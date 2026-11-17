import Foundation
import GRDB

public struct SessionStore: Sendable {
  private let database: AppDatabase

  public init(database: AppDatabase) {
    self.database = database
  }

  public func replaceCurrentSession(
    _ snapshot: SessionRowSnapshot,
    updatedAt: Date
  ) throws {
    let normalized = snapshot.withUpdatedAt(updatedAt)
    let tabIDs = Set(normalized.workspaceTabs.map(\.id))
    try database.queue.inTransaction { db in
      // Only compare previously saved tabs, since a new tab can index before its first save.
      let removedTabs: [Row]
      if try db.columns(in: "file_tree_index").contains(where: { $0.name == "workspace_tab_id" }) {
        removedTabs = try Row.fetchAll(db, sql: "SELECT id, workspace_id FROM session_workspace_tabs")
          .filter { !tabIDs.contains($0["id"]) }
      } else {
        removedTabs = []
      }
      try Self.deleteSessionRows(in: db)
      try Self.insert(normalized, in: db)
      for tab in removedTabs {
        let arguments: StatementArguments = [tab["workspace_id"] as String, tab["id"] as String]
        for table in ["search_records", "file_tree_index"] {
          try db.execute(
            sql: "DELETE FROM \(table) WHERE workspace_id = ? AND workspace_tab_id = ?",
            arguments: arguments
          )
        }
      }
      return .commit
    }
  }

  public func currentSessionRows() throws -> SessionRowSnapshot {
    try database.queue.read { db in
      let windows = try Row.fetchAll(
        db,
        sql: """
          SELECT id, selected_workspace_id, payload, updated_at
          FROM session_windows
          ORDER BY id ASC
          """
      ).map(Self.windowRow(from:))
      let workspaces = try Row.fetchAll(
        db,
        sql: """
          SELECT id, window_id, position, payload, updated_at
          FROM session_workspaces
          ORDER BY window_id ASC, position ASC, id ASC
          """
      ).map(Self.workspaceRow(from:))
      let workspaceTabs = try Row.fetchAll(
        db,
        sql: """
          SELECT id, window_id, workspace_id, position, payload, updated_at
          FROM session_workspace_tabs
          ORDER BY workspace_id ASC, position ASC, id ASC
          """
      ).map(Self.workspaceTabRow(from:))
      let paneTabs = try Row.fetchAll(
        db,
        sql: """
          SELECT id, workspace_tab_id, position, kind, payload, updated_at
          FROM session_pane_tabs
          ORDER BY workspace_tab_id ASC, position ASC, id ASC
          """
      ).map(Self.paneTabRow(from:))
      let layoutSnapshots = try Row.fetchAll(
        db,
        sql: """
          SELECT workspace_tab_id, layout_version, payload, updated_at
          FROM session_layout_snapshots
          ORDER BY workspace_tab_id ASC
          """
      ).map(Self.layoutSnapshotRow(from:))

      return SessionRowSnapshot(
        windows: windows,
        workspaces: workspaces,
        workspaceTabs: workspaceTabs,
        paneTabs: paneTabs,
        layoutSnapshots: layoutSnapshots,
        updatedAt: Self.maxUpdatedAt(
          windows: windows,
          workspaces: workspaces,
          workspaceTabs: workspaceTabs,
          paneTabs: paneTabs,
          layoutSnapshots: layoutSnapshots
        )
      )
    }
  }

  public func resetSessionRestore() throws {
    try database.queue.inTransaction { db in
      // Commit the cleanup intent with the reset, so a crash cannot lose the IDs.
      try db.execute(
        sql: """
          INSERT OR IGNORE INTO session_reset_terminals (id)
          SELECT id FROM session_pane_tabs WHERE kind = 'terminal'
          """)
      for intent in try Self.managedResetIntents(in: db) {
        try db.execute(
          sql: "INSERT OR IGNORE INTO session_reset_terminals (id) VALUES (?)",
          arguments: [intent.storedKey])
      }
      try Self.deleteSessionRows(in: db)
      return .commit
    }
  }

  public func pendingResetTerminalIntents() throws -> [SessionResetTerminalIntent] {
    try database.queue.read { db in try Self.pendingResetIntents(in: db) }
  }

