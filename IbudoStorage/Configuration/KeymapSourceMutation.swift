import Foundation
import IbudoCore

extension KeymapContext {
  /// `WorkspaceTab` and `Workspace` are both active everywhere, so they are one place to a person.
  fileprivate var place: KeymapContext { self == .workspaceTab ? .workspace : self }
}

extension KeymapBindingEntry {
  func matches(_ other: KeymapBindingEntry) -> Bool {
    context.place == other.context.place && trigger == other.trigger && value == other.value
  }

  /// Whether one of `entries` does the same thing on the same trigger where this one can fire.
  func repeats(anyOf entries: [KeymapBindingEntry]) -> Bool {
    entries.contains { $0.trigger == trigger && $0.value == value && $0.context.overlaps(context) }
  }

  fileprivate func sameSlot(as other: KeymapBindingEntry) -> Bool {
    context == other.context && trigger == other.trigger
  }

  fileprivate init(context: KeymapContext, trigger: KeymapBindingTrigger, value: KeymapBindingValue)
  {
    switch trigger {
    case .shortcut(let shortcut):
      self = .regular(KeymapBinding(context: context, shortcut: shortcut, value: value))
    case .leaderSequence(let sequence):
      self = .leader(LeaderKeymapBinding(context: context, sequence: sequence, value: value))
    }
  }
}

/// Decides which lines of a keymap file an edit changes, then changes only those.
struct KeymapSourceMutation {
  private struct Group {
    let context: KeymapContext
    let bindings: JSONCSourceTree.Node
  }

  private struct Line {
    let group: Int
    let member: Int
    let written: KeymapBindingEntry
    /// A later line on the same context and trigger overrides this one.
    var isShadowed = false
    var entry: KeymapBindingEntry
    var isKept = true
    var isClaimed = false
  }

  private let source: JSONCSourceTree
  private let list: JSONCSourceTree.Node
  private let groups: [Group]
  private var lines: [Line] = []
  private var appended: [KeymapBindingEntry] = []

  /// Also returns the `null` lines it removed so that an added trigger can work.
  static func apply(_ edit: KeymapEdit, to source: String, url: URL) throws
    -> (source: String, clearedNulls: [KeymapBindingEntry])
  {
    var mutation = try KeymapSourceMutation(source: source, url: url)
    let clearedNulls = mutation.plan(edit)
    return (mutation.rendered(newline: source.contains("\r\n") ? "\r\n" : "\n"), clearedNulls)
  }

  private init(source text: String, url: URL) throws {
    var tree = JSONCSourceTree(source: text)
    let root = try tree.parse()
    source = tree
    var list = root
    if tree.bytes[root.range.lowerBound] == UInt8(ascii: "{") {
      let keymaps = root.members.filter { $0.name == "keymap" }
      guard keymaps.count == 1 else { throw KeymapSourceEditError.unsafeChange }
      list = keymaps[0].value
    }
    self.list = list

    let string = { (range: Range<Int>) in String(decoding: tree.bytes[range], as: UTF8.self) }
    var groups: [Group] = []
    for node in list.elements {
      let contexts = node.members.filter { $0.name == "context" }
      let maps = node.members.filter { $0.name == "bindings" }
      guard contexts.count == 1, maps.count == 1 else { throw KeymapSourceEditError.unsafeChange }
      let contextText = string(contexts[0].value.range)
      let name = try JSONSerialization.jsonObject(
        with: Data(contextText.utf8), options: .fragmentsAllowed)
      guard let context = (name as? String).flatMap(KeymapContext.init(rawValue:)) else {
        throw KeymapSourceEditError.invalidSource
      }
      for (index, member) in maps[0].value.members.enumerated() {
        // Loading the line as its own document keeps the loader the only parser of bindings.
        let line = string(member.keyRange.lowerBound..<member.value.range.upperBound)
        let result = IbudoKeymapLoader().loadKeymap(
          source: "[{\"context\":\(contextText),\"bindings\":{\(line)}}]", sourceURL: url,
          layeredOverDefaults: false)
        guard result.state == .loaded else { throw KeymapSourceEditError.invalidSource }
        // A leader group name loads no entry, so it is never edited.
        guard let entry = result.keymap.bindingEntries.first else { continue }
        lines.append(Line(group: groups.count, member: index, written: entry, entry: entry))
      }
      groups.append(Group(context: context, bindings: maps[0].value))
    }
    self.groups = groups
    for index in lines.indices {
      lines[index].isShadowed = lines[(index + 1)...].contains {
        $0.written.sameSlot(as: lines[index].written)
      }
    }
  }

