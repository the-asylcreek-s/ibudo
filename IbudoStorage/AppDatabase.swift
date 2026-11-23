import Darwin
import Foundation
import GRDB

public final class AppDatabase: @unchecked Sendable {
  let queue: DatabaseQueue
  let fileSearchCleanupRequests = AsyncStream<FileSearchSnapshotCleanup.Scope>.makeStream()

  private init(queue: DatabaseQueue) {
    self.queue = queue
  }

  public static func open(at databaseURL: URL) throws -> AppDatabase {
    try prepareDatabaseFiles(at: databaseURL)
    var configuration = Configuration()
    // The native client and owner service share this database. Match the owner's
    // bounded wait so a short service write does not discard a session save.
    configuration.busyMode = .timeout(5)
    return try AppDatabase(
      queue: DatabaseQueue(path: databaseURL.path, configuration: configuration))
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

  public func requestFileSearchCleanup(workspaceID: String, tabID: String) {
    fileSearchCleanupRequests.continuation.yield(.closedTab(workspace: workspaceID, tab: tabID))
  }

  public func close() throws {
    try queue.close()
  }
}
