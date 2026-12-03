import Foundation
import IbudoCore

/// Markdown usage report built from the daily counters.
public enum UsageReport {
  /// Sources that don't say how the user prefers to work: scripted calls and tests.
  static let scriptedSources: Set<String> = ["local_control", "test"]
  static let windowDays = 30
  static let topLimit = 25

  /// `titles` and `bindings` (action to its current shortcut label) come from the live registry and keymap.
  public static func markdown(
    rows: [ActionUsageRow],
    titles: [ActionID: String],
    bindings: [ActionID: String],
    now: Date = Date(),
    calendar: Calendar = .current,
    minimumRuns: Int = 5
  ) -> String {
    let since = calendar.date(byAdding: .day, value: -(windowDays - 1), to: now) ?? now
    let firstDay = ActionUsageRow.day(of: since, in: calendar)
    let succeeded = rows.filter { $0.outcome == .succeeded }
    let recent = succeeded.filter { $0.day >= firstDay }

    func title(_ id: ActionID) -> String { cell(titles[id] ?? id.rawValue) }

    func topTable(_ rows: [ActionUsageRow]) -> String {
      let counts = total(rows) { Pair($0.actionID, $0.source) }
        .sorted { ($0.value, $1.key.source) > ($1.value, $0.key.source) }
        .prefix(topLimit)
      return table(
        ["Action", "Source", "Runs"],
        counts.map { [title($0.key.actionID), cell($0.key.source), "\($0.value)"] })
    }

    let uiRuns = succeeded.filter {
      $0.source != "shortcut" && !scriptedSources.contains($0.source)
    }
    let noShortcut = total(uiRuns) { $0.actionID }
      .filter { bindings[$0.key] == nil && $0.value >= minimumRuns }
      .sorted { ($0.value, $1.key.rawValue) > ($1.value, $0.key.rawValue) }
    let noShortcutRows = noShortcut.map { id, runs in
      let sources = total(uiRuns.filter { $0.actionID == id }) { $0.source }
        .sorted { ($0.value, $1.key) > ($1.value, $0.key) }
        .map { "\($0.key) \($0.value)" }.joined(separator: ", ")
      return [title(id), "\(runs)", cell(sources)]
    }

    let keyRuns = total(recent.filter { $0.source == "shortcut" }) { $0.actionID }
    let otherRuns = total(recent.filter { $0.source != "shortcut" }) { $0.actionID }
    let unusedBindings = bindings.keys
      .filter { keyRuns[$0] == nil }
      .sorted { (title($0), $0.rawValue) < (title($1), $1.rawValue) }
      .map { [cell(bindings[$0] ?? ""), title($0), "\(otherRuns[$0] ?? 0)"] }

    let unavailable = total(rows.filter { $0.outcome == .unavailable }) {
      Pair($0.actionID, $0.source)
    }
    .sorted { ($0.value, $1.key.source) > ($1.value, $0.key.source) }
    .map { [title($0.key.actionID), cell($0.key.source), "\($0.value)"] }

    return """
      # Usage report

      Generated \(ActionUsageRow.day(of: now, in: calendar)). Counts are successful runs unless noted. The last 30 days start \(firstDay).

      ## Top actions, last 30 days

      \(topTable(recent))

      ## Top actions, all time

      \(topTable(succeeded))

      ## Run \(minimumRuns)+ times without a shortcut

      All time, from the palette, menus and in-app buttons. Scripted calls are left out. Candidates to bind.

      \(table(["Action", "Runs", "Sources"], noShortcutRows))

      ## Bound shortcuts not pressed in 30 days

      A leader or direct binding with no key-press run in the window. "Run other ways" counts palette, menu and button runs in the same window.

      \(table(["Binding", "Action", "Run other ways"], unusedBindings))

      ## Pressed while unavailable

      All time. The action was requested but could not run.

      \(table(["Action", "Source", "Presses"], unavailable))

      """
  }

  private struct Pair: Hashable {
    let actionID: ActionID
    let source: String
    init(_ actionID: ActionID, _ source: String) {
      self.actionID = actionID
      self.source = source
    }
  }

  private static func total<Key: Hashable>(
    _ rows: [ActionUsageRow], by key: (ActionUsageRow) -> Key
  ) -> [Key: Int] {
    rows.reduce(into: [:]) { $0[key($1), default: 0] += $1.count }
  }

  private static func table(_ header: [String], _ rows: [[String]]) -> String {
    guard !rows.isEmpty else { return "None." }
    let lines = [header, header.map { _ in "---" }] + rows
    return lines.map { "| " + $0.joined(separator: " | ") + " |" }.joined(separator: "\n")
  }

  private static func cell(_ text: String) -> String {
    text.replacingOccurrences(of: "|", with: "\\|")
  }
}
