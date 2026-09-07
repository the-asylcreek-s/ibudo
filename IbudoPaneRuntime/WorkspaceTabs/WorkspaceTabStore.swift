import Foundation
import IbudoCore

@MainActor
public final class WorkspaceTabStore {
  public internal(set) var tabs: [WorkspaceTabRecord]
  public private(set) var selectedTabID: WorkspaceTabID
  internal weak var lifecycleRecorder: WorkspaceTabLifecycleRecording?
  internal weak var paneLifecycleRecorder: PaneContentLifecycleRecording?
  internal var nextPaneSlotIndex: Int
  internal let defaultTerminalCWD: String
  internal var sshRemoteCapabilityGenerations: [PaneContentID: SSHCapabilityConnectionGeneration] =
    [:]

  internal var idGenerator: WorkspaceTabIDGenerator
  internal var paneContentIDGenerator: PaneContentIDGenerator
  internal let workspaceTabIDAllocator: (() -> WorkspaceTabID)?
  internal let paneContentIDAllocator: (() -> PaneContentID)?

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
  internal func closeTab(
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

  internal static func makeTab(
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

  internal static func nextNumericSuffix(after ids: [String], prefix: String) -> Int {
    let maxSuffix =
      ids.compactMap { id -> Int? in
        guard id.hasPrefix(prefix) else { return nil }
        return Int(id.dropFirst(prefix.count))
      }.max() ?? 0
    return maxSuffix + 1
  }

  internal func nextPaneDisplayIndex(for tabID: WorkspaceTabID) -> Int {
    guard let tab = tabs.first(where: { $0.id == tabID }) else {
      return 1
    }
    return (tab.paneContents.map(\.displayIndex).max() ?? 0) + 1
  }

  internal func terminalCWD(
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

  internal func nextFreshWorkspaceTabID() -> WorkspaceTabID {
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

  internal func nextFreshPaneContentID() -> PaneContentID {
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

  internal func updateTerminalContext(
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

  internal func updateSSHTerminalContext(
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

  @discardableResult
  public func updateSSHTerminalRemoteCapability(
    _ snapshot: SSHRemoteCapabilitySnapshot,
    for paneContentID: PaneContentID
  ) -> Bool {
    guard snapshot.paneContentID == paneContentID else { return false }
    if let currentGeneration = sshRemoteCapabilityGenerations[paneContentID],
      currentGeneration != snapshot.generation,
      snapshot.state != .notStarted
    {
      return false
    }
    sshRemoteCapabilityGenerations[paneContentID] = snapshot.generation
    return updateSSHTerminalContext(for: paneContentID) { context in
      context.remoteConnectionGeneration = snapshot.generation
      context.updateRemoteCapabilitySessionID(snapshot.sessionID)
      context.remoteCapabilityState = snapshot.state
      context.remoteCapabilityDiagnostic = snapshot.state == .ended ? nil : snapshot.diagnostic
      context.remoteCapabilitySummary = snapshot.state == .ended ? nil : snapshot.summary
    }
  }

  internal func updateBrowserContext(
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

  internal func terminalPane(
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

  internal func titleSource(for pane: PaneContentRecord) -> TerminalTitleSource {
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

  internal func containsPaneContentID(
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

  internal func reindexTabs(updatedAt: Date? = nil) {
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

  internal func restoreFocusAfterClose(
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

  internal func closeFocusCandidate(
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

  internal func sameSlotFocusCandidate(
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

  internal func nearestLayoutFocusCandidate(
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

  internal func promoteTerminalLikeFocus(in tab: inout WorkspaceTabRecord) {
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

  internal func invalidateMissingMaximizedPane(
    in tab: inout WorkspaceTabRecord, validPaneContentIDs: Set<PaneContentID>
  ) {
    guard let maximizedPaneID = tab.maximizedPaneContentID,
      !validPaneContentIDs.contains(maximizedPaneID)
    else {
      return
    }
    tab.maximizedPaneContentID = nil
  }

  internal func recordFocusTransition(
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

  internal func recordPaneFailure(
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

  internal func recordPaneFailure(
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

  internal func lifecycleContext(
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
  internal func syncLayoutSelectionToFocusedPane(in tab: inout WorkspaceTabRecord, now: Date)
    -> Bool
  {
    guard let focusedPaneID = tab.focusState.selectedPaneContentID else {
      return false
    }
    return tab.layoutState.selectContent(focusedPaneID, now: now)
  }

  internal static func deduplicatedFocusHistory(_ ids: [PaneContentID]) -> [PaneContentID] {
    var seen: Set<PaneContentID> = []
    return ids.filter { seen.insert($0).inserted }
  }

  internal static func boundedFocusHistory(_ ids: [PaneContentID]) -> [PaneContentID] {
    Array(ids.prefix(20))
  }

  internal func isValidBrowserContext(_ context: BrowserPaneContext) -> Bool {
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
