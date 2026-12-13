import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("ClientDatabase WAL")
struct ClientDatabaseWALSwiftPMTests {
  @Test
  func clientDatabaseUsesWALWithOwnerOnlySidecars() throws {
    let hostURL = StorageTestFixture.temporaryDirectoryURL().appendingPathComponent("server.sqlite")
    let clientURL = ClientDatabase.url(beside: hostURL)
    let database = try ClientDatabase.open(beside: hostURL)
    defer { try? database.close() }
    try CommandUsageStore(database: database).recordUse(actionID: ActionID("wal.fixture"))

    let readerPragmas = try database.queue.read { db in
      (try String.fetchOne(db, sql: "PRAGMA journal_mode"), try Int.fetchOne(db, sql: "PRAGMA synchronous"))
    }
    let writerPragmas = try database.queue.write { db in
      (try String.fetchOne(db, sql: "PRAGMA journal_mode"), try Int.fetchOne(db, sql: "PRAGMA synchronous"))
    }

    #expect(readerPragmas.0 == "wal")
    #expect(writerPragmas.0 == "wal")
    #expect(writerPragmas.1 == 1)
    for suffix in ["", "-wal", "-shm"] {
      let attributes = try FileManager.default.attributesOfItem(atPath: clientURL.path + suffix)
      #expect((attributes[.posixPermissions] as? Int) == 0o600, "\(suffix)")
    }
  }

  @Test
  func serverDatabaseStaysInRollbackJournalMode() throws {
    let databaseURL = StorageTestFixture.temporaryDatabaseURL()
    let result = try DatabaseBootstrapper(pathResolver: .testing(databaseURL: databaseURL)).bootstrap()
    defer { try? result.database.close() }

    let mode = try result.database.queue.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") }

    #expect(mode == "delete")
  }

  @Test
  func existingRollbackJournalClientDatabaseConvertsWithItsData() throws {
    let hostURL = StorageTestFixture.temporaryDirectoryURL().appendingPathComponent("server.sqlite")
    let clientURL = ClientDatabase.url(beside: hostURL)
    try FileManager.default.createDirectory(
      at: clientURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let legacy = try AppDatabase.open(at: clientURL)
    _ = try MigrationRunner(migrations: ClientDatabase.migrations).migrate(legacy)
    let action = ActionID("legacy.fixture")
    try CommandUsageStore(database: legacy).recordUse(actionID: action)
    #expect(try legacy.queue.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") } == "delete")
    try legacy.close()

    let database = try ClientDatabase.open(beside: hostURL)
    defer { try? database.close() }

    #expect(try database.queue.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") } == "wal")
    #expect(try CommandUsageStore(database: database).usageEntry(actionID: action)?.useCount == 1)
  }

  @Test
  func readsAndWritesRunWhileAnotherWriteIsOpen() throws {
    let hostURL = StorageTestFixture.temporaryDirectoryURL().appendingPathComponent("server.sqlite")
    let database = try ClientDatabase.open(beside: hostURL)
    defer { try? database.close() }
    let usage = CommandUsageStore(database: database)
    try usage.recordUse(actionID: ActionID("before"))

    let writerHolding = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let writerFinished = DispatchSemaphore(value: 0)
    let writerWaitTimedOut = LockedFlag()
    DispatchQueue.global().async {
      defer { writerFinished.signal() }
      do {
        try database.queue.write { db in
          try db.execute(
            sql: "INSERT INTO command_usage (action_id, use_count, last_used_at) VALUES ('uncommitted', 1, '2026-01-01T00:00:00.000Z')"
          )
          writerHolding.signal()
          if release.wait(timeout: .now() + 5) == .timedOut { writerWaitTimedOut.set() }
        }
      } catch { Issue.record(error) }
    }
    #expect(writerHolding.wait(timeout: .now() + 5) == .success)

    // A queue would hold this read behind the open write until the writer's own timeout.
    let history = try usage.usageHistory(limit: 10)
    release.signal()
    writerFinished.wait()

    #expect(history.map(\.actionID) == [ActionID("before")])
    #expect(!writerWaitTimedOut.isSet)
    #expect(try usage.usageEntry(actionID: ActionID("uncommitted"))?.useCount == 1)
  }

  @Test
  func compactionRunsOffTheCallerAndReclaimsTheFreelist() throws {
    let hostURL = StorageTestFixture.temporaryDirectoryURL().appendingPathComponent("server.sqlite")
    let database = try ClientDatabase.open(beside: hostURL)
    defer { try? database.close() }
    try database.queue.write { db in
      try db.execute(sql: "CREATE TABLE bloat (payload BLOB)")
      for _ in 0..<200 {
        try db.execute(sql: "INSERT INTO bloat VALUES (zeroblob(16384))")
      }
    }
    try database.queue.write { try $0.execute(sql: "DELETE FROM bloat") }
    let freePagesBefore = try database.queue.read { try Int.fetchOne($0, sql: "PRAGMA freelist_count") } ?? 0
    #expect(freePagesBefore > 500)

    let writerHolding = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let writerFinished = DispatchSemaphore(value: 0)
    let writerWaitTimedOut = LockedFlag()
    DispatchQueue.global().async {
      defer { writerFinished.signal() }
      do {
        try database.queue.writeWithoutTransaction { _ in
          writerHolding.signal()
          if release.wait(timeout: .now() + 5) == .timedOut { writerWaitTimedOut.set() }
        }
      } catch { Issue.record(error) }
    }
    #expect(writerHolding.wait(timeout: .now() + 5) == .success)

    // Run in the foreground, the VACUUM would wait for the writer held above, so this call would
    // not return until that writer's own timeout.
    let compaction = DatabaseBootstrapper.compactFileSearchStorageInBackground(database)
    release.signal()
    writerFinished.wait()
    let compacted = DispatchSemaphore(value: 0)
    Task.detached {
      await compaction.value
      compacted.signal()
    }
    #expect(compacted.wait(timeout: .now() + 10) == .success)

    #expect(!writerWaitTimedOut.isSet)
    #expect(try database.queue.read { try Int.fetchOne($0, sql: "PRAGMA freelist_count") } == 0)
  }
}

private final class LockedFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false

  var isSet: Bool { lock.withLock { value } }

  func set() { lock.withLock { value = true } }
}
