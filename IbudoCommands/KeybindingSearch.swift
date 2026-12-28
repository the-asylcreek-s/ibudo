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
  public let actions: [KeybindingAction]
  public var id: KeybindingTopic { topic }
}

/// What one or more keybindings run, with all of them. Never without a row.
public struct KeybindingAction: Identifiable, Equatable, Sendable {
  public fileprivate(set) var rows: [KeybindingRow]
  public var id: KeybindingRow.ID { rows[0].id }

  /// Where another keybinding can work.
  public var places: [KeymapContext] { KeymapContext.places(for: rows[0].actionID) }

  /// The keys it already has in one of them.
  public func keysText(in place: KeymapContext, leader: ConfiguredLeaderShortcut?) -> String? {
    let keys = rows.filter { $0.context?.placeName == place.placeName }
      .compactMap { $0.display(leader: leader)?.keysText }
    return keys.isEmpty ? nil : keys.joined(separator: ", ")
  }

  /// Whether another keybinding can go beside the ones there are.
  public var takesAnother: Bool {
    rows[0].entry != nil && rows[0].topic != .sendKeys
      && !rows.contains {
        switch $0.problem {
        case .unknownAction, .wrongDetails, .ineligibleAction: true
        default: false
        }
      }
  }

  /// The rows by what they run, in their order. A key to send is changed on its row, so those stay apart.
  fileprivate static func grouping(_ rows: [KeybindingRow]) -> [KeybindingAction] {
    var actions: [KeybindingAction] = []
    for row in rows {
      let index = actions.lastIndex {
        $0.rows[0].actionID == row.actionID && $0.rows[0].value.payload == row.value.payload
      }
      if let index, row.topic != .sendKeys {
        actions[index].rows.append(row)
      } else {
        actions.append(KeybindingAction(rows: [row]))
      }
    }
    return actions
  }
}

extension KeybindingEdits {
  /// The row that adds a send key. The page draws it under the ones there are.
  public static let addSendKeyRowID = "input.send_key|add"

  /// The action that has the row.
  public func actionID(with rowID: KeybindingRow.ID) -> KeybindingAction.ID? {
    KeybindingAction.grouping(list.rows).first { $0.rows.contains { $0.id == rowID } }?.id
  }

  /// What the page shows. An action shows with all its keybindings when one of them is asked for,
  /// or is in `kept`.
  public func sections(
    filter: KeybindingFilter, search: String, keeping kept: [KeybindingRow.ID] = []
  ) -> [KeybindingSection] {
    let query = KeybindingQuery(search)
    let changed = filter == .changed ? changedRows : []
    func shows(_ row: KeybindingRow) -> Bool {
      if kept.contains(row.id) { return true }
      let passes =
        switch filter {
        case .all: true
        case .withKeybinding: row.entry != nil
        case .changed: changed.contains(row.id)
        }
      return passes && query.matches(row, leader: leader)
    }
    var byTopic = Dictionary(
      grouping: KeybindingAction.grouping(list.rows).filter { $0.rows.contains(where: shows) },
      by: { $0.rows[0].topic })
    // A key to send is added from its section, so the section shows with no rows too.
    if kept.contains(Self.addSendKeyRowID)
      || filter != .changed && query.matches(KeybindingTopic.sendKeys.rawValue)
    {
      byTopic[.sendKeys] = byTopic[.sendKeys] ?? []
    }
    return KeybindingTopic.allCases.compactMap { topic in
      byTopic[topic].map { KeybindingSection(topic: topic, actions: $0) }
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
