import Foundation
import IbudoCore

public struct IbudoKeymapLoader {
  private let fileManager: FileManager

  public init(fileManager: FileManager = .default) {
    self.fileManager = fileManager
  }

  public func loadKeymap(from url: URL) -> IbudoKeymapLoadResult {
    guard fileManager.fileExists(atPath: url.path) else {
      return IbudoKeymapLoadResult(keymap: .defaults, state: .defaulted, diagnostics: [])
    }

    do {
      let source = try String(contentsOf: url, encoding: .utf8)
      let json = try JSONCPreprocessor().preprocess(source)
      let root = try JSONSerialization.jsonObject(with: Data(json.utf8))
      guard let groups = root as? [[String: Any]] else {
        throw KeymapValidationError(location: nil, summary: "Keymap must be a JSON array")
      }
      let bindingOrders = try OrderedKeymapBindingReader().bindingOrders(from: json)
      let parsed = try parse(groups: groups, bindingOrders: bindingOrders, sourcePath: url.path)
      return IbudoKeymapLoadResult(keymap: parsed.keymap, state: .loaded, diagnostics: parsed.diagnostics)
    } catch let error as KeymapValidationError {
      return failure(url: url, location: error.location, summary: error.summary)
    } catch {
      return failure(url: url, location: nil, summary: "Invalid JSONC keymap")
    }
  }

  private func parse(
    groups: [[String: Any]],
    bindingOrders: [[OrderedKeymapBinding]],
    sourcePath: String
  ) throws -> (keymap: IbudoKeymap, diagnostics: [ConfigurationDiagnostic]) {
    var bindingsByKey: [BindingKey: KeymapBinding] = [:]
    var orderedKeys: [BindingKey] = []
    var diagnostics: [ConfigurationDiagnostic] = []

    for (groupIndex, group) in groups.enumerated() {
      guard let rawContext = group["context"] as? String,
        let context = KeymapContext(rawValue: rawContext)
      else {
        throw KeymapValidationError(location: group["context"] as? String, summary: "Unknown keymap context")
      }

      guard let bindings = group["bindings"] as? [String: Any] else {
        throw KeymapValidationError(location: rawContext, summary: "Keymap group must include bindings")
      }

      let orderedBindings =
        bindingOrders.indices.contains(groupIndex)
        ? bindingOrders[groupIndex]
        : bindings.map { OrderedKeymapBinding(shortcut: $0.key, value: $0.value) }
      for orderedBinding in orderedBindings {
        let rawShortcut = orderedBinding.shortcut
        let rawValue = orderedBinding.value
        let shortcut = try parseShortcut(rawShortcut)
        let value = try parseBindingValue(rawValue, shortcut: rawShortcut)
        let key = BindingKey(context: context, shortcut: shortcut.normalized)

        if let existing = bindingsByKey[key] {
          diagnostics.append(
            ConfigurationDiagnostic(
              domain: .keymap,
              severity: .warning,
              recovery: .autoRecovered,
              sourcePath: sourcePath,
              location: rawShortcut,
              summary: existing.value == value ? "Duplicate keymap binding" : "Duplicate keymap shortcut"
            )
          )
          orderedKeys.removeAll { $0 == key }
        }

        bindingsByKey[key] = KeymapBinding(context: context, shortcut: shortcut, value: value)
        orderedKeys.append(key)
      }
    }

    let ordered = orderedKeys.compactMap { bindingsByKey[$0] }

    return (IbudoKeymap(bindings: ordered), diagnostics)
  }

