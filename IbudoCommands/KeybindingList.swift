import IbudoCore

/// The page's sections, in the order they show.
public enum KeybindingTopic: String, CaseIterable, Sendable {
  case palette = "Palette"
  case workspaces = "Workspaces"
  case tabs = "Tabs"
  case panes = "Panes"
  case terminal = "Terminal"
  case programs = "Programs"
  case sendKeys = "Send keys"
  case browser = "Browser"
  case composer = "Composer"
  case files = "Files"
  case filePreview = "File preview"
  case git = "Git"
  case snippets = "Snippets"
  case ssh = "SSH"
  case editor = "Editor"
  case ibudo = "ibùdó"

  init(_ actionID: ActionID) {
    switch actionID.rawValue.prefix(while: { $0 != "." }) {
    case "command_palette", "palette": self = .palette
    case "workspace": self = .workspaces
    case "workspace_tab": self = .tabs
    case "pane": self = .panes
    case "terminal", "popup": self = .terminal
    case "program": self = .programs
    case "input": self = .sendKeys
    case "browser": self = .browser
    case "composer": self = .composer
    case "file_tree": self = .files
    case "file_preview": self = .filePreview
    case "git", "github": self = .git
    case "snippet", "snippets": self = .snippets
    case "ssh", "ssh_profile", "transfer": self = .ssh
    case "tool": self = .editor
    default: self = .ibudo
    }
  }
}

extension KeymapContext {
  /// What the Keybindings page calls this context.
  public var placeName: String {
    switch self {
    case .workspace, .workspaceTab: "Everywhere"
    case .pane: "Panes"
    case .terminalPane: "Terminals"
    case .sshPane: "SSH terminals"
    case .browserPane: "Browser"
    case .filePreviewPane: "File previews"
    case .diffPane: "Diffs"
    case .composer: "Composer"
    case .floatingPane: "Floating pane"
    case .popup: "Popups"
    case .gitPanel: "Git panel"
    case .fileTreePanel: "Files panel"
    case .snippetsPanel: "Snippets panel"
    case .settings: "Settings"
    case .commandPalette: "Command palette"
    }
  }

  /// Where an action finds what it acts on.
  static func places(for actionID: ActionID) -> [KeymapContext] {
    let everyPane: [KeymapContext] = [
      .workspace, .pane, .terminalPane, .sshPane, .browserPane, .filePreviewPane, .diffPane,
    ]
    // These two open a pane, so they need none.
    if ["browser.open_url", "file_preview.choose_local_file"].contains(actionID) {
      return everyPane
    }
    if actionID.rawValue.hasPrefix("git.diff_pane.") { return [.diffPane] }
    if ["popup.open", "popup.minimise", "terminal.new_floating_pane"].contains(actionID) {
      return [.workspace]
    }
    if actionID == "popup.put_back" { return [.popup] }
    if actionID == "terminal.close_floating_pane"
      || actionID.rawValue.hasPrefix("terminal.dock_floating_pane")
    {
      return [.floatingPane]
    }
    return switch actionID.rawValue.prefix(while: { $0 != "." }) {
    case "input": [.terminalPane, .sshPane]
    case "browser": [.browserPane]
    case "file_preview": [.filePreviewPane]
    case "file_tree": [.fileTreePanel]
    case "ssh_profile": [.sshPane]
    case "ssh" where ["ssh.reconnect_pane", "ssh.retry_remote_helper"].contains(actionID):
      [.sshPane]
    case "composer": everyPane + [.composer]
    case "git", "github": everyPane + [.gitPanel]
    case "snippet", "snippets": everyPane + [.snippetsPanel]
    default: everyPane
    }
  }

  /// Whether an action works in the floating pane or a popup, on its terminal or on the window.
  func runs(_ actionID: ActionID) -> Bool {
    actionID == "input.send_key"
      || (self == .popup
        ? actionID.rawValue.hasPrefix("popup.") : Self.places(for: actionID) == [.floatingPane])
  }
}

/// Why a keybinding in the file does nothing.
public enum KeybindingProblem: Equatable, Sendable {
  /// Settings or the command palette, which the file accepts but never look keys up in.
  case deadPlace(KeymapContext)
  /// A leader sequence for the floating pane or a popup.
  case deadLeader(KeymapContext)
  /// An action of the main window, in the floating pane or a popup.
  case deadAction(KeymapContext)
  case unknownAction(ActionID)
  case wrongDetails
  case ineligibleAction
  case sameKeys(as: String)
  case isLeaderKey(String)
  case leaderKeyAlsoRuns(leader: String, title: String)

