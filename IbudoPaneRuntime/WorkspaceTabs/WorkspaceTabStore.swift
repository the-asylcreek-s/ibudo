import Foundation
import IbudoCore

@MainActor
public final class WorkspaceTabStore {
  public private(set) var tabs: [WorkspaceTabRecord]
  public private(set) var selectedTabID: WorkspaceTabID
  private weak var lifecycleRecorder: WorkspaceTabLifecycleRecording?
  private weak var paneLifecycleRecorder: PaneContentLifecycleRecording?
  private var nextPaneSlotIndex: Int
  private let defaultTerminalCWD: String

  private var idGenerator: WorkspaceTabIDGenerator
  private var paneContentIDGenerator: PaneContentIDGenerator
  private let workspaceTabIDAllocator: (() -> WorkspaceTabID)?
  private let paneContentIDAllocator: (() -> PaneContentID)?

  public var selectedTab: WorkspaceTabRecord? {
    tabs.first { $0.id == selectedTabID }
  }

  public var selectedTabComposerState: ComposerTabState? {
    selectedTab?.composerState
  }

  public var selectedTabComposerProjection: WorkspaceTabComposerProjection? {
    guard let composerState = selectedTabComposerState else {
      return nil
    }

    return WorkspaceTabComposerProjection(
      workspaceTabID: selectedTabID,
      composerDraft: composerState.composerDraft,
      presentation: composerState.presentation,
      targetAvailability: selectedTabComposerTargetAvailability
    )
  }

  public var selectedTabComposerTargetAvailability: ComposerTargetAvailability {
    ComposerTargetResolver.resolve(tabs: tabs, selectedTabID: selectedTabID)
  }

  public init(
    idGenerator: WorkspaceTabIDGenerator = .uuid(),
    paneContentIDGenerator: PaneContentIDGenerator = .deterministic(prefix: "pane"),
    workspaceTabIDAllocator: (() -> WorkspaceTabID)? = nil,
    paneContentIDAllocator: (() -> PaneContentID)? = nil,
    defaultTerminalCWD: String = NSHomeDirectory(),
    now: Date = Date(),
    lifecycleRecorder: WorkspaceTabLifecycleRecording? = nil,
    paneLifecycleRecorder: PaneContentLifecycleRecording? = nil
  ) {
    var generator = idGenerator
    var paneGenerator = paneContentIDGenerator
    let tab = Self.makeTab(
      id: workspaceTabIDAllocator?() ?? generator.nextID(),
      displayIndex: 1,
      paneID: paneContentIDAllocator?() ?? paneGenerator.nextID(),
      slotID: PaneSlotID("slot-1"),
      terminalCWD: defaultTerminalCWD,
      now: now
    )
    self.idGenerator = generator
    self.paneContentIDGenerator = paneGenerator
    self.workspaceTabIDAllocator = workspaceTabIDAllocator
    self.paneContentIDAllocator = paneContentIDAllocator
    self.nextPaneSlotIndex = 2
    self.defaultTerminalCWD = defaultTerminalCWD
    self.lifecycleRecorder = lifecycleRecorder
    self.paneLifecycleRecorder = paneLifecycleRecorder
    self.tabs = [tab]
    self.selectedTabID = tab.id
  }

  public init(
    restoredTabs: [WorkspaceTabRecord],
    selectedTabID: WorkspaceTabID,
    idGenerator: WorkspaceTabIDGenerator = .uuid(),
    paneContentIDGenerator: PaneContentIDGenerator = .deterministic(prefix: "pane"),
    workspaceTabIDAllocator: (() -> WorkspaceTabID)? = nil,
    paneContentIDAllocator: (() -> PaneContentID)? = nil,
    defaultTerminalCWD: String = NSHomeDirectory(),
    now _: Date = Date(),
    lifecycleRecorder: WorkspaceTabLifecycleRecording? = nil,
    paneLifecycleRecorder: PaneContentLifecycleRecording? = nil
  ) {
    precondition(!restoredTabs.isEmpty, "restoredTabs must not be empty")
    var generator = idGenerator
    generator.advance(
      toNextIndex: Self.nextNumericSuffix(
        after: restoredTabs.map(\.id.rawValue),
        prefix: "tab-"
      )
    )
    var paneGenerator = paneContentIDGenerator
    paneGenerator.advance(
      toNextIndex: Self.nextNumericSuffix(
        after: restoredTabs.flatMap { $0.paneContents.map(\.id.rawValue) },
        prefix: "pane-"
      )
    )
    let validSelectedTabID =
      restoredTabs.contains { $0.id == selectedTabID } ? selectedTabID : restoredTabs[0].id
    self.idGenerator = generator
    self.paneContentIDGenerator = paneGenerator
    self.workspaceTabIDAllocator = workspaceTabIDAllocator
    self.paneContentIDAllocator = paneContentIDAllocator
    self.nextPaneSlotIndex = Self.nextNumericSuffix(
      after: restoredTabs.flatMap { $0.layoutState.slotRecords.map(\.id.rawValue) },
      prefix: "slot-"
    )
    self.defaultTerminalCWD = defaultTerminalCWD
    self.lifecycleRecorder = lifecycleRecorder
    self.paneLifecycleRecorder = paneLifecycleRecorder
    self.tabs = restoredTabs
    self.selectedTabID = validSelectedTabID
  }

  public func createTab(now: Date = Date()) -> WorkspaceTabCreateResult {
    let displayIndex = tabs.count + 1
    let paneSlotIndex = nextPaneSlotIndex
    let paneContentID = nextFreshPaneContentID()
    nextPaneSlotIndex += 1
    let terminalCWD = selectedTab.map { self.terminalCWD(in: $0) } ?? defaultTerminalCWD
    let tab = Self.makeTab(
      id: nextFreshWorkspaceTabID(),
      displayIndex: displayIndex,
      paneID: paneContentID,
      slotID: PaneSlotID("slot-\(paneSlotIndex)"),
      terminalCWD: terminalCWD,
      now: now
    )
    tabs.append(tab)
    reindexTabs()
    selectedTabID = tab.id
    lifecycleRecorder?.recordCreate(tabID: tab.id)
    return .created(tab.id)
  }

  @discardableResult
  public func selectTab(_ id: WorkspaceTabID) -> WorkspaceTabSelectResult {
    guard tabs.contains(where: { $0.id == id }) else {
      return .notFound(id)
    }

    selectedTabID = id
    lifecycleRecorder?.recordSelect(tabID: id)
    return .selected(id)
  }

  @discardableResult
  public func renameTab(
    _ id: WorkspaceTabID,
    title: String,
    now: Date = Date()
  ) -> WorkspaceTabRenameResult {
    let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedTitle.isEmpty else {
      return .invalidTitle
    }

    guard let index = tabs.firstIndex(where: { $0.id == id }) else {
      return .notFound(id)
    }

    tabs[index].userTitleOverride = trimmedTitle
    tabs[index].updatedAt = now
    lifecycleRecorder?.recordRename(tabID: id)
    return .renamed(id)
  }

  @discardableResult
  public func closeTab(_ id: WorkspaceTabID, now: Date = Date()) -> WorkspaceTabCloseResult {
    closeTab(id, allowingLastTab: false, now: now)
  }

  @discardableResult
  private func closeTab(
    _ id: WorkspaceTabID,
    allowingLastTab: Bool,
    now: Date
  ) -> WorkspaceTabCloseResult {
    guard let closingIndex = tabs.firstIndex(where: { $0.id == id }) else {
      return .notFound(id)
    }

    guard tabs.count > 1 || allowingLastTab else {
      return .lastTabRejected
    }

    let closingID = id
    let closingSelectedTab = selectedTabID == id
    tabs.remove(at: closingIndex)
    reindexTabs(updatedAt: now)

    if closingSelectedTab, !tabs.isEmpty {
      selectedTabID = tabs[max(closingIndex - 1, 0)].id
    }

    lifecycleRecorder?.recordClose(tabID: closingID)
    return .closed(selectedTabID: selectedTabID)
  }

