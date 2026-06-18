import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("CommandUsageStore")
struct CommandUsageStoreSwiftPMTests {
  @Test
  func recordUseInsertsNewActionUsage() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = CommandUsageStore(database: database)
    let usedAt = Date(timeIntervalSince1970: 1_800_000_000)

    try store.recordUse(actionID: "diagnostics.copy_action_context", at: usedAt)

    let entry = try #require(try store.usageEntry(actionID: "diagnostics.copy_action_context"))
    #expect(entry.actionID == "diagnostics.copy_action_context")
    #expect(entry.useCount == 1)
    #expect(entry.lastUsedAt == usedAt)
  }

  @Test
  func recordUsePersistsISO8601TimestampText() throws {
    let database = try StorageTestFixture.migratedDatabase()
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

    #expect(rawTimestamp == "2027-01-15T08:00:00.000Z")
  }

  @Test
  func recordUseIncrementsExistingActionUsage() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = CommandUsageStore(database: database)

    try store.recordUse(
      actionID: "diagnostics.copy_action_context", at: Date(timeIntervalSince1970: 10))
    try store.recordUse(
      actionID: "diagnostics.copy_action_context", at: Date(timeIntervalSince1970: 20))

    let entry = try #require(try store.usageEntry(actionID: "diagnostics.copy_action_context"))
    #expect(entry.useCount == 2)
    #expect(entry.lastUsedAt == Date(timeIntervalSince1970: 20))
  }

  @Test
  func usageHistoryIsDeterministic() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = CommandUsageStore(database: database)

    try store.recordUse(actionID: "settings.open", at: Date(timeIntervalSince1970: 10))
    try store.recordUse(
      actionID: "diagnostics.copy_action_context", at: Date(timeIntervalSince1970: 20))
    try store.recordUse(actionID: "settings.open", at: Date(timeIntervalSince1970: 30))

    #expect(
      try store.usageHistory(limit: 10).map(\.actionID.rawValue) == [
        "settings.open", "diagnostics.copy_action_context",
      ]
    )
  }

  @Test
  func frecencyScoresCombineUseCountAndRecency() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = CommandUsageStore(database: database)
    let now = Date(timeIntervalSince1970: 1_000)

    try store.recordUse(actionID: "settings.open", at: Date(timeIntervalSince1970: 100))
    try store.recordUse(actionID: "settings.open", at: Date(timeIntervalSince1970: 200))
    try store.recordUse(
      actionID: "diagnostics.copy_action_context", at: Date(timeIntervalSince1970: 990))

    let scores = try store.frecencyScores(now: now)

    #expect(scores["diagnostics.copy_action_context", default: 0] > 0)
    #expect(scores["settings.open", default: 0] > 0)
    #expect(scores["settings.open", default: 0] <= 200)
  }
}