  var message: String {
    switch self {
    case .deadPlace(.commandPalette): "keybindings don't work in the command palette"
    case .deadPlace: "keybindings don't work in Settings"
    case .deadLeader(.popup): "leader keys don't work in a popup"
    case .deadLeader: "leader keys don't work in the floating pane"
    case .deadAction(.popup): "this action doesn't work in a popup"
    case .deadAction: "this action doesn't work in the floating pane"
    case .unknownAction(let id): "ibùdó has no action called \(id.rawValue)"
    case .wrongDetails: "its details are wrong"
    case .ineligibleAction: "this action can't have a keybinding"
    case .sameKeys(let title): "same keys as \(title)"
    case .isLeaderKey(let leader): "\(leader) is the leader key"
    case .leaderKeyAlsoRuns(let leader, let title): "\(leader) also runs \(title)"
    }
  }
}

public struct KeybindingRow: Identifiable, Equatable, Sendable {
  public let id: String
  /// The canonical ID, even when the entries use a deprecated one.
  public let actionID: ActionID
  public let title: String
  public let topic: KeybindingTopic
  /// The keybinding as it stands in the keymap. Nil for an action without one.
  public let entry: KeymapBindingEntry?
  /// What a new keybinding on this row runs.
  let value: KeymapBindingValue
  /// More words to find the action by.
  let keywords: [String]
  public let problem: KeybindingProblem?

  public var context: KeymapContext? { entry?.context }

  /// The places to offer, with the one the keybinding has when a file puts it somewhere else.
  public func places(with current: KeymapContext) -> [KeymapContext] {
    let places = KeymapContext.places(for: actionID)
    return places.contains { $0.placeName == current.placeName } ? places : places + [current]
  }

  /// Whether the page says that a keybinding works in `place`. An action's only place goes without
  /// saying.
  public func shows(_ place: KeymapContext) -> Bool { places(with: place).count > 1 }

  /// Where a new keybinding starts out.
  public var defaultPlace: KeymapContext {
    let places = KeymapContext.places(for: actionID)
    return switch topic {
    case .panes: .pane
    case .composer: .composer
    default: places[0]
    }
  }

  public var problemText: String? { problem.map { "Not working: \($0.message)" } }

  public func display(leader: ConfiguredLeaderShortcut?) -> ShortcutDisplay? {
    entry.map { ShortcutDisplay(trigger: $0.trigger, leader: leader) }
  }

  /// The key an `input.send_key` row sends, unless its line has none that can be read.
  public var sentKey: InputKeyStroke? {
    keySent(by: actionID, value.payload)
  }

  /// The title, with a sent key in words.
  public var spokenTitle: String {
    sentKey.map { "Send \(ShortcutDisplay(sending: $0).spokenText)" } ?? title
  }

  public func accessibilityLabel(leader: ConfiguredLeaderShortcut?) -> String {
    guard let context, let display = display(leader: leader) else {
      return "\(spokenTitle), no keybinding"
    }
    return [spokenTitle, context.placeName, display.spokenText, problemText]
      .compactMap { $0 }.joined(separator: ", ")
  }
}

/// The Keybindings page's rows, made from the running keymap.
public struct KeybindingList: Sendable {
  /// Every row, whatever the page's filter and search show.
  let rows: [KeybindingRow]
  let programs: [TerminalProgram]

