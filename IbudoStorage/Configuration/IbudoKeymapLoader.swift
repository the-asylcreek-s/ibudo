import Foundation
import IbudoCore

public struct IbudoKeymapLoader {
  private let fileManager: FileManager

  public init(fileManager: FileManager = .default) {
    self.fileManager = fileManager
  }

  /// The user's file layers over `IbudoKeymap.defaults`; a missing or invalid file yields the defaults.
  public func loadKeymap(from url: URL) -> IbudoKeymapLoadResult {
    load(from: url, layeredOverDefaults: true)
  }

  /// Only what the file declares, without the defaults.
  func loadUserLayer(from url: URL) -> IbudoKeymapLoadResult {
    load(from: url, layeredOverDefaults: false)
  }

  private func load(from url: URL, layeredOverDefaults: Bool) -> IbudoKeymapLoadResult {
    guard fileManager.fileExists(atPath: url.path) else {
      return IbudoKeymapLoadResult(keymap: .defaults, state: .defaulted, diagnostics: [])
    }

    guard let source = try? String(contentsOf: url, encoding: .utf8) else {
      return failure(url: url, location: nil, summary: "Invalid JSONC keymap")
    }
    return loadKeymap(source: source, sourceURL: url, layeredOverDefaults: layeredOverDefaults)
  }