  private func parseShortcut(_ rawShortcut: String) throws -> Shortcut {
    let parts = rawShortcut.lowercased().split(separator: "-", omittingEmptySubsequences: false).map(String.init)
    guard !parts.contains("") else {
      throw KeymapValidationError(location: rawShortcut, summary: "Invalid shortcut")
    }

    guard let key = parts.last, !key.isEmpty else {
      throw KeymapValidationError(location: rawShortcut, summary: "Invalid shortcut")
    }

    let modifiers = try parts.dropLast().map { modifier in
      guard let canonical = canonicalModifier(for: modifier) else {
        throw KeymapValidationError(location: rawShortcut, summary: "Invalid shortcut modifier")
      }
      return canonical
    }
    guard Set(modifiers).count == modifiers.count else {
      throw KeymapValidationError(location: rawShortcut, summary: "Duplicate shortcut modifier")
    }

    let controlKeys = Set([
      "tab", "return", "enter", "escape", "backspace", "delete", "space", "left", "right", "up", "down"
    ])
    guard isPrintableShortcutKey(key) || controlKeys.contains(key) else {
      throw KeymapValidationError(location: rawShortcut, summary: "Invalid shortcut key")
    }
    guard !modifiers.isEmpty || controlKeys.contains(key) else {
      throw KeymapValidationError(location: rawShortcut, summary: "Shortcut requires a modifier")
    }

    let sortedModifiers = modifiers.sorted { modifierRank($0) < modifierRank($1) }
    return Shortcut((sortedModifiers + [key]).joined(separator: "-"))
  }

  private func isPrintableShortcutKey(_ key: String) -> Bool {
    let scalars = Array(key.unicodeScalars)
    guard scalars.count == 1 else {
      return false
    }
    return (0x21...0x7E).contains(Int(scalars[0].value))
  }

  private func canonicalModifier(for modifier: String) -> String? {
    switch modifier {
    case "cmd", "command":
      return "cmd"
    case "ctrl", "control":
      return "ctrl"
    case "option", "opt", "alt":
      return "option"
    case "shift":
      return "shift"
    default:
      return nil
    }
  }

  private func modifierRank(_ modifier: String) -> Int {
    switch modifier {
    case "cmd":
      return 0
    case "ctrl":
      return 1
    case "option":
      return 2
    case "shift":
      return 3
    default:
      return Int.max
    }
  }

  private func parseBindingValue(_ rawValue: Any, shortcut: String) throws -> KeymapBindingValue {
    if rawValue is NSNull {
      return .disabled
    }
    if let actionID = rawValue as? String, !actionID.isEmpty {
      return .action(ActionID(actionID), payload: [:])
    }
    if let array = rawValue as? [Any], array.count == 2,
      let actionID = array[0] as? String, !actionID.isEmpty {
      guard let payloadObject = array[1] as? [String: Any] else {
        throw KeymapValidationError(location: shortcut, summary: "Parameterized binding payload must be an object")
      }
      return .action(ActionID(actionID), payload: try parsePayload(payloadObject, shortcut: shortcut))
    }

    throw KeymapValidationError(location: shortcut, summary: "Invalid keymap binding")
  }

  private func parsePayload(_ payloadObject: [String: Any], shortcut: String) throws -> [String: KeymapPayloadValue] {
    var payload: [String: KeymapPayloadValue] = [:]

    for (key, value) in payloadObject {
      switch value {
      case let string as String:
        payload[key] = .string(string)
      case let bool as Bool:
        payload[key] = .bool(bool)
      case let number as NSNumber:
        payload[key] = .number(number.doubleValue)
      case _ as NSNull:
        payload[key] = .null
      default:
        throw KeymapValidationError(location: shortcut, summary: "Unsupported keymap payload value")
      }
    }

    return payload
  }

  private func failure(url: URL, location: String?, summary: String) -> IbudoKeymapLoadResult {
    IbudoKeymapLoadResult(
      keymap: .defaults,
      state: .defaulted,
      diagnostics: [
        ConfigurationDiagnostic(
          domain: .keymap,
          severity: .error,
          recovery: .needsUserAction,
          sourcePath: url.path,
          location: location,
          summary: summary
        )
      ]
    )
  }
}

private struct BindingKey: Hashable {
  let context: KeymapContext
  let shortcut: String
}

private struct OrderedKeymapBinding {
  let shortcut: String
  let value: Any
}

private struct OrderedKeymapBindingReader {
  func bindingOrders(from source: String) throws -> [[OrderedKeymapBinding]] {
    var parser = OrderedJSONParser(characters: Array(source))
    return try parser.parseBindingOrders()
  }
}

private struct OrderedJSONParser {
  private let characters: [Character]
  private var index = 0

  init(characters: [Character]) {
    self.characters = characters
  }

  mutating func parseBindingOrders() throws -> [[OrderedKeymapBinding]] {
    skipWhitespace()
    try consume("[")

    var orders: [[OrderedKeymapBinding]] = []
    skipWhitespace()
    while peek() != "]" {
      orders.append(try parseGroup())
      skipWhitespace()
      if peek() == "," {
        advance()
        skipWhitespace()
      }
    }

    try consume("]")
    return orders
  }

