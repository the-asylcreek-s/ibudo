public struct IbudoKeymap: Equatable, Sendable {
  private var storedBindingEntries: [KeymapBindingEntry]
  /// Names shown for leader prefixes in the next-key hints.
  public var leaderGroups: [LeaderKeymapGroup] = []

  public var bindings: [KeymapBinding] {
    get { storedBindingEntries.compactMap(\.regularBinding) }
    set { storedBindingEntries = newValue.map(KeymapBindingEntry.regular) }
  }

  public var leaderBindings: [LeaderKeymapBinding] {
    get { storedBindingEntries.compactMap(\.leaderBinding) }
    set {
      storedBindingEntries = Self.replacingLeaderBindings(
        in: storedBindingEntries,
        with: newValue
      )
    }
  }

  public var bindingEntries: [KeymapBindingEntry] {
    get { storedBindingEntries }
    set { storedBindingEntries = newValue }
  }

  public init(bindings: [KeymapBinding]) {
    storedBindingEntries = bindings.map(KeymapBindingEntry.regular)
  }

  public init(bindingEntries: [KeymapBindingEntry]) {
    storedBindingEntries = bindingEntries
  }

  private static func replacingLeaderBindings(
    in entries: [KeymapBindingEntry],
    with leaderBindings: [LeaderKeymapBinding]
  ) -> [KeymapBindingEntry] {
    var replacementIndex = 0
    var replacedEntries: [KeymapBindingEntry] = []

    for entry in entries {
      switch entry {
      case .regular:
        replacedEntries.append(entry)
      case .leader:
        if replacementIndex < leaderBindings.count {
          replacedEntries.append(.leader(leaderBindings[replacementIndex]))
          replacementIndex += 1
        }
      }
    }

    replacedEntries.append(
      contentsOf: leaderBindings.dropFirst(replacementIndex).map(KeymapBindingEntry.leader))
    return replacedEntries
  }
}

public struct KeymapBinding: Equatable, Sendable {
  public let context: KeymapContext
  public let shortcut: Shortcut
  public let value: KeymapBindingValue

  public init(context: KeymapContext, shortcut: Shortcut, value: KeymapBindingValue) {
    self.context = context
    self.shortcut = shortcut
    self.value = value
  }
}

public struct LeaderKeymapBinding: Equatable, Sendable {
  public let context: KeymapContext
  public let sequence: LeaderSequence
  public let value: KeymapBindingValue

  public init(context: KeymapContext, sequence: LeaderSequence, value: KeymapBindingValue) {
    self.context = context
    self.sequence = sequence
    self.value = value
  }
}

public struct LeaderKeymapGroup: Equatable, Sendable {
  public let context: KeymapContext
  public let sequence: LeaderSequence
  public let name: String

  public init(context: KeymapContext, sequence: LeaderSequence, name: String) {
    self.context = context
    self.sequence = sequence
    self.name = name
  }
}

public struct LeaderSequence: Equatable, Hashable, Sendable {
  public let keys: [String]

  public init(keys: [String]) {
    self.keys = keys
  }
}

public enum KeymapBindingTrigger: Equatable, Hashable, Sendable {
  case shortcut(Shortcut)
  case leaderSequence(LeaderSequence)
}

public enum KeymapBindingEntry: Equatable, Sendable {
  case regular(KeymapBinding)
  case leader(LeaderKeymapBinding)

  public var context: KeymapContext {
    switch self {
    case .regular(let binding):
      binding.context
    case .leader(let binding):
      binding.context
    }
  }

  public var trigger: KeymapBindingTrigger {
    switch self {
    case .regular(let binding):
      .shortcut(binding.shortcut)
    case .leader(let binding):
      .leaderSequence(binding.sequence)
    }
  }

  public var value: KeymapBindingValue {
    switch self {
    case .regular(let binding):
      binding.value
    case .leader(let binding):
      binding.value
    }
  }

  public var regularBinding: KeymapBinding? {
    switch self {
    case .regular(let binding):
      binding
    case .leader:
      nil
    }
  }

  public var leaderBinding: LeaderKeymapBinding? {
    switch self {
    case .regular:
      nil
    case .leader(let binding):
      binding
    }
  }
}

