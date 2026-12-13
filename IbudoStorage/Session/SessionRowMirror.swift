import Foundation

public enum SessionTable: String, Sendable {
  case windows = "session_windows"
  case workspaces = "session_workspaces"
  case workspaceTabs = "session_workspace_tabs"
  case paneTabs = "session_pane_tabs"
  case layoutSnapshots = "session_layout_snapshots"
}

/// A layout row's `id` is its workspace tab id.
public struct SessionRowKey: Hashable, Sendable {
  public var table: SessionTable
  public var id: String

  public init(table: SessionTable, id: String) {
    self.table = table
    self.id = id
  }
}

public struct SessionRowBatch: Equatable, Sendable {
  public var sequence: UInt64
  public var sessionRevision: String
  public var windows: [SessionWindowRow]
  public var workspaces: [SessionWorkspaceRow]
  public var workspaceTabs: [SessionWorkspaceTabRow]
  public var paneTabs: [SessionPaneTabRow]
  public var layoutSnapshots: [SessionLayoutSnapshotRow]
  public var deletes: [SessionRowKey]

  public init(
    sequence: UInt64,
    sessionRevision: String,
    windows: [SessionWindowRow] = [],
    workspaces: [SessionWorkspaceRow] = [],
    workspaceTabs: [SessionWorkspaceTabRow] = [],
    paneTabs: [SessionPaneTabRow] = [],
    layoutSnapshots: [SessionLayoutSnapshotRow] = [],
    deletes: [SessionRowKey] = []
  ) {
    self.sequence = sequence
    self.sessionRevision = sessionRevision
    self.windows = windows
    self.workspaces = workspaces
    self.workspaceTabs = workspaceTabs
    self.paneTabs = paneTabs
    self.layoutSnapshots = layoutSnapshots
    self.deletes = deletes
  }
}

/// The rows that describe one workspace tab. `workspace` is included because a v2 tab payload is
/// only valid next to its workspace row.
public struct SessionTabRows: Equatable, Sendable {
  public var workspace: SessionWorkspaceRow
  public var tab: SessionWorkspaceTabRow
  public var panes: [SessionPaneTabRow]
  public var layout: SessionLayoutSnapshotRow?

  public var snapshot: SessionRowSnapshot {
    SessionRowSnapshot(
      windows: [], workspaces: [workspace], workspaceTabs: [tab], paneTabs: panes,
      layoutSnapshots: layout.map { [$0] } ?? [], updatedAt: tab.updatedAt)
  }
}

public enum SessionSnapshotReason: Equatable, Sendable {
  case sequenceGap(expected: UInt64, got: UInt64)
  case danglingRow(SessionRowKey)
  case emptyWorkspace(String)
  case baseWorkspaceMissing
  /// The store always holds a base workspace of its own, so one arriving in a batch is installed
  /// by the whole-session restore.
  case baseWorkspaceAdded
  case undecodableTab(String)
  case undecodableWorkspace(String)
}

public struct RemovedTab: Equatable, Sendable {
  public var tabID: String
  public var workspaceID: String

  public init(tabID: String, workspaceID: String) {
    self.tabID = tabID
    self.workspaceID = workspaceID
  }
}

/// Workspace ids are normalized: a legacy `"default"` id reads as `"base"`.
public struct SessionRowDelta: Equatable, Sendable {
  /// The mirror before the batch; the source of "saved" values for device-local merging.
  public var before: SessionRowMirror
  public var workspacesAdded: [String]
  public var workspacesRemoved: [String]
  /// The workspace row's payload (name) changed.
  public var workspacesChanged: [String]
  public var workspacesWithTabOrderChange: [String]
  /// Existing workspaces that gained or lost a tab, including by a move to or from another one.
  public var workspacesWithTabMembershipChange: [String]
  public var workspaceOrderChanged: Bool
  /// Tab, pane or layout rows changed, or the tab is new. Moving a tab between workspaces counts.
  public var tabsChanged: [String]
  public var tabsRemoved: [RemovedTab]
  public var windowChanged: Bool
}

public enum SessionRowApplyOutcome: Equatable, Sendable {
  case applied(SessionRowDelta)
  case stale
  case snapshotRequired(SessionSnapshotReason)
}