  @_spi(WorkspaceLifecycle) public func closeTabsForWorkspaceDeletion(now: Date = Date()) {
    for tabID in tabs.map(\.id) {
      while let tab = tabs.first(where: { $0.id == tabID }),
        let paneID = tab.paneContents.first?.id
      {
        _ = closePaneContent(paneID, in: tabID, allowingLastPane: true, now: now)
      }
      _ = closeTab(tabID, allowingLastTab: true, now: now)
    }
  }

  public func updateSidebarMode(
    _ mode: PanelModeID,
    for id: WorkspaceTabID,
    now: Date = Date()
  ) {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else {
      return
    }

    tabs[index].sidebarState.activeMode = mode
    tabs[index].updatedAt = now
  }

  public func toggleSidebarMode(
    _ mode: PanelModeID,
    for id: WorkspaceTabID,
    now: Date = Date()
  ) {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else {
      return
    }

    if tabs[index].sidebarState.isVisible, tabs[index].sidebarState.activeMode == mode {
      tabs[index].sidebarState.isVisible = false
    } else {
      tabs[index].sidebarState.activeMode = mode
      tabs[index].sidebarState.isVisible = true
    }
    tabs[index].updatedAt = now
  }

  @discardableResult
  public func showSidebarMode(
    _ mode: PanelModeID,
    for id: WorkspaceTabID,
    now: Date = Date()
  ) -> Bool {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else {
      return false
    }

    guard !tabs[index].sidebarState.isVisible || tabs[index].sidebarState.activeMode != mode
    else {
      return false
    }

    tabs[index].sidebarState.activeMode = mode
    tabs[index].sidebarState.isVisible = true
    tabs[index].updatedAt = now
    return true
  }

  public func updateComposerState(
    draft: String,
    isExpanded: Bool,
    for id: WorkspaceTabID,
    now _: Date = Date()
  ) {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else {
      return
    }

    tabs[index].composerState = ComposerTabState(draft: draft, isExpanded: isExpanded)
  }

  public func composerTargetAvailability(
    for tabID: WorkspaceTabID
  ) -> ComposerTargetAvailability {
    ComposerTargetResolver.resolve(tabs: tabs, selectedTabID: selectedTabID, tabID: tabID)
  }

  @discardableResult
  public func updateComposerDraftBody(
    _ bodyText: String,
    for id: WorkspaceTabID,
    now _: Date = Date()
  ) -> WorkspaceTabComposerMutationResult {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else {
      return .tabNotFound(id)
    }

    tabs[index].composerState.composerDraft.bodyText = bodyText
    tabs[index].composerState.presentation.sendError = nil
    return .updated(id)
  }

  @discardableResult
  public func clearComposerDraftBody(
    for id: WorkspaceTabID,
    now: Date = Date()
  ) -> WorkspaceTabComposerMutationResult {
    updateComposerDraftBody("", for: id, now: now)
  }

  @discardableResult
  public func clearComposerDraftBody(
    matchingSubmittedBody submittedBody: String,
    forSubmittedTabID id: WorkspaceTabID,
    now _: Date = Date()
  ) -> WorkspaceTabComposerMutationResult {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else {
      return .tabNotFound(id)
    }

    if tabs[index].composerState.composerDraft.bodyText == submittedBody {
      tabs[index].composerState.composerDraft.bodyText = ""
    }
    return .updated(id)
  }

  @discardableResult
  public func updateComposerPresentation(
    _ presentation: ComposerPresentationState,
    for id: WorkspaceTabID,
    now _: Date = Date()
  ) -> WorkspaceTabComposerMutationResult {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else {
      return .tabNotFound(id)
    }

    tabs[index].composerState.presentation = presentation
    return .updated(id)
  }

  @discardableResult
  public func renamePaneContent(
    _ paneID: PaneContentID,
    in tabID: WorkspaceTabID,
    title: String,
    now: Date = Date()
  ) -> PaneTitleMutationResult {
    guard let tabIndex = tabs.firstIndex(where: { $0.id == tabID }) else {
      return .tabNotFound(tabID)
    }
    guard let paneIndex = tabs[tabIndex].paneContents.firstIndex(where: { $0.id == paneID }) else {
      return .paneNotFound(paneID)
    }

    let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedTitle.isEmpty else {
      return .invalidTitle
    }

    tabs[tabIndex].paneContents[paneIndex].titleOverride = trimmedTitle
    tabs[tabIndex].updatedAt = now
    return .renamed(paneID)
  }

  @discardableResult
  public func clearPaneContentTitle(
    _ paneID: PaneContentID,
    in tabID: WorkspaceTabID,
    now: Date = Date()
  ) -> PaneTitleMutationResult {
    guard let tabIndex = tabs.firstIndex(where: { $0.id == tabID }) else {
      return .tabNotFound(tabID)
    }
    guard let paneIndex = tabs[tabIndex].paneContents.firstIndex(where: { $0.id == paneID }) else {
      return .paneNotFound(paneID)
    }

    tabs[tabIndex].paneContents[paneIndex].titleOverride = nil
    tabs[tabIndex].updatedAt = now
    return .cleared(paneID)
  }

  @discardableResult
  public func toggleMaximizedPane(
    _ paneID: PaneContentID,
    in tabID: WorkspaceTabID,
    now: Date = Date()
  ) -> PaneMaximizeResult {
    guard let tabIndex = tabs.firstIndex(where: { $0.id == tabID }) else {
      return .tabNotFound(tabID)
    }
    guard tabs[tabIndex].paneContents.contains(where: { $0.id == paneID }) else {
      return .paneNotFound(paneID)
    }
    guard tabs[tabIndex].layoutState.slotRecords.count > 1 else {
      return .unavailableSinglePane
    }

    if tabs[tabIndex].maximizedPaneContentID == paneID {
      tabs[tabIndex].maximizedPaneContentID = nil
      tabs[tabIndex].updatedAt = now
      return .restored
    }

    tabs[tabIndex].maximizedPaneContentID = paneID
    tabs[tabIndex].updatedAt = now
    return .maximized(paneID)
  }

  public func reservePlaceholderPaneIdentity(
    for tabID: WorkspaceTabID? = nil,
    inheritingFrom sourcePaneContentID: PaneContentID? = nil
  ) -> ReservedPanePlaceholder {
    let targetTabID = tabID ?? selectedTabID
    let paneDisplayIndex = nextPaneDisplayIndex(for: targetTabID)
    let slotID = PaneSlotID("slot-\(nextPaneSlotIndex)")
    let paneContentID = nextFreshPaneContentID()
    nextPaneSlotIndex += 1
    let inheritedCWD =
      tabs.first { $0.id == targetTabID }
      .map { terminalCWD(in: $0, inheritingFrom: sourcePaneContentID) }
      ?? defaultTerminalCWD

    return ReservedPanePlaceholder(
      slotID: slotID,
      paneContent: PaneContentRecord(
        id: paneContentID,
        displayIndex: paneDisplayIndex,
        kind: .terminal,
        terminalContext: TerminalPaneContext(requestedCWD: inheritedCWD),
        fallbackTitle: "Terminal \(paneDisplayIndex)"
      )
    )
  }

  @discardableResult
  public func createSSHTerminalPane(
    hostIntent: SSHHostIntent,
    in tabID: WorkspaceTabID? = nil,
    now: Date = Date()
  ) -> WorkspaceTabSSHTerminalCreateResult {
    createSSHTerminalPane(launchIdentity: .manual(hostIntent), in: tabID, now: now)
  }

