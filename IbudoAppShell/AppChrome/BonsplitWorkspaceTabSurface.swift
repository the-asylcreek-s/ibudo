import Bonsplit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import Observation
import SwiftUI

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

public enum PaneSurfaceTargetResult: Equatable, Sendable {
  case succeeded(PaneContentID)
  case unavailable(String)
  case rejected(String)
}

public typealias ActionConfirmationRequester =
  @MainActor (ActionConfirmationPrompt, ActionRequest) -> Bool

@MainActor
@Observable
public final class BonsplitWorkspaceTabSurface: NSObject, @MainActor BonsplitDelegate {
  public let workspaceTabID: WorkspaceTabID
  public let controller: BonsplitController
  let managedSSHCloseState: ManagedSSHCloseState?
  @ObservationIgnored public var paneContentRenderer: PaneContentRenderer
  public private(set) var keyboardFocusRevision: UInt64 = 0

  let sshProfileDisplayName: (UUID) -> String?
  let reservePane: (PaneContentID?) -> ReservedPanePlaceholder
  let applySnapshot:
    (WorkspaceTabLayoutState, PaneContentRecord?)
      -> ApplyBonsplitLayoutSnapshotResult
  let focusPaneContent: (PaneContentID) -> PaneFocusResult
  let preflightClosePaneContent: (PaneContentID) -> PaneContentCloseResult
  let closePaneContent: (PaneContentID) -> PaneContentCloseResult
  let recordDirectCloseMutation: () -> Void
  let recordIgnoredFocusCallback: (PaneContentID?, PaneSlotID?) -> Void
  var dispatchAction: @MainActor (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult
  @ObservationIgnored public var confirmAction: ActionConfirmationRequester
  /// Installation ID of the server that owns these panes; it scopes copied pane IDs.
  @ObservationIgnored public var paneOwnerServerID: @MainActor () -> String? = { nil }
  @ObservationIgnored private var interactionFocusRealizedHandler:
    ((PaneContentID, String) -> Void)?
  weak var layoutLifecycleRecorder: PaneLayoutLifecycleRecording?

  var isRetiredFromLayout = false
  var installedGeometryRoot: SerializedSplitLayoutNode?
  var paneIDMap: [PaneID: PaneSlotID] = [:]
  var tabIDMap: [TabID: PaneContentID] = [:]
  /// Survives tab rebuilds, which recreate Bonsplit tabs with loading off.
  var loadingPaneContentIDs: Set<PaneContentID> = []
  var contentByID: [PaneContentID: PaneContentRecord] = [:]
  var knownSlotRecordsByID: [PaneSlotID: PaneSlotRecord] = [:]
  var isApplyingProgrammaticSplit = false
  var isApplyingProgrammaticClose = false
  var isApplyingProgrammaticFocus = false
  var suppressProgrammaticSplitGeometryUntil: Date?
  @ObservationIgnored var programmaticSplitSuppressionNow: () -> Date = Date.init

  public var ibudoPaneCount: Int {
    Set(paneIDMap.values).count
  }

  public var mappedTabCount: Int {
    tabIDMap.count
  }

  public func setActive(_ isActive: Bool) {
    controller.isInteractive = isActive
  }

  public func retireFromLayout() {
    setActive(false)
    isRetiredFromLayout = true
    cancelPendingInteractionFocus()
    bindInteractionFocusRealizedHandler(nil)
    controller.delegate = nil
    dispatchAction = { _, _ in
      .unavailable(ActionUnavailable(reason: "Workspace tab removed", diagnosticCode: "tab_not_found"))
    }
    paneIDMap.removeAll()
    tabIDMap.removeAll()
    contentByID.removeAll()
    knownSlotRecordsByID.removeAll()
  }

  public func setKeyboardFocusedPaneContentID(_ paneContentID: PaneContentID?) {
    guard let paneContentID else {
      controller.keyboardFocusedPaneId = nil
      return
    }
    controller.keyboardFocusedPaneId = paneID(for: paneContentID)
  }

  public func setKeyboardFocusRevision(
    _ revision: UInt64,
    paneContentID: PaneContentID,
    intendedWindowID: String?
  ) {
    keyboardFocusRevision = max(keyboardFocusRevision, revision)
    guard contentByID[paneContentID]?.kind == .filePreview,
      let paneID = paneID(for: paneContentID)
    else {
      return
    }
    controller.requestPaneInteractionFocusReverification(
      paneID,
      intendedWindowID: intendedWindowID,
      revision: revision
    )
  }

  public func isKeyboardFocusedPaneContentID(_ paneContentID: PaneContentID) -> Bool {
    guard
      let paneID = paneID(for: paneContentID),
      let tabID = tabID(for: paneContentID)
    else {
      return false
    }
    return controller.keyboardFocusedPaneId == paneID
      && controller.selectedTab(inPane: paneID)?.id == tabID
  }

  @discardableResult
  public func realizeInteractionFocus(
    paneContentID: PaneContentID,
    intendedWindowID: String? = nil
  ) -> Bool {
    guard contentByID[paneContentID]?.kind == .filePreview,
      let paneID = paneID(for: paneContentID)
    else {
      return false
    }
    return controller.realizePaneInteractionFocus(
      paneID,
      intendedWindowID: intendedWindowID
    )
  }

  public func isInteractionFocusRealized(
    paneContentID: PaneContentID,
    intendedWindowID: String? = nil
  ) -> Bool {
    guard contentByID[paneContentID]?.kind == .filePreview,
      let paneID = paneID(for: paneContentID)
    else {
      return false
    }
    return controller.isPaneInteractionFocusRealized(
      paneID,
      intendedWindowID: intendedWindowID
    )
  }

  public func bindInteractionFocusRealizedHandler(
    _ handler: ((PaneContentID, String) -> Void)?
  ) {
    interactionFocusRealizedHandler = handler
  }

  public func cancelPendingInteractionFocus() {
    controller.cancelPendingPaneInteractionFocus()
  }

  public func isVisiblePaneContentID(_ paneContentID: PaneContentID) -> Bool {
    guard controller.isInteractive,
      let paneID = paneID(for: paneContentID),
      let tabID = tabID(for: paneContentID)
    else {
      return false
    }
    return controller.selectedTab(inPane: paneID)?.id == tabID
  }

  public init(
    workspaceTabID: WorkspaceTabID,
    layoutState: WorkspaceTabLayoutState,
    paneContents: [PaneContentRecord],
    reservePane: @escaping (PaneContentID?) -> ReservedPanePlaceholder,
    applySnapshot:
      @escaping (
        WorkspaceTabLayoutState,
        PaneContentRecord?
      ) -> ApplyBonsplitLayoutSnapshotResult,
    focusPaneContent: @escaping (PaneContentID) -> PaneFocusResult = { .notFound($0) },
    preflightClosePaneContent: @escaping (PaneContentID) -> PaneContentCloseResult = {
      .paneNotFound($0)
    },
    closePaneContent: @escaping (PaneContentID) -> PaneContentCloseResult = { .paneNotFound($0) },
    recordDirectCloseMutation: @escaping () -> Void = {},
    recordIgnoredFocusCallback: @escaping (PaneContentID?, PaneSlotID?) -> Void = { _, _ in },
    dispatchAction:
      @escaping @MainActor (
        ActionRequest, ActionDispatchConfirmation
      ) -> ActionDispatchResult = { _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "Action dispatch unavailable", diagnosticCode: "dispatch_unavailable"))
      },
    confirmAction: @escaping ActionConfirmationRequester = { _, _ in false },
    layoutLifecycleRecorder: PaneLayoutLifecycleRecording? = nil,
    paneContentRenderer: PaneContentRenderer? = nil,
    sshProfileDisplayName: @escaping (UUID) -> String? = { _ in nil },
    managedSSHCloseState: ManagedSSHCloseState? = nil
  ) {
    self.sshProfileDisplayName = sshProfileDisplayName
    self.managedSSHCloseState = managedSSHCloseState
    self.workspaceTabID = workspaceTabID
    self.reservePane = reservePane
    self.applySnapshot = applySnapshot
    self.focusPaneContent = focusPaneContent
    self.preflightClosePaneContent = preflightClosePaneContent
    self.closePaneContent = closePaneContent
    self.recordDirectCloseMutation = recordDirectCloseMutation
    self.recordIgnoredFocusCallback = recordIgnoredFocusCallback
    self.dispatchAction = dispatchAction
    self.confirmAction = confirmAction
    self.layoutLifecycleRecorder = layoutLifecycleRecorder
    self.paneContentRenderer =
      paneContentRenderer
      ?? PaneContentRenderer.placeholder(splitRight: { _ in }, splitDown: { _ in })
    self.controller = BonsplitController(configuration: Self.configuration)
    super.init()
    self.controller.onPaneInteractionFocusRealized = { [weak self] paneID, windowID in
      guard let self, let paneContentID = self.selectedPaneContentID(for: paneID) else {
        return
      }
      self.interactionFocusRealizedHandler?(paneContentID, windowID)
    }
    if paneContentRenderer == nil {
      self.paneContentRenderer = PaneContentRenderer.placeholder(
        splitRight: { [weak self] paneContentID in
          _ = self?.requestSplitRightFromVisibleControl(paneContentID: paneContentID)
        },
        splitDown: { [weak self] paneContentID in
          _ = self?.requestSplitDownFromVisibleControl(paneContentID: paneContentID)
        }
      )
    }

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
      title: Self.tabTitle(for: initialPaneContent),
      hasCustomTitle: initialPaneContent.titleOverride != nil,
      icon: Self.tabIconName(for: initialPaneContent),
      leadingBadge: tabLeadingBadge(for: initialPaneContent),
      tooltip: tabTooltip(for: initialPaneContent),
      kind: Self.tabKindName(for: initialPaneContent),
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
    repairVisibleTerminalHostsAfterLayout()
  }

  public static func tabIconName(for paneContent: PaneContentRecord) -> String {
    switch paneContent.kind {
    case .browser:
      "globe"
    case .filePreview:
      "doc.text"
    case .changes:
      "plus.forwardslash.minus"
    case .sshTerminal:
      "desktopcomputer"
    default:
      "terminal"
    }
  }

  public static func tabTitle(for paneContent: PaneContentRecord) -> String {
    paneContent.effectiveTitle
  }

  public static func tabBadge(for paneContent: PaneContentRecord,
    profileDisplayName: (UUID) -> String? = { _ in nil }) -> String? {
    let identity: SSHPaneLaunchIdentity
    let capturedName: String
    if let context = paneContent.sshTerminalContext {
      identity = context.launchIdentity
      capturedName = context.resolvedDisplayLabel
    } else if let remote = paneContent.filePreviewContext?.location.remote {
      identity = remote.launchIdentity
      capturedName = remote.sourceLabel
    } else if let context = paneContent.changesContext {
      return changesConnectionLabel(for: context, profileDisplayName: profileDisplayName)
    } else {
      return nil
    }
    switch identity {
    case .profile(let id, _, _): return profileDisplayName(id) ?? capturedName
    }
  }

  public static func changesConnectionLabel(for context: ChangesPaneContext,
    profileDisplayName: (UUID) -> String? = { _ in nil }) -> String? {
    guard case .ssh(let identity) = context.repositoryID.endpoint else { return nil }
    let name: String
    switch identity {
    case .profile(let id, _, _): name = profileDisplayName(id) ?? identity.displayLabel
    }
    return name
  }

  func tabLeadingBadge(for content: PaneContentRecord) -> String? {
    Self.tabBadge(for: content, profileDisplayName: sshProfileDisplayName)
  }

  func tabTooltip(for content: PaneContentRecord) -> String? {
    guard content.kind == .changes, let context = content.changesContext else {
      return Self.tabTooltip(for: content, profileDisplayName: sshProfileDisplayName)
    }
    var lines = [tabLeadingBadge(for: content), context.repositoryID.root].compactMap { $0 }
    if case .commit(let objectID) = context.capturedSource {
      lines.insert(String(objectID.rawValue.prefix(7)), at: 0)
    }
    return lines.joined(separator: "\n")
  }

  public static func tabKindName(for paneContent: PaneContentRecord) -> String {
    paneContent.kind.rawValue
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

  public func renderRequest(for tabID: TabID, in paneID: PaneID) -> PaneContentRenderRequest? {
    guard
      let contentID = tabIDMap[tabID],
      let content = contentByID[contentID]
    else {
      return nil
    }

    let selectedTabID = controller.selectedTab(inPane: paneID)?.id
    let isKeyboardFocused =
      controller.isInteractive && controller.keyboardFocusedPaneId == paneID
      && selectedTabID == tabID

    return PaneContentRenderRequest(
      workspaceTabID: workspaceTabID,
      paneContentID: content.id,
      displayIndex: content.displayIndex,
      title: content.effectiveTitle,
      kind: content.kind,
      paneContent: content,
      isVisible: selectedTabID == tabID,
      isKeyboardFocused: isKeyboardFocused,
      keyboardFocusRevision: keyboardFocusRevision
    )
  }

  public func renderContent(for tabID: TabID, in paneID: PaneID) -> AnyView {
    guard let request = renderRequest(for: tabID, in: paneID) else {
      return AnyView(EmptyView())
    }

    if request.kind.isTerminalLike {
      let content = paneContentRenderer.render(request)
      guard request.kind == .sshTerminal, let managedSSHCloseState else { return content }
      return AnyView(
        content.overlay(alignment: .top) {
          SSHClosingIndicator(state: managedSSHCloseState, paneID: request.paneContentID)
        })
    }

    if request.kind == .filePreview {
      return AnyView(
        paneContentRenderer.renderFilePreview(request)
          .environment(\.paneContentIsVisible, request.isVisible))
    }

    if request.kind == .browser {
      return paneContentRenderer.renderBrowser(request)
    }

    if request.kind == .changes {
      return paneContentRenderer.renderChanges(request)
    }

    return placeholderContentRenderer().render(request)
  }

  public func refreshNotificationBadges(_ hasUnread: (PaneContentID) -> Bool) {
    for (tabID, paneID) in tabIDMap {
      controller.updateTab(tabID, showsNotificationBadge: hasUnread(paneID))
    }
  }

  public func setNotificationBadge(_ visible: Bool, for paneID: PaneContentID) {
    guard let tabID = tabID(for: paneID) else { return }
    controller.updateTab(tabID, showsNotificationBadge: visible)
  }

  public func updatePaneContentTitle(
    paneContentID: PaneContentID,
    titleOverride: String?
  ) {
    guard contentByID[paneContentID] != nil else {
      return
    }
    contentByID[paneContentID]?.titleOverride = titleOverride
    updateControllerTabTitle(for: paneContentID)
  }

  public func updatePaneContent(_ paneContent: PaneContentRecord) {
    guard contentByID[paneContent.id] != nil else {
      return
    }
    contentByID[paneContent.id] = paneContent
    updateControllerTabTitle(for: paneContent.id)
  }

  public func replacePaneContent(
    _ oldPaneContentID: PaneContentID,
    with paneContent: PaneContentRecord
  ) -> Bool {
    guard let tabID = tabID(for: oldPaneContentID) else {
      return false
    }

    tabIDMap[tabID] = paneContent.id
    contentByID[oldPaneContentID] = nil
    contentByID[paneContent.id] = paneContent
    updateControllerTabTitle(for: paneContent.id)
    return true
  }

  public func setPaneContentLoading(_ paneContentID: PaneContentID, isLoading: Bool) {
    if isLoading {
      loadingPaneContentIDs.insert(paneContentID)
    } else {
      loadingPaneContentIDs.remove(paneContentID)
    }
    guard let tabID = tabID(for: paneContentID) else { return }
    controller.updateTab(tabID, isLoading: isLoading)
  }

  private func updateControllerTabTitle(for paneContentID: PaneContentID) {
    guard let tabID = tabID(for: paneContentID),
      let paneContent = contentByID[paneContentID]
    else {
      return
    }
    controller.updateTab(
      tabID,
      title: Self.tabTitle(for: paneContent),
      icon: .some(Self.tabIconName(for: paneContent)),
      leadingBadge: .some(tabLeadingBadge(for: paneContent)),
      tooltip: .some(tabTooltip(for: paneContent)),
      kind: .some(Self.tabKindName(for: paneContent)),
      hasCustomTitle: paneContent.titleOverride != nil
    )
  }

  private func placeholderContentRenderer() -> PaneContentRenderer {
    PaneContentRenderer.placeholder(
      splitRight: { [weak self] paneContentID in
        _ = self?.requestSplitRightFromVisibleControl(paneContentID: paneContentID)
      },
      splitDown: { [weak self] paneContentID in
        _ = self?.requestSplitDownFromVisibleControl(paneContentID: paneContentID)
      }
    )
  }

  func repairVisibleTerminalHostsAfterLayout() {
    let requests = controller.allPaneIds.compactMap { paneID -> PaneContentRenderRequest? in
      guard let tabID = controller.selectedTab(inPane: paneID)?.id else {
        return nil
      }
      return renderRequest(for: tabID, in: paneID)
    }.filter { $0.kind.isTerminalLike }

    guard !requests.isEmpty else {
      return
    }

    paneContentRenderer.repairVisibleContent(requests)
  }
}

private struct SSHClosingIndicator: View {
  let state: ManagedSSHCloseState
  let paneID: PaneContentID

  var body: some View {
    if state.paneIDs.contains(paneID) {
      HStack(spacing: 8) {
        ProgressView().controlSize(.small)
        Text("Closing…")
      }
      .font(AppChromeStyle.bodyFont(size: 12))
      .padding(8)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
      .padding(8)
      .allowsHitTesting(false)
    }
  }
}