/// The client's copy of the server's session rows. Rows are applied in batches; `apply` leaves
/// the mirror untouched unless the result is consistent.
public struct SessionRowMirror: Equatable, Sendable {
  public private(set) var sequence: UInt64?
  public private(set) var sessionRevision: String?
  fileprivate var windows: [String: SessionWindowRow] = [:]
  fileprivate var workspaces: [String: SessionWorkspaceRow] = [:]
  fileprivate var tabs: [String: SessionWorkspaceTabRow] = [:]
  fileprivate var panes: [String: SessionPaneTabRow] = [:]
  fileprivate var layouts: [String: SessionLayoutSnapshotRow] = [:]
  /// Derived from `panes` and `tabs`, so a tab's rows are found without scanning the session.
  fileprivate var paneIDsByTab: [String: Set<String>] = [:]
  fileprivate var tabIDsByWorkspace: [String: Set<String>] = [:]

  public init() {}

  public init(snapshot: SessionRowSnapshot, sequence: UInt64, sessionRevision: String) {
    replace(with: snapshot, sequence: sequence, sessionRevision: sessionRevision)
  }

  public mutating func replace(
    with snapshot: SessionRowSnapshot, sequence: UInt64, sessionRevision: String
  ) {
    windows = Self.index(snapshot.windows, by: \.id)
    workspaces = Self.index(snapshot.workspaces, by: \.id)
    tabs = Self.index(snapshot.workspaceTabs, by: \.id)
    panes = Self.index(snapshot.paneTabs, by: \.id)
    layouts = Self.index(snapshot.layoutSnapshots, by: \.workspaceTabID)
    paneIDsByTab = Dictionary(grouping: panes.values, by: \.workspaceTabID).mapValues {
      Set($0.map(\.id))
    }
    tabIDsByWorkspace = Dictionary(grouping: tabs.values, by: { Self.normalized($0.workspaceID) })
      .mapValues { Set($0.map(\.id)) }
    self.sequence = sequence
    self.sessionRevision = sessionRevision
  }

  public mutating func apply(_ batch: SessionRowBatch) -> SessionRowApplyOutcome {
    guard let current = sequence else {
      return .snapshotRequired(.sequenceGap(expected: 0, got: batch.sequence))
    }
    if batch.sequence <= current { return .stale }
    if batch.sequence - current > 1 {
      return .snapshotRequired(.sequenceGap(expected: current + 1, got: batch.sequence))
    }
    let touched = touched(by: batch)
    var next = self
    next.merge(batch)
    if let reason = next.inconsistency(comparedTo: self, touchedBy: batch) {
      return .snapshotRequired(reason)
    }
    next.sequence = batch.sequence
    next.sessionRevision = batch.sessionRevision
    let delta = SessionRowDelta(before: self, after: next, touched: touched)
    self = next
    return .applied(delta)
  }

  /// Every row the mirror holds, ordered by id.
  public var snapshot: SessionRowSnapshot {
    let epoch = Date(timeIntervalSince1970: 0)
    let windows = self.windows.values.sorted { $0.id < $1.id }
    let workspaces = self.workspaces.values.sorted { $0.id < $1.id }
    let tabs = self.tabs.values.sorted { $0.id < $1.id }
    let panes = self.panes.values.sorted { $0.id < $1.id }
    let layouts = self.layouts.values.sorted { $0.workspaceTabID < $1.workspaceTabID }
    let stamps =
      windows.map(\.updatedAt) + workspaces.map(\.updatedAt) + tabs.map(\.updatedAt)
      + panes.map(\.updatedAt) + layouts.map(\.updatedAt)
    return SessionRowSnapshot(
      windows: windows, workspaces: workspaces, workspaceTabs: tabs, paneTabs: panes,
      layoutSnapshots: layouts, updatedAt: stamps.max() ?? epoch)
  }

  /// The rows the mirror holds for these keys, by their stored ids. Keys it lacks are skipped.
  public func rows(for keys: Set<SessionRowKey>) -> SessionRowSnapshot {
    var windows: [SessionWindowRow] = []
    var workspaces: [SessionWorkspaceRow] = []
    var tabs: [SessionWorkspaceTabRow] = []
    var panes: [SessionPaneTabRow] = []
    var layouts: [SessionLayoutSnapshotRow] = []
    for key in keys {
      switch key.table {
      case .windows: self.windows[key.id].map { windows.append($0) }
      case .workspaces: self.workspaces[key.id].map { workspaces.append($0) }
      case .workspaceTabs: self.tabs[key.id].map { tabs.append($0) }
      case .paneTabs: self.panes[key.id].map { panes.append($0) }
      case .layoutSnapshots: self.layouts[key.id].map { layouts.append($0) }
      }
    }
    return SessionRowSnapshot(
      windows: windows, workspaces: workspaces, workspaceTabs: tabs, paneTabs: panes,
      layoutSnapshots: layouts, updatedAt: .distantPast)
  }

