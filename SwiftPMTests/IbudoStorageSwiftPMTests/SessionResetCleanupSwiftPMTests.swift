import Foundation
import GRDB
import Testing
@testable import IbudoStorage

@Suite("Session reset cleanup")
struct SessionResetCleanupSwiftPMTests {
  @Test
  func cleanupIntentIsDurableAndAdoptedPanesArePreserved() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SessionStore(database: database)
    try database.queue.write { db in
      // Foreign keys require the normal session hierarchy.
      try db.execute(sql: "INSERT INTO session_windows (id, selected_workspace_id, payload, updated_at) VALUES ('window', 'base', '{}', '0')")
      try db.execute(sql: "INSERT INTO session_workspaces VALUES ('base', 'window', 0, '{}', '0')")
      try db.execute(sql: "INSERT INTO session_workspace_tabs (id, window_id, workspace_id, position, payload, updated_at) VALUES ('tab', 'window', 'base', 0, '{}', '0')")
      for (id, kind) in [("local-one", "terminal"), ("local-two", "terminal"), ("remote", "sshTerminal")] {
        try db.execute(sql: "INSERT INTO session_pane_tabs VALUES (?, 'tab', 0, ?, '{}', '0')", arguments: [id, kind])
      }
    }
    let rows = try store.currentSessionRows()
    try store.resetSessionRestore()
    #expect(try store.currentSessionRows().paneTabs.isEmpty)
    #expect(try SessionStore(database: database).pendingResetTerminalIDs() == ["local-one", "local-two"])
    try store.resetSessionRestore()
    #expect(try store.pendingResetTerminalIDs() == ["local-one", "local-two"])
    // A durable save before quitting re-adopts local-one, but not local-two.
    try store.replaceCurrentSession(rows, updatedAt: Date())
    try database.queue.write { db in
      try db.execute(sql: "DELETE FROM session_pane_tabs WHERE id = 'local-two'")
    }
    #expect(try store.pendingResetTerminalIDs() == ["local-two"])
    try store.acknowledgeResetTerminalCleanup(["local-two"])
    #expect(try store.pendingResetTerminalIDs().isEmpty)
    #expect(try database.queue.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM session_reset_terminals") } == 0)
  }

  @Test
  func failedResetRollsBackCleanupIntent() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SessionStore(database: database)
    try database.queue.write { db in
      try db.execute(sql: "CREATE TRIGGER reject_reset BEFORE DELETE ON session_windows BEGIN SELECT RAISE(ABORT, 'test'); END")
      try db.execute(sql: "INSERT INTO session_windows (id, selected_workspace_id, payload, updated_at) VALUES ('window', 'base', '{}', '0')")
    }
    try database.queue.write { db in
      try db.execute(sql: "INSERT INTO session_pane_tabs VALUES ('local-one', 'tab', 0, 'terminal', '{}', '0')")
    }
    #expect(throws: (any Error).self) { try store.resetSessionRestore() }
    #expect(try store.currentSessionRows().windows.count == 1)
    #expect(try database.queue.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM session_reset_terminals") } == 0)
  }
}