  @discardableResult
  public func createSSHTerminalPane(
    launchIdentity: SSHPaneLaunchIdentity,
    in tabID: WorkspaceTabID? = nil,
    now: Date = Date()
  ) -> WorkspaceTabSSHTerminalCreateResult {
    let targetTabID = tabID ?? selectedTabID
    guard let tab = tabs.first(where: { $0.id == targetTabID }) else {
      return .tabNotFound(targetTabID)
    }

    let pane = makeSSHTerminalPaneContent(launchIdentity: launchIdentity, in: targetTabID)
    var snapshot = tab.layoutState
    snapshot.appendContent(pane.id, now: now)

    switch applyBonsplitLayoutSnapshot(snapshot, to: targetTabID, appendingPaneContent: pane, now: now)
    {
    case .applied:
      return .created(pane.id)
    case .rejected(let reason):
      return .layoutRejected(reason)
    case .tabNotFound(let tabID):
      return .tabNotFound(tabID)
    }
  }

  @discardableResult
  public func createOrFocusLocalFilePreviewPane(
    location: LocalFileLocation,
    in tabID: WorkspaceTabID? = nil,
    now: Date = Date()
  ) -> WorkspaceTabLocalFilePreviewCreateResult {
    createOrFocusLocalFilePreviewPane(
      context: FilePreviewPaneContext(location: location),
      in: tabID,
      now: now
    )
  }

  @discardableResult
  public func createOrFocusLocalFilePreviewPane(
    context: FilePreviewPaneContext,
    in tabID: WorkspaceTabID? = nil,
    now: Date = Date()
  ) -> WorkspaceTabLocalFilePreviewCreateResult {
    let targetTabID = tabID ?? selectedTabID
    guard let tab = tabs.first(where: { $0.id == targetTabID }) else {
      return .tabNotFound(targetTabID)
    }

    guard !context.location.path.isEmpty else {
      return .invalidContext
    }

    if let existingPane = tab.paneContents.first(where: {
      $0.kind == .filePreview
        && $0.filePreviewContext?.location.matchesSameLocalFile(context.location) == true
    }) {
      switch selectPaneContent(existingPane.id, in: targetTabID, now: now) {
      case .focused, .unchanged:
        return .focusedExisting(existingPane.id)
      case .tabNotFound(let tabID):
        return .tabNotFound(tabID)
      case .notFound:
        return .layoutRejected("file_preview_focus_missing")
      case .restored, .cleared:
        return .layoutRejected("file_preview_focus_rejected")
      }
    }

    let pane = makeLocalFilePreviewPaneContent(context: context, in: targetTabID)
    var snapshot = tab.layoutState
    snapshot.appendContent(pane.id, now: now)

    switch applyBonsplitLayoutSnapshot(snapshot, to: targetTabID, appendingPaneContent: pane, now: now)
    {
    case .applied:
      return .created(pane.id)
    case .rejected(let reason):
      return .layoutRejected(reason)
    case .tabNotFound(let tabID):
      return .tabNotFound(tabID)
    }
  }

  @discardableResult
  public func createBrowserPane(
    context: BrowserPaneContext,
    targeting paneContentID: PaneContentID? = nil,
    in tabID: WorkspaceTabID? = nil,
    now: Date = Date()
  ) -> WorkspaceTabBrowserCreateResult {
    let targetTabID = tabID ?? selectedTabID
    guard let tab = tabs.first(where: { $0.id == targetTabID }) else {
      return .tabNotFound(targetTabID)
    }

    guard isValidBrowserContext(context) else {
      return .invalidContext
    }

    if let paneContentID {
      guard let existingPane = tab.paneContents.first(where: { $0.id == paneContentID }) else {
        return .layoutRejected("browser_target_missing")
      }
      guard existingPane.kind == .browser else {
        return .invalidContext
      }

      _ = updateBrowserPaneContext(context, for: paneContentID)
      switch selectPaneContent(paneContentID, in: targetTabID, now: now) {
      case .focused, .unchanged:
        return .focusedExisting(paneContentID)
      case .tabNotFound(let tabID):
        return .tabNotFound(tabID)
      case .notFound:
        return .layoutRejected("browser_target_missing")
      case .restored, .cleared:
        return .layoutRejected("browser_focus_rejected")
      }
    }

    let pane = makeBrowserPaneContent(context: context, in: targetTabID)
    var snapshot = tab.layoutState
    snapshot.appendContent(pane.id, now: now)

    switch applyBonsplitLayoutSnapshot(snapshot, to: targetTabID, appendingPaneContent: pane, now: now)
    {
    case .applied:
      return .created(pane.id)
    case .rejected(let reason):
      return .layoutRejected(reason)
    case .tabNotFound(let tabID):
      return .tabNotFound(tabID)
    }
  }

  @discardableResult
  public func createOrFocusChangesPane(
    context: ChangesPaneContext?,
    in tabID: WorkspaceTabID? = nil,
    now: Date = Date()
  ) -> WorkspaceTabChangesPaneCreateResult {
    let targetTabID = tabID ?? selectedTabID
    guard let context else {
      return .invalidContext
    }
    guard let tab = tabs.first(where: { $0.id == targetTabID }) else {
      return .tabNotFound(targetTabID)
    }

    if let existingPane = tab.paneContents.first(where: {
      $0.kind == .changes && $0.changesContext == context
    }) {
      switch selectPaneContent(existingPane.id, in: targetTabID, now: now) {
      case .focused, .unchanged:
        return .focusedExisting(existingPane.id)
      case .tabNotFound(let tabID):
        return .tabNotFound(tabID)
      case .notFound:
        return .layoutRejected("changes_focus_missing")
      case .restored, .cleared:
        return .layoutRejected("changes_focus_rejected")
      }
    }

    let pane = makeChangesPaneContent(context: context, in: targetTabID)
    var snapshot = tab.layoutState
    snapshot.appendContent(pane.id, now: now)

    switch applyBonsplitLayoutSnapshot(snapshot, to: targetTabID, appendingPaneContent: pane, now: now)
    {
    case .applied:
      return .created(pane.id)
    case .rejected(let reason):
      return .layoutRejected(reason)
    case .tabNotFound(let tabID):
      return .tabNotFound(tabID)
    }
  }

  public func reserveSSHTerminalPaneContent(
    hostIntent: SSHHostIntent,
    in tabID: WorkspaceTabID? = nil
  ) -> PaneContentRecord? {
    reserveSSHTerminalPaneContent(launchIdentity: .manual(hostIntent), in: tabID)
  }

  public func reserveSSHTerminalPaneContent(
    launchIdentity: SSHPaneLaunchIdentity,
    in tabID: WorkspaceTabID? = nil
  ) -> PaneContentRecord? {
    let targetTabID = tabID ?? selectedTabID
    guard tabs.contains(where: { $0.id == targetTabID }) else {
      return nil
    }
    return makeSSHTerminalPaneContent(launchIdentity: launchIdentity, in: targetTabID)
  }

  public func reserveLocalFilePreviewPaneContent(
    context: FilePreviewPaneContext,
    in tabID: WorkspaceTabID? = nil
  ) -> PaneContentRecord? {
    let targetTabID = tabID ?? selectedTabID
    guard tabs.contains(where: { $0.id == targetTabID }) else {
      return nil
    }
    return makeLocalFilePreviewPaneContent(context: context, in: targetTabID)
  }

  public func reserveBrowserPaneContent(
    context: BrowserPaneContext,
    in tabID: WorkspaceTabID? = nil
  ) -> PaneContentRecord? {
    let targetTabID = tabID ?? selectedTabID
    guard tabs.contains(where: { $0.id == targetTabID }), isValidBrowserContext(context) else {
      return nil
    }
    return makeBrowserPaneContent(context: context, in: targetTabID)
  }

  public func reserveChangesPaneContent(
    context: ChangesPaneContext,
    in tabID: WorkspaceTabID? = nil
  ) -> PaneContentRecord? {
    let targetTabID = tabID ?? selectedTabID
    guard tabs.contains(where: { $0.id == targetTabID }) else {
      return nil
    }
    return makeChangesPaneContent(context: context, in: targetTabID)
  }

