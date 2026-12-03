import Foundation
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("ActionUsage")
struct ActionUsageSwiftPMTests {
  private func openStore() throws -> ActionUsageStore {
    let hostURL = StorageTestFixture.temporaryDirectoryURL().appendingPathComponent("server.sqlite")
    return ActionUsageStore(database: try ClientDatabase.open(beside: hostURL))
  }

  private func calendar(_ identifier: String) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: identifier)!
    return calendar
  }

  @Test
  func clientDatabaseMigratesUsageTableAndKeepsExistingTables() throws {
    let hostURL = StorageTestFixture.temporaryDirectoryURL().appendingPathComponent("server.sqlite")
    let database = try ClientDatabase.open(beside: hostURL)
    #expect(try database.tableExists("action_usage_daily"))
    #expect(try database.tableExists("command_usage"))
  }

  @Test
  func recorderBatchesCountsAndAddsAcrossFlushes() throws {
    let store = try openStore()
    let recorder = ActionUsageRecorder(
      store: store, calendar: calendar("UTC"), now: { Date(timeIntervalSince1970: 1_800_000_000) })

    recorder.record("pane.close", source: "shortcut", outcome: .succeeded)
    recorder.record("pane.close", source: "shortcut", outcome: .succeeded)
    recorder.record("pane.close", source: "menu", outcome: .unavailable)
    #expect(try store.allRows().isEmpty)

    recorder.flush()
    recorder.record("pane.close", source: "shortcut", outcome: .succeeded)
    recorder.flush()
    recorder.flush()

    let rows = try store.allRows().sorted { $0.source < $1.source }
    #expect(
      rows == [
        ActionUsageRow(
          day: "2027-01-15", actionID: "pane.close", source: "menu", outcome: .unavailable, count: 1
        ),
        ActionUsageRow(
          day: "2027-01-15", actionID: "pane.close", source: "shortcut", outcome: .succeeded,
          count: 3),
      ])
  }

  @Test
  func dayIsTheLocalCalendarDay() {
    // 2027-01-15 23:30 UTC is already the 16th in Tokyo and still the 15th in Los Angeles.
    let instant = Date(timeIntervalSince1970: 1_800_000_000 + 23 * 3600 + 1800 - 12 * 3600)
    #expect(ActionUsageRow.day(of: instant, in: calendar("UTC")) == "2027-01-15")
    #expect(ActionUsageRow.day(of: instant, in: calendar("Asia/Tokyo")) == "2027-01-16")
    #expect(ActionUsageRow.day(of: instant, in: calendar("America/Los_Angeles")) == "2027-01-15")
  }
}
