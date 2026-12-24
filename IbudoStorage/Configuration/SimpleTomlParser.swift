import Foundation

enum SimpleTomlValue: Equatable {
  case string(String)
  case bool(Bool)
  case int(Int)
  case double(Double)
}

enum SimpleTomlParserError: Error, Equatable {
  case invalidSection(String)
  case keyValueOutsideSection(Int)
  case invalidAssignment(Int)
  case invalidValue(String)
}

struct SimpleTomlParser {
  /// Keys outside `includedKeys` go to `onExcludedKey`; their values are never parsed.
  func parse(
    _ source: String, including includedKeys: Set<String>? = nil,
    onExcludedKey: (String) -> Void = { _ in }
  ) throws -> [String: SimpleTomlValue] {
    var section: [String] = []
    var values: [String: SimpleTomlValue] = [:]

    for (lineIndex, rawLine) in source.components(separatedBy: .newlines).enumerated() {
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

      let fullKey = (section + [key]).joined(separator: ".")
      guard includedKeys?.contains(fullKey) ?? true else {
        onExcludedKey(fullKey)
        continue
      }
      values[fullKey] = try parseValue(valueSource)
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