  func replaceFocusedTerminalContext(_ context: TerminalPaneContext) {
    guard let tabIndex = tabs.firstIndex(where: { $0.id == selectedTabID }) else {
      return
    }

    let focusedPaneID = tabs[tabIndex].focusState.selectedPaneContentID
    let lastTerminalPaneID = tabs[tabIndex].focusState.lastFocusedTerminalLikePaneContentID
    guard let paneID = focusedPaneID ?? lastTerminalPaneID else {
      return
    }
    guard let paneIndex = tabs[tabIndex].paneContents.firstIndex(where: { $0.id == paneID }) else {
      return
    }
    guard tabs[tabIndex].paneContents[paneIndex].kind == .terminal else {
      return
    }

    tabs[tabIndex].paneContents[paneIndex].terminalContext = context
  }

  @discardableResult
  public func recordTerminalReportedCWD(
    _ cwd: String,
    for paneContentID: PaneContentID
  ) -> Bool {
    updateTerminalContext(for: paneContentID) { context in
      context.reportedCWD = cwd
    }
  }

  @discardableResult
  public func recordTerminalProgramTitle(
    _ title: String,
    for paneContentID: PaneContentID,
    acceptedAt: Date = Date()
  ) -> Bool {
    updateTerminalContext(for: paneContentID) { context in
      context.titleMetadata = TerminalTitleMetadata(
        programTitle: title,
        lastReportedTitle: title,
        lastAcceptedAt: acceptedAt
      )
    }
  }

  @discardableResult
  public func recordSSHTerminalProgramTitle(
    _ title: String,
    for paneContentID: PaneContentID,
    acceptedAt: Date = Date()
  ) -> Bool {
    updateSSHTerminalContext(for: paneContentID) { context in
      context.titleMetadata = TerminalTitleMetadata(
        programTitle: title,
        lastReportedTitle: title,
        lastAcceptedAt: acceptedAt
      )
    }
  }

  @discardableResult
  public func updateSSHTerminalProcessState(
    _ state: SSHProcessState,
    for paneContentID: PaneContentID
  ) -> Bool {
    updateSSHTerminalContext(for: paneContentID) { context in
      context.processState = state
    }
  }

  @discardableResult
  public func recordTerminalShellIntegrationStatus(
    _ status: TerminalShellIntegrationStatus,
    for paneContentID: PaneContentID
  ) -> Bool {
    updateTerminalContext(for: paneContentID) { context in
      context.shellIntegrationStatus = status
    }
  }

  @discardableResult
  public func updateBrowserPaneContext(
    _ context: BrowserPaneContext,
    for paneContentID: PaneContentID
  ) -> Bool {
    guard isValidBrowserContext(context) else {
      return false
    }

    return updateBrowserContext(for: paneContentID) { browserContext in
      browserContext = context
    }
  }

  public func terminalMetadataSnapshot(
    for paneContentID: PaneContentID
  ) -> TerminalMetadataSnapshot? {
    terminalPane(for: paneContentID)?.pane.terminalContext?.metadataSnapshot
  }

  public func terminalPaneLocation(for paneContentID: PaneContentID) -> TerminalPaneLocation? {
    guard let match = terminalPane(for: paneContentID), let context = match.pane.terminalContext else {
      return nil
    }

    return TerminalPaneLocation(
      workspaceTabID: match.tab.id,
      paneContentID: match.pane.id,
      paneIndex: match.pane.displayIndex,
      paneTitle: match.pane.effectiveTitle,
      titleSource: titleSource(for: match.pane),
      hasUserTitleOverride: match.pane.titleOverride != nil,
      requestedCWD: context.requestedCWD,
      reportedCWD: context.reportedCWD,
      effectiveCWD: context.effectiveCWD,
      isSelected: match.tab.id == selectedTabID
        && match.tab.focusState.selectedPaneContentID == match.pane.id
    )
  }

