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
    // The loader ignores unknown values. Refuse multiline constructs whose contents
    // could otherwise look like a known assignment to this line-oriented editor.
    guard !source.contains("\"\"\""), !source.contains("'''"),
      !source.replacingOccurrences(of: "\r\n", with: "").contains("\r")
    else { throw ConfigurationSourceEditError.ambiguousAssignment }
    var lines = source.components(separatedBy: "\n")
    var section = ""
    var matches: [Match] = []
    var arrayEnd = -1
    let parent = settingKey.split(separator: ".").dropLast().joined(separator: ".")
    var insertionSection: (name: String, end: Int)?
    var rootSibling = false
    let parser = SimpleTomlParser()
    for (index, raw) in lines.enumerated() where index > arrayEnd {
      let content = parser.stripComment(from: raw)
      let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.hasPrefix("[") {
        if !section.isEmpty, parent == section || parent.hasPrefix(section + ".") {
          if insertionSection == nil || section.count >= insertionSection!.name.count {
            insertionSection = (section, index)
          }
        }
        section = String(trimmed.dropFirst().dropLast())
          .trimmingCharacters(in: .whitespaces).split(separator: ".").joined(separator: ".")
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
        insertionSection = (section, lines.count)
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
