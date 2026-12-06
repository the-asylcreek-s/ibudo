import Foundation
import IbudoCore
import Observation

@MainActor
@Observable
public final class ManagedSSHCloseState {
  public enum Scope: Hashable {
    case pane(PaneContentID)
    case tab(WorkspaceTabID)
    case workspace
  }

  public private(set) var paneIDs: Set<PaneContentID> = []
  public private(set) var coveredPaneIDs: Set<PaneContentID> = []
  private var scopes: Set<Scope> = []

  public func covers(_ scope: Scope) -> Bool {
    scopes.contains(.workspace) || scopes.contains(scope)
  }

  public func begin(
    _ scope: Scope, covering targets: Set<PaneContentID>, managedPaneIDs: Set<PaneContentID>
  ) {
    guard !managedPaneIDs.isEmpty else { return }
    scopes.insert(scope)
    coveredPaneIDs.formUnion(targets)
    paneIDs.formUnion(managedPaneIDs)
  }

  public func end(
    _ scope: Scope, covering targets: Set<PaneContentID>, managedPaneIDs: Set<PaneContentID>
  ) {
    guard !managedPaneIDs.isEmpty else { return }
    scopes.remove(scope)
    coveredPaneIDs.subtract(targets)
    paneIDs.subtract(managedPaneIDs)
  }
}

@MainActor
public final class WorkspaceTabStore {
  public let managedSSHCloseState = ManagedSSHCloseState()
  public internal(set) var tabs: [WorkspaceTabRecord]
  public internal(set) var selectedTabID: WorkspaceTabID
  internal var composerDraftObservers: [UUID: (WorkspaceTabID) -> Void] = [:]
  internal var composerCommentObservers: [UUID: (WorkspaceTabID) -> Void] = [:]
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

