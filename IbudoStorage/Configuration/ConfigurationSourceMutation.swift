import Foundation

/// Uses exactly the loader's section/key and comment rules; never serializes unrelated values.
enum ConfigurationSourceMutation {
  static func replace(setting: ConfigurationSetting, replacement: String?, source: String) throws -> String {
    // The loader ignores unknown values. Refuse multiline constructs whose contents
    // could otherwise look like a known assignment to this line-oriented editor.
    guard !source.contains("\"\"\""), !source.contains("'''"),
      !source.replacingOccurrences(of: "\r\n", with: "").contains("\r")
    else { throw ConfigurationSourceEditError.ambiguousAssignment }
    var lines = source.components(separatedBy: "\n")
    var section = ""
    var matches: [(Int, Range<String.Index>)] = []
    let parent = setting.rawValue.split(separator: ".").dropLast().joined(separator: ".")
    var insertionSection: (name: String, end: Int)?
    var rootSibling = false
    let parser = SimpleTomlParser()
    for (index, raw) in lines.enumerated() {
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
      if section.isEmpty, key.hasPrefix(parent + ".") { rootSibling = true }
      // Inline tables and scalar ancestors cannot be extended by a later assignment.
      guard !setting.rawValue.hasPrefix(fullKey + ".") else {
        throw ConfigurationSourceEditError.ambiguousAssignment
      }
      guard fullKey == setting.rawValue else { continue }
      let tail = content[content.index(after: equals)...]
      let value = tail.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !value.isEmpty, let range = raw.range(of: value, range: raw.index(after: equals)..<raw.endIndex) else {
        throw ConfigurationSourceEditError.ambiguousAssignment
      }
      matches.append((index, range))
    }
    if !section.isEmpty, parent == section || parent.hasPrefix(section + ".") {
      if insertionSection == nil || section.count >= insertionSection!.name.count {
        insertionSection = (section, lines.count)
      }
    }
    guard matches.count <= 1 else { throw ConfigurationSourceEditError.ambiguousAssignment }
    if let (index, range) = matches.first {
      if let replacement {
        lines[index].replaceSubrange(range, with: replacement)
      } else {
        let raw = lines[index]
        let content = parser.stripComment(from: raw)
        let suffix = String(raw.dropFirst(content.count))
        if suffix.hasPrefix("#") {
          lines[index] = String(raw.prefix(while: { $0 == " " || $0 == "\t" })) + suffix
        } else {
          lines.remove(at: index)
        }
      }
      return lines.joined(separator: "\n")
    }
    guard let replacement else { return source }
    let ending = source.contains("\r\n") ? "\r\n" : "\n"
    if let insertionSection {
      let key = String(setting.rawValue.dropFirst(insertionSection.name.count + 1))
      let assignment = "\(key) = \(replacement)"
      if insertionSection.end < lines.count {
        lines.insert(assignment + (ending == "\r\n" ? "\r" : ""), at: insertionSection.end)
        return lines.joined(separator: "\n")
      }
      return source + (source.hasSuffix("\n") ? "" : ending) + assignment + ending
    }
    if rootSibling {
      return "\(setting.rawValue) = \(replacement)\(ending)" + source
    }
    let key = setting.rawValue.split(separator: ".").last!
    let prefix = source.isEmpty || source.hasSuffix("\n") ? "" : ending
    return source + prefix + "[\(parent)]\(ending)\(key) = \(replacement)\(ending)"
  }
}
