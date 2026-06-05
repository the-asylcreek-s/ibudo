import GRDB
import IbudoCore
import XCTest

@testable import IbudoStorage

final class CommandUsageStoreTests: XCTestCase {
  func testRecordUseInsertsNewActionUsage() throws {
    let database = try Self.migratedDatabase()
    let store = CommandUsageStore(database: database)
    let usedAt = Date(timeIntervalSince1970: 1_800_000_000)

    try store.recordUse(actionID: "diagnostics.copy_action_context", at: usedAt)

    let entry = try XCTUnwrap(store.usageEntry(actionID: "diagnostics.copy_action_context"))
    XCTAssertEqual(entry.actionID, "diagnostics.copy_action_context")
    XCTAssertEqual(entry.useCount, 1)
    XCTAssertEqual(entry.lastUsedAt, usedAt)
  }

  func testRecordUsePersistsISO8601TimestampText() throws {
    let database = try Self.migratedDatabase()
    let store = CommandUsageStore(database: database)

    try store.recordUse(
      actionID: "diagnostics.copy_action_context",
      at: Date(timeIntervalSince1970: 1_800_000_000)
    )

    let rawTimestamp = try database.queue.read { db in
      try String.fetchOne(
        db,
        sql: "SELECT last_used_at FROM command_usage WHERE action_id = ?",
        arguments: ["diagnostics.copy_action_context"]
      )
    }

    XCTAssertEqual(rawTimestamp, "2027-01-15T08:00:00.000Z")
  }

  func testRecordUseIncrementsExistingActionUsage() throws {
    let database = try Self.migratedDatabase()
    let store = CommandUsageStore(database: database)

    try store.recordUse(
      actionID: "diagnostics.copy_action_context", at: Date(timeIntervalSince1970: 10))
    try store.recordUse(
      actionID: "diagnostics.copy_action_context", at: Date(timeIntervalSince1970: 20))

    let entry = try XCTUnwrap(store.usageEntry(actionID: "diagnostics.copy_action_context"))
    XCTAssertEqual(entry.useCount, 2)
    XCTAssertEqual(entry.lastUsedAt, Date(timeIntervalSince1970: 20))
  }

  func testUsageHistoryIsDeterministic() throws {
    let database = try Self.migratedDatabase()
    let store = CommandUsageStore(database: database)

    try store.recordUse(actionID: "settings.open", at: Date(timeIntervalSince1970: 10))
    try store.recordUse(
      actionID: "diagnostics.copy_action_context", at: Date(timeIntervalSince1970: 20))
    try store.recordUse(actionID: "settings.open", at: Date(timeIntervalSince1970: 30))

    XCTAssertEqual(
      try store.usageHistory(limit: 10).map(\.actionID.rawValue),
      ["settings.open", "diagnostics.copy_action_context"]
    )
  }

  func testFrecencyScoresCombineUseCountAndRecency() throws {
    let database = try Self.migratedDatabase()
    let store = CommandUsageStore(database: database)
    let now = Date(timeIntervalSince1970: 1_000)

    try store.recordUse(actionID: "settings.open", at: Date(timeIntervalSince1970: 100))
    try store.recordUse(actionID: "settings.open", at: Date(timeIntervalSince1970: 200))
    try store.recordUse(
      actionID: "diagnostics.copy_action_context", at: Date(timeIntervalSince1970: 990))

    let scores = try store.frecencyScores(now: now)

    XCTAssertGreaterThan(scores["diagnostics.copy_action_context", default: 0], 0)
    XCTAssertGreaterThan(scores["settings.open", default: 0], 0)
    XCTAssertLessThanOrEqual(scores["settings.open", default: 0], 200)
  }

  private static func migratedDatabase() throws -> AppDatabase {
    try StorageTestFixture.migratedDatabase()
  }
}
