import Foundation
import IbudoCore

public enum KeybindingFilter: CaseIterable, Sendable {
  case all
  case withKeybinding
  case changed

  public var title: String {
    switch self {
    case .all: "All"
    case .withKeybinding: "With a keybinding"
    case .changed: "Changed by you"
    }
  }
}

public struct KeybindingSection: Identifiable, Equatable, Sendable {
  public let topic: KeybindingTopic
  public let rows: [KeybindingRow]
  public var id: KeybindingTopic { topic }
}

extension KeybindingEdits {
  /// The row that adds a send key. The page draws it under the ones there are.
  public static let addSendKeyRowID = "input.send_key|add"

  /// What the page shows. The rows in `kept` stay, whatever else is asked for.
  public func sections(
    filter: KeybindingFilter, search: String, keeping kept: [KeybindingRow.ID] = []
  ) -> [KeybindingSection] {
    let query = KeybindingQuery(search)
    let changed = filter == .changed ? changedRows : []
    let shown = list.rows.filter { row in
      if kept.contains(row.id) { return true }
      let passes =
        switch filter {
        case .all: true
        case .withKeybinding: row.entry != nil
        case .changed: changed.contains(row.id)
        }
      return passes && query.matches(row, leader: leader)
    }
    var byTopic = Dictionary(grouping: shown, by: \.topic)
    // A key to send is added from its section, so the section shows with no rows too.
    if kept.contains(Self.addSendKeyRowID)
      || filter != .changed && query.matches(KeybindingTopic.sendKeys.rawValue)
    {
      byTopic[.sendKeys] = byTopic[.sendKeys] ?? []
    }
    return KeybindingTopic.allCases.compactMap { topic in
      byTopic[topic].map { KeybindingSection(topic: topic, rows: $0) }
    }
  }
}

/// A search for words, or for keys written as words or symbols, such as "cmd shift d" and "⇧⌘D".
private struct KeybindingQuery {
  private let words: String
  /// Nil unless the search names a modifier or a key like Tab, as every letter is some row's key.
  private let strokes: [Stroke]?

  private struct Stroke {
    var modifiers: [String] = []
    var key = ""
  }

  init(_ search: String) {
    words = search.trimmingCharacters(in: .whitespaces)
    var strokes = [Stroke()]
    var namesKey = false
    for name in Self.names(in: words.lowercased()) {
      if !strokes[strokes.count - 1].key.isEmpty { strokes.append(Stroke()) }
      if let modifier = Self.modifiers[name] ?? ShortcutModifierName.canonicalModifier(for: name) {
        namesKey = true
        strokes[strokes.count - 1].modifiers.append(modifier)
      } else {
        let key = ShortcutKeyName.canonicalKey(for: name)
        namesKey = namesKey || Self.namedKeys.contains(key)
        strokes[strokes.count - 1].key = key
      }
    }
    self.strokes = namesKey ? strokes : nil
  }

  func matches(_ text: String) -> Bool {
    words.isEmpty || text.localizedCaseInsensitiveContains(words)
  }

  func matches(_ row: KeybindingRow, leader: ConfiguredLeaderShortcut) -> Bool {
    let text = [row.title, row.topic.rawValue, row.context?.placeName ?? ""] + row.keywords
    if matches(text.joined(separator: " ")) { return true }
    let shown = [row.display(leader: leader), row.sentKey.map { ShortcutDisplay(sending: $0) }]
    return shown.contains { $0.map { matches($0.strokes) } == true }
  }

  /// Whether the presses follow each other in `shown`, each with at least the modifiers asked for.
  private func matches(_ shown: [[String]]) -> Bool {
    guard let strokes, strokes.count <= shown.count else { return false }
    return (0...(shown.count - strokes.count)).contains { start in
      zip(strokes, shown[start...]).allSatisfy { wanted, press in
        let keys = ShortcutDisplayLabel.keys(modifiers: wanted.modifiers, key: wanted.key)
        return Set(keys.dropLast()).isSubset(of: press)
          && press.last!.lowercased().hasPrefix(keys.last!.lowercased())
      }
    }
  }

  /// Keys that are not a letter, by their names and as the page shows them.
  private static let namedKeys = ShortcutKeyName.controlKeys.union(
    ShortcutKeyName.controlKeys.flatMap { ShortcutDisplayLabel.keys(modifiers: [], key: $0) }
      .map { $0.lowercased() })

  private static let modifiers = [
    "⌘": ShortcutModifierName.command, "⌃": ShortcutModifierName.control,
    "⌥": ShortcutModifierName.option, "⇧": ShortcutModifierName.shift,
  ]

  /// Splits at spaces, around symbols, and at a "-" or "+" that joins two names.
  private static func names(in search: String) -> [String] {
    var names = [""]
    for character in search {
      if character.isWhitespace {
        names.append("")
      } else if modifiers[String(character)] != nil {
        names += [String(character), ""]
      } else if "-+".contains(character), names.last?.isEmpty == false {
        names.append("")
      } else {
        names[names.count - 1].append(character)
      }
    }
    return names.filter { !$0.isEmpty }
  }
}