  private mutating func plan(_ edit: KeymapEdit) -> [KeymapBindingEntry] {
    for index in lines.indices where edit.removing.contains(where: lines[index].entry.sameSlot) {
      lines[index].isKept = false
    }
    let isDefault = { (entry: KeymapBindingEntry) in
      IbudoKeymap.defaults.bindingEntries.contains(where: entry.matches)
    }
    var clearedNulls: [KeymapBindingEntry] = []
    for added in edit.adding {
      // A default is dropped by a `null` anywhere it overlaps. Another binding is stopped by one in
      // its own place, and one that works everywhere by one in any place of the main window. A `null`
      // in a single kind of pane stays when the binding is for all panes: it may be hiding a removed
      // default there.
      for index in lines.indices
      where lines[index].entry.value == .disabled && lines[index].entry.trigger == added.trigger {
        let context = lines[index].entry.context
        let blocks =
          isDefault(added)
          ? context.overlaps(added.context)
          : added.context.place == .workspace && context.overlaps(added.context)
            || context.place == added.context.place
        if blocks {
          lines[index].isKept = false
          clearedNulls.append(lines[index].entry)
        }
      }
    }
    // An earlier line on the same trigger would come back to life once the one after it is gone.
    for line in lines where !line.isKept && !line.isShadowed {
      for index in lines.indices where lines[index].written.sameSlot(as: line.written) {
        lines[index].isKept = false
      }
    }

    var pending = claim(edit.adding) { $0.entry.matches($1) }.filter { !isDefault($0) }
    pending = claim(pending) {
      !$0.isKept && $0.entry.context.place == $1.context.place && $0.entry.value == $1.value
    }
    pending = claim(pending) {
      (!$0.isKept || $0.entry.value == .disabled) && $0.entry.context.place == $1.context.place
        && $0.entry.trigger == $1.trigger
    }
    appended = pending
    for claimed in lines where claimed.isClaimed {
      for index in lines.indices
      where !lines[index].isClaimed && lines[index].entry.sameSlot(as: claimed.entry) {
        lines[index].isKept = false
      }
    }
    hideRemovedDefaults(edit)
    return clearedNulls
  }

  /// Gives each entry the first line that matches it, and returns the entries left without one.
  private mutating func claim(
    _ entries: [KeymapBindingEntry], where matches: (Line, KeymapBindingEntry) -> Bool
  ) -> [KeymapBindingEntry] {
    entries.filter { entry in
      guard
        let index = lines.firstIndex(where: {
          !$0.isClaimed && !$0.isShadowed && matches($0, entry)
        })
      else { return true }
      lines[index].entry = KeymapBindingEntry(
        context: lines[index].entry.context, trigger: entry.trigger, value: entry.value)
      lines[index].isKept = true
      lines[index].isClaimed = true
      return false
    }
  }

  /// A removed keybinding must not keep working through a default that does the same thing.
  private mutating func hideRemovedDefaults(_ edit: KeymapEdit) {
    let layer = lines.filter(\.isKept).map(\.entry) + appended
    let inEffect = IbudoKeymap(bindingEntries: layer).layered(over: .defaults).bindingEntries
      .dropLast(layer.count)
    for inherited in inEffect
    where inherited.repeats(anyOf: edit.removing) && !edit.adding.contains(where: inherited.matches)
    {
      let disabled = KeymapBindingEntry(
        context: inherited.context, trigger: inherited.trigger, value: .disabled)
      if let index = lines.lastIndex(where: { !$0.isKept && $0.entry.sameSlot(as: disabled) }) {
        lines[index].entry = disabled
        lines[index].isKept = true
      } else {
        appended.append(disabled)
      }
    }
  }

