import Foundation
import GRDB
import Testing

@testable import IbudoStorage

@Suite("AppDatabase busy timeout")
struct AppDatabaseBusyTimeoutSwiftPMTests {
  @Test
  func nativeWriteWaitsForShortOwnerTransaction() throws {
    let url = StorageTestFixture.temporaryDatabaseURL()
    let database = try AppDatabase.open(at: url)
    let owner = try AppDatabase.open(at: url)
    defer {
      try? owner.close()
      try? database.close()
    }
    try database.queue.write { db in
      try db.execute(sql: "CREATE TABLE close_intents (id INTEGER PRIMARY KEY)")
    }
    let locked = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let finished = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      defer { finished.signal() }
      do {
        try owner.queue.write { db in
          try db.execute(sql: "INSERT INTO close_intents VALUES (1)")
          locked.signal()
          _ = release.wait(timeout: .now() + 2)
        }
      } catch { Issue.record(error) }
    }
    defer {
      release.signal()
      finished.wait()
    }
    #expect(locked.wait(timeout: .now() + 2) == .success)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { release.signal() }
    try database.queue.write { db in
      try db.execute(sql: "INSERT INTO close_intents VALUES (2)")
    }
    let count = try database.queue.read {
      try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM close_intents")
    }
    #expect(count == 2)
  }
}