  private mutating func parseGroup() throws -> [OrderedKeymapBinding] {
    try consume("{")

    var bindings: [OrderedKeymapBinding] = []
    skipWhitespace()
    while peek() != "}" {
      let key = try parseString()
      skipWhitespace()
      try consume(":")
      skipWhitespace()

      if key == "bindings" {
        bindings = try parseBindings()
      } else {
        _ = try parseValue()
      }

      skipWhitespace()
      if peek() == "," {
        advance()
        skipWhitespace()
      }
    }

    try consume("}")
    return bindings
  }

  private mutating func parseBindings() throws -> [OrderedKeymapBinding] {
    try consume("{")

    var bindings: [OrderedKeymapBinding] = []
    skipWhitespace()
    while peek() != "}" {
      let shortcut = try parseString()
      skipWhitespace()
      try consume(":")
      skipWhitespace()
      bindings.append(OrderedKeymapBinding(shortcut: shortcut, value: try parseValue()))

      skipWhitespace()
      if peek() == "," {
        advance()
        skipWhitespace()
      }
    }

    try consume("}")
    return bindings
  }

  private mutating func parseValue() throws -> Any {
    skipWhitespace()

    if peek() == "\"" {
      return try parseString()
    }

    if peek() == "{" {
      return try parseObject()
    }

    if peek() == "[" {
      return try parseArray()
    }

    return try parseLiteral()
  }

  private mutating func parseLiteral() throws -> Any {
    var token = ""
    while let character = peek(), character != ",", character != "}", character != "]", !character.isWhitespace {
      token.append(character)
      advance()
    }

    switch token {
    case "true":
      return true
    case "false":
      return false
    case "null":
      return NSNull()
    default:
      if let int = Int(token) {
        return NSNumber(value: int)
      }
      if let double = Double(token) {
        return NSNumber(value: double)
      }
      throw KeymapValidationError(location: nil, summary: "Invalid JSONC keymap")
    }
  }

  private mutating func parseObject() throws -> [String: Any] {
    try consume("{")
    var object: [String: Any] = [:]
    skipWhitespace()

    while peek() != "}" {
      let key = try parseString()
      skipWhitespace()
      try consume(":")
      skipWhitespace()
      object[key] = try parseValue()
      skipWhitespace()
      if peek() == "," {
        advance()
        skipWhitespace()
      }
    }

    try consume("}")
    return object
  }

  private mutating func parseArray() throws -> [Any] {
    try consume("[")
    var array: [Any] = []
    skipWhitespace()

    while peek() != "]" {
      array.append(try parseValue())
      skipWhitespace()
      if peek() == "," {
        advance()
        skipWhitespace()
      }
    }

    try consume("]")
    return array
  }

  private mutating func parseString() throws -> String {
    let start = index
    try consume("\"")

    var escaped = false
    while let character = peek() {
      advance()

      if escaped {
        escaped = false
        continue
      }

      if character == "\\" {
        escaped = true
        continue
      }

      if character == "\"" {
        let literal = String(characters[start..<index])
        do {
          guard
            let decoded = try JSONSerialization.jsonObject(
              with: Data(literal.utf8),
              options: [.fragmentsAllowed]
            ) as? String
          else {
            throw KeymapValidationError(location: nil, summary: "Invalid JSONC keymap")
          }
          return decoded
        } catch let error as KeymapValidationError {
          throw error
        } catch {
          throw KeymapValidationError(location: nil, summary: "Invalid JSONC keymap")
        }
      }
    }

    throw KeymapValidationError(location: nil, summary: "Invalid JSONC keymap")
  }

  private mutating func consume(_ expected: Character) throws {
    guard peek() == expected else {
      throw KeymapValidationError(location: nil, summary: "Invalid JSONC keymap")
    }
    advance()
  }

  private mutating func skipWhitespace() {
    while let character = peek(), character.isWhitespace {
      advance()
    }
  }

  private func peek() -> Character? {
    index < characters.count ? characters[index] : nil
  }

  private mutating func advance() {
    index += 1
  }
}

private struct KeymapValidationError: Error {
  let location: String?
  let summary: String
}