  public var workspaceRows: [SessionWorkspaceRow] { Array(workspaces.values) }

  public var windowIDs: [String] { Array(windows.keys) }

  public func paneIDs(inTab tabID: String) -> Set<String> { paneIDsByTab[tabID] ?? [] }

  public func tabIDs(inWorkspace workspaceID: String) -> Set<String> {
    tabIDsByWorkspace[Self.normalized(workspaceID)] ?? []
  }

  public func tabRows(_ tabID: String) -> SessionTabRows? {
    guard let tab = tabs[tabID], let workspace = workspaceRow(tab.workspaceID) else { return nil }
    return SessionTabRows(
      workspace: workspace, tab: tab,
      panes: (paneIDsByTab[tabID] ?? []).compactMap { panes[$0] }
        .sorted { ($0.position, $0.id) < ($1.position, $1.id) },
      layout: layouts[tabID])
  }

  /// The ids of every pane whose tab and workspace the mirror holds.
  public func authoritativePaneIDs() -> Set<String> {
    var result = Set<String>()
    for (tabID, tab) in tabs where workspaceRow(tab.workspaceID) != nil {
      result.formUnion(paneIDsByTab[tabID] ?? [])
    }
    return result
  }

  /// Base first, then `(position, id)`, as the restore decoder orders them.
  public func orderedWorkspaceIDs() -> [String] {
    workspaces.values.sorted { lhs, rhs in
      let lhsBase = Self.normalized(lhs.id) == Self.baseID
      let rhsBase = Self.normalized(rhs.id) == Self.baseID
      if lhsBase != rhsBase { return lhsBase }
      return (lhs.position, lhs.id) < (rhs.position, rhs.id)
    }.map { Self.normalized($0.id) }
  }

  public func orderedTabIDs(in workspaceID: String) -> [String] {
    (tabIDsByWorkspace[Self.normalized(workspaceID)] ?? []).compactMap { tabs[$0] }
      .sorted { ($0.position, $0.id) < ($1.position, $1.id) }.map(\.id)
  }

  public static let baseID = "base"

  public func workspaceRow(_ workspaceID: String) -> SessionWorkspaceRow? {
    let id = Self.normalized(workspaceID)
    if id == Self.baseID { return workspaces[Self.baseID] ?? workspaces["default"] }
    return workspaces[id]
  }

  /// A legacy `"default"` workspace id reads as `"base"`.
  public static func normalized(_ workspaceID: String) -> String {
    workspaceID == "default" ? baseID : workspaceID
  }

  private static func index<Row>(_ rows: [Row], by id: KeyPath<Row, String>) -> [String: Row] {
    Dictionary(rows.map { ($0[keyPath: id], $0) }, uniquingKeysWith: { _, last in last })
  }

  // Deletes run first and cascade, so an upsert of the same key wins.
  private mutating func merge(_ batch: SessionRowBatch) {
    for key in batch.deletes { remove(key) }
    for row in batch.windows { windows[row.id] = row }
    for row in batch.workspaces { workspaces[row.id] = row }
    for row in batch.workspaceTabs { setTab(row) }
    for row in batch.paneTabs { setPane(row) }
    for row in batch.layoutSnapshots { layouts[row.workspaceTabID] = row }
  }

  private mutating func setTab(_ row: SessionWorkspaceTabRow) {
    if let old = tabs[row.id] { forgetTab(old) }
    tabs[row.id] = row
    tabIDsByWorkspace[Self.normalized(row.workspaceID), default: []].insert(row.id)
  }

  private mutating func forgetTab(_ row: SessionWorkspaceTabRow) {
    let workspaceID = Self.normalized(row.workspaceID)
    tabIDsByWorkspace[workspaceID]?.remove(row.id)
    if tabIDsByWorkspace[workspaceID]?.isEmpty == true { tabIDsByWorkspace[workspaceID] = nil }
  }

