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
  let applySnapshot:
    (WorkspaceTabLayoutState)
      -> ApplyBonsplitLayoutSnapshotResult
  let focusPaneContent: (PaneContentID) -> PaneFocusResult
  let recordIgnoredFocusCallback: (PaneContentID?, PaneSlotID?) -> Void
  var dispatchAction: @MainActor (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult
  @ObservationIgnored public var confirmAction: ActionConfirmationRequester
  /// Installation ID of the server that owns these panes; it scopes copied pane IDs.
  @ObservationIgnored public var paneOwnerServerID: @MainActor () -> String? = { nil }
  @ObservationIgnored public var openInPopup: @MainActor (PaneContentID) -> Void = { _ in }
  @ObservationIgnored private var interactionFocusRealizedHandler:
    ((PaneContentID, String) -> Void)?
  weak var layoutLifecycleRecorder: PaneLayoutLifecycleRecording?

  @ObservationIgnored private nonisolated(unsafe) var themeObserver: NSObjectProtocol?

  deinit {
    if let themeObserver { NotificationCenter.default.removeObserver(themeObserver) }
  }

  var isRetiredFromLayout = false
  /// Each divider's ratio, by the slots on its two sides, as Bonsplit reported it right after the
  /// last install. A later ratio that differs is the user moving the divider.
  var dividerBaseline: [Set<PaneSlotID>: Double]?
  @ObservationIgnored var dividerSave: Task<Void, Never>?
  @ObservationIgnored var dividerSaveDelay: Duration = .milliseconds(200)
  /// Sends a divider's ratio to the server, named by branch id; false when it was refused.
  @ObservationIgnored public var setDividerRatio: @MainActor (String, Double) async -> Bool = {
    _, _ in true
  }
  /// This tab as the store has it now, for reinstalling after the server refused a divider.
  @ObservationIgnored public var currentTabRecord: @MainActor () -> WorkspaceTabRecord? = { nil }
  var paneIDMap: [PaneID: PaneSlotID] = [:] {
    didSet { paneIDsBySlotIDCache = nil }
  }
  var tabIDMap: [TabID: PaneContentID] = [:] {
    didSet { tabIDsByContentIDCache = nil }
  }
  /// Reverse lookups of the two maps above, built on first use after a change.
  @ObservationIgnored var paneIDsBySlotIDCache: [PaneSlotID: PaneID]?
  @ObservationIgnored var tabIDsByContentIDCache: [PaneContentID: TabID]?
  /// Survives tab rebuilds, which recreate Bonsplit tabs with loading off.
  var loadingPaneContentIDs: Set<PaneContentID> = []
  var contentByID: [PaneContentID: PaneContentRecord] = [:]
  var knownSlotRecordsByID: [PaneSlotID: PaneSlotRecord] = [:]
  var isApplyingProgrammaticSplit = false
  var isApplyingProgrammaticFocus = false
  var suppressProgrammaticSplitGeometryUntil: Date?
  @ObservationIgnored var programmaticSplitSuppressionNow: () -> Date = Date.init

  public var ibudoPaneCount: Int {
    Set(paneIDMap.values).count
  }

  public var mappedTabCount: Int {
    tabIDMap.count
  }

  /// The content on show in the split that has focus.
  public var focusedPaneContentID: PaneContentID? {
    guard let paneID = controller.focusedPaneId, let tab = controller.selectedTab(inPane: paneID)
    else { return nil }
    return tabIDMap[tab.id]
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
    applySnapshot:
      @escaping (WorkspaceTabLayoutState) -> ApplyBonsplitLayoutSnapshotResult,
    focusPaneContent: @escaping (PaneContentID) -> PaneFocusResult = { .notFound($0) },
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
    self.applySnapshot = applySnapshot
    self.focusPaneContent = focusPaneContent
    self.recordIgnoredFocusCallback = recordIgnoredFocusCallback
    self.dispatchAction = dispatchAction
    self.confirmAction = confirmAction
    self.layoutLifecycleRecorder = layoutLifecycleRecorder
    self.paneContentRenderer =
      paneContentRenderer
      ?? PaneContentRenderer.placeholder(splitRight: { _ in }, splitDown: { _ in })
    self.controller = BonsplitController(configuration: Self.makeConfiguration())
    super.init()
    themeObserver = NotificationCenter.default.addObserver(
      forName: AppAppearanceState.didChange, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.applyTheme() }
    }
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
    recordDividerBaseline()
    repairVisibleTerminalHostsAfterLayout()
  }

  public static func tabIconName(for paneContent: PaneContentRecord) -> String {
    paneContent.kind.symbolName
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
    } else if let host = paneContent.browserContext?.sshLaunchIdentity {
      // On a public site too: localhost typed in this pane still means that host.
      identity = host
      capturedName = host.displayLabel
    } else if let context = paneContent.diffContext {
      return diffConnectionLabel(for: context, profileDisplayName: profileDisplayName)
    } else {
      return nil
    }
    switch identity {
    case .profile(let id, _, _): return profileDisplayName(id) ?? capturedName
    }
  }

  public static func diffConnectionLabel(for context: DiffPaneContext,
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
    guard content.kind == .diff, let context = content.diffContext else {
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
        .overlay(alignment: .top) { PaneProgressBarView(paneID: request.paneContentID) }
      guard request.kind == .sshTerminal, let managedSSHCloseState else { return AnyView(content) }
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

    if request.kind == .diff {
      return paneContentRenderer.renderDiff(request)
    }

    return placeholderContentRenderer().render(request)
  }

  public func setStatusGlyph(_ indicator: PaneStatusIndicator?, for paneID: PaneContentID) {
    guard let tabID = tabID(for: paneID) else { return }
    controller.updateTab(tabID, statusGlyph: .some(indicator.map(Self.statusGlyph)))
  }

  /// Applies the store's current status to tabs that were just created or rebuilt.
  public func refreshStatusGlyphs(_ indicator: (PaneContentID) -> PaneStatusIndicator?) {
    for (tabID, paneID) in tabIDMap {
      controller.updateTab(tabID, statusGlyph: .some(indicator(paneID).map(Self.statusGlyph)))
    }
  }

  private static func statusGlyph(_ indicator: PaneStatusIndicator) -> TabStatusGlyph {
    switch indicator {
    case .spinner: .spinner
    // A tab-sized ring cannot show 1% steps, and every glyph change redraws the tab strip, so
    // fast progress moves it in 5% steps. The pane's bar keeps the exact percent.
    case .ring(let percent, let tone):
      .ring(percent: Int((Double(percent) / 5).rounded()) * 5, tone: tone.tabTone)
    case .failed: .failed
    case .done: .done
    case .needsYou: .needsYou
    }
  }

  public func updatePaneContent(_ paneContent: PaneContentRecord) {
    guard contentByID[paneContent.id] != nil else {
      return
    }
    contentByID[paneContent.id] = paneContent
    updateControllerTabTitle(for: paneContent.id)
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

extension PaneStatusTone {
  fileprivate var tabTone: TabStatusTone {
    switch self {
    case .accent: .accent
    case .warning: .warning
    case .error: .error
    case .success: .success
    }
  }
}
