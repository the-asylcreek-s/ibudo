import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("Session reset cleanup")
struct SessionResetCleanupSwiftPMTests {
  @Test
  func pendingConnectionResetRetainsOriginalOperationAndReAdoption() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SessionStore(database: database)
    let operation = ServerSSHPendingConnection(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), operationID: UUID().uuidString)
    let encoded = try JSONEncoder().encode(operation)
    let payload =
      "{\"sshTerminalContext\":{\"pendingServerConnection\":\(String(decoding: encoded, as: UTF8.self))}}"
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO session_pane_tabs VALUES ('pending', 'tab', 0, 'sshTerminal', ?, '0')",
        arguments: [payload])
    }
    try store.resetSessionRestore()
    let intents = try store.pendingResetTerminalIntents()
    #expect(intents.count == 1)
    guard case .pendingSSH(let pending) = try #require(intents.first).target else {
      Issue.record("Pending connection lost its operation identity")
      return
    }
    #expect(pending.operationID == operation.operationID)
    #expect(pending.serverID == operation.owner.serverID)
    #expect(try store.pendingResetTerminalIDs().isEmpty)
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO session_pane_tabs VALUES ('renamed', 'tab', 0, 'sshTerminal', ?, '0')",
        arguments: [payload])
    }
    #expect(try store.pendingResetTerminalIntents().isEmpty)
    let connectionID = UUID().uuidString
    let resource = ServerSSHConnectionResource(
      owner: operation.owner, connectionID: connectionID, generation: UUID().uuidString,
      terminalID: "ssh-\(connectionID)", profileID: UUID().uuidString, profileRevision: 1,
      operationID: operation.operationID)
    let resourceJSON = String(decoding: try JSONEncoder().encode(resource), as: UTF8.self)
    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE session_pane_tabs SET payload = ? WHERE id = 'renamed'",
        arguments: ["{\"sshTerminalContext\":{\"serverResource\":\(resourceJSON)}}"])
    }
    #expect(try store.pendingResetTerminalIntents().isEmpty)
  }

  @Test
  func managedCleanupRetainsExactResourceAndReadoptionIgnoresPaneRename() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SessionStore(database: database)
    let connectionID = UUID().uuidString
    let resource = ServerSSHConnectionResource(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: connectionID,
      generation: UUID().uuidString, terminalID: "ssh-\(connectionID)",
      profileID: UUID().uuidString, profileRevision: 1)
    let encoded = try JSONEncoder().encode(resource)
    let payload =
      "{\"sshTerminalContext\":{\"serverResource\":\(String(decoding: encoded, as: UTF8.self))}}"
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO session_pane_tabs VALUES ('managed', 'tab', 0, 'sshTerminal', ?, '0')",
        arguments: [payload])
    }
    try store.resetSessionRestore()
    try store.resetSessionRestore()
    let intents = try SessionStore(database: database).pendingResetTerminalIntents()
    #expect(intents.count == 1)
    let intent = try #require(intents.first)
    guard case .managedSSH(let managed) = intent.target else {
      Issue.record("Managed cleanup became a local terminal ID")
      return
    }
    #expect(managed.connectionID == resource.connectionID)
    #expect(managed.generation == resource.generation)
    #expect(managed.serverID == resource.owner.serverID)
    #expect(managed.epoch == resource.owner.epoch)
    #expect(try store.pendingResetTerminalIDs().isEmpty)
    // The same pane ID cannot adopt another generation's cleanup intent.
    let changedPayload = payload.replacingOccurrences(
      of: resource.generation, with: UUID().uuidString)
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO session_pane_tabs VALUES ('managed', 'tab', 0, 'sshTerminal', ?, '0')",
        arguments: [changedPayload])
    }
    #expect(try store.pendingResetTerminalIntents() == intents)
    // A different pane can adopt the exact same server resource.
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO session_pane_tabs VALUES ('renamed', 'tab', 0, 'sshTerminal', ?, '0')",
        arguments: [payload])
    }
    #expect(try store.pendingResetTerminalIntents().isEmpty)
    try store.acknowledgeResetTerminalCleanup([])
    #expect(
      try database.queue.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM session_reset_terminals")
      } == 0)
  }

  @Test
  func unknownManagedCleanupRemainsPendingAndNeverBecomesLocalID() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SessionStore(database: database)
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO session_reset_terminals VALUES (?)", arguments: ["\nibudo-reset-v9:{}"])
    }
    #expect(try store.pendingResetTerminalIDs().isEmpty)
    #expect(throws: (any Error).self) { try store.pendingResetTerminalIntents() }
    #expect(throws: (any Error).self) { try store.acknowledgeResetTerminalCleanup([]) }
    #expect(
      try database.queue.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM session_reset_terminals")
      } == 1)
  }

  @Test
  func cleanupIntentIsDurableAndAdoptedPanesArePreserved() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SessionStore(database: database)
    try database.queue.write { db in
      // Foreign keys require the normal session hierarchy.
      try db.execute(
        sql:
          "INSERT INTO session_windows (id, selected_workspace_id, payload, updated_at) VALUES ('window', 'base', '{}', '0')"
      )
      try db.execute(sql: "INSERT INTO session_workspaces VALUES ('base', 'window', 0, '{}', '0')")
      try db.execute(
        sql:
          "INSERT INTO session_workspace_tabs (id, window_id, workspace_id, position, payload, updated_at) VALUES ('tab', 'window', 'base', 0, '{}', '0')"
      )
      for (id, kind) in [
        ("local-one", "terminal"), ("local-two", "terminal"), ("remote", "sshTerminal"),
      ] {
        try db.execute(
          sql: "INSERT INTO session_pane_tabs VALUES (?, 'tab', 0, ?, '{}', '0')",
          arguments: [id, kind])
      }
    }
    let rows = try store.currentSessionRows()
    try store.resetSessionRestore()
    #expect(try store.currentSessionRows().paneTabs.isEmpty)
    #expect(
      try SessionStore(database: database).pendingResetTerminalIDs() == ["local-one", "local-two"])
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
    #expect(
      try database.queue.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM session_reset_terminals")
      } == 0)
  }

  @Test
  func failedResetRollsBackCleanupIntent() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SessionStore(database: database)
    try database.queue.write { db in
      try db.execute(
        sql:
          "CREATE TRIGGER reject_reset BEFORE DELETE ON session_windows BEGIN SELECT RAISE(ABORT, 'test'); END"
      )
      try db.execute(
        sql:
          "INSERT INTO session_windows (id, selected_workspace_id, payload, updated_at) VALUES ('window', 'base', '{}', '0')"
      )
    }
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO session_pane_tabs VALUES ('local-one', 'tab', 0, 'terminal', '{}', '0')")
    }
    let connectionID = UUID().uuidString
    let managed = ServerSSHConnectionResource(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: connectionID,
      generation: UUID().uuidString, terminalID: "ssh-\(connectionID)",
      profileID: UUID().uuidString, profileRevision: 1)
    let resourceData = try JSONEncoder().encode(managed)
    let payload =
      "{\"sshTerminalContext\":{\"serverResource\":\(String(decoding: resourceData, as: UTF8.self))}}"
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO session_pane_tabs VALUES ('managed', 'tab', 0, 'sshTerminal', ?, '0')",
        arguments: [payload])
    }
    #expect(throws: (any Error).self) { try store.resetSessionRestore() }
    #expect(try store.currentSessionRows().windows.count == 1)
    #expect(
      try database.queue.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM session_reset_terminals")
      } == 0)
  }
}
