import Foundation
import IbudoCommands
import IbudoCore
import Testing

@Suite("UsageReport")
struct UsageReportSwiftPMTests {
  private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
  }

  // 2027-01-15
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func row(
    _ day: String, _ action: String, _ source: String, _ count: Int,
    _ outcome: ActionUsageOutcome = .succeeded
  ) -> ActionUsageRow {
    ActionUsageRow(
      day: day, actionID: ActionID(action), source: source, outcome: outcome, count: count)
  }

  private func report(_ rows: [ActionUsageRow]) -> String {
    UsageReport.markdown(
      rows: rows,
      titles: ["pane.close": "Close Pane", "git.stage": "Stage", "tab.next": "Next Tab"],
      bindings: ["pane.close": "⌘W", "tab.next": "⌘]"],
      now: now, calendar: calendar, minimumRuns: 5)
  }

  private func section(_ name: String, in report: String) -> String {
    let parts = report.components(separatedBy: "## ")
    return parts.first { $0.hasPrefix(name) } ?? ""
  }

  @Test
  func listsFrequentUnboundActionsAndIgnoresScriptedAndShortcutSources() {
    let text = report([
      row("2027-01-10", "git.stage", "command_palette", 4),
      row("2027-01-01", "git.stage", "git_panel", 3),
      row("2027-01-10", "git.stage", "local_control", 100),
      row("2027-01-10", "other.action", "menu", 2),
      row("2027-01-10", "pane.close", "command_palette", 9),
    ])
    let section = section("Run 5+ times without a shortcut", in: text)
    #expect(section.contains("| Stage | 7 | command_palette 4, git_panel 3"))
    #expect(!section.contains("local_control 100"))
    #expect(!section.contains("other.action"))
    #expect(!section.contains("Close Pane"))
  }

  @Test
  func listsBoundShortcutsWithNoKeyPressInThirtyDays() {
    let text = report([
      row("2027-01-14", "pane.close", "shortcut", 3),
      row("2027-01-14", "tab.next", "command_palette", 2),
      row("2026-11-01", "tab.next", "shortcut", 40),
    ])
    let section = section("Bound shortcuts not pressed", in: text)
    #expect(section.contains("| ⌘] | Next Tab | 2 |"))
    #expect(!section.contains("Close Pane"))
  }

  @Test
  func listsUnavailablePressesSeparatelyFromSuccesses() {
    let text = report([
      row("2027-01-14", "git.stage", "shortcut", 6, .unavailable),
      row("2027-01-14", "git.stage", "shortcut", 1),
    ])
    #expect(section("Pressed while unavailable", in: text).contains("| Stage | shortcut | 6 |"))
    #expect(section("Top actions, all time", in: text).contains("| Stage | shortcut | 1 |"))
  }

  @Test
  func emptyDataStillProducesEveryTableSection() {
    let text = report([])
    #expect(text.contains("## Top actions, last 30 days\n\nNone."))
    #expect(text.contains("## Pressed while unavailable"))
  }
}