  private func rendered(newline: String) -> String {
    var edits = JSONCEdits(bytes: source.bytes, comments: source.comments, newline: newline)
    for line in lines where line.isKept {
      let member = groups[line.group].bindings.members[line.member]
      if line.entry.trigger != line.written.trigger {
        edits.replace(member.keyRange, with: Self.key(line.entry))
      }
      if line.entry.value != line.written.value {
        edits.replace(
          member.value.range, with: ConfigurationTemplateWriter.bindingValue(line.entry.value))
      }
    }

    var additions: [Int: [String]] = [:]
    var newGroups: [(context: KeymapContext, members: [String])] = []
    for entry in appended {
      let member = "\(Self.key(entry)): \(ConfigurationTemplateWriter.bindingValue(entry.value))"
      let place = entry.context.place
      if let group = groups.lastIndex(where: { $0.context.place == place }) {
        additions[group, default: []].append(member)
      } else if let group = newGroups.firstIndex(where: { $0.context == place }) {
        newGroups[group].members.append(member)
      } else {
        newGroups.append((place, [member]))
      }
    }

    for (index, group) in groups.enumerated() {
      let items = group.bindings.members.map {
        JSONCEdits.Item(range: $0.keyRange.lowerBound..<$0.value.range.upperBound, comma: $0.comma)
      }
      let deleted = Set(lines.filter { $0.group == index && !$0.isKept }.map(\.member))
      let layout = edits.layout(of: group.bindings, items: items)
      edits.change(
        group.bindings, items: items, deleting: deleted, appending: additions[index] ?? [],
        layout: layout)
    }

    let items = list.elements.enumerated().map { index, node in
      JSONCEdits.Item(
        range: node.range, comma: index < list.commas.count ? list.commas[index] : nil)
    }
    let layout = edits.layout(of: list, items: items)
    let texts = newGroups.map { edits.group($0.context, members: $0.members, layout: layout) }
    edits.change(list, items: items, deleting: [], appending: texts, layout: layout)
    return edits.output()
  }

  private static func key(_ entry: KeymapBindingEntry) -> String {
    ConfigurationTemplateWriter.jsonString(ConfigurationTemplateWriter.triggerKey(entry))
  }
}

/// Byte edits to JSONC that never remove or move a comment. All positions are in the original bytes.
private struct JSONCEdits {
  struct Item {
    let range: Range<Int>
    let comma: Int?
  }

  struct Layout {
    let isInline: Bool
    let indent: String
  }

  private let bytes: [UInt8]
  private let comments: [Range<Int>]
  private let newline: String
  private var removed: [Bool]
  private var insertions: [Int: String] = [:]

  init(bytes: [UInt8], comments: [Range<Int>], newline: String) {
    self.bytes = bytes
    self.comments = comments
    self.newline = newline
    removed = Array(repeating: false, count: bytes.count)
  }

  mutating func replace(_ range: Range<Int>, with text: String) {
    if comments.contains(where: { range.contains($0.lowerBound) }) {
      // After the comments, so that the new text stays next to its comma.
      remove(range)
      insert(text, at: range.upperBound)
    } else {
      for position in range { removed[position] = true }
      insert(text, at: range.lowerBound)
    }
  }

  func layout(of container: JSONCSourceTree.Node, items: [Item]) -> Layout {
    Layout(
      isInline: !items.isEmpty && !bytes[container.range].contains(UInt8(ascii: "\n")),
      indent: items.last.map { indentation(at: $0.range.lowerBound) }
        ?? Self.deeper(indentation(at: container.range.upperBound - 1)))
  }

  private static func deeper(_ indent: String) -> String {
    indent + (indent.contains("\t") ? "\t" : "  ")
  }

  /// A new group for the keymap list, indented to sit at `layout`.
  func group(_ context: KeymapContext, members: [String], layout: Layout) -> String {
    let context = "\"context\": \(ConfigurationTemplateWriter.jsonString(context.rawValue))"
    if layout.isInline { return "{\(context), \"bindings\": {\(members.joined(separator: ", "))}}" }
    let inner = Self.deeper(layout.indent)
    let bindings = members.map { Self.deeper(inner) + $0 }.joined(separator: "," + newline)
    return [
      "{", "\(inner)\(context),", "\(inner)\"bindings\": {", bindings, "\(inner)}",
      "\(layout.indent)}",
    ].joined(separator: newline)
  }

