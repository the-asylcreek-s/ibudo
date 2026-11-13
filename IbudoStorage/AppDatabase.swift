import Foundation
import GRDB

public final class AppDatabase: @unchecked Sendable {
  let queue: DatabaseQueue

  private init(queue: DatabaseQueue) {
    self.queue = queue
  }

  public static func open(at databaseURL: URL) throws -> AppDatabase {
    var configuration = Configuration()
    // The native client and owner service share this database. Match the owner's
    // bounded wait so a short service write does not discard a session save.
    configuration.busyMode = .timeout(5)
    return try AppDatabase(
      queue: DatabaseQueue(path: databaseURL.path, configuration: configuration))
  }

  public func tableExists(_ tableName: String) throws -> Bool {
    try queue.read { db in
      try db.tableExists(tableName)
    }
  }

  public func close() throws {
    try queue.close()
  }
}