  public init(
    keymap: IbudoKeymap, registry: ActionRegistry, programs: [TerminalProgram] = [],
    diagnostics: [ShortcutResolutionDiagnostic] = [], conflicts: [ShortcutConflictDiagnostic] = []
  ) {
    let live = Self.liveEntries(in: keymap, registry: registry)
    let problems = Self.problems(
      in: live, registry: registry, programs: programs, diagnostics: diagnostics,
      conflicts: conflicts)
    self.programs = programs

    func row(
      _ actionID: ActionID, id: String, title: String, entry: KeymapBindingEntry? = nil,
      value: KeymapBindingValue, problem: KeybindingProblem? = nil
    ) -> KeybindingRow {
      let command = Self.programIndex(actionID, value.payload, in: programs)
        .map { programs[$0].command }
      return KeybindingRow(
        id: "\(actionID.rawValue)\(id)", actionID: actionID, title: title,
        topic: registry.contains(id: actionID) ? KeybindingTopic(actionID) : .ibudo,
        entry: entry, value: value,
        keywords: (registry.descriptor(for: actionID)?.keywords ?? [])
          + [command].compactMap { $0 },
        problem: problem)
    }

    let bound = live.map { entry in
      row(
        entry.actionID, id: "|\(entry.slot.name)",
        title: Self.title(of: entry, registry: registry, programs: programs),
        entry: entry.entry, value: entry.entry.value, problem: problems[entry.slot])
    }
    let boundIDs = Set(live.map(\.actionID))
    let unbound = registry.allDescriptors().filter {
      ShortcutKeymapEligibility.runsWithoutDetails($0) && !boundIDs.contains($0.id)
    }.map { row($0.id, id: "", title: $0.title, value: .action($0.id, payload: [:])) }
    let unboundNumbers = Self.numbers.filter { registry.contains(id: $0.key) }
      .flatMap { actionID, numbers in
        numbers.filter { number in
          !live.contains {
            $0.actionID == actionID && Self.number(actionID, $0.entry.value.payload) == number
          }
        }.map { number in
          row(
            actionID, id: "|\(number)", title: Self.title(actionID, number: number),
            value: .action(actionID, payload: ["index": .number(Double(number))]))
        }
      }

    let unboundPrograms = programs.compactMap { program -> KeybindingRow? in
      let payload: [String: ActionPayload] = ["program": .string(program.id)]
      guard
        !live.contains(where: {
          $0.actionID == "program.open" && $0.entry.value.payload == payload
        })
      else { return nil }
      return row(
        "program.open", id: "|\(program.id)",
        title: Self.title(
          "program.open", payload: payload, registry: registry, programs: programs),
        value: .action("program.open", payload: payload))
    }

    // An action's keybindings keep the order of the file, or of their numbers or programs.
    func order(_ row: KeybindingRow) -> Int {
      if row.actionID == "program.open" {
        return Self.programIndex(row.actionID, row.value.payload, in: programs) ?? .max
      }
      return Self.number(row.actionID, row.value.payload).map { $0 == 0 ? .max : $0 } ?? 0
    }
    rows = (bound + unbound + unboundNumbers + unboundPrograms).enumerated().sorted {
      ($0.element.actionID.rawValue, order($0.element), $0.offset)
        < ($1.element.actionID.rawValue, order($1.element), $1.offset)
    }.map(\.element)
  }

  /// The numbers an action takes. Each has a row of its own, and 0 is the last tab.
  private static let numbers: [ActionID: [Int]] = [
    "workspace_tab.goto": Array(0...9),
    "pane.focus_in_slot": Array(1...9),
  ]

  static func number(_ actionID: ActionID, _ payload: [String: ActionPayload]) -> Int? {
    guard numbers[actionID] != nil, case .number(let number) = payload["index"] else { return nil }
    return Int(exactly: number)
  }

  private static func programIndex(
    _ actionID: ActionID, _ payload: [String: ActionPayload], in programs: [TerminalProgram]
  ) -> Int? {
    guard actionID == "program.open" else { return nil }
    return programs.firstIndex { payload["program"] == .string($0.id) }
  }

  private static func title(_ actionID: ActionID, number: Int) -> String {
    if actionID == "pane.focus_in_slot" { return "Go to Pane \(number) in Current Slot" }
    return number == 0 ? "Go to Last Tab" : "Go to Tab \(number)"
  }

  /// What the running map keeps: the last entry for each place and trigger, unless it is `null`.
  static func liveEntries(in keymap: IbudoKeymap, registry: ActionRegistry) -> [LiveEntry] {
    var last: [Slot: Int] = [:]
    for (position, entry) in keymap.bindingEntries.enumerated() {
      last[Slot(context: entry.context, trigger: entry.trigger)] = position
    }
    return keymap.bindingEntries.enumerated().compactMap { position, entry in
      let slot = Slot(context: entry.context, trigger: entry.trigger)
      guard last[slot] == position, let actionID = entry.value.actionID else { return nil }
      return LiveEntry(
        position: position, slot: slot, entry: entry,
        actionID: registry.canonicalID(for: actionID))
    }
  }

  static func title(
    of entry: LiveEntry, registry: ActionRegistry, programs: [TerminalProgram]
  ) -> String {
    title(
      entry.actionID, payload: entry.entry.value.payload, registry: registry, programs: programs)
  }

  /// What a run of an action with these details is called.
  public static func title(
    _ actionID: ActionID, payload: [String: ActionPayload], registry: ActionRegistry,
    programs: [TerminalProgram]
  ) -> String {
    if let number = number(actionID, payload) {
      return title(actionID, number: number)
    }
    if let key = keySent(by: actionID, payload) {
      return "Send \(ShortcutDisplay(sending: key).keysText)"
    }
    if actionID == "program.open", case .string(let id)? = payload["program"] {
      let index = programIndex(actionID, payload, in: programs)
      let name = index.map { programs[$0].name } ?? id
      guard case .string(let raw)? = payload["place"],
        let place = TerminalProgram.Place(rawValue: raw)
      else { return "Open \(name)" }
      return "Open \(name) (\(place.title))"
    }
    return registry.descriptor(for: actionID)?.title ?? actionID.rawValue
  }