public enum KeymapContext: String, CaseIterable, Sendable {
  case workspace = "Workspace"
  case workspaceTab = "WorkspaceTab"
  case pane = "Pane"
  case terminalPane = "TerminalPane"
  case sshPane = "SshPane"
  case browserPane = "BrowserPane"
  case filePreviewPane = "FilePreviewPane"
  case diffPane = "DiffPane"
  case gitPanel = "GitPanel"
  case fileTreePanel = "FileTreePanel"
  case snippetsPanel = "SnippetsPanel"
  case composer = "Composer"
  case floatingPane = "FloatingPane"
  case popup = "Popup"
  case settings = "Settings"
  case commandPalette = "CommandPalette"

  /// The floating pane and a popup are windows of their own. They look a key up here first, and the
  /// leader key never starts in them.
  public var isPaneWindow: Bool { self == .floatingPane || self == .popup }

  /// Bindings in overlapping contexts can fire for the same key.
  public func overlaps(_ other: KeymapContext) -> Bool {
    if isPaneWindow || other.isPaneWindow { return self == other }
    return self == other || self == .workspace || other == .workspace
      || self == .workspaceTab || other == .workspaceTab
  }
}

public struct Shortcut: Equatable, Hashable, Sendable {
  public let normalized: String

  public init(_ rawValue: String) {
    guard let components = Self.components(from: rawValue) else {
      normalized = rawValue.lowercased()
      return
    }

    let modifiers = ShortcutModifierName.sorted(
      components.modifiers.map { ShortcutModifierName.canonicalModifier(for: $0) ?? $0 })
    normalized = (modifiers + [ShortcutKeyName.canonicalKey(for: components.key)]).joined(
      separator: "-")
  }

  public static func components(from rawValue: String) -> (modifiers: [String], key: String)? {
    let lowercased = rawValue.lowercased()
    if lowercased == "-" {
      return ([], "-")
    }

    if lowercased.hasSuffix("--") {
      let modifierSource = String(lowercased.dropLast(2))
      let modifiers =
        modifierSource.isEmpty
        ? []
        : modifierSource.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
      guard !modifiers.contains("") else {
        return nil
      }
      return (modifiers, "-")
    }

    let parts = lowercased.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
    guard !parts.contains(""), let key = parts.last, !key.isEmpty else {
      return nil
    }

    return (Array(parts.dropLast()), key)
  }
}

public enum ShortcutModifierName {
  public static let command = "cmd"
  public static let control = "ctrl"
  public static let option = "option"
  public static let shift = "shift"

  public static func canonicalModifier(for modifier: String) -> String? {
    switch modifier {
    case command, "command":
      return command
    case control, "control":
      return control
    case option, "opt", "alt":
      return option
    case shift:
      return shift
    default:
      return nil
    }
  }

  public static func orderedNames(
    command: Bool,
    control: Bool,
    option: Bool,
    shift: Bool
  ) -> [String] {
    [
      command ? Self.command : nil,
      control ? Self.control : nil,
      option ? Self.option : nil,
      shift ? Self.shift : nil,
    ].compactMap { $0 }
  }

  public static func sorted(_ modifiers: [String]) -> [String] {
    modifiers.sorted { modifierRank($0) < modifierRank($1) }
  }

  public static func modifierRank(_ modifier: String) -> Int {
    switch modifier {
    case command:
      return 0
    case control:
      return 1
    case option:
      return 2
    case shift:
      return 3
    default:
      return Int.max
    }
  }
}

public enum ShortcutKeyName {
  public static let tab = "tab"
  public static let returnKey = "return"
  public static let enter = "enter"
  public static let escape = "escape"
  public static let backspace = "backspace"
  public static let delete = "delete"
  public static let space = "space"
  public static let leftArrow = "left"
  public static let rightArrow = "right"
  public static let upArrow = "up"
  public static let downArrow = "down"

  public static let keyNamesByKeyCode: [UInt16: String] = [
    36: returnKey,
    76: returnKey,
    49: space,
    48: tab,
    51: backspace,
    53: escape,
    117: delete,
    123: leftArrow,
    124: rightArrow,
    125: downArrow,
    126: upArrow,
  ]

