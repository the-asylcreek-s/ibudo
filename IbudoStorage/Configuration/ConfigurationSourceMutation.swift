import Foundation

/// Uses exactly the loader's section/key and comment rules; never serializes unrelated values.
enum ConfigurationSourceMutation {
  /// Where a value sits: from `start` on `line` to `end` on `lastLine`.
  private struct Match {
    let line: Int
    let start: String.Index
    let lastLine: Int
    let end: String.Index
  }

  static func replace(settingKey: String, replacement: String?, source: String) throws -> String {
    try requireLineEditable(source)
    var lines = source.components(separatedBy: "\n")
    var section = ""
    var matches: [Match] = []
    var arrayEnd = -1
    let parent = settingKey.split(separator: ".").dropLast().joined(separator: ".")
    var insertionSection: (name: String, end: Int)?
    // Below the section's last assignment, so a new key never lands under the next one's comment.
    var sectionEnd = 0
    var rootSibling = false
    let parser = SimpleTomlParser()
    for (index, raw) in lines.enumerated() where index > arrayEnd {
      let content = parser.stripComment(from: raw)
      let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.hasPrefix("[") {
        if !section.isEmpty, parent == section || parent.hasPrefix(section + ".") {
          if insertionSection == nil || section.count >= insertionSection!.name.count {
            insertionSection = (section, sectionEnd)
          }
        }
        section = sectionName(trimmed)
        sectionEnd = index + 1
        continue
      }
      guard let equals = content.firstIndex(of: "=") else { continue }
      let key = content[..<equals].trimmingCharacters(in: .whitespaces)
      let fullKey = section.isEmpty ? key : section + "." + key
      let value = content[content.index(after: equals)...]
        .trimmingCharacters(in: .whitespacesAndNewlines)
      var array: SimpleTomlArray?
      if value.hasPrefix("[") {
        array = SimpleTomlArray(lines: lines, assignedOn: index)
        guard let array else { throw ConfigurationSourceEditError.ambiguousAssignment }
        arrayEnd = array.lastLine
      }
      sectionEnd = (array?.lastLine ?? index) + 1
      if section.isEmpty, key.hasPrefix(parent + ".") { rootSibling = true }
      // Inline tables and scalar ancestors cannot be extended by a later assignment.
      guard !settingKey.hasPrefix(fullKey + ".") else {
        throw ConfigurationSourceEditError.ambiguousAssignment
      }
      guard fullKey == settingKey else { continue }
      // A comment between the brackets would be lost with the old value.
      guard array?.hasComment != true else { throw ConfigurationSourceEditError.commentInArray }
      guard !value.isEmpty,
        let range = raw.range(of: value, range: raw.index(after: equals)..<raw.endIndex)
      else {
        throw ConfigurationSourceEditError.ambiguousAssignment
      }
      matches.append(
        Match(
          line: index, start: range.lowerBound, lastLine: array?.lastLine ?? index,
          end: array?.end ?? range.upperBound))
    }
    if !section.isEmpty, parent == section || parent.hasPrefix(section + ".") {
      if insertionSection == nil || section.count >= insertionSection!.name.count {
        insertionSection = (section, sectionEnd)
      }
    }
    guard matches.count <= 1 else { throw ConfigurationSourceEditError.ambiguousAssignment }
    if let match = matches.first {
      write(replacement, over: match, in: &lines)
      return lines.joined(separator: "\n")
    }
    guard let replacement else { return source }
    let ending = source.contains("\r\n") ? "\r\n" : "\n"
    if let insertionSection {
      let key = String(settingKey.dropFirst(insertionSection.name.count + 1))
      let assignment = "\(key) = \(replacement)"
      if insertionSection.end < lines.count {
        lines.insert(assignment + (ending == "\r\n" ? "\r" : ""), at: insertionSection.end)
        return lines.joined(separator: "\n")
      }
      return source + (source.hasSuffix("\n") ? "" : ending) + assignment + ending
    }
    if rootSibling {
      return "\(settingKey) = \(replacement)\(ending)" + source
    }
    let key = settingKey.split(separator: ".").last!
    let prefix = source.isEmpty || source.hasSuffix("\n") ? "" : ending
    return source + prefix + "[\(parent)]\(ending)\(key) = \(replacement)\(ending)"
  }

