import Foundation
import GRDB

public final class AppDatabase: @unchecked Sendable {
  let queue: DatabaseQueue

  private init(queue: DatabaseQueue) {
    self.queue = queue
  }

  public static func open(at databaseURL: URL) throws -> AppDatabase {
    try AppDatabase(queue: DatabaseQueue(path: databaseURL.path))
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
