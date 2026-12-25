import Foundation

enum SimpleTomlValue: Equatable {
  case string(String)
  case bool(Bool)
  case int(Int)
  case double(Double)
  case strings([String])
}

enum SimpleTomlParserError: Error, Equatable {
  case invalidSection(String)
  case keyValueOutsideSection(Int)
  case invalidAssignment(Int)
  case invalidValue(String)
}

/// The extent of an array value. The loader and the source editor share it, so both agree on which
/// lines belong to the value.
struct SimpleTomlArray {
  /// From `[` to `]` with comments removed and lines joined by spaces.
  let text: String
  let hasComment: Bool
  let lastLine: Int
  /// Just past the closing bracket in `lines[lastLine]`.
  let end: String.Index

  /// Reads the value assigned on `lines[first]`, which the caller has seen starts with `[`.
  /// Nil when the array, or a string in it, is not closed.
  init?(lines: [String], assignedOn first: Int) {
    guard let equals = lines[first].firstIndex(of: "="),
      let opening = lines[first][equals...].firstIndex(of: "[")
    else { return nil }
    var text = ""
    var hasComment = false
    var depth = 0
    for index in first..<lines.count {
      let line = lines[index]
      var quote: Character?
      var escaped = false
      for position in line[(index == first ? opening : line.startIndex)...].indices {
        let character = line[position]
        if escaped {
          escaped = false
        } else if let open = quote {
          // Literal (single-quoted) strings have no escapes.
          escaped = character == "\\" && open == "\""
          if character == open { quote = nil }
        } else if character == "#" {
          hasComment = true
          break
        } else if character == "\"" || character == "'" {
          quote = character
        } else if character == "[" {
          depth += 1
        } else if character == "]" {
          depth -= 1
        }
        text.append(character)
        if depth == 0 {
          self.text = text
          self.hasComment = hasComment
          self.lastLine = index
          self.end = line.index(after: position)
          return
        }
      }
      guard quote == nil else { return nil }
      text.append(" ")
    }
    return nil
  }
}

struct SimpleTomlParser {
  /// Keys outside `includedKeys` go to `onExcludedKey`; their values are never parsed.
  func parse(
    _ source: String, including includedKeys: Set<String>? = nil,
    onExcludedKey: (String) -> Void = { _ in }
  ) throws -> [String: SimpleTomlValue] {
    var section: [String] = []
    var values: [String: SimpleTomlValue] = [:]
    let lines = source.components(separatedBy: .newlines)
    var arrayEnd = -1

    for (lineIndex, rawLine) in lines.enumerated() where lineIndex > arrayEnd {
      let line = stripComment(from: rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
      if line.isEmpty {
        continue
      }

      if line.hasPrefix("[") {
        guard line.hasSuffix("]") else {
          throw SimpleTomlParserError.invalidSection(rawLine)
        }
        let name = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else {
          throw SimpleTomlParserError.invalidSection(rawLine)
        }
        section = name.split(separator: ".").map(String.init)
        continue
      }

      let pieces = line.split(separator: "=", maxSplits: 1).map(String.init)
      guard pieces.count == 2 else {
        throw SimpleTomlParserError.invalidAssignment(lineIndex + 1)
      }

      let key = pieces[0].trimmingCharacters(in: .whitespaces)
      let valueSource = pieces[1].trimmingCharacters(in: .whitespaces)
      guard !key.isEmpty else {
        throw SimpleTomlParserError.invalidAssignment(lineIndex + 1)
      }

      var array: SimpleTomlArray?
      if valueSource.hasPrefix("[") {
        array = SimpleTomlArray(lines: lines, assignedOn: lineIndex)
        guard let array else {
          throw SimpleTomlParserError.invalidValue(valueSource)
        }
        arrayEnd = array.lastLine
      }

      let fullKey = (section + [key]).joined(separator: ".")
      guard includedKeys?.contains(fullKey) ?? true else {
        onExcludedKey(fullKey)
        continue
      }
      if let array {
        let rest = stripComment(from: String(lines[array.lastLine][array.end...]))
        guard rest.trimmingCharacters(in: .whitespaces).isEmpty else {
          throw SimpleTomlParserError.invalidValue(valueSource)
        }
        values[fullKey] = .strings(try parseStrings(array.text))
      } else {
        values[fullKey] = try parseValue(valueSource)
      }
    }

    return values
  }

  func stripComment(from line: String) -> String {
    var inString = false
    var escaped = false
    var result = ""

    for character in line {
      if escaped {
        result.append(character)
        escaped = false
        continue
      }
      if character == "\\" {
        result.append(character)
        escaped = true
        continue
      }
      if character == "\"" {
        inString.toggle()
        result.append(character)
        continue
      }
      if character == "#", !inString {
        break
      }
      result.append(character)
    }

    return result
  }

  private func parseValue(_ source: String) throws -> SimpleTomlValue {
    if source.hasPrefix("\""), source.hasSuffix("\""), source.count >= 2 {
      return .string(try parseString(source))
    }
    if source == "true" {
      return .bool(true)
    }
    if source == "false" {
      return .bool(false)
    }
    if let int = Int(source), !source.contains(".") {
      return .int(int)
    }
    if let double = Double(source) {
      return .double(double)
    }
    throw SimpleTomlParserError.invalidValue(source)
  }

  private func parseStrings(_ source: String) throws -> [String] {
    var rest = source.dropFirst().dropLast().drop(while: \.isWhitespace)
    var strings: [String] = []

    while !rest.isEmpty {
      // One quoted string, then a comma or the end of the array.
      guard let item = rest.prefixMatch(of: #/("(?:\\.|[^"\\])*")\s*(?:,\s*|$)/#) else {
        throw SimpleTomlParserError.invalidValue(source)
      }
      strings.append(try parseString(String(item.1)))
      rest = rest[item.range.upperBound...]
    }

    return strings
  }

  private func parseString(_ source: String) throws -> String {
    let characters = Array(source.dropFirst().dropLast())
    var index = 0
    var result = ""

    while index < characters.count {
      let character = characters[index]
      if character == "\"" {
        throw SimpleTomlParserError.invalidValue(source)
      }
      if character != "\\" {
        result.append(character)
        index += 1
        continue
      }

      let nextIndex = index + 1
      guard nextIndex < characters.count else {
        throw SimpleTomlParserError.invalidValue(source)
      }

      switch characters[nextIndex] {
      case "\\":
        result.append("\\")
      case "\"":
        result.append("\"")
      case "n":
        result.append("\n")
      case "t":
        result.append("\t")
      default:
        throw SimpleTomlParserError.invalidValue(source)
      }
      index += 2
    }

    return result
  }
}