  static func append(
    section: String, assignments: [(key: String, value: String)], source: String
  ) throws -> String {
    try requireLineEditable(source)
    let ending = source.contains("\r\n") ? "\r\n" : "\n"
    var result = source
    if !source.isEmpty {
      var lines = source.components(separatedBy: "\n")
      if lines.last == "" { lines.removeLast() } else { result += ending }
      if lines.last.map(isBlank) == false { result += ending }
    }
    let block = ["[\(section)]"] + assignments.map { "\($0.key) = \($0.value)" }
    return result + block.map { $0 + ending }.joined()
  }

  /// Deletes `[section]` through its last assignment, and dotted `section.` assignments elsewhere.
  static func remove(section name: String, source: String) throws -> String {
    try requireLineEditable(source)
    let lines = source.components(separatedBy: "\n")
    let parser = SimpleTomlParser()
    var section = ""
    var blockEnd: Int?
    var removed = IndexSet()
    var arrayEnd = -1
    for (index, raw) in lines.enumerated() where index > arrayEnd {
      let content = parser.stripComment(from: raw)
      let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.hasPrefix("[") {
        section = sectionName(trimmed)
        blockEnd = section == name ? index : nil
        if section == name { removed.insert(index) }
        continue
      }
      guard let equals = content.firstIndex(of: "=") else { continue }
      let key = content[..<equals].trimmingCharacters(in: .whitespaces)
      var last = index
      if content[content.index(after: equals)...].trimmingCharacters(in: .whitespaces)
        .hasPrefix("[")
      {
        guard let array = SimpleTomlArray(lines: lines, assignedOn: index) else {
          throw ConfigurationSourceEditError.ambiguousAssignment
        }
        arrayEnd = array.lastLine
        last = array.lastLine
      }
      if let end = blockEnd {
        removed.insert(integersIn: end...last)
        blockEnd = last
      } else if (section.isEmpty ? key : section + "." + key).hasPrefix(name + ".") {
        removed.insert(integersIn: index...last)
      }
    }
    // A block that had a blank line on both sides leaves only one behind.
    for range in removed.rangeView.reversed()
    where range.lowerBound > 0 && isBlank(lines[range.lowerBound - 1])
      && (range.upperBound == lines.count || isBlank(lines[range.upperBound]))
    {
      removed.insert(range.lowerBound - 1)
    }
    return lines.indices.filter { !removed.contains($0) }.map { lines[$0] }.joined(separator: "\n")
  }

  /// The loader ignores unknown values. Refuse multiline constructs whose contents could otherwise
  /// look like a known assignment to this line-oriented editor.
  private static func requireLineEditable(_ source: String) throws {
    guard !source.contains("\"\"\""), !source.contains("'''"),
      !source.replacingOccurrences(of: "\r\n", with: "").contains("\r")
    else { throw ConfigurationSourceEditError.ambiguousAssignment }
  }

  private static func sectionName(_ header: String) -> String {
    String(header.dropFirst().dropLast())
      .trimmingCharacters(in: .whitespaces).split(separator: ".").joined(separator: ".")
  }

  private static func isBlank(_ line: String) -> Bool {
    line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private static func write(_ replacement: String?, over match: Match, in lines: inout [String]) {
    let raw = lines[match.line]
    let tail = String(lines[match.lastLine][match.end...])
    lines.removeSubrange(match.line + 1..<match.lastLine + 1)
    if let replacement {
      lines[match.line] = raw[..<match.start] + replacement + tail
      return
    }
    let suffix = String(tail.dropFirst(SimpleTomlParser().stripComment(from: tail).count))
    if suffix.hasPrefix("#") {
      lines[match.line] = String(raw.prefix(while: { $0 == " " || $0 == "\t" })) + suffix
    } else {
      lines.remove(at: match.line)
    }
  }
}
