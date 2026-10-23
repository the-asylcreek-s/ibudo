import Bonsplit
import CoreGraphics
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

extension AppShellBonsplitLayoutAdapterTests {
  @MainActor
  final class BonsplitSurfaceHarness {
    private var nextPaneIndex = 2
    private(set) var appliedSnapshots: [WorkspaceTabLayoutState] = []
    private(set) var persistedLayoutState: WorkspaceTabLayoutState?
    private(set) var focusedPaneContentIDs: [PaneContentID] = []
    private(set) var closedPaneContentIDs: [PaneContentID] = []
    private(set) var ignoredFocusCallbacks:
      [(paneID: PaneContentID?, diagnosticSlotID: PaneSlotID?)] = []
    var applyResult: ApplyBonsplitLayoutSnapshotResult
    var applyResults: [ApplyBonsplitLayoutSnapshotResult] = []
    var closeResult: PaneContentCloseResult?
    var reservedTitleOverride: String?
    private let dispatchAction:
      @MainActor @Sendable (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult

    init(
      applyResult: ApplyBonsplitLayoutSnapshotResult = .applied("tab-1"),
      dispatchAction:
        @escaping @MainActor @Sendable (
          ActionRequest, ActionDispatchConfirmation
        ) -> ActionDispatchResult = { _, _ in
          .unavailable(
            ActionUnavailable(
              reason: "dispatch_unavailable", diagnosticCode: "dispatch_unavailable"))
        }
    ) {
      self.applyResult = applyResult
      self.dispatchAction = dispatchAction
    }

    func makeSurface(
      initialTitleOverride: String? = nil,
      layoutLifecycleRecorder: PaneLayoutLifecycleRecording? = nil,
      sshProfileDisplayName: @escaping (UUID) -> String? = { _ in nil }
    ) -> BonsplitWorkspaceTabSurface {
      let initialLayoutState = WorkspaceTabLayoutState.initial(
        slotID: "slot-1",
        paneContentID: "pane-1",
        now: Date(timeIntervalSince1970: 1)
      )
      persistedLayoutState = initialLayoutState
      return BonsplitWorkspaceTabSurface(
        workspaceTabID: "tab-1",
        layoutState: initialLayoutState,
        paneContents: [
          PaneContentRecord(
            id: "pane-1",
            displayIndex: 1,
            kind: .terminal,
            titleOverride: initialTitleOverride,
            fallbackTitle: "Terminal 1"
          )
        ],
        reservePane: { [self] _ in reservePane() },
        applySnapshot: { [weak self] snapshot, _ in
          guard let self else {
            return .applied("tab-1")
          }
          appliedSnapshots.append(snapshot)
          let result = nextApplyResult()
          if case .applied = result {
            persistedLayoutState = snapshot
          }
          return result
        },
        focusPaneContent: { [weak self] paneID in
          self?.focusedPaneContentIDs.append(paneID)
          return .focused(paneID)
        },
        preflightClosePaneContent: { [weak self] paneID in
          self?.closeResult ?? .closed(closedPaneContentID: paneID, selectedPaneContentID: nil)
        },
        closePaneContent: { [weak self] paneID in
          self?.closedPaneContentIDs.append(paneID)
          return self?.closeResult
            ?? .closed(closedPaneContentID: paneID, selectedPaneContentID: nil)
        },
        recordIgnoredFocusCallback: { [weak self] paneID, selectedSlotID in
          self?.ignoredFocusCallbacks.append((paneID: paneID, diagnosticSlotID: selectedSlotID))
        },
        dispatchAction: dispatchAction,
        layoutLifecycleRecorder: layoutLifecycleRecorder,
        sshProfileDisplayName: sshProfileDisplayName
      )
    }

    private func reservePane() -> ReservedPanePlaceholder {
      defer { nextPaneIndex += 1 }
      return ReservedPanePlaceholder(
        slotID: PaneSlotID("slot-\(nextPaneIndex)"),
        paneContent: PaneContentRecord(
          id: PaneContentID("pane-\(nextPaneIndex)"),
          displayIndex: nextPaneIndex,
          kind: .terminal,
          titleOverride: reservedTitleOverride,
          fallbackTitle: "Terminal \(nextPaneIndex)"
        )
      )
    }

    func appendPaneContent(
      to surface: BonsplitWorkspaceTabSurface,
      slotID: PaneSlotID
    ) -> PaneContentID? {
      guard let paneID = surface.paneIDMap.first(where: { $0.value == slotID })?.key else {
        return nil
      }

      let reservation = reservePane()
      guard
        let tabID = surface.controller.createTab(
          title: reservation.paneContent.effectiveTitle,
          icon: "terminal",
          inPane: paneID
        )
      else {
        return nil
      }

      surface.tabIDMap[tabID] = reservation.paneContent.id
      surface.contentByID[reservation.paneContent.id] = reservation.paneContent
      _ = surface.reconcile()
      return reservation.paneContent.id
    }

    private func nextApplyResult() -> ApplyBonsplitLayoutSnapshotResult {
      guard !applyResults.isEmpty else {
        return applyResult
      }
      return applyResults.removeFirst()
    }
  }

  @MainActor
  final class ActionDispatchRecorder: @unchecked Sendable {
    private(set) var requests: [ActionRequest] = []
    private(set) var confirmations: [ActionDispatchConfirmation] = []
    let result: ActionDispatchResult

    init(result: ActionDispatchResult = .succeeded(ActionDispatchReceipt(actionID: "pane.action")))
    {
      self.result = result
    }

    @MainActor
    func dispatch(
      _ request: ActionRequest,
      confirmation: ActionDispatchConfirmation
    ) -> ActionDispatchResult {
      requests.append(request)
      confirmations.append(confirmation)
      return result
    }
  }

  @MainActor
  struct BonsplitSurfaceSnapshot: Equatable {
    let mappedTabCount: Int
    let ibudoPaneCount: Int
    let controllerTabIDs: [TabID]
    let controllerPaneIDs: [PaneID]
    let tabIDMap: [TabID: PaneContentID]
    let paneIDMap: [PaneID: PaneSlotID]

    init(_ surface: BonsplitWorkspaceTabSurface) {
      mappedTabCount = surface.mappedTabCount
      ibudoPaneCount = surface.ibudoPaneCount
      controllerTabIDs = surface.controller.allTabIds
      controllerPaneIDs = surface.controller.allPaneIds
      tabIDMap = surface.tabIDMap
      paneIDMap = surface.paneIDMap
    }
  }
}