  public static let baseKeyNamesByKeyCode: [UInt16: String] = [
    0: "a",
    1: "s",
    2: "d",
    3: "f",
    4: "h",
    5: "g",
    6: "z",
    7: "x",
    8: "c",
    9: "v",
    11: "b",
    12: "q",
    13: "w",
    14: "e",
    15: "r",
    16: "y",
    17: "t",
    18: "1",
    19: "2",
    20: "3",
    21: "4",
    22: "6",
    23: "5",
    24: "=",
    25: "9",
    26: "7",
    27: "-",
    28: "8",
    29: "0",
    30: "]",
    31: "o",
    32: "u",
    33: "[",
    34: "i",
    35: "p",
    37: "l",
    38: "j",
    39: "'",
    40: "k",
    41: ";",
    42: "\\",
    43: ",",
    44: "/",
    45: "n",
    46: "m",
    47: ".",
    50: "`",
    65: ".",
    67: "*",
    69: "+",
    75: "/",
    78: "-",
    81: "=",
    82: "0",
    83: "1",
    84: "2",
    85: "3",
    86: "4",
    87: "5",
    88: "6",
    89: "7",
    91: "8",
    92: "9",
  ]

  public static let controlKeys: Set<String> = [
    tab,
    returnKey,
    escape,
    backspace,
    delete,
    space,
    leftArrow,
    rightArrow,
    upArrow,
    downArrow,
  ]

  public static let nativeTextInputOwnedShortcuts: Set<Shortcut> = Set([
    Shortcut(leftArrow),
    Shortcut(rightArrow),
    Shortcut(upArrow),
    Shortcut(downArrow),
    Shortcut(backspace),
    Shortcut(delete),
    Shortcut(returnKey),
    Shortcut(tab),
    Shortcut(escape),
    Shortcut("cmd-a"),
    Shortcut("cmd-c"),
    Shortcut("cmd-v"),
    Shortcut("cmd-x"),
    Shortcut("cmd-z"),
    Shortcut("cmd-shift-z"),
  ]).union(nativeTextNavigationShortcuts)
    .union(nativeTextDeletionShortcuts)

  public static func canonicalKey(for key: String) -> String {
    switch key {
    case enter:
      return returnKey
    default:
      return key
    }
  }

  public static func keyName(forKeyCode keyCode: UInt16) -> String? {
    keyNamesByKeyCode[keyCode]
  }

  public static func baseKeyName(forKeyCode keyCode: UInt16) -> String? {
    baseKeyNamesByKeyCode[keyCode]
  }

  public static func isSupportedShortcutKey(_ key: String) -> Bool {
    let canonicalKey = canonicalKey(for: key)
    return isPrintableShortcutKey(canonicalKey) || controlKeys.contains(canonicalKey)
  }

  public static func requiresModifier(_ key: String) -> Bool {
    !controlKeys.contains(canonicalKey(for: key))
  }

  public static func isPrintableShortcutKey(_ key: String) -> Bool {
    let scalars = Array(key.unicodeScalars)
    guard scalars.count == 1 else {
      return false
    }
    return (0x21...0x7E).contains(Int(scalars[0].value))
  }

  private static let nativeTextNavigationShortcuts: Set<Shortcut> = {
    let arrows = [leftArrow, rightArrow, upArrow, downArrow]
    let modifierGroups = [
      "",
      "shift",
      "cmd",
      "cmd-shift",
      "option",
      "option-shift",
    ]

    return Set(
      modifierGroups.flatMap { modifier in
        arrows.map { arrow in
          Shortcut(modifier.isEmpty ? arrow : "\(modifier)-\(arrow)")
        }
      })
  }()

  private static let nativeTextDeletionShortcuts: Set<Shortcut> = {
    let deletionKeys = [backspace, delete]
    let modifierGroups = [
      "",
      "shift",
      "cmd",
      "cmd-shift",
      "option",
      "option-shift",
    ]

    return Set(
      modifierGroups.flatMap { modifier in
        deletionKeys.map { key in
          Shortcut(modifier.isEmpty ? key : "\(modifier)-\(key)")
        }
      })
  }()
}

public enum KeymapBindingValue: Equatable, Sendable {
  case disabled
  case action(ActionID, payload: [String: ActionPayload])

  public var actionID: ActionID? {
    switch self {
    case .disabled:
      nil
    case .action(let actionID, _):
      actionID
    }
  }

  public var payload: [String: ActionPayload] {
    switch self {
    case .disabled:
      [:]
    case .action(_, let payload):
      payload
    }
  }
}
