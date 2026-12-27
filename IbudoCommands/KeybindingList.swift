import Foundation
import IbudoCore

public enum KeybindingFilter: Sendable {
  case withKeybinding
  case allActions
}

/// The page's sections, in the order they show.
public enum KeybindingTopic: String, CaseIterable, Sendable {
  case palette = "Palette"
  case workspaces = "Workspaces"
  case tabs = "Tabs"
  case panes = "Panes"
  case terminal = "Terminal"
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
    case "terminal": self = .terminal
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
    case .gitPanel: "Git panel"
    case .fileTreePanel: "Files panel"
    case .snippetsPanel: "Snippets panel"
    case .settings: "Settings"
    case .commandPalette: "Command palette"
    }
  }
}

/// Why a keybinding in the file does nothing.
public enum KeybindingProblem: Equatable, Sendable {
  /// Settings or the command palette, which the file accepts but never look keys up in.
  case deadPlace(KeymapContext)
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
  /// Nil for an action with no keybinding.
  public let context: KeymapContext?
  /// The entries as they stand in the keymap: one, a run of numbers, or none.
  public let entries: [KeymapBindingEntry]
  /// What a new keybinding on this row runs. The numbers of a 1–9 row are not in it.
  let value: KeymapBindingValue
  public let isNumbered: Bool
  public let problem: KeybindingProblem?
  /// Set when only some of a numbered row is broken.
  public let problemShortcut: Shortcut?

  public var problemText: String? {
    guard let problem else { return nil }
    guard let problemShortcut else { return "Not working: \(problem.message)" }
    let keys = ShortcutDisplayLabel.keys(for: problemShortcut).joined()
    return "\(keys) not working: \(problem.message)"
  }