  /// A later durable save can adopt a terminal again before the app quits.
  public func pendingResetTerminalIDs() throws -> [String] {
    try database.queue.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT id FROM session_reset_terminals
          WHERE id NOT IN (SELECT id FROM session_pane_tabs WHERE kind = 'terminal')
          ORDER BY id
          """
      ).filter { !$0.contains("\n") }
    }
  }

  public func acknowledgeResetTerminalCleanup(_ ids: [String]) throws {
    try database.queue.inTransaction { db in
      for id in ids {
        try db.execute(sql: "DELETE FROM session_reset_terminals WHERE id = ?", arguments: [id])
      }
      // Re-adoption compares managed connection identity, not just pane IDs.
      let pending = Set(try Self.pendingResetIntents(in: db).map(\.storedKey))
      for key in try String.fetchAll(db, sql: "SELECT id FROM session_reset_terminals")
      where !pending.contains(key) {
        try db.execute(sql: "DELETE FROM session_reset_terminals WHERE id = ?", arguments: [key])
      }
      return .commit
    }
  }

  private static func deleteSessionRows(in db: Database) throws {
    try db.execute(sql: "DELETE FROM session_layout_snapshots")
    try db.execute(sql: "DELETE FROM session_pane_tabs")
    try db.execute(sql: "DELETE FROM session_workspace_tabs")
    try db.execute(sql: "DELETE FROM session_workspaces")
    try db.execute(sql: "DELETE FROM session_windows")
  }

  private static func insert(_ snapshot: SessionRowSnapshot, in db: Database) throws {
    for window in snapshot.windows {
      try db.execute(
        sql: """
          INSERT INTO session_windows (
            id, selected_workspace_id, payload, updated_at
          ) VALUES (?, ?, ?, ?)
          """,
        arguments: [
          window.id,
          window.selectedWorkspaceID,
          window.payload,
          timestamp(window.updatedAt),
        ]
      )
    }

    for workspace in snapshot.workspaces {
      try db.execute(
        sql: """
          INSERT INTO session_workspaces (
            id, window_id, position, payload, updated_at
          ) VALUES (?, ?, ?, ?, ?)
          """,
        arguments: [
          workspace.id,
          workspace.windowID,
          workspace.position,
          workspace.payload,
          timestamp(workspace.updatedAt),
        ]
      )
    }

    for workspaceTab in snapshot.workspaceTabs {
      try db.execute(
        sql: """
          INSERT INTO session_workspace_tabs (
            id, window_id, workspace_id, position, payload, updated_at
          ) VALUES (?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          workspaceTab.id,
          workspaceTab.windowID,
          workspaceTab.workspaceID,
          workspaceTab.position,
          workspaceTab.payload,
          timestamp(workspaceTab.updatedAt),
        ]
      )
    }

    for paneTab in snapshot.paneTabs {
      try db.execute(
        sql: """
          INSERT INTO session_pane_tabs (
            id, workspace_tab_id, position, kind, payload, updated_at
          ) VALUES (?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          paneTab.id,
          paneTab.workspaceTabID,
          paneTab.position,
          paneTab.kind,
          paneTab.payload,
          timestamp(paneTab.updatedAt),
        ]
      )
    }

    for layoutSnapshot in snapshot.layoutSnapshots {
      try db.execute(
        sql: """
          INSERT INTO session_layout_snapshots (
            workspace_tab_id, layout_version, payload, updated_at
          ) VALUES (?, ?, ?, ?)
          """,
        arguments: [
          layoutSnapshot.workspaceTabID,
          layoutSnapshot.layoutVersion,
          layoutSnapshot.payload,
          timestamp(layoutSnapshot.updatedAt),
        ]
      )
    }
  }

  private static func windowRow(from row: Row) -> SessionWindowRow {
    SessionWindowRow(
      id: row["id"],
      selectedWorkspaceID: row["selected_workspace_id"],
      payload: row["payload"],
      updatedAt: date(from: row["updated_at"])
    )
  }

  private static func workspaceRow(from row: Row) -> SessionWorkspaceRow {
    SessionWorkspaceRow(
      id: row["id"],
      windowID: row["window_id"],
      position: row["position"],
      payload: row["payload"],
      updatedAt: date(from: row["updated_at"])
    )
  }

  private static func workspaceTabRow(from row: Row) -> SessionWorkspaceTabRow {
    SessionWorkspaceTabRow(
      id: row["id"],
      windowID: row["window_id"],
      workspaceID: row["workspace_id"],
      position: row["position"],
      payload: row["payload"],
      updatedAt: date(from: row["updated_at"])
    )
  }

  private static func paneTabRow(from row: Row) -> SessionPaneTabRow {
    SessionPaneTabRow(
      id: row["id"],
      workspaceTabID: row["workspace_tab_id"],
      position: row["position"],
      kind: row["kind"],
      payload: row["payload"],
      updatedAt: date(from: row["updated_at"])
    )
  }

  private static func layoutSnapshotRow(from row: Row) -> SessionLayoutSnapshotRow {
    SessionLayoutSnapshotRow(
      workspaceTabID: row["workspace_tab_id"],
      layoutVersion: row["layout_version"],
      payload: row["payload"],
      updatedAt: date(from: row["updated_at"])
    )
  }

  private static func maxUpdatedAt(
    windows: [SessionWindowRow],
    workspaces: [SessionWorkspaceRow],
    workspaceTabs: [SessionWorkspaceTabRow],
    paneTabs: [SessionPaneTabRow],
    layoutSnapshots: [SessionLayoutSnapshotRow]
  ) -> Date {
    let dates =
      windows.map(\.updatedAt)
      + workspaces.map(\.updatedAt)
      + workspaceTabs.map(\.updatedAt)
      + paneTabs.map(\.updatedAt)
      + layoutSnapshots.map(\.updatedAt)
    return dates.max() ?? Date(timeIntervalSince1970: 0)
  }

  private static func timestamp(_ date: Date) -> String {
    timestampFormatter().string(from: date)
  }

  private static func date(from rawTimestamp: String) -> Date {
    timestampFormatter().date(from: rawTimestamp)
      ?? timestampFormatterWithoutFractionalSeconds().date(from: rawTimestamp)
      ?? Date(timeIntervalSince1970: 0)
  }

  private static func timestampFormatter() -> ISO8601DateFormatter {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }

  private static func timestampFormatterWithoutFractionalSeconds() -> ISO8601DateFormatter {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
  }
}