  public init(
    idGenerator: WorkspaceTabIDGenerator = .uuid(),
    paneContentIDGenerator: PaneContentIDGenerator = .deterministic(prefix: "pane"),
    workspaceTabIDAllocator: (() -> WorkspaceTabID)? = nil,
    paneContentIDAllocator: (() -> PaneContentID)? = nil,
    initialTabID: WorkspaceTabID? = nil,
    initialPaneID: PaneContentID? = nil,
    initialSlotID: PaneSlotID? = nil,
    defaultTerminalCWD: String = NSHomeDirectory(),
    now: Date = Date(),
    lifecycleRecorder: WorkspaceTabLifecycleRecording? = nil,
    paneLifecycleRecorder: PaneContentLifecycleRecording? = nil
  ) {
    var generator = idGenerator
    var paneGenerator = paneContentIDGenerator
    let tab = Self.makeTab(
      id: initialTabID ?? workspaceTabIDAllocator?() ?? generator.nextID(),
      displayIndex: 1,
      paneID: initialPaneID ?? paneContentIDAllocator?() ?? paneGenerator.nextID(),
      slotID: initialSlotID ?? PaneSlotID("slot-1"),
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

  internal func installRestoredTabs(
    _ records: [WorkspaceTabRecord], savedTerminalDirectories: [PaneContentID: String],
    savedPaneTitles: [PaneContentID: String], savedWorkspaceTabTitles: [WorkspaceTabID: String]
  ) {
    precondition(!records.isEmpty)
    let incomingIDs = Set(records.map(\.id))
    if !incomingIDs.contains(selectedTabID) {
      let preceding = tabs.prefix { $0.id != selectedTabID }
      let following = tabs.dropFirst(preceding.count)
      selectedTabID = (preceding.last { incomingIDs.contains($0.id) }
        ?? following.first { incomingIDs.contains($0.id) } ?? records[0]).id
    }

    let existing = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
    tabs = records.map { record in
      guard let previous = existing[record.id] else { return record }
      return preservingPresentation(
        of: previous, in: record, savedTerminalDirectories: savedTerminalDirectories,
        savedPaneTitles: savedPaneTitles,
        savedWorkspaceTabTitle: savedWorkspaceTabTitles[record.id])
    }
    let sshIDs = Set(tabs.flatMap(\.paneContents).filter { $0.kind == .sshTerminal }.map(\.id))
    sshRemoteCapabilityGenerations = sshRemoteCapabilityGenerations.filter { sshIDs.contains($0.key) }
    nextPaneSlotIndex = max(
      nextPaneSlotIndex,
      Self.nextNumericSuffix(
        after: records.flatMap { $0.layoutState.slotRecords.map(\.id.rawValue) }, prefix: "slot-")
    )
  }

  func preservingPresentation(
    of previous: WorkspaceTabRecord, in record: WorkspaceTabRecord,
    savedTerminalDirectories: [PaneContentID: String], savedPaneTitles: [PaneContentID: String],
    savedWorkspaceTabTitle: String?
  ) -> WorkspaceTabRecord {
    var tab = record
    tab.composerState = previous.composerState
    tab.sidebarState = previous.sidebarState

    if previous.userTitleOverride != savedWorkspaceTabTitle {
      tab.userTitleOverride = previous.userTitleOverride
    }
    let previousPanes = Dictionary(uniqueKeysWithValues: previous.paneContents.map { ($0.id, $0) })
    let survivingIDs = Set(tab.paneContents.filter { previousPanes[$0.id]?.kind == $0.kind }.map(\.id))
    for index in tab.paneContents.indices {
      if let previousPane = previousPanes[tab.paneContents[index].id] {
        tab.paneContents[index].preserveViewerState(
          from: previousPane, savedTerminalDirectory: savedTerminalDirectories[previousPane.id],
          savedPaneTitle: savedPaneTitles[previousPane.id])
        tab.paneContents[index].preserveLocalPaneState(from: previousPane)
      }
    }
    tab.maximizedPaneContentID = previous.maximizedPaneContentID.flatMap {
      survivingIDs.contains($0) ? $0 : nil
    }

    let oldSlots = previous.layoutState.slotRecords
    for index in tab.layoutState.slotRecords.indices {
      let slot = tab.layoutState.slotRecords[index]
      if let selection = oldSlots.first(where: { $0.id == slot.id })?.selectedContentID,
        survivingIDs.contains(selection), slot.contentIDs.contains(selection)
      {
        tab.layoutState.slotRecords[index].selectedContentID = selection
      }
    }

    tab.focusState = previous.focusState
    tab.focusState.focusHistory = previous.focusState.focusHistory.filter(survivingIDs.contains)
    tab.focusState.lastFocusedTerminalLikePaneContentID =
      previous.focusState.lastFocusedTerminalLikePaneContentID.flatMap {
        survivingIDs.contains($0) ? $0 : nil
      }
    if let focused = previous.focusState.selectedPaneContentID, !survivingIDs.contains(focused) {
      restoreFocusAfterClose(
        removedPaneID: focused,
        previousFocusedPaneID: nil,
        closingSlotID: oldSlots.first { $0.contentIDs.contains(focused) }?.id,
        previousLayoutOrder: previous.layoutState.root.leafSlotIDs,
        tab: &tab
      )
      if tab.focusState.selectedPaneContentID == nil,
        let fallback = tab.layoutState.selectedPaneContentID ?? tab.paneContents.first?.id
      {
        _ = PaneFocusReducer.focus(fallback, in: tab.paneContents, state: &tab.focusState)
      }
    }
    _ = syncLayoutSelectionToFocusedPane(in: &tab, now: tab.updatedAt)
    return tab
  }

  public func createTab(
    tabID: WorkspaceTabID? = nil, paneID: PaneContentID? = nil, slotID: PaneSlotID? = nil,
    select: Bool = true, now: Date = Date()
  ) -> WorkspaceTabCreateResult {
    let displayIndex = tabs.count + 1
    let paneSlotIndex = nextPaneSlotIndex
    let paneContentID = paneID ?? nextFreshPaneContentID()
    nextPaneSlotIndex += 1
    let terminalCWD = selectedTab.map { self.terminalCWD(in: $0) } ?? defaultTerminalCWD
    let tab = Self.makeTab(
      id: tabID ?? nextFreshWorkspaceTabID(),
      displayIndex: displayIndex,
      paneID: paneContentID,
      slotID: slotID ?? PaneSlotID("slot-\(paneSlotIndex)"),
      terminalCWD: terminalCWD,
      now: now
    )
    tabs.append(tab)
    reindexTabs()
    if select { selectedTabID = tab.id }
    lifecycleRecorder?.recordCreate(tabID: tab.id)
    return .created(tab.id)
  }

  /// A nil destination appends. Resolve the destination by identity before changing the array.
  @discardableResult
  public func reorderTab(
    _ id: WorkspaceTabID,
    before destinationID: WorkspaceTabID?,
    now: Date = Date()
  ) -> WorkspaceTabReorderResult {
    guard let sourceIndex = tabs.firstIndex(where: { $0.id == id }) else {
      return .notFound(id)
    }
    if let destinationID, !tabs.contains(where: { $0.id == destinationID }) {
      return .notFound(destinationID)
    }
    guard id != destinationID else { return .unchanged }
    var reordered = tabs
    let tab = reordered.remove(at: sourceIndex)
    let destinationIndex =
      destinationID.flatMap { target in
        reordered.firstIndex(where: { $0.id == target })
      } ?? reordered.count
    guard sourceIndex != destinationIndex else { return .unchanged }
    reordered.insert(tab, at: destinationIndex)
    tabs = reordered
    reindexTabs(updatedAt: now)
    return .reordered(id)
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
  public func clearTabTitle(_ id: WorkspaceTabID, now: Date = Date()) -> Bool {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else { return false }
    tabs[index].userTitleOverride = nil
    tabs[index].updatedAt = now
    return true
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
