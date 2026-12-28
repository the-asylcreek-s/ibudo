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
  /// What the page shows. The row with the ID `kept` stays, whatever else is asked for.
  public func sections(
    filter: KeybindingFilter, search: String, keeping kept: KeybindingRow.ID? = nil
  ) -> [KeybindingSection] {
    let query = KeybindingQuery(search)
    let changed = filter == .changed ? changedRows : []
    let shown = list.rows.filter { row in
      if row.id == kept { return true }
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
    if filter != .changed && query.matches(KeybindingTopic.sendKeys.rawValue) {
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
  private let keys: String?

  init(_ search: String) {
    words = search.trimmingCharacters(in: .whitespaces)
    var strokes: [(modifiers: [String], key: String)] = [([], "")]
    var namesKey = false
    for name in Self.names(in: words.lowercased()) {
      if !strokes[strokes.count - 1].key.isEmpty { strokes.append(([], "")) }
      if let modifier = Self.modifiers[name] ?? ShortcutModifierName.canonicalModifier(for: name) {
        namesKey = true
        strokes[strokes.count - 1].modifiers.append(modifier)
      } else {
        let key = ShortcutKeyName.canonicalKey(for: name)
        namesKey = namesKey || ShortcutKeyName.controlKeys.contains(key)
        strokes[strokes.count - 1].key = key
      }
    }
    keys =
      namesKey
      ? strokes.flatMap { stroke in
        ShortcutDisplayLabel.keys(modifiers: stroke.modifiers, key: stroke.key)
      }.joined().lowercased() : nil
  }

  func matches(_ text: String) -> Bool {
    words.isEmpty || text.localizedCaseInsensitiveContains(words)
  }

  func matches(_ row: KeybindingRow, leader: ConfiguredLeaderShortcut) -> Bool {
    let text = [row.title, row.topic.rawValue, row.context?.placeName ?? ""] + row.keywords
    if matches(text.joined(separator: " ")) { return true }
    guard let keys, let display = row.display(leader: leader) else { return false }
    return display.strokes.joined().joined().lowercased().contains(keys)
  }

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