  /// Applies the deletions and appends for one object or list, then settles its commas.
  mutating func change(
    _ container: JSONCSourceTree.Node, items: [Item], deleting: Set<Int>, appending: [String],
    layout: Layout
  ) {
    for index in deleting {
      let item = items[index]
      remove(item.range.lowerBound..<(item.comma.map { $0 + 1 } ?? item.range.upperBound))
    }
    let hasTrailingComma = items.last?.comma != nil
    let lastKept = items.indices.last { !deleting.contains($0) }
    if appending.isEmpty {
      if !hasTrailingComma, let lastKept, let comma = items[lastKept].comma {
        removed[comma] = true
      }
      return
    }
    if let lastKept, items[lastKept].comma == nil {
      insert(",", at: items[lastKept].range.upperBound)
    }

    let close = container.range.upperBound - 1
    let trailing = hasTrailingComma ? "," : ""
    let lineStart = lineStart(of: close)
    var end = close
    while !items.isEmpty, isBlank(bytes[end - 1]) { end -= 1 }
    if layout.isInline {
      insert(" " + appending.joined(separator: ", ") + trailing, at: end)
    } else if bytes[lineStart..<close].allSatisfy(isBlank) {
      let text = appending.map { layout.indent + $0 }.joined(separator: "," + newline)
      insert(text + trailing + newline, at: lineStart)
    } else {
      let text = appending.map { newline + layout.indent + $0 }.joined(separator: ",")
      insert(text + trailing + (items.isEmpty ? newline + indentation(at: close) : ""), at: end)
    }
  }

  /// A line this emptied is dropped. A comment left alone on one keeps the line's indentation.
  func output() -> String {
    var output: [UInt8] = []
    var line: [UInt8] = []
    var start = 0
    var firstKept: Int?
    var hasRemoval = false
    var hasInsertion = false
    for position in 0...bytes.count {
      if let text = insertions[position] {
        line += text.utf8
        hasInsertion = true
      }
      if position < bytes.count {
        if removed[position] {
          hasRemoval = true
          continue
        }
        line.append(bytes[position])
        if firstKept == nil, !isBlank(bytes[position]) { firstKept = position }
        if bytes[position] != UInt8(ascii: "\n") { continue }
      }
      if !hasRemoval || hasInsertion {
        output += line
      } else if let first = line.firstIndex(where: { !isBlank($0) }) {
        if comments.contains(where: { $0.lowerBound == firstKept }) {
          output += Array(indentation(at: start).utf8) + line[first...]
        } else {
          output += line
        }
      }
      line = []
      start = position + 1
      firstKept = nil
      hasRemoval = false
      hasInsertion = false
    }
    return String(decoding: output, as: UTF8.self)
  }

  private mutating func insert(_ text: String, at position: Int) {
    insertions[position, default: ""] += text
  }

  /// Removes a range but keeps its comments, the space before them, indentation and line breaks.
  private mutating func remove(_ range: Range<Int>) {
    let inside = comments.filter { range.contains($0.lowerBound) }
    for position in range
    where !inside.contains(where: { $0.contains(position) })
      && !Array("\r\n".utf8).contains(bytes[position])
      && !bytes[lineStart(of: position)...position].allSatisfy(isBlank)
    {
      removed[position] = true
    }
    for comment in inside {
      var position = comment.lowerBound - 1
      while position >= range.lowerBound, Array(" \t".utf8).contains(bytes[position]) {
        removed[position] = false
        position -= 1
      }
    }
  }

  private func isBlank(_ byte: UInt8) -> Bool {
    Array(" \t\r\n".utf8).contains(byte)
  }

  private func lineStart(of position: Int) -> Int {
    bytes[..<position].lastIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? 0
  }

  private func indentation(at position: Int) -> String {
    let indent = bytes[lineStart(of: position)...].prefix { Array(" \t".utf8).contains($0) }
    return String(decoding: indent, as: UTF8.self)
  }
}
