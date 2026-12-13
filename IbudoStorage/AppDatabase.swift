import Darwin
import Foundation
import GRDB
import os

public final class AppDatabase: @unchecked Sendable {
  let queue: any DatabaseWriter
  let fileSearchMembership = OSAllocatedUnfairLock<FileSearchMembership?>(initialState: nil)
  let fileSearchCleanupRequests = AsyncStream<FileSearchSnapshotCleanup.Scope>.makeStream()
  /// Set once the root identity columns are seen. Migrations only add them, so it never reverts.
  let hasFileSearchRootIdentityColumns = OSAllocatedUnfairLock(initialState: false)

  private init(queue: any DatabaseWriter) {
    self.queue = queue
  }

  /// `usesWAL` opens a GRDB `DatabasePool` for client-owned databases (`client.sqlite`).
  /// `server.sqlite` is opened by the owner service (which manages WAL itself), so diagnostic
  /// reads from the app stay on `DatabaseQueue`.
  public static func open(at databaseURL: URL, usesWAL: Bool = false) throws -> AppDatabase {
    try prepareDatabaseFiles(at: databaseURL)
    var configuration = Configuration()
    // The native client and owner service share this database. Match the owner's
    // bounded wait so a short service write does not discard a session save.
    configuration.busyMode = .timeout(5)
    guard usesWAL else {
      return try AppDatabase(
        queue: DatabaseQueue(path: databaseURL.path, configuration: configuration))
    }
    // A pool puts the database in WAL mode and sets `synchronous = NORMAL` on its writer: reads
    // run while a file search index write holds the writer, and a commit no longer waits for an
    // fsync. A power loss can drop the last commits but never corrupts the file.
    let pool = try DatabasePool(path: databaseURL.path, configuration: configuration)
    // SQLite creates the sidecars with the database file's mode; make sure of it.
    prepareDatabaseFiles(permissionsFor: databaseURL.path)
    return AppDatabase(queue: pool)
  }

  private static func prepareDatabaseFiles(at url: URL) throws {
    let path = url.path
    // Set the mode before SQLite can create sidecars. Exclusive creation avoids
    // opening or truncating an existing database.
    let descriptor = Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    if descriptor >= 0 {
      Darwin.close(descriptor)
    } else if errno != EEXIST {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    prepareDatabaseFiles(permissionsFor: path)
  }

  private static func prepareDatabaseFiles(permissionsFor path: String) {
    // Tightening files left by older builds is best-effort: a chmod failure must
    // not stop an otherwise readable database from opening.
    for suffix in ["", "-wal", "-shm", "-journal"] {
      _ = chmod(path + suffix, 0o600)
    }
  }

  public func tableExists(_ tableName: String) throws -> Bool {
    try queue.read { db in
      try db.tableExists(tableName)
    }
  }

  public func updateFileSearchMembership(from rows: SessionRowSnapshot?) {
    let membership = rows.map(FileSearchMembership.init)
    fileSearchMembership.withLock { previous in
      defer { previous = membership }
      guard let previous, let membership, previous != membership else { return }
      for scope in previous.removals(from: membership) {
        fileSearchCleanupRequests.continuation.yield(scope)
      }
    }
  }

  public func close() throws {
    try queue.close()
  }
}

extension DatabaseWriter {
  /// `DatabaseQueue.inTransaction`, for any writer.
  func inTransaction(
    _ kind: Database.TransactionKind? = nil,
    _ updates: (Database) throws -> Database.TransactionCompletion
  ) throws {
    try writeWithoutTransaction { db in
      try db.inTransaction(kind) { try updates(db) }
    }
  }
}