  @discardableResult
  public func replaceExitedTerminalWithFreshTerminal(
    paneContentID: PaneContentID,
    requestedCWD: String
  ) -> WorkspaceTabTerminalReplacementResult {
    guard
      let tabIndex = tabs.firstIndex(where: { tab in
        tab.paneContents.contains { $0.id == paneContentID }
      })
    else {
      return .paneNotFound(paneContentID)
    }
    guard let paneIndex = tabs[tabIndex].paneContents.firstIndex(where: { $0.id == paneContentID })
    else {
      return .paneNotFound(paneContentID)
    }

    let previousPane = tabs[tabIndex].paneContents[paneIndex]
    guard previousPane.kind.isTerminalLike else {
      return .notTerminal(paneContentID)
    }

    let newPaneID = nextFreshPaneContentID()
    let newPane = PaneContentRecord(
      id: newPaneID,
      displayIndex: previousPane.displayIndex,
      kind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: requestedCWD),
      titleOverride: previousPane.titleOverride,
      fallbackTitle: previousPane.fallbackTitle
    )
    _ = replacePaneContent(paneContentID, with: newPane, in: tabs[tabIndex].id)
    return .replaced(oldPaneContentID: paneContentID, newPaneContentID: newPaneID)
  }

  @discardableResult
  public func applyBonsplitLayoutSnapshot(
    _ snapshot: WorkspaceTabLayoutState,
    to tabID: WorkspaceTabID? = nil,
    appendingPaneContent paneContent: PaneContentRecord? = nil,
    now: Date = Date()
  ) -> ApplyBonsplitLayoutSnapshotResult {
    let targetTabID = tabID ?? selectedTabID
    guard let index = tabs.firstIndex(where: { $0.id == targetTabID }) else {
      return .tabNotFound(targetTabID)
    }

    var contentIDs = Set(tabs[index].paneContents.map(\.id))
    if let paneContent {
      contentIDs.insert(paneContent.id)
    }

    let validationResult = snapshot.validationResult(contentIDs: contentIDs)
    guard validationResult == .valid else {
      if case .invalid(let reason) = validationResult {
        return .rejected(reason)
      }
      return .rejected("invalid_layout")
    }

    let previousFocusedPaneID = tabs[index].focusState.selectedPaneContentID
    let visiblePaneContentIDs = Set(snapshot.slotRecords.flatMap(\.contentIDs))
    tabs[index].layoutState = snapshot
    if let paneContent, !tabs[index].paneContents.contains(where: { $0.id == paneContent.id }) {
      tabs[index].paneContents.append(paneContent)
    }
    tabs[index].paneContents.removeAll { !visiblePaneContentIDs.contains($0.id) }
    invalidateMissingMaximizedPane(in: &tabs[index], validPaneContentIDs: visiblePaneContentIDs)
    if let selectedPaneID = snapshot.selectedPaneContentID {
      _ = PaneFocusReducer.focus(
        selectedPaneID,
        in: tabs[index].paneContents,
        state: &tabs[index].focusState
      )
      _ = PaneFocusReducer.prune(
        in: tabs[index].paneContents,
        state: &tabs[index].focusState
      )
    } else {
      _ = PaneFocusReducer.prune(
        in: tabs[index].paneContents,
        state: &tabs[index].focusState
      )
      syncLayoutSelectionToFocusedPane(in: &tabs[index], now: now)
    }
    tabs[index].updatedAt = now
    recordFocusTransition(
      from: previousFocusedPaneID,
      to: tabs[index].focusState.selectedPaneContentID,
      in: tabs[index],
      at: now
    )
    return .applied(targetTabID)
  }

  @discardableResult
  public func selectPaneContent(
    _ paneID: PaneContentID,
    in tabID: WorkspaceTabID,
    now: Date = Date()
  ) -> PaneFocusResult {
    guard let index = tabs.firstIndex(where: { $0.id == tabID }) else {
      recordPaneFailure(
        paneID: paneID,
        tabID: tabID,
        diagnosticCode: "pane_focus_invalid_tab",
        at: now
      )
      return .tabNotFound(tabID)
    }

    let previousFocusedPaneID = tabs[index].focusState.selectedPaneContentID
    let result = PaneFocusReducer.focus(
      paneID,
      in: tabs[index].paneContents,
      state: &tabs[index].focusState
    )
    if case .focused = result {
      syncLayoutSelectionToFocusedPane(in: &tabs[index], now: now)
      tabs[index].updatedAt = now
      recordFocusTransition(from: previousFocusedPaneID, to: paneID, in: tabs[index], at: now)
    } else if case .notFound = result {
      recordPaneFailure(
        paneID: paneID,
        tab: tabs[index],
        previousFocusedPaneID: previousFocusedPaneID,
        diagnosticCode: "pane_focus_missing",
        at: now
      )
    }
    return result
  }

  @discardableResult
  public func focusPaneContent(
    _ paneID: PaneContentID,
    in tabID: WorkspaceTabID,
    now: Date = Date()
  ) -> PaneFocusResult {
    selectPaneContent(paneID, in: tabID, now: now)
  }

  public func recordIgnoredPaneFocusCallback(
    paneID: PaneContentID?,
    in tabID: WorkspaceTabID,
    selectedSlotID: PaneSlotID? = nil,
    now: Date = Date()
  ) {
    guard let index = tabs.firstIndex(where: { $0.id == tabID }) else {
      recordPaneFailure(
        paneID: paneID,
        tabID: tabID,
        selectedSlotID: selectedSlotID,
        diagnosticCode: "pane_focus_stale_callback",
        at: now
      )
      return
    }

    recordPaneFailure(
      paneID: paneID,
      tab: tabs[index],
      selectedSlotID: selectedSlotID,
      diagnosticCode: "pane_focus_stale_callback",
      at: now
    )
  }

  @discardableResult
  public func reconcileFocus(
    in tabID: WorkspaceTabID,
    now: Date = Date()
  ) -> PaneFocusResult {
    guard let index = tabs.firstIndex(where: { $0.id == tabID }) else {
      return .tabNotFound(tabID)
    }

    let previousFocusedPaneID = tabs[index].focusState.selectedPaneContentID
    let result = PaneFocusReducer.prune(
      in: tabs[index].paneContents,
      state: &tabs[index].focusState
    )
    if case .unchanged = result {
      if syncLayoutSelectionToFocusedPane(in: &tabs[index], now: now) {
        tabs[index].updatedAt = now
      }
      return result
    }
    syncLayoutSelectionToFocusedPane(in: &tabs[index], now: now)
    tabs[index].updatedAt = now
    recordFocusTransition(
      from: previousFocusedPaneID,
      to: tabs[index].focusState.selectedPaneContentID,
      in: tabs[index],
      at: now
    )
    return result
  }

  @discardableResult
  public func closePaneContent(
    _ paneID: PaneContentID,
    in tabID: WorkspaceTabID,
    now: Date = Date()
  ) -> PaneContentCloseResult {
    closePaneContent(paneID, in: tabID, allowingLastPane: false, now: now)
  }

  @discardableResult
  private func closePaneContent(
    _ paneID: PaneContentID,
    in tabID: WorkspaceTabID,
    allowingLastPane: Bool,
    now: Date
  ) -> PaneContentCloseResult {
    guard let index = tabs.firstIndex(where: { $0.id == tabID }) else {
      return .tabNotFound(tabID)
    }
    guard tabs[index].paneContents.contains(where: { $0.id == paneID }) else {
      return .paneNotFound(paneID)
    }
    guard tabs[index].paneContents.count > 1 || allowingLastPane else {
      return .lastPaneRejected
    }

    let previousFocusedPaneID = tabs[index].focusState.selectedPaneContentID
    let closingPaneKind = tabs[index].paneContents.first { $0.id == paneID }?.kind
    let closingSlotID = tabs[index].layoutState.slotRecords
      .first { $0.contentIDs.contains(paneID) }?
      .id
    let previousLayoutOrder = tabs[index].layoutState.root.leafSlotIDs
    tabs[index].paneContents.removeAll { $0.id == paneID }
    if tabs[index].maximizedPaneContentID == paneID {
      tabs[index].maximizedPaneContentID = nil
    }
    tabs[index].layoutState.removeContent(paneID, now: now)
    restoreFocusAfterClose(
      removedPaneID: paneID,
      previousFocusedPaneID: previousFocusedPaneID,
      closingSlotID: closingSlotID,
      previousLayoutOrder: previousLayoutOrder,
      tab: &tabs[index]
    )
    syncLayoutSelectionToFocusedPane(in: &tabs[index], now: now)
    tabs[index].updatedAt = now
    recordFocusTransition(
      from: previousFocusedPaneID,
      to: tabs[index].focusState.selectedPaneContentID,
      in: tabs[index],
      at: now
    )
    paneLifecycleRecorder?.recordClose(
      paneID: paneID,
      context: lifecycleContext(
        for: paneID,
        in: tabs[index],
        paneKind: closingPaneKind,
        previousFocusedPaneID: previousFocusedPaneID
      ),
      at: now
    )
    return .closed(
      closedPaneContentID: paneID,
      selectedPaneContentID: tabs[index].focusState.selectedPaneContentID
    )
  }

  public func preflightClosePaneContent(
    _ paneID: PaneContentID,
    in tabID: WorkspaceTabID
  ) -> PaneContentCloseResult {
    guard let index = tabs.firstIndex(where: { $0.id == tabID }) else {
      return .tabNotFound(tabID)
    }
    guard tabs[index].paneContents.contains(where: { $0.id == paneID }) else {
      return .paneNotFound(paneID)
    }
    guard tabs[index].paneContents.count > 1 else {
      return .lastPaneRejected
    }
    return .closed(
      closedPaneContentID: paneID,
      selectedPaneContentID: tabs[index].focusState.selectedPaneContentID
    )
  }

  @discardableResult
  public func replacePaneContent(
    _ oldPaneID: PaneContentID,
    with newPane: PaneContentRecord,
    in tabID: WorkspaceTabID,
    now: Date = Date()
  ) -> PaneContentReplaceResult {
    guard let index = tabs.firstIndex(where: { $0.id == tabID }) else {
      return .tabNotFound(tabID)
    }
    guard let paneIndex = tabs[index].paneContents.firstIndex(where: { $0.id == oldPaneID }) else {
      return .paneNotFound(oldPaneID)
    }
    if containsPaneContentID(newPane.id, except: oldPaneID, in: tabID) {
      return .duplicatePaneContentID(newPane.id)
    }

    let previousFocusedPaneID = tabs[index].focusState.selectedPaneContentID
    let oldPaneKind = tabs[index].paneContents[paneIndex].kind
    let oldPaneWasFocused = previousFocusedPaneID == oldPaneID
    tabs[index].paneContents[paneIndex] = newPane
    tabs[index].layoutState.replaceContent(oldPaneID, with: newPane.id, now: now)

    if oldPaneWasFocused {
      _ = PaneFocusReducer.focus(
        newPane.id,
        in: tabs[index].paneContents,
        state: &tabs[index].focusState
      )
    }
    _ = PaneFocusReducer.prune(
      in: tabs[index].paneContents,
      state: &tabs[index].focusState
    )
    syncLayoutSelectionToFocusedPane(in: &tabs[index], now: now)
    tabs[index].updatedAt = now
    recordFocusTransition(
      from: previousFocusedPaneID,
      to: tabs[index].focusState.selectedPaneContentID,
      in: tabs[index],
      at: now
    )
    if oldPaneID != newPane.id {
      paneLifecycleRecorder?.recordClose(
        paneID: oldPaneID,
        context: lifecycleContext(
          for: oldPaneID,
          in: tabs[index],
          paneKind: oldPaneKind,
          previousFocusedPaneID: previousFocusedPaneID
        ),
        at: now
      )
    }
    return .replaced(oldPaneContentID: oldPaneID, newPaneContentID: newPane.id)
  }

  @discardableResult
  public func movePaneContent(
    _ paneID: PaneContentID,
    to targetSlotID: PaneSlotID,
    in tabID: WorkspaceTabID,
    now: Date = Date()
  ) -> PaneContentMoveResult {
    guard let index = tabs.firstIndex(where: { $0.id == tabID }) else {
      return .tabNotFound(tabID)
    }
    guard tabs[index].paneContents.contains(where: { $0.id == paneID }) else {
      return .paneNotFound(paneID)
    }
    guard tabs[index].layoutState.slotRecords.contains(where: { $0.id == targetSlotID }) else {
      return .slotNotFound(targetSlotID)
    }

    let previousFocusedPaneID = tabs[index].focusState.selectedPaneContentID
    tabs[index].layoutState.moveContent(paneID, to: targetSlotID, now: now)
    _ = PaneFocusReducer.prune(
      in: tabs[index].paneContents,
      state: &tabs[index].focusState
    )
    syncLayoutSelectionToFocusedPane(in: &tabs[index], now: now)
    tabs[index].updatedAt = now
    recordFocusTransition(
      from: previousFocusedPaneID,
      to: tabs[index].focusState.selectedPaneContentID,
      in: tabs[index],
      at: now
    )
    return .moved(paneContentID: paneID, targetSlotID: targetSlotID)
  }

  private static func makeTab(
    id: WorkspaceTabID,
    displayIndex: Int,
    paneID: PaneContentID,
    slotID: PaneSlotID,
    terminalCWD: String,
    now: Date
  ) -> WorkspaceTabRecord {
    let pane = PaneContentRecord(
      id: paneID,
      displayIndex: 1,
      kind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: terminalCWD),
      fallbackTitle: "Terminal 1"
    )

    return WorkspaceTabRecord(
      id: id,
      displayIndex: displayIndex,
      fallbackTitle: "Tab \(displayIndex)",
      layoutState: .initial(slotID: slotID, paneContentID: paneID, now: now),
      paneContents: [pane],
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: paneID,
        lastFocusedTerminalLikePaneContentID: paneID,
        focusHistory: [paneID]
      ),
      createdAt: now,
      updatedAt: now
    )
  }

  private static func nextNumericSuffix(after ids: [String], prefix: String) -> Int {
    let maxSuffix = ids.compactMap { id -> Int? in
      guard id.hasPrefix(prefix) else { return nil }
      return Int(id.dropFirst(prefix.count))
    }.max() ?? 0
    return maxSuffix + 1
  }

  private func nextPaneDisplayIndex(for tabID: WorkspaceTabID) -> Int {
    guard let tab = tabs.first(where: { $0.id == tabID }) else {
      return 1
    }
    return (tab.paneContents.map(\.displayIndex).max() ?? 0) + 1
  }

  private func terminalCWD(
    in tab: WorkspaceTabRecord,
    inheritingFrom sourcePaneContentID: PaneContentID? = nil
  ) -> String {
    if let sourcePaneContentID,
      let context = tab.paneContents.first(where: {
        $0.id == sourcePaneContentID && $0.kind.isTerminalLike
      })?.terminalContext
    {
      return context.effectiveCWD
    }

    if let paneID = tab.focusState.lastFocusedTerminalLikePaneContentID,
      let context = tab.paneContents.first(where: { $0.id == paneID && $0.kind == .terminal })?
        .terminalContext
    {
      return context.effectiveCWD
    }

    if let context = tab.paneContents.first(where: { $0.kind == .terminal })?.terminalContext {
      return context.effectiveCWD
    }

    return defaultTerminalCWD
  }

  private func nextFreshWorkspaceTabID() -> WorkspaceTabID {
    let usedIDs = Set(tabs.map(\.id))
    for _ in 0..<128 {
      let candidate = workspaceTabIDAllocator?() ?? idGenerator.nextID()
      if !usedIDs.contains(candidate) {
        return candidate
      }
    }
    var fallback = WorkspaceTabID(UUID().uuidString)
    while usedIDs.contains(fallback) {
      fallback = WorkspaceTabID(UUID().uuidString)
    }
    return fallback
  }

  private func nextFreshPaneContentID() -> PaneContentID {
    let usedPaneIDs = Set(
      tabs.flatMap { tab in
        tab.paneContents.map(\.id)
      })

    for _ in 0..<128 {
      let candidate = paneContentIDAllocator?() ?? paneContentIDGenerator.nextID()
      if !usedPaneIDs.contains(candidate) {
        return candidate
      }
    }

    var fallback = PaneContentID(UUID().uuidString)
    while usedPaneIDs.contains(fallback) {
      fallback = PaneContentID(UUID().uuidString)
    }
    return fallback
  }

  private func updateTerminalContext(
    for paneContentID: PaneContentID,
    mutate: (inout TerminalPaneContext) -> Void
  ) -> Bool {
    guard
      let tabIndex = tabs.firstIndex(where: { tab in
        tab.paneContents.contains { $0.id == paneContentID }
      }),
      let paneIndex = tabs[tabIndex].paneContents.firstIndex(where: { $0.id == paneContentID }),
      tabs[tabIndex].paneContents[paneIndex].kind == .terminal,
      var context = tabs[tabIndex].paneContents[paneIndex].terminalContext
    else {
      return false
    }

    let previousContext = context
    mutate(&context)
    guard context != previousContext else {
      return false
    }
    tabs[tabIndex].paneContents[paneIndex].terminalContext = context
    return true
  }

  private func updateSSHTerminalContext(
    for paneContentID: PaneContentID,
    mutate: (inout SSHTerminalPaneContext) -> Void
  ) -> Bool {
    guard
      let tabIndex = tabs.firstIndex(where: { tab in
        tab.paneContents.contains { $0.id == paneContentID }
      }),
      let paneIndex = tabs[tabIndex].paneContents.firstIndex(where: { $0.id == paneContentID }),
      tabs[tabIndex].paneContents[paneIndex].kind == .sshTerminal,
      var context = tabs[tabIndex].paneContents[paneIndex].sshTerminalContext
    else {
      return false
    }

    let previousContext = context
    mutate(&context)
    guard context != previousContext else {
      return false
    }
    tabs[tabIndex].paneContents[paneIndex].sshTerminalContext = context
    return true
  }

  private func updateBrowserContext(
    for paneContentID: PaneContentID,
    mutate: (inout BrowserPaneContext) -> Void
  ) -> Bool {
    guard
      let tabIndex = tabs.firstIndex(where: { tab in
        tab.paneContents.contains { $0.id == paneContentID }
      }),
      let paneIndex = tabs[tabIndex].paneContents.firstIndex(where: { $0.id == paneContentID }),
      tabs[tabIndex].paneContents[paneIndex].kind == .browser,
      var context = tabs[tabIndex].paneContents[paneIndex].browserContext
    else {
      return false
    }

    let previousContext = context
    mutate(&context)
    guard context != previousContext else {
      return false
    }
    tabs[tabIndex].paneContents[paneIndex].browserContext = context
    return true
  }

  private func terminalPane(
    for paneContentID: PaneContentID
  ) -> (tab: WorkspaceTabRecord, pane: PaneContentRecord)? {
    for tab in tabs {
      guard let pane = tab.paneContents.first(where: { $0.id == paneContentID }) else {
        continue
      }
      guard pane.kind == .terminal else {
        return nil
      }
      return (tab, pane)
    }

    return nil
  }

  private func titleSource(for pane: PaneContentRecord) -> TerminalTitleSource {
    if pane.titleOverride != nil {
      return .userOverride
    }
    if pane.terminalContext?.titleMetadata.programTitle != nil
      || pane.sshTerminalContext?.titleMetadata.programTitle != nil
    {
      return .program
    }
    return .fallback
  }

  private func containsPaneContentID(
    _ paneID: PaneContentID,
    except oldPaneID: PaneContentID,
    in tabID: WorkspaceTabID
  ) -> Bool {
    tabs.contains { tab in
      tab.paneContents.contains { pane in
        pane.id == paneID && !(tab.id == tabID && pane.id == oldPaneID)
      }
    }
  }

  private func reindexTabs(updatedAt: Date? = nil) {
    tabs = tabs.enumerated().map { offset, tab in
      var tab = tab
      tab.displayIndex = offset + 1
      tab.fallbackTitle = "Tab \(tab.displayIndex)"
      if let updatedAt {
        tab.updatedAt = updatedAt
      }
      return tab
    }
  }

  private func restoreFocusAfterClose(
    removedPaneID: PaneContentID,
    previousFocusedPaneID: PaneContentID?,
    closingSlotID: PaneSlotID?,
    previousLayoutOrder: [PaneSlotID],
    tab: inout WorkspaceTabRecord
  ) {
    let validPaneIDs = Set(tab.paneContents.map(\.id))
    tab.focusState.focusHistory = Self.boundedFocusHistory(
      Self.deduplicatedFocusHistory(
        tab.focusState.focusHistory.filter { $0 != removedPaneID && validPaneIDs.contains($0) }
      )
    )

    let candidate = closeFocusCandidate(
      previousFocusedPaneID: previousFocusedPaneID,
      closingSlotID: closingSlotID,
      previousLayoutOrder: previousLayoutOrder,
      tab: tab,
      validPaneIDs: validPaneIDs
    )

    if let candidate {
      _ = PaneFocusReducer.focus(candidate, in: tab.paneContents, state: &tab.focusState)
    } else {
      tab.focusState.selectedPaneContentID = nil
      tab.focusState.lastFocusedTerminalLikePaneContentID = nil
    }

    promoteTerminalLikeFocus(in: &tab)
  }

  private func closeFocusCandidate(
    previousFocusedPaneID: PaneContentID?,
    closingSlotID: PaneSlotID?,
    previousLayoutOrder: [PaneSlotID],
    tab: WorkspaceTabRecord,
    validPaneIDs: Set<PaneContentID>
  ) -> PaneContentID? {
    if let previousFocusedPaneID, validPaneIDs.contains(previousFocusedPaneID) {
      return previousFocusedPaneID
    }
    if let historyPaneID = tab.focusState.focusHistory.first {
      return historyPaneID
    }
    if let sameSlotPaneID = sameSlotFocusCandidate(closingSlotID: closingSlotID, tab: tab) {
      return sameSlotPaneID
    }
    return nearestLayoutFocusCandidate(
      closingSlotID: closingSlotID,
      previousLayoutOrder: previousLayoutOrder,
      tab: tab
    )
  }

  private func sameSlotFocusCandidate(
    closingSlotID: PaneSlotID?,
    tab: WorkspaceTabRecord
  ) -> PaneContentID? {
    guard let closingSlotID,
      let slot = tab.layoutState.slotRecords.first(where: { $0.id == closingSlotID })
    else {
      return nil
    }
    return slot.selectedContentID ?? slot.contentIDs.first
  }

  private func nearestLayoutFocusCandidate(
    closingSlotID: PaneSlotID?,
    previousLayoutOrder: [PaneSlotID],
    tab: WorkspaceTabRecord
  ) -> PaneContentID? {
    let currentSlotOrder = tab.layoutState.root.leafSlotIDs
    let slotByID = Dictionary(uniqueKeysWithValues: tab.layoutState.slotRecords.map { ($0.id, $0) })
    guard let closingSlotID,
      let closingIndex = previousLayoutOrder.firstIndex(of: closingSlotID)
    else {
      return currentSlotOrder.compactMap {
        slotByID[$0]?.selectedContentID ?? slotByID[$0]?.contentIDs.first
      }.first
    }

    let maxOffset = max(closingIndex, previousLayoutOrder.count - closingIndex - 1)
    guard maxOffset > 0 else {
      return currentSlotOrder.compactMap {
        slotByID[$0]?.selectedContentID ?? slotByID[$0]?.contentIDs.first
      }.first
    }

    for offset in 1...maxOffset {
      if closingIndex - offset >= 0 {
        let slotID = previousLayoutOrder[closingIndex - offset]
        if currentSlotOrder.contains(slotID),
          let paneID = slotByID[slotID]?.selectedContentID ?? slotByID[slotID]?.contentIDs.first
        {
          return paneID
        }
      }
      if closingIndex + offset < previousLayoutOrder.count {
        let slotID = previousLayoutOrder[closingIndex + offset]
        if currentSlotOrder.contains(slotID),
          let paneID = slotByID[slotID]?.selectedContentID ?? slotByID[slotID]?.contentIDs.first
        {
          return paneID
        }
      }
    }

    return nil
  }

  private func promoteTerminalLikeFocus(in tab: inout WorkspaceTabRecord) {
    if let terminalLikePaneID = tab.focusState.lastFocusedTerminalLikePaneContentID,
      tab.paneContents.contains(where: { $0.id == terminalLikePaneID && $0.kind.isTerminalLike })
    {
      return
    }

    tab.focusState.lastFocusedTerminalLikePaneContentID =
      tab.focusState.focusHistory
      .compactMap { paneID in
        tab.paneContents.first { $0.id == paneID && $0.kind.isTerminalLike }?.id
      }
      .first
  }

  private func invalidateMissingMaximizedPane(
    in tab: inout WorkspaceTabRecord, validPaneContentIDs: Set<PaneContentID>
  ) {
    guard let maximizedPaneID = tab.maximizedPaneContentID,
      !validPaneContentIDs.contains(maximizedPaneID)
    else {
      return
    }
    tab.maximizedPaneContentID = nil
  }

  private func recordFocusTransition(
    from oldPaneID: PaneContentID?,
    to newPaneID: PaneContentID?,
    in tab: WorkspaceTabRecord,
    at date: Date
  ) {
    guard let newPaneID, oldPaneID != newPaneID else {
      return
    }
    paneLifecycleRecorder?.recordFocus(
      paneID: newPaneID,
      context: lifecycleContext(for: newPaneID, in: tab, previousFocusedPaneID: oldPaneID),
      at: date
    )
  }

  private func recordPaneFailure(
    paneID: PaneContentID?,
    tab: WorkspaceTabRecord,
    previousFocusedPaneID: PaneContentID? = nil,
    selectedSlotID: PaneSlotID? = nil,
    diagnosticCode: String,
    at date: Date
  ) {
    paneLifecycleRecorder?.recordFailure(
      paneID: paneID,
      context: lifecycleContext(
        for: paneID,
        in: tab,
        previousFocusedPaneID: previousFocusedPaneID,
        selectedSlotID: selectedSlotID,
        diagnosticCode: diagnosticCode
      ),
      at: date
    )
  }

  private func recordPaneFailure(
    paneID: PaneContentID?,
    tabID: WorkspaceTabID,
    selectedSlotID: PaneSlotID? = nil,
    diagnosticCode: String,
    at date: Date
  ) {
    paneLifecycleRecorder?.recordFailure(
      paneID: paneID,
      context: PaneContentLifecycleContext(
        workspaceTabID: tabID,
        selectedSlotID: selectedSlotID,
        diagnosticCode: diagnosticCode
      ),
      at: date
    )
  }

  private func lifecycleContext(
    for paneID: PaneContentID?,
    in tab: WorkspaceTabRecord,
    paneKind: PaneKind? = nil,
    previousFocusedPaneID: PaneContentID? = nil,
    selectedSlotID: PaneSlotID? = nil,
    diagnosticCode: String? = nil
  ) -> PaneContentLifecycleContext {
    PaneContentLifecycleContext(
      workspaceTabID: tab.id,
      paneKind: paneKind ?? paneID.flatMap { id in tab.paneContents.first { $0.id == id }?.kind },
      previousFocusedPaneContentID: previousFocusedPaneID,
      selectedSlotID: selectedSlotID ?? tab.layoutState.selectedSlotID,
      diagnosticCode: diagnosticCode
    )
  }

  @discardableResult
  private func syncLayoutSelectionToFocusedPane(in tab: inout WorkspaceTabRecord, now: Date) -> Bool
  {
    guard let focusedPaneID = tab.focusState.selectedPaneContentID else {
      return false
    }
    return tab.layoutState.selectContent(focusedPaneID, now: now)
  }

  private static func deduplicatedFocusHistory(_ ids: [PaneContentID]) -> [PaneContentID] {
    var seen: Set<PaneContentID> = []
    return ids.filter { seen.insert($0).inserted }
  }

  private static func boundedFocusHistory(_ ids: [PaneContentID]) -> [PaneContentID] {
    Array(ids.prefix(20))
  }

  private func isValidBrowserContext(_ context: BrowserPaneContext) -> Bool {
    guard let currentURL = context.currentURL else {
      return true
    }

    switch BrowserURLPolicy.resolve(
      currentURL.absoluteString,
      isEmptyNewPane: currentURL.absoluteString == "about:blank"
    ) {
    case .embeddedLoad, .emptyNewPane:
      return true
    case .externalHandoff, .denied:
      return false
    }
  }
}