  /// The first reason found for an entry wins.
  private static func problems(
    in live: [LiveEntry], registry: ActionRegistry, programs: [TerminalProgram],
    diagnostics: [ShortcutResolutionDiagnostic], conflicts: [ShortcutConflictDiagnostic]
  ) -> [Slot: KeybindingProblem] {
    let entries = Dictionary(uniqueKeysWithValues: live.map { ($0.slot, $0) })
    var problems: [Slot: KeybindingProblem] = [:]
    func mark(_ slot: Slot, _ problem: KeybindingProblem) {
      if problems[slot] == nil { problems[slot] = problem }
    }
    func title(_ slot: Slot, _ actionID: ActionID) -> String {
      entries[slot].map { Self.title(of: $0, registry: registry, programs: programs) }
        ?? actionID.rawValue
    }

    for diagnostic in diagnostics {
      let found: (Slot, KeybindingProblem)? =
        switch diagnostic {
        case .unknownActionID(let id, let context, let shortcut):
          (Slot(context: context, trigger: .shortcut(shortcut)), .unknownAction(id))
        case .unknownLeaderActionID(let id, let context, let sequence):
          (Slot(context: context, trigger: .leaderSequence(sequence)), .unknownAction(id))
        case .invalidPayload(_, let context, let shortcut, _):
          (Slot(context: context, trigger: .shortcut(shortcut)), .wrongDetails)
        case .invalidLeaderPayload(_, let context, let sequence, _):
          (Slot(context: context, trigger: .leaderSequence(sequence)), .wrongDetails)
        case .ineligibleActionID(_, let context, let shortcut):
          (Slot(context: context, trigger: .shortcut(shortcut)), .ineligibleAction)
        case .ineligibleLeaderActionID(_, let context, let sequence):
          (Slot(context: context, trigger: .leaderSequence(sequence)), .ineligibleAction)
        case .deprecatedAlias, .deprecatedLeaderAlias: nil
        }
      guard let (slot, problem) = found,
        entries[slot]?.actionID == registry.canonicalID(for: diagnostic.actionID)
      else { continue }
      mark(slot, problem)
    }
    for entry in live
    where entry.slot.context == .settings || entry.slot.context == .commandPalette {
      mark(entry.slot, .deadPlace(entry.slot.context))
    }
    for entry in live where entry.entry.isDeadLeader {
      mark(entry.slot, .deadLeader(entry.slot.context))
    }
    for entry in live
    where entry.slot.context.isPaneWindow && !entry.slot.context.runs(entry.actionID) {
      mark(entry.slot, .deadAction(entry.slot.context))
    }
    for conflict in conflicts {
      switch conflict {
      case .conflict(let shortcut, let leftContext, let rightContext, let leftID, let rightID):
        let left = Slot(context: leftContext, trigger: .shortcut(shortcut))
        let right = Slot(context: rightContext, trigger: .shortcut(shortcut))
        mark(left, .sameKeys(as: title(right, rightID)))
        mark(right, .sameKeys(as: title(left, leftID)))
      case .leaderConflict(let sequence, let leftContext, let rightContext, let leftID, let rightID):
        let left = Slot(context: leftContext, trigger: .leaderSequence(sequence))
        let right = Slot(context: rightContext, trigger: .leaderSequence(sequence))
        mark(left, .sameKeys(as: title(right, rightID)))
        mark(right, .sameKeys(as: title(left, leftID)))
      case .shortcutConflictWithConfiguredLeader(
        let shortcut, let context, let leaderContext, let actionID, _, let sequence):
        let keys = ShortcutDisplayLabel.keys(for: shortcut).joined()
        let regular = Slot(context: context, trigger: .shortcut(shortcut))
        mark(regular, .isLeaderKey(keys))
        mark(
          Slot(context: leaderContext, trigger: .leaderSequence(sequence)),
          .leaderKeyAlsoRuns(leader: keys, title: title(regular, actionID)))
      }
    }
    return problems
  }
}

struct Slot: Hashable {
  let context: KeymapContext
  let trigger: KeymapBindingTrigger

  var name: String {
    switch trigger {
    case .shortcut(let shortcut): "\(context.rawValue)|\(shortcut.normalized)"
    case .leaderSequence(let sequence):
      "\(context.rawValue)|\(ShortcutDisplayLabel.label(for: sequence))"
    }
  }
}

extension KeymapBindingEntry {
  var isDeadLeader: Bool {
    guard case .leaderSequence = trigger else { return false }
    return context.isPaneWindow
  }
}

struct LiveEntry {
  let position: Int
  let slot: Slot
  let entry: KeymapBindingEntry
  let actionID: ActionID
}

/// The key an `input.send_key` entry sends.
private func keySent(by actionID: ActionID, _ payload: [String: ActionPayload]) -> InputKeyStroke? {
  guard actionID == "input.send_key", case .string(let raw) = payload["key"] else { return nil }
  return InputKeyStroke(raw)
}