  func loadKeymap(source: String, sourceURL url: URL, layeredOverDefaults: Bool)
    -> IbudoKeymapLoadResult
  {
    do {
      let json = try JSONCPreprocessor().preprocess(source)
      let root = try JSONSerialization.jsonObject(with: Data(json.utf8))
      let rawGroups: Any
      if let document = root as? [String: Any] {
        if let schema = document["$schema"], !(schema is String) {
          throw KeymapValidationError(
            location: "$schema", summary: "Keymap $schema must be a string")
        }
        guard let keymap = document["keymap"] else {
          throw KeymapValidationError(
            location: "keymap", summary: "Keymap document must include keymap")
        }
        rawGroups = keymap
      } else {
        rawGroups = root
      }
      guard let groups = rawGroups as? [[String: Any]] else {
        throw KeymapValidationError(
          location: nil,
          summary: "Keymap must be an array of groups or an object containing a keymap array")
      }
      let bindingOrders = try OrderedKeymapBindingReader().bindingOrders(from: json)
      let parsed = try parse(groups: groups, bindingOrders: bindingOrders, sourcePath: url.path)
      var keymap = layeredOverDefaults ? parsed.keymap.layered(over: .defaults) : parsed.keymap
      var diagnostics = parsed.diagnostics
      keymap.leaderGroups = keymap.leaderGroups.filter { group in
        let hasBindings = keymap.hasActiveLeaderBinding(under: group.sequence, in: group.context)
        let declaredByUser = parsed.keymap.leaderGroups.contains {
          $0.context == group.context && $0.sequence == group.sequence
        }
        if !hasBindings && declaredByUser {
          diagnostics.append(
            warning(
              sourcePath: url.path, location: "<leader> " + group.sequence.keys.joined(separator: " "),
              summary: "Leader group has no bindings under it"))
        }
        return hasBindings
      }
      return IbudoKeymapLoadResult(keymap: keymap, state: .loaded, diagnostics: diagnostics)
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
    var bindingsByKey: [BindingKey: KeymapBindingEntry] = [:]
    var orderedKeys: [BindingKey] = []
    var diagnostics: [ConfigurationDiagnostic] = []
    var leaderGroups: [LeaderKeymapGroup] = []

    for (groupIndex, group) in groups.enumerated() {
      guard let rawContext = group["context"] as? String,
        let context = KeymapContext(rawValue: rawContext)
      else {
        throw KeymapValidationError(
          location: group["context"] as? String, summary: "Unknown keymap context")
      }

      guard let bindings = group["bindings"] as? [String: Any] else {
        throw KeymapValidationError(
          location: rawContext, summary: "Keymap group must include bindings")
      }

      let orderedBindings =
        bindingOrders.indices.contains(groupIndex)
        ? bindingOrders[groupIndex]
        : bindings.map { OrderedKeymapBinding(shortcut: $0.key, value: $0.value) }
      for orderedBinding in orderedBindings {
        let rawShortcut = orderedBinding.shortcut
        let rawValue = orderedBinding.value
        if let object = rawValue as? [String: Any] {
          if let trigger = try? parseBindingTrigger(rawShortcut),
            let group = leaderGroup(object, trigger: trigger, context: context)
          {
            leaderGroups.removeAll { $0.context == context && $0.sequence == group.sequence }
            leaderGroups.append(group)
          } else {
            diagnostics.append(
              warning(sourcePath: sourcePath, location: rawShortcut, summary: "Invalid leader group"))
          }
          continue
        }
        let trigger = try parseBindingTrigger(rawShortcut)
        let value = try parseBindingValue(rawValue, shortcut: rawShortcut)
        let key = BindingKey(context: context, trigger: trigger)

        if let existing = bindingsByKey[key] {
          diagnostics.append(
            ConfigurationDiagnostic(
              domain: .keymap,
              severity: .warning,
              recovery: .autoRecovered,
              sourcePath: sourcePath,
              location: rawShortcut,
              summary: existing.value == value
                ? "Duplicate keymap binding" : "Same keys bound twice, the last one is used"
            )
          )
          orderedKeys.removeAll { $0 == key }
        }

        bindingsByKey[key] = bindingEntry(context: context, trigger: trigger, value: value)
        orderedKeys.append(key)
      }
    }

    var keymap = IbudoKeymap(bindingEntries: orderedKeys.compactMap { bindingsByKey[$0] })
    keymap.leaderGroups = leaderGroups
    return (keymap, diagnostics)
  }

  /// `"<leader> p": { "group": "New Pane" }` names the `p` prefix in next-key hints.
  private func leaderGroup(
    _ object: [String: Any], trigger: KeymapBindingTrigger, context: KeymapContext
  ) -> LeaderKeymapGroup? {
    guard case .leaderSequence(let sequence) = trigger, object.count == 1,
      let name = (object["group"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty
    else { return nil }
    return LeaderKeymapGroup(context: context, sequence: sequence, name: name)
  }

  private func warning(sourcePath: String, location: String, summary: String)
    -> ConfigurationDiagnostic
  {
    ConfigurationDiagnostic(
      domain: .keymap, severity: .warning, recovery: .autoRecovered, sourcePath: sourcePath,
      location: location, summary: summary)
  }

  private func bindingEntry(
    context: KeymapContext,
    trigger: KeymapBindingTrigger,
    value: KeymapBindingValue
  ) -> KeymapBindingEntry {
    switch trigger {
    case .shortcut(let shortcut):
      .regular(KeymapBinding(context: context, shortcut: shortcut, value: value))
    case .leaderSequence(let sequence):
      .leader(LeaderKeymapBinding(context: context, sequence: sequence, value: value))
    }
  }

  private func parseBindingTrigger(_ rawShortcut: String) throws -> KeymapBindingTrigger {
    let trimmed = rawShortcut.trimmingCharacters(in: .whitespacesAndNewlines)
    let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)

    if tokens.first == "<leader>" {
      return .leaderSequence(
        try parseLeaderSequence(tokens: Array(tokens.dropFirst()), rawKey: rawShortcut))
    }

    if tokens.count > 1 || tokens.contains("<leader>") {
      throw KeymapValidationError(location: rawShortcut, summary: "Invalid keymap binding trigger")
    }

    return .shortcut(try parseShortcut(rawShortcut))
  }

  private func parseLeaderSequence(tokens: [String], rawKey: String) throws -> LeaderSequence {
    guard (1...2).contains(tokens.count) else {
      throw KeymapValidationError(location: rawKey, summary: "Invalid leader binding sequence")
    }

    return LeaderSequence(
      keys: try tokens.map { token in
        guard let components = Shortcut.components(from: token), components.modifiers.isEmpty else {
          throw KeymapValidationError(location: rawKey, summary: "Invalid leader binding key")
        }

        let key = ShortcutKeyName.canonicalKey(for: components.key)
        guard ShortcutKeyName.isSupportedShortcutKey(key), key != ShortcutKeyName.escape else {
          throw KeymapValidationError(location: rawKey, summary: "Invalid leader binding key")
        }
        return key
      })
  }

  private func parseShortcut(_ rawShortcut: String) throws -> Shortcut {
    do {
      return try RegularShortcutParser.parse(rawShortcut)
    } catch let error as RegularShortcutValidationError {
      throw KeymapValidationError(location: rawShortcut, summary: error.summary)
    } catch {
      throw KeymapValidationError(location: rawShortcut, summary: "Invalid keybinding")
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
      let actionID = array[0] as? String, !actionID.isEmpty
    {
      guard let payloadObject = array[1] as? [String: Any] else {
        throw KeymapValidationError(
          location: shortcut, summary: "Parameterized binding payload must be an object")
      }
      return .action(
        ActionID(actionID), payload: try parsePayload(payloadObject, shortcut: shortcut))
    }

    throw KeymapValidationError(location: shortcut, summary: "Invalid keymap binding")
  }

  private func parsePayload(_ payloadObject: [String: Any], shortcut: String) throws -> [String:
    ActionPayload]
  {
    var payload: [String: ActionPayload] = [:]

    for (key, value) in payloadObject {
      switch value {
      case let string as String:
        payload[key] = .string(string)
      case let number as NSNumber where !Self.isBooleanNumber(number):
        payload[key] = .number(number.doubleValue)
      case let bool as Bool:
        payload[key] = .bool(bool)
      case let number as NSNumber:
        payload[key] = .bool(number.boolValue)
      case _ as NSNull:
        payload[key] = .null
      default:
        throw KeymapValidationError(location: shortcut, summary: "Unsupported keymap payload value")
      }
    }

    return payload
  }

  private static func isBooleanNumber(_ number: NSNumber) -> Bool {
    CFGetTypeID(number) == CFBooleanGetTypeID()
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
  let trigger: KeymapBindingTrigger
}

struct OrderedKeymapBinding {
  let shortcut: String
  let value: Any
}

struct OrderedKeymapBindingReader {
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
    guard peek() == "{" else { return try parseGroups() }
    try consume("{")
    var orders: [[OrderedKeymapBinding]] = []
    skipWhitespace()
    while peek() != "}" {
      let key = try parseString()
      skipWhitespace()
      try consume(":")
      skipWhitespace()
      if key == "keymap" {
        orders = try parseGroups()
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
    return orders
  }

  private mutating func parseGroups() throws -> [[OrderedKeymapBinding]] {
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
    while let character = peek(), character != ",", character != "}", character != "]",
      !character.isWhitespace
    {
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

  /// Decodes the string as JSON does: the same escapes, and a raw control character or a
  /// lone surrogate is an error.
  private mutating func parseString() throws -> String {
    try consume("\"")

    var decoded = String.UnicodeScalarView()
    while let character = peek() {
      advance()

      if character == "\"" {
        return String(decoded)
      }
      if character == "\\" {
        decoded.append(try parseEscape())
        continue
      }
      if character.unicodeScalars.contains(where: { $0.value < 0x20 }) {
        throw Self.invalid()
      }
      decoded.append(contentsOf: character.unicodeScalars)
    }

    throw Self.invalid()
  }

  /// The scalar after a backslash, which `parseString` has already consumed.
  private mutating func parseEscape() throws -> Unicode.Scalar {
    guard let escape = peek() else { throw Self.invalid() }
    advance()
    switch escape {
    case "\"": return "\""
    case "\\": return "\\"
    case "/": return "/"
    case "b": return "\u{08}"
    case "f": return "\u{0C}"
    case "n": return "\n"
    case "r": return "\r"
    case "t": return "\t"
    case "u":
      let unit = try parseHexUnit()
      switch unit {
      case 0xD800...0xDBFF:
        // A high surrogate must be followed by a low one.
        guard peek() == "\\" else { throw Self.invalid() }
        advance()
        guard peek() == "u" else { throw Self.invalid() }
        advance()
        let low = try parseHexUnit()
        guard (0xDC00...0xDFFF).contains(low),
          let scalar = Unicode.Scalar(0x10000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(low) - 0xDC00))
        else { throw Self.invalid() }
        return scalar
      case 0xDC00...0xDFFF:
        throw Self.invalid()
      default:
        guard let scalar = Unicode.Scalar(UInt32(unit)) else { throw Self.invalid() }
        return scalar
      }
    default:
      throw Self.invalid()
    }
  }

  private mutating func parseHexUnit() throws -> UInt16 {
    var value: UInt16 = 0
    for _ in 0..<4 {
      // `hexDigitValue` alone would also take fullwidth digits.
      guard let character = peek(), character.isASCII, let digit = character.hexDigitValue else {
        throw Self.invalid()
      }
      value = value << 4 | UInt16(digit)
      advance()
    }
    return value
  }

  private static func invalid() -> KeymapValidationError {
    KeymapValidationError(location: nil, summary: "Invalid JSONC keymap")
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
