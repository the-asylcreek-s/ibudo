import Bonsplit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import Observation

public struct PanePlaceholderItem: Equatable, Sendable {
  public let id: PaneContentID
  public let displayIndex: Int
  public let title: String
  public let kind: PaneKind
}

public enum PaneSurfaceOperationResult: Equatable, Sendable {
  case succeeded
  case unavailable(String)
  case rejected(String)
}

@MainActor
@Observable
public final class BonsplitWorkspaceTabSurface: NSObject, @MainActor BonsplitDelegate {
  public let workspaceTabID: WorkspaceTabID
  public let controller: BonsplitController

  let reservePane: () -> ReservedPanePlaceholder
  let applySnapshot:
    (WorkspaceTabLayoutState, PaneContentRecord?)
      -> ApplyBonsplitLayoutSnapshotResult
  let focusPaneContent: (PaneContentID) -> PaneFocusResult
  let closePaneContent: (PaneContentID) -> PaneContentCloseResult
  let recordIgnoredFocusCallback: (PaneContentID?, PaneSlotID?) -> Void
  let dispatchAction: @MainActor (ActionRequest) -> ActionDispatchResult
  weak var layoutLifecycleRecorder: PaneLayoutLifecycleRecording?

  var paneIDMap: [PaneID: PaneSlotID] = [:]
  var tabIDMap: [TabID: PaneContentID] = [:]
  var contentByID: [PaneContentID: PaneContentRecord] = [:]
  var knownSlotRecordsByID: [PaneSlotID: PaneSlotRecord] = [:]
  var isApplyingProgrammaticSplit = false
  var suppressCloseSync: Set<PaneContentID> = []
  var suppressProgrammaticSplitGeometryUntil: Date?

  public var ibudoPaneCount: Int {
    Set(paneIDMap.values).count
  }

  public var mappedTabCount: Int {
    tabIDMap.count
  }

  public init(
    workspaceTabID: WorkspaceTabID,
    layoutState: WorkspaceTabLayoutState,
    paneContents: [PaneContentRecord],
    reservePane: @escaping () -> ReservedPanePlaceholder,
    applySnapshot:
      @escaping (
        WorkspaceTabLayoutState,
        PaneContentRecord?
      ) -> ApplyBonsplitLayoutSnapshotResult,
    focusPaneContent: @escaping (PaneContentID) -> PaneFocusResult = { .notFound($0) },
    closePaneContent: @escaping (PaneContentID) -> PaneContentCloseResult = { .paneNotFound($0) },
    recordIgnoredFocusCallback: @escaping (PaneContentID?, PaneSlotID?) -> Void = { _, _ in },
    dispatchAction: @escaping @MainActor (ActionRequest) -> ActionDispatchResult = { _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable", diagnosticCode: "dispatch_unavailable"))
    },
    layoutLifecycleRecorder: PaneLayoutLifecycleRecording? = nil
  ) {
    self.workspaceTabID = workspaceTabID
    self.reservePane = reservePane
    self.applySnapshot = applySnapshot
    self.focusPaneContent = focusPaneContent
    self.closePaneContent = closePaneContent
    self.recordIgnoredFocusCallback = recordIgnoredFocusCallback
    self.dispatchAction = dispatchAction
    self.layoutLifecycleRecorder = layoutLifecycleRecorder
    self.controller = BonsplitController(configuration: Self.configuration)
    super.init()

    let contentIDs = paneContents.map(\.id)
    guard layoutState.validationResult(contentIDs: contentIDs) == .valid else {
      return
    }

    let slotRecordsByID = Dictionary(
      uniqueKeysWithValues: layoutState.slotRecords.map { ($0.id, $0) })
    knownSlotRecordsByID = slotRecordsByID
    let paneContentsByID = Dictionary(uniqueKeysWithValues: paneContents.map { ($0.id, $0) })
    let initialSlotID = layoutState.root.firstLeafSlotID
    guard
      let initialPaneContent = Self.selectedPaneContent(
        for: initialSlotID,
        slotRecordsByID: slotRecordsByID,
        paneContentsByID: paneContentsByID
      )
    else {
      return
    }

    let defaultTabIDs = controller.allTabIds
    let tabID = controller.createTab(
      title: initialPaneContent.effectiveTitle,
      icon: "terminal",
      inPane: controller.focusedPaneId
    )
    for defaultTabID in defaultTabIDs {
      _ = controller.closeTab(defaultTabID)
    }

    guard let focusedPaneID = controller.focusedPaneId, let tabID else {
      return
    }

    paneIDMap[focusedPaneID] = initialSlotID
    tabIDMap[tabID] = initialPaneContent.id
    contentByID[initialPaneContent.id] = initialPaneContent
    restore(
      node: layoutState.root,
      into: focusedPaneID,
      slotRecordsByID: slotRecordsByID,
      paneContentsByID: paneContentsByID
    )
    if let selectedSlotID = layoutState.selectedSlotID,
      let selectedPaneID = paneIDMap.first(where: { $0.value == selectedSlotID })?.key
    {
      controller.focusPane(selectedPaneID)
    }
    controller.delegate = self
    installActionMediatedBonsplitRequests()
  }

  public func placeholderItem(for tabID: TabID) -> PanePlaceholderItem? {
    guard
      let contentID = tabIDMap[tabID],
      let content = contentByID[contentID]
    else {
      return nil
    }

    return PanePlaceholderItem(
      id: content.id,
      displayIndex: content.displayIndex,
      title: content.effectiveTitle,
      kind: content.kind
    )
  }

  public func updatePaneContentTitle(
    paneContentID: PaneContentID,
    titleOverride: String?
  ) {
    guard contentByID[paneContentID] != nil else {
      return
    }
    contentByID[paneContentID]?.titleOverride = titleOverride
  }
}
