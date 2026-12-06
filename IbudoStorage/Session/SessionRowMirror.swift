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
    var next = self
    next.merge(batch)
    if let reason = next.inconsistency(comparedTo: self) { return .snapshotRequired(reason) }
    next.sequence = batch.sequence
    next.sessionRevision = batch.sessionRevision
    let delta = SessionRowDelta(before: self, after: next)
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

  public func tabRows(_ tabID: String) -> SessionTabRows? {
    guard let tab = tabs[tabID],
      let workspace = workspaces.values.first(where: {
        Self.normalized($0.id) == Self.normalized(tab.workspaceID)
      })
    else { return nil }
    return SessionTabRows(
      workspace: workspace, tab: tab,
      panes: panes.values.filter { $0.workspaceTabID == tabID }
        .sorted { ($0.position, $0.id) < ($1.position, $1.id) },
      layout: layouts[tabID])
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
    tabs.values.filter { Self.normalized($0.workspaceID) == Self.normalized(workspaceID) }
      .sorted { ($0.position, $0.id) < ($1.position, $1.id) }.map(\.id)
  }

  public static let baseID = "base"

  public func workspaceRow(_ workspaceID: String) -> SessionWorkspaceRow? {
    workspaces.values.first { Self.normalized($0.id) == Self.normalized(workspaceID) }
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
    for row in batch.workspaceTabs { tabs[row.id] = row }
    for row in batch.paneTabs { panes[row.id] = row }
    for row in batch.layoutSnapshots { layouts[row.workspaceTabID] = row }
  }

  private mutating func remove(_ key: SessionRowKey) {
    switch key.table {
    case .windows:
      windows[key.id] = nil
    case .workspaces:
      workspaces[key.id] = nil
      let children = tabs.values.filter {
        Self.normalized($0.workspaceID) == Self.normalized(key.id)
      }
      for tab in children { remove(SessionRowKey(table: .workspaceTabs, id: tab.id)) }
    case .workspaceTabs:
      tabs[key.id] = nil
      layouts[key.id] = nil
      panes = panes.filter { $0.value.workspaceTabID != key.id }
    case .paneTabs:
      panes[key.id] = nil
    case .layoutSnapshots:
      layouts[key.id] = nil
    }
  }

  /// Rows whose parent is missing: tabs, then panes, then layouts, each by id.
  private var danglingKeys: [SessionRowKey] {
    let workspaceIDs = Set(workspaces.keys.map(Self.normalized))
    let tabKeys = tabs.values.sorted { $0.id < $1.id }
      .filter { !workspaceIDs.contains(Self.normalized($0.workspaceID)) }
      .map { SessionRowKey(table: .workspaceTabs, id: $0.id) }
    let paneKeys = panes.values.sorted { $0.id < $1.id }.filter { tabs[$0.workspaceTabID] == nil }
      .map { SessionRowKey(table: .paneTabs, id: $0.id) }
    let layoutKeys = layouts.keys.sorted().filter { tabs[$0] == nil }
      .map { SessionRowKey(table: .layoutSnapshots, id: $0) }
    return tabKeys + paneKeys + layoutKeys
  }

  /// Only what this batch broke counts: rows that were already inconsistent in `before` (the
  /// restore accepts them with a warning) must not fail every later batch.
  private func inconsistency(comparedTo before: SessionRowMirror) -> SessionSnapshotReason? {
    let workspaceIDs = Set(workspaces.keys.map(Self.normalized))
    let baseWasPresent = before.workspaces.keys.contains { Self.normalized($0) == Self.baseID }
    if baseWasPresent && !workspaceIDs.contains(Self.baseID) { return .baseWorkspaceMissing }
    let danglingBefore = Set(before.danglingKeys)
    if let key = danglingKeys.first(where: { !danglingBefore.contains($0) }) {
      return .danglingRow(key)
    }
    // A workspace that was already empty before this batch is not this batch's problem.
    let populated = Set(tabs.values.map { Self.normalized($0.workspaceID) })
    let populatedBefore = Set(before.tabs.values.map { Self.normalized($0.workspaceID) })
    let knownBefore = Set(before.workspaces.keys.map(Self.normalized))
    for id in workspaceIDs.sorted()
    where !populated.contains(id) && (populatedBefore.contains(id) || !knownBefore.contains(id)) {
      return .emptyWorkspace(id)
    }
    return nil
  }
}

extension SessionRowDelta {
  fileprivate init(before: SessionRowMirror, after: SessionRowMirror) {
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
    workspacesWithTabOrderChange = newOrder.filter { id in
      guard oldWorkspaces[id] != nil else { return false }
      let oldTabs = before.orderedTabIDs(in: id)
      let newTabs = after.orderedTabIDs(in: id)
      return oldTabs.filter(newTabs.contains) != newTabs.filter(oldTabs.contains)
    }
    workspacesWithTabMembershipChange = newOrder.filter { id in
      guard oldWorkspaces[id] != nil else { return false }
      return Set(before.orderedTabIDs(in: id)) != Set(after.orderedTabIDs(in: id))
    }
    tabsChanged = after.tabRowIDs.filter { id in
      let old = before.tabRows(id)
      let new = after.tabRows(id)
      // A tab without its workspace has no rows on either side and is not in the store.
      guard let old, let new else { return old != nil || new != nil }
      return !old.hasSameContent(as: new)
    }
    tabsRemoved = before.tabRowIDs.compactMap { id in
      guard after.tabs[id] == nil, let old = before.tabs[id] else { return nil }
      return RemovedTab(tabID: id, workspaceID: Mirror.normalized(old.workspaceID))
    }
    windowChanged =
      before.windows.mapValues { $0.withUpdatedAt(.distantPast) }
      != after.windows.mapValues { $0.withUpdatedAt(.distantPast) }
  }
}

extension SessionRowMirror {
  fileprivate var tabRowIDs: [String] { tabs.keys.sorted() }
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