extension WorkspaceTabStore {
  private func makeSSHTerminalPaneContent(
    launchIdentity: SSHPaneLaunchIdentity,
    in tabID: WorkspaceTabID
  ) -> PaneContentRecord {
    let sshContext = SSHTerminalPaneContext(launchIdentity: launchIdentity)
    return PaneContentRecord(
      id: nextFreshPaneContentID(),
      displayIndex: nextPaneDisplayIndex(for: tabID),
      kind: .sshTerminal,
      terminalContext: nil,
      sshTerminalContext: sshContext,
      fallbackTitle: "ssh \(sshContext.resolvedDisplayLabel)"
    )
  }

  private func makeLocalFilePreviewPaneContent(
    context: FilePreviewPaneContext,
    in tabID: WorkspaceTabID
  ) -> PaneContentRecord {
    let displayIndex = nextPaneDisplayIndex(for: tabID)
    return PaneContentRecord(
      id: nextFreshPaneContentID(),
      displayIndex: displayIndex,
      kind: .filePreview,
      filePreviewContext: context,
      fallbackTitle: "Preview \(displayIndex)"
    )
  }

  private func makeBrowserPaneContent(
    context: BrowserPaneContext,
    in tabID: WorkspaceTabID
  ) -> PaneContentRecord {
    let displayIndex = nextPaneDisplayIndex(for: tabID)
    return PaneContentRecord(
      id: nextFreshPaneContentID(),
      displayIndex: displayIndex,
      kind: .browser,
      browserContext: context,
      fallbackTitle: "Browser \(displayIndex)"
    )
  }