  private mutating func setPane(_ row: SessionPaneTabRow) {
    if let old = panes[row.id] { forgetPane(old) }
    panes[row.id] = row
    paneIDsByTab[row.workspaceTabID, default: []].insert(row.id)
  }

  private mutating func forgetPane(_ row: SessionPaneTabRow) {
    paneIDsByTab[row.workspaceTabID]?.remove(row.id)
    if paneIDsByTab[row.workspaceTabID]?.isEmpty == true { paneIDsByTab[row.workspaceTabID] = nil }
  }

  private mutating func remove(_ key: SessionRowKey) {
    switch key.table {
    case .windows:
      windows[key.id] = nil
    case .workspaces:
      workspaces[key.id] = nil
      for tabID in tabIDsByWorkspace[Self.normalized(key.id)] ?? [] {
        remove(SessionRowKey(table: .workspaceTabs, id: tabID))
      }
    case .workspaceTabs:
      if let old = tabs[key.id] { forgetTab(old) }
      tabs[key.id] = nil
      layouts[key.id] = nil
      for paneID in paneIDsByTab[key.id] ?? [] { panes[paneID] = nil }
      paneIDsByTab[key.id] = nil
    case .paneTabs:
      if let old = panes[key.id] { forgetPane(old) }
      panes[key.id] = nil
    case .layoutSnapshots:
      layouts[key.id] = nil
    }
  }

  /// The tabs and workspaces whose rows or tab lists this batch can change, cascades included.
  fileprivate struct Touched {
    var tabs = Set<String>()
    var workspaces = Set<String>()
  }

  private func touched(by batch: SessionRowBatch) -> Touched {
    var result = Touched()
    func touchWorkspace(_ id: String) {
      let normalized = Self.normalized(id)
      result.workspaces.insert(normalized)
      result.tabs.formUnion(tabIDsByWorkspace[normalized] ?? [])
    }
    for key in batch.deletes {
      switch key.table {
      case .windows: break
      case .workspaces: touchWorkspace(key.id)
      case .workspaceTabs:
        result.tabs.insert(key.id)
        if let old = tabs[key.id] { result.workspaces.insert(Self.normalized(old.workspaceID)) }
      case .paneTabs:
        if let old = panes[key.id] { result.tabs.insert(old.workspaceTabID) }
      case .layoutSnapshots: result.tabs.insert(key.id)
      }
    }
    for row in batch.workspaces { touchWorkspace(row.id) }
    for row in batch.workspaceTabs {
      result.tabs.insert(row.id)
      result.workspaces.insert(Self.normalized(row.workspaceID))
      if let old = tabs[row.id] { result.workspaces.insert(Self.normalized(old.workspaceID)) }
    }
    for row in batch.paneTabs {
      result.tabs.insert(row.workspaceTabID)
      if let old = panes[row.id] { result.tabs.insert(old.workspaceTabID) }
    }
    for row in batch.layoutSnapshots { result.tabs.insert(row.workspaceTabID) }
    return result
  }

  private func isDangling(_ key: SessionRowKey) -> Bool {
    switch key.table {
    case .workspaceTabs:
      guard let tab = tabs[key.id] else { return false }
      return workspaceRow(tab.workspaceID) == nil
    case .paneTabs:
      guard let pane = panes[key.id] else { return false }
      return tabs[pane.workspaceTabID] == nil
    case .layoutSnapshots:
      return layouts[key.id] != nil && tabs[key.id] == nil
    case .windows, .workspaces:
      return false
    }
  }