  public func display(leader: ConfiguredLeaderShortcut?) -> ShortcutDisplay? {
    guard let first = entries.first, let last = entries.last else { return nil }
    let display = ShortcutDisplay(trigger: first.trigger, leader: leader)
    guard isNumbered, let low = first.value.payload["index"]?.integer,
      let high = last.value.payload["index"]?.integer
    else { return display }
    return ShortcutDisplay(strokes: [display.strokes[0].dropLast() + ["\(low)–\(high)"]])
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

public struct KeybindingSection: Identifiable, Equatable, Sendable {
  public let topic: KeybindingTopic
  public let rows: [KeybindingRow]
  public var id: KeybindingTopic { topic }
}

public struct KeybindingResults: Equatable, Sendable {
  public let sections: [KeybindingSection]
  /// Actions the search matches that only All actions shows.
  public let moreWithoutKeybinding: Int
}

/// The Keybindings page's rows, made from the running keymap.
public struct KeybindingList: Sendable {
  /// Every row, whatever the page's filter and search show.
  let rows: [KeybindingRow]

  /// What ⇧ with 1 to 9 types on a US keyboard.
  public static let usShiftedDigits = ["!", "@", "#", "$", "%", "^", "&", "*", "("]

  /// `shiftedDigits` is what ⇧ with 1 to 9 types on the keyboard in use.
  public init(
    keymap: IbudoKeymap, registry: ActionRegistry,
    diagnostics: [ShortcutResolutionDiagnostic] = [], conflicts: [ShortcutConflictDiagnostic] = [],
    shiftedDigits: [String] = usShiftedDigits
  ) {
    let live = Self.liveEntries(in: keymap, registry: registry)
    let problems = Self.problems(
      in: live, registry: registry, diagnostics: diagnostics, conflicts: conflicts)
    var built: [(position: Int, row: KeybindingRow)] = []

    func topic(_ actionID: ActionID) -> KeybindingTopic {
      registry.contains(id: actionID) ? KeybindingTopic(actionID) : .ibudo
    }

    func add(_ members: [LiveEntry], title: String, isNumbered: Bool) {
      let first = members[0]
      let broken = members.compactMap { member in
        problems[member.slot].map { (entry: member.entry, problem: $0) }
      }
      let partly = broken.count < members.count
      built.append(
        (
          members.map(\.position).min() ?? first.position,
          KeybindingRow(
            id: "\(first.actionID.rawValue)|\(first.slot.name)", actionID: first.actionID,
            title: title, topic: topic(first.actionID), context: first.slot.context,
            entries: members.map(\.entry), value: first.entry.value,
            isNumbered: isNumbered, problem: broken.first?.problem,
            problemShortcut: partly ? broken.first?.entry.regularBinding?.shortcut : nil)
        ))
    }

    var numbers: [NumberGroup: [(number: Int, entry: LiveEntry)]] = [:]
    for entry in live {
      guard let (number, group) = Self.number(of: entry, shiftedDigits: shiftedDigits) else {
        continue
      }
      numbers[group, default: []].append((number, entry))
    }
    var grouped: Set<Slot> = []
    for (group, members) in numbers {
      for run in Self.runs(members) where run.count >= 4 {
        let range = "\(run[0].number)–\(run[run.count - 1].number)"
        add(
          run.map(\.entry), title: "\(Self.numberedTitles[group.actionID] ?? "") \(range)",
          isNumbered: true)
        grouped.formUnion(run.map(\.entry.slot))
      }
    }
    for entry in live where !grouped.contains(entry.slot) {
      add([entry], title: Self.title(of: entry, registry: registry), isNumbered: false)
    }

    func addUnbound(
      _ actionID: ActionID, id: String, title: String, isNumbered: Bool,
      payload: [String: ActionPayload] = [:]
    ) {
      built.append(
        (
          Int.max,
          KeybindingRow(
            id: id, actionID: actionID, title: title, topic: topic(actionID), context: nil,
            entries: [], value: .action(actionID, payload: payload),
            isNumbered: isNumbered, problem: nil, problemShortcut: nil)
        ))
    }

    let bound = Set(live.map(\.actionID))
    for descriptor in registry.allDescriptors()
    where ShortcutKeymapEligibility.runsWithoutDetails(descriptor) && !bound.contains(descriptor.id)
    {
      addUnbound(
        descriptor.id, id: descriptor.id.rawValue, title: descriptor.title, isNumbered: false)
    }
    for (actionID, title) in Self.numberedTitles
    where registry.contains(id: actionID)
      && !built.contains(where: { $0.row.actionID == actionID && $0.row.isNumbered })
    {
      addUnbound(
        actionID, id: "\(actionID.rawValue)|1–9", title: "\(title) 1–9", isNumbered: true)
    }

    let goto: ActionID = "workspace_tab.goto"
    if registry.contains(id: goto) && !live.contains(where: Self.isLastTab) {
      addUnbound(
        goto, id: "\(goto.rawValue)|last", title: Self.lastTabTitle, isNumbered: false,
        payload: ["index": .number(0)])
    }

    rows = built.sorted {
      ($0.row.actionID.rawValue, $0.position) < ($1.row.actionID.rawValue, $1.position)
    }.map(\.row)
  }

  public func results(filter: KeybindingFilter, search: String) -> KeybindingResults {
    let query = search.trimmingCharacters(in: .whitespaces)
    let matching = rows.filter {
      query.isEmpty
        || "\($0.title) \($0.topic.rawValue) \($0.context?.placeName ?? "")"
          .localizedCaseInsensitiveContains(query)
    }
    let shown = filter == .allActions ? matching : matching.filter { $0.context != nil }
    var byTopic = Dictionary(grouping: shown, by: \.topic)
    // A key to send is added from its section, so the section shows with no rows too.
    if query.isEmpty || KeybindingTopic.sendKeys.rawValue.localizedCaseInsensitiveContains(query) {
      byTopic[.sendKeys] = byTopic[.sendKeys] ?? []
    }
    return KeybindingResults(
      sections: KeybindingTopic.allCases.compactMap { topic in
        byTopic[topic].map { KeybindingSection(topic: topic, rows: $0) }
      },
      moreWithoutKeybinding: query.isEmpty ? 0 : matching.count - shown.count)
  }

  static let numberedTitles: [ActionID: String] = [
    "workspace_tab.goto": "Go to Tab",
    "pane.focus_in_slot": "Focus Pane in Split",
  ]

  static let lastTabTitle = "Go to Last Tab"

  private static func isLastTab(_ entry: LiveEntry) -> Bool {
    isLastTab(entry.actionID, entry.entry.value.payload)
  }

  /// Go to Last Tab and Go to Tab 1–9 are one action, told apart by the number.
  static func isLastTab(_ actionID: ActionID, _ payload: [String: ActionPayload]) -> Bool {
    actionID == "workspace_tab.goto" && payload["index"] == .number(0)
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

  static func title(of entry: LiveEntry, registry: ActionRegistry) -> String {
    let payload = entry.entry.value.payload
    if isLastTab(entry) { return lastTabTitle }
    if let title = numberedTitles[entry.actionID], let index = payload["index"]?.integer {
      return "\(title) \(index)"
    }
    if let key = keySent(by: entry.actionID, payload) {
      return "Send \(ShortcutDisplay(sending: key).keysText)"
    }
    return registry.descriptor(for: entry.actionID)?.title ?? entry.actionID.rawValue
  }

  /// The number an entry can share a row under: its key is that digit, or with ⇧ the symbol
  /// the keyboard types for it.
  private static func number(of entry: LiveEntry, shiftedDigits: [String]) -> (Int, NumberGroup)? {
    let payload = entry.entry.value.payload
    guard numberedTitles[entry.actionID] != nil, payload.count == 1,
      let number = payload["index"]?.integer, (1...9).contains(number),
      let shortcut = entry.entry.regularBinding?.shortcut,
      let components = Shortcut.components(from: shortcut.normalized),
      components.key == String(number)
        || (components.modifiers.contains(ShortcutModifierName.shift)
          && components.key == shiftedDigits[number - 1])
    else { return nil }
    return (
      number,
      NumberGroup(
        actionID: entry.actionID, place: entry.slot.context.placeName,
        modifiers: components.modifiers)
    )
  }

  /// Consecutive numbers. A second entry for a number is left out, so it gets a row of its own.
  private static func runs(_ members: [(number: Int, entry: LiveEntry)])
    -> [[(number: Int, entry: LiveEntry)]]
  {
    var runs: [[(number: Int, entry: LiveEntry)]] = []
    for member in members.sorted(by: {
      ($0.number, $0.entry.position) < ($1.number, $1.entry.position)
    }) {
      switch runs.last?.last?.number {
      case member.number: continue
      case member.number - 1: runs[runs.count - 1].append(member)
      default: runs.append([member])
      }
    }
    return runs
  }

  /// The first reason found for an entry wins.
  private static func problems(
    in live: [LiveEntry], registry: ActionRegistry,
    diagnostics: [ShortcutResolutionDiagnostic], conflicts: [ShortcutConflictDiagnostic]
  ) -> [Slot: KeybindingProblem] {
    let entries = Dictionary(uniqueKeysWithValues: live.map { ($0.slot, $0) })
    var problems: [Slot: KeybindingProblem] = [:]
    func mark(_ slot: Slot, _ problem: KeybindingProblem) {
      if problems[slot] == nil { problems[slot] = problem }
    }
    func title(_ slot: Slot, _ actionID: ActionID) -> String {
      entries[slot].map { Self.title(of: $0, registry: registry) } ?? actionID.rawValue
    }

    for entry in live
    where entry.slot.context == .settings || entry.slot.context == .commandPalette {
      mark(entry.slot, .deadPlace(entry.slot.context))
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

struct LiveEntry {
  let position: Int
  let slot: Slot
  let entry: KeymapBindingEntry
  let actionID: ActionID
}

private struct NumberGroup: Hashable {
  let actionID: ActionID
  let place: String
  let modifiers: [String]
}

extension ActionPayload {
  fileprivate var integer: Int? {
    if case .number(let number) = self { Int(exactly: number) } else { nil }
  }
}

/// The key an `input.send_key` entry sends.
private func keySent(by actionID: ActionID, _ payload: [String: ActionPayload]) -> InputKeyStroke? {
  guard actionID == "input.send_key", case .string(let raw) = payload["key"] else { return nil }
  return InputKeyStroke(raw)
}