  private func makeChangesPaneContent(
    context: ChangesPaneContext,
    in tabID: WorkspaceTabID
  ) -> PaneContentRecord {
    let displayIndex = nextPaneDisplayIndex(for: tabID)
    return PaneContentRecord(
      id: nextFreshPaneContentID(),
      displayIndex: displayIndex,
      kind: .changes,
      changesContext: context,
      fallbackTitle: "Changes \(displayIndex)"
    )
  }
}

extension WorkspaceTabLayoutState {
  fileprivate var selectedPaneContentID: PaneContentID? {
    guard let selectedSlotID,
      let selectedSlot = slotRecords.first(where: { $0.id == selectedSlotID }),
      let selectedContentID = selectedSlot.selectedContentID,
      selectedSlot.contentIDs.contains(selectedContentID)
    else {
      return nil
    }
    return selectedContentID
  }

  fileprivate mutating func selectContent(_ paneID: PaneContentID, now: Date) -> Bool {
    guard let slotIndex = slotRecords.firstIndex(where: { $0.contentIDs.contains(paneID) }) else {
      return false
    }
    guard
      selectedSlotID != slotRecords[slotIndex].id
        || slotRecords[slotIndex].selectedContentID != paneID
    else {
      return false
    }

    selectedSlotID = slotRecords[slotIndex].id
    slotRecords[slotIndex].selectedContentID = paneID
    slotRecords[slotIndex].updatedAt = now
    return true
  }