  /// Only what this batch broke counts: rows that were already inconsistent in `before` (the
  /// restore accepts them with a warning) must not fail every later batch. A row can only become
  /// an orphan by being written by the batch itself: deleting a parent removes its children.
  private func inconsistency(
    comparedTo before: SessionRowMirror, touchedBy batch: SessionRowBatch
  ) -> SessionSnapshotReason? {
    let workspaceIDs = Set(workspaces.keys.map(Self.normalized))
    let baseWasPresent = before.workspaces.keys.contains { Self.normalized($0) == Self.baseID }
    if baseWasPresent && !workspaceIDs.contains(Self.baseID) { return .baseWorkspaceMissing }
    func newlyDangling(_ table: SessionTable, _ ids: [String]) -> SessionRowKey? {
      ids.sorted().lazy.map { SessionRowKey(table: table, id: $0) }
        .first { isDangling($0) && !before.isDangling($0) }
    }
    if let key = newlyDangling(.workspaceTabs, batch.workspaceTabs.map(\.id))
      ?? newlyDangling(.paneTabs, batch.paneTabs.map(\.id))
      ?? newlyDangling(.layoutSnapshots, batch.layoutSnapshots.map(\.workspaceTabID))
    {
      return .danglingRow(key)
    }
    // A workspace that was already empty before this batch is not this batch's problem.
    let knownBefore = Set(before.workspaces.keys.map(Self.normalized))
    for id in workspaceIDs.sorted()
    where tabIDsByWorkspace[id] == nil
      && (before.tabIDsByWorkspace[id] != nil || !knownBefore.contains(id))
    {
      return .emptyWorkspace(id)
    }
    return nil
  }
}

extension SessionRowDelta {
  fileprivate init(
    before: SessionRowMirror, after: SessionRowMirror, touched: SessionRowMirror.Touched
  ) {
    typealias Mirror = SessionRowMirror
    let oldWorkspaces = Dictionary(
      before.workspaces.values.map { (Mirror.normalized($0.id), $0) },
      uniquingKeysWith: { _, last in last })
    let newWorkspaces = Dictionary(
      after.workspaces.values.map { (Mirror.normalized($0.id), $0) },
      uniquingKeysWith: { _, last in last })
    let oldOrder = before.orderedWorkspaceIDs()
    let newOrder = after.orderedWorkspaceIDs()

    self.before = before
    workspacesAdded = newOrder.filter { oldWorkspaces[$0] == nil }
    workspacesRemoved = oldOrder.filter { newWorkspaces[$0] == nil }
    workspacesChanged = newOrder.filter { id in
      guard let old = oldWorkspaces[id], let new = newWorkspaces[id] else { return false }
      return old.payload != new.payload
    }
    workspaceOrderChanged =
      oldOrder.filter { newWorkspaces[$0] != nil } != newOrder.filter { oldWorkspaces[$0] != nil }
    // A workspace the batch did not touch keeps its tabs, so only touched ones are compared.
    workspacesWithTabOrderChange = newOrder.filter { id in
      guard touched.workspaces.contains(id), oldWorkspaces[id] != nil else { return false }
      let oldTabs = before.orderedTabIDs(in: id)
      let newTabs = after.orderedTabIDs(in: id)
      return oldTabs.filter(newTabs.contains) != newTabs.filter(oldTabs.contains)
    }
    workspacesWithTabMembershipChange = newOrder.filter { id in
      guard touched.workspaces.contains(id), oldWorkspaces[id] != nil else { return false }
      return before.tabIDsByWorkspace[id] ?? [] != after.tabIDsByWorkspace[id] ?? []
    }
    tabsChanged = touched.tabs.filter { after.tabs[$0] != nil }.sorted().filter { id in
      let old = before.tabRows(id)
      let new = after.tabRows(id)
      // A tab whose workspace row is missing has no rows on either side to compare.
      guard let old, let new else { return old != nil || new != nil }
      return !old.hasSameContent(as: new)
    }
    tabsRemoved = touched.tabs.sorted().compactMap { id in
      guard after.tabs[id] == nil, let old = before.tabs[id] else { return nil }
      return RemovedTab(tabID: id, workspaceID: Mirror.normalized(old.workspaceID))
    }
    windowChanged =
      before.windows.mapValues { $0.withUpdatedAt(.distantPast) }
      != after.windows.mapValues { $0.withUpdatedAt(.distantPast) }
  }
}

extension SessionTabRows {
  /// Equal apart from `updatedAt` and the tab's position, which only orders tabs.
  fileprivate func hasSameContent(as other: SessionTabRows) -> Bool {
    let stamp = Date.distantPast
    return tab.id == other.tab.id && tab.windowID == other.tab.windowID
      && tab.workspaceID == other.tab.workspaceID && tab.payload == other.tab.payload
      && panes.map { $0.withUpdatedAt(stamp) } == other.panes.map { $0.withUpdatedAt(stamp) }
      && layout?.withUpdatedAt(stamp) == other.layout?.withUpdatedAt(stamp)
  }
}
