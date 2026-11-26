import Foundation
import GRDB
import Testing

@testable import IbudoStorage

@Suite
struct AppDatabasePermissionsSwiftPMTests {
  @Test(arguments: [false, true])
  func opensDatabaseAndWALFilesOwnerOnly(existing: Bool) throws {
    let root = StorageTestFixture.temporaryDirectoryURL()
    let files = FileManager.default
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: root) }
    let url = root.appendingPathComponent("server.sqlite")
    let paths = ["", "-wal", "-shm"].map { url.path + $0 }

    // Keep a connection alive so the legacy WAL and shared-memory files survive the reopen.
    let legacy = existing ? try DatabaseQueue(path: url.path) : nil
    defer { try? legacy?.close() }
    try legacy?.writeWithoutTransaction { db in
      _ = try String.fetchOne(db, sql: "PRAGMA journal_mode = WAL")
      try db.execute(sql: "CREATE TABLE legacy (id INTEGER)")
    }
    if existing {
      for path in paths {
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
      }
    }

    let database = try AppDatabase.open(at: url)
    defer { try? database.close() }
    try database.queue.writeWithoutTransaction { db in
      #expect(try String.fetchOne(db, sql: "PRAGMA journal_mode = WAL") == "wal")
      try db.execute(sql: "CREATE TABLE current (id INTEGER)")
    }

    for path in paths {
      #expect(try files.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
    }
  }

  @Test
  func createsRollbackJournalOwnerOnly() throws {
    let url = StorageTestFixture.temporaryDatabaseURL()
    defer { try? FileManager.default.removeItem(at: url) }
    let database = try AppDatabase.open(at: url)
    defer { try? database.close() }
    try database.queue.write { db in
      try db.execute(sql: "CREATE TABLE example (id INTEGER)")
      let attributes = try FileManager.default.attributesOfItem(atPath: url.path + "-journal")
      #expect(attributes[.posixPermissions] as? Int == 0o600)
    }
  }
}