  fileprivate mutating func appendContent(_ paneID: PaneContentID, now: Date) {
    let targetSlotID = selectedSlotID ?? root.firstLeafSlotID
    guard let slotIndex = slotRecords.firstIndex(where: { $0.id == targetSlotID }) else {
      return
    }

    slotRecords[slotIndex].contentIDs.append(paneID)
    slotRecords[slotIndex].selectedContentID = paneID
    slotRecords[slotIndex].updatedAt = now
    selectedSlotID = targetSlotID
  }

  fileprivate mutating func removeContent(_ paneID: PaneContentID, now: Date) {
    var emptiedSlotIDs: [PaneSlotID] = []
    slotRecords = slotRecords.compactMap { slot in
      var slot = slot
      slot.contentIDs.removeAll { $0 == paneID }
      if slot.selectedContentID == paneID {
        slot.selectedContentID = slot.contentIDs.first
      }
      slot.updatedAt = now
      if slot.contentIDs.isEmpty {
        emptiedSlotIDs.append(slot.id)
        return nil
      }
      return slot
    }
    removeEmptySlots(Set(emptiedSlotIDs))
  }

  fileprivate mutating func replaceContent(
    _ oldPaneID: PaneContentID, with newPaneID: PaneContentID, now: Date
  ) {
    slotRecords = slotRecords.map { slot in
      var slot = slot
      slot.contentIDs = slot.contentIDs.map { $0 == oldPaneID ? newPaneID : $0 }
      if slot.selectedContentID == oldPaneID {
        slot.selectedContentID = newPaneID
      }
      slot.updatedAt = now
      return slot
    }
  }

  fileprivate mutating func moveContent(
    _ paneID: PaneContentID, to targetSlotID: PaneSlotID, now: Date
  ) {
    var emptiedSlotIDs: [PaneSlotID] = []
    slotRecords = slotRecords.compactMap { slot in
      var slot = slot
      slot.contentIDs.removeAll { $0 == paneID }
      if slot.selectedContentID == paneID {
        slot.selectedContentID = slot.contentIDs.first
      }
      if slot.id == targetSlotID {
        slot.contentIDs.append(paneID)
        slot.selectedContentID = paneID
      }
      slot.updatedAt = now
      if slot.contentIDs.isEmpty {
        emptiedSlotIDs.append(slot.id)
        return nil
      }
      return slot
    }
    selectedSlotID = targetSlotID
    removeEmptySlots(Set(emptiedSlotIDs))
  }

  fileprivate mutating func removeEmptySlots(_ slotIDs: Set<PaneSlotID>) {
    guard !slotIDs.isEmpty else {
      return
    }
    if let collapsed = root.removingLeaves(slotIDs) {
      root = collapsed
    }
    if let selectedSlotID, slotIDs.contains(selectedSlotID) {
      self.selectedSlotID = root.firstLeafSlotID
    }
  }
}

extension SerializedSplitLayoutNode {
  fileprivate func removingLeaves(_ slotIDs: Set<PaneSlotID>) -> SerializedSplitLayoutNode? {
    switch self {
    case .leaf(let slotID):
      return slotIDs.contains(slotID) ? nil : self
    case .split(let branch):
      let first = branch.first.removingLeaves(slotIDs)
      let second = branch.second.removingLeaves(slotIDs)
      switch (first, second) {
      case (let first?, let second?):
        return .split(
          SerializedSplitLayoutBranch(
            id: branch.id,
            axis: branch.axis,
            ratio: branch.ratio,
            first: first,
            second: second
          )
        )
      case (let first?, nil):
        return first
      case (nil, let second?):
        return second
      case (nil, nil):
        return nil
      }
    }
  }
}
