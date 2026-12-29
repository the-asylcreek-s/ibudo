import Foundation
import IbudoCore

/// What to ask before other keybindings are replaced.
public struct KeybindingQuestion: Equatable, Sendable {
  public let text: String
  /// The keys and names in `text`, which stand out from the words around them.
  public let emphasized: [String]
}

/// What a change removes and adds, or why it can't be made.
public struct KeybindingProposal: Sendable {
  public fileprivate(set) var removing: [KeymapBindingEntry] = []
  public fileprivate(set) var adding: [KeymapBindingEntry] = []
  /// Set when other keybindings hold the keys. Saving the proposal replaces them.
  public fileprivate(set) var taken: KeybindingQuestion?
  public fileprivate(set) var refusal: String?
  public let isReset: Bool
  private let summary: String
  fileprivate var followUp: String?
  /// A default that comes back says more than the summary of a removal does.
  fileprivate var returnedReplacesSummary = false
  private let leader: ConfiguredLeaderShortcut
  private let registry: ActionRegistry
  private let programs: [TerminalProgram]

  public var isEmpty: Bool { removing.isEmpty && adding.isEmpty }

  /// What the note says once this is saved, given the defaults that came back.
  public func note(returned: [KeymapBindingEntry]) -> String {
    let back = KeybindingList(
      keymap: IbudoKeymap(bindingEntries: returned), registry: registry, programs: programs
    )
    .rows
    .compactMap { row in
      row.display(leader: leader).map { "\($0.keysText) is \(row.title) again." }
    }
    let first = returnedReplacesSummary && !back.isEmpty ? [] : [summary]
    return (first + back + [followUp].compactMap { $0 }).joined(separator: " ")
  }

  fileprivate init(
    summary: String, isReset: Bool, leader: ConfiguredLeaderShortcut, registry: ActionRegistry,
    programs: [TerminalProgram]
  ) {
    self.summary = summary
    self.isReset = isReset
    self.leader = leader
    self.registry = registry
    self.programs = programs
  }
}

/// The reset control of an action that differs from its default.
public struct KeybindingReset: Equatable, Sendable {
  public let label: String
  public let accessibilityLabel: String
}

extension ShortcutDisplay {
  /// The keys as they are written in a sentence.
  public var keysText: String { strokes.map { $0.joined() }.joined(separator: " ") }
}

/// The changes the Keybindings page can make to the running keymap.
public struct KeybindingEdits: Sendable {
  public let list: KeybindingList
  private let keymap: IbudoKeymap
  private let defaults: [KeymapBindingEntry]
  private let registry: ActionRegistry
  let leader: ConfiguredLeaderShortcut
  private let live: [LiveEntry]

  public init(
    list: KeybindingList, keymap: IbudoKeymap, defaults: IbudoKeymap, registry: ActionRegistry,
    leader: Shortcut
  ) {
    self.list = list
    self.keymap = keymap
    self.defaults = defaults.bindingEntries
    self.registry = registry
    self.leader = ConfiguredLeaderShortcut(shortcut: leader)
    live = KeybindingList.liveEntries(in: keymap, registry: registry)
  }

  public func row(_ id: KeybindingRow.ID) -> KeybindingRow? {
    list.rows.first { $0.id == id }
  }

  /// The rows that open a program as it is set up, so none with a `place`. A program without keys
  /// has one.
  public func rows(opening programID: String) -> [KeybindingRow] {
    list.rows.filter {
      $0.actionID == "program.open" && $0.value.payload == ["program": .string(programID)]
    }
  }

  /// The row that now holds `entry`. `Workspace` and `WorkspaceTab` are one place.
  public func rowID(holding entry: KeymapBindingEntry) -> KeybindingRow.ID? {
    list.rows.first { $0.entry.map { isSame($0, entry) } == true }?.id
  }

  /// Another row for what `row` ran, once `row` is gone. An action that needs details has none.
  public func rowID(replacing row: KeybindingRow) -> KeybindingRow.ID? {
    list.rows.first { doesSame($0.value, row.value) }?.id
  }

  /// New keys, another place, another key to send, or several of these.
  public func change(
    _ row: KeybindingRow, keys: KeymapBindingTrigger?, place: KeymapContext,
    sending key: InputKeyStroke? = nil
  ) -> KeybindingProposal {
    // The same key is left as it is spelled in the file.
    let sent = key == row.sentKey ? nil : key
    let old = [row.entry].compactMap { $0 }
    let adding = old.map { entry in
      self.entry(
        written(place, keeping: entry.context), keys ?? entry.trigger,
        sent.map(sendKey) ?? entry.value)
    }
    let summary =
      if let key = sent ?? row.sentKey, sent != nil || keys != nil, let added = adding.first {
        sentence(added.trigger, sends: key)
      } else if let keys {
        now(keys, in: place)
      } else {
        isEverywhere(place) ? "Now works everywhere." : "Now works in \(place.placeName)."
      }
    return proposal(removing: old, adding: adding, own: old, summary: summary)
  }

  /// A new keybinding that sends `key` to a terminal.
  public func add(sending key: InputKeyStroke, trigger: KeymapBindingTrigger, place: KeymapContext)
    -> KeybindingProposal
  {
    proposal(
      removing: [], adding: [entry(place, trigger, sendKey(key))], own: [],
      summary: sentence(trigger, sends: key))
  }

  /// A first keybinding for a row without one, or another one beside the row's.
  public func add(_ row: KeybindingRow, keys: KeymapBindingTrigger, place: KeymapContext)
    -> KeybindingProposal
  {
    proposal(
      removing: [], adding: [entry(written(place, keeping: nil), keys, row.value)], own: [],
      summary: now(keys, in: place))
  }

  public func remove(_ row: KeybindingRow) -> KeybindingProposal {
    let old = [row.entry].compactMap { $0 }
    let keys = old.map { text($0.trigger) }.joined()
    var proposal = proposal(removing: old, adding: [], own: old, summary: "\(keys) removed.")
    proposal.returnedReplacesSummary = true
    return proposal
  }

  /// Puts back every default of the row's action.
  public func reset(_ row: KeybindingRow) -> KeybindingProposal? {
    guard let state = state(of: unit(of: row)) else { return nil }
    return proposal(
      removing: state.changed, adding: state.missing, own: state.changed,
      summary: "Back to the default.", isReset: true)
  }

  /// The reset control of each row that has one.
  public func resets() -> [KeybindingRow.ID: KeybindingReset] {
    var resets: [KeybindingRow.ID: KeybindingReset] = [:]
    for unit in Set(defaults.compactMap { unit(of: $0) }) {
      guard let state = state(of: unit) else { continue }
      let rows = list.rows.filter { self.unit(of: $0) == unit }
      var marked = rows.filter { $0.entry.map(state.changed.contains) == true }
      if marked.isEmpty { marked = Array(rows.prefix(1)) }
      for row in marked { resets[row.id] = reset(to: state.defaults, title: row.title) }
    }
    return resets
  }

  /// The rows that are not as ibùdó comes: the user's own, or missing a default.
  var changedRows: Set<KeybindingRow.ID> {
    let own = list.rows.filter { row in
      row.entry.map { entry in !defaults.contains { isSame($0, entry) } } ?? false
    }
    return Set(own.map(\.id)).union(resets().keys)
  }

  /// Why `shortcut` can't be the leader key.
  public func leaderClash(_ shortcut: Shortcut) -> String? {
    let holder = list.rows.first { $0.entry?.trigger == .shortcut(shortcut) }
    guard let holder else { return nil }
    let keys = ShortcutDisplayLabel.keys(for: shortcut).joined()
    return "\(keys) is already \(holder.title). Change that keybinding first."
  }

  // MARK: - Proposals

  private func proposal(
    removing: [KeymapBindingEntry], adding: [KeymapBindingEntry], own: [KeymapBindingEntry],
    summary: String, isReset: Bool = false
  ) -> KeybindingProposal {
    var removing = removing
    var adding = adding.map { added in defaults.first { isSame($0, added) } ?? added }
    // A default that does the same in one kind of pane stays, or a `null` would switch it off there.
    // One that was switched off or replaced there stays so.
    adding += defaults.filter { standard in
      adding.contains {
        $0.trigger == standard.trigger && doesSame($0.value, standard.value)
          && narrower(than: $0.context).contains(standard.context)
      }
        && !keymap.bindingEntries.contains {
          stops($0, standard) && !isSame($0, standard) && !removing.contains($0)
            && ($0.value == .disabled || $0.context == standard.context)
        }
    }
    // What is already there stays as it is.
    let unchanged = adding.filter { added in live.contains { isSame($0.entry, added) } }
    adding.removeAll { added in unchanged.contains { isSame($0, added) } }
    removing.removeAll { removed in unchanged.contains { isSame($0, removed) } }

    // Every stored line that could stop a new one goes too, hidden lines included.
    let blocking = keymap.bindingEntries.filter { stored in
      stored.value != .disabled && !own.contains(stored)
        && !unchanged.contains { isSame($0, stored) }
        && (adding.contains { stops(stored, $0) }
          || live.contains { $0.entry == stored } && unchanged.contains { stops(stored, $0) })
    }
    for entry in blocking where !removing.contains(entry) { removing.append(entry) }

    var summary = summary
    let exceptions = exceptions(to: adding, removing: removing)
    if !exceptions.isEmpty {
      let places = exceptions.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))
      summary = "\(summary.dropLast()), except in \(places)."
    }
    var proposal = KeybindingProposal(
      summary: summary, isReset: isReset, leader: leader, registry: registry,
      programs: list.programs)

    if adding.contains(where: { $0.trigger == .shortcut(leader.shortcut) }) {
      let keys = ShortcutDisplayLabel.keys(for: leader.shortcut).joined()
      let advice = isReset ? "Change the leader key first." : "Try another."
      proposal.refusal = "\(keys) is the leader key. \(advice)"
      return proposal
    }

    if let dead = adding.first(where: \.isDeadLeader) {
      let message = KeybindingProblem.deadLeader(dead.context).message
      proposal.refusal = "\(message.prefix(1).uppercased() + message.dropFirst()). Try another."
      return proposal
    }

    proposal.taken = question(
      holders: blocking, removing: removing, adding: adding + unchanged)
    proposal.removing = removing
    proposal.adding = adding
    let hints = [
      keptElsewhere(from: adding, removing: removing),
      isReset ? nil : prefixHint(for: adding, removing: removing),
    ].compactMap { $0 }
    if !hints.isEmpty { proposal.followUp = hints.joined(separator: " ") }
    return proposal
  }

  private func stops(_ stored: KeymapBindingEntry, _ wanted: KeymapBindingEntry) -> Bool {
    stored.trigger == wanted.trigger && stored.context.overlaps(wanted.context)
  }

  private func question(
    holders: [KeymapBindingEntry], removing: [KeymapBindingEntry], adding: [KeymapBindingEntry]
  ) -> KeybindingQuestion? {
    let rows = list.rows.filter { $0.entry.map(holders.contains) == true }
    guard !rows.isEmpty else { return nil }
    let held = rows.compactMap(\.entry)
    var triggers: [KeymapBindingTrigger] = []
    for added in adding
    where !triggers.contains(added.trigger) && held.contains(where: { $0.trigger == added.trigger })
    {
      triggers.append(added.trigger)
    }

    let taken = triggers.map { trigger in
      (keys: text(trigger), rows: rows.filter { $0.entry?.trigger == trigger })
    }
    var sentences = taken.map { "\($0.keys) is already \(names(of: $0.rows))." }
    var emphasized = taken.flatMap { [$0.keys] + $0.rows.map(\.title) }
    let everywhere = held.first { holder in
      isEverywhere(holder.context)
        && adding.contains { $0.trigger == holder.trigger && !isEverywhere($0.context) }
    }
    if rows.count == 1 && endsUnbound(rows[0], removing: removing, adding: adding) {
      sentences.append("Replacing it leaves that with no keybinding.")
    } else if let everywhere {
      let keys = text(everywhere.trigger)
      sentences.append("Replacing it removes \(keys) everywhere.")
      emphasized.append(keys)
    }
    return KeybindingQuestion(text: sentences.joined(separator: " "), emphasized: emphasized)
  }

  private func names(of rows: [KeybindingRow]) -> String {
    let titles = rows.map(\.title)
    return switch titles.count {
    case 1: titles[0]
    case 2: "\(titles[0]) and \(titles[1])"
    default: "\(titles[0]), \(titles[1]) and \(titles.count - 2) more"
    }
  }

  /// Whether nothing does what `row` did once the change is made.
  private func endsUnbound(
    _ row: KeybindingRow, removing: [KeymapBindingEntry], adding: [KeymapBindingEntry]
  ) -> Bool {
    let left = live.map(\.entry).filter { !removing.contains($0) } + adding
    return !left.contains { doesSame($0.value, row.value) }
  }

  /// The kinds of pane that look keys up before `place` does.
  private func narrower(than place: KeymapContext) -> [KeymapContext] {
    switch place {
    case .pane: [.terminalPane, .sshPane, .browserPane, .filePreviewPane, .diffPane]
    case .terminalPane: [.sshPane]
    default: []
    }
  }

  /// The kinds of pane where the new keys do something else, or nothing.
  private func exceptions(to adding: [KeymapBindingEntry], removing: [KeymapBindingEntry])
    -> [String]
  {
    var last: [Slot: KeymapBindingValue] = [:]
    for entry in keymap.bindingEntries where !removing.contains(entry) {
      last[slot(entry)] = entry.value
    }
    let places = adding.flatMap { added in
      narrower(than: added.context).filter { place in
        if let value = last[Slot(context: place, trigger: added.trigger)] {
          return !doesSame(value, added.value)
        }
        // Without the keybinding that replaced it, a default is back or switched off.
        return defaults.contains { standard in
          standard.context == place && standard.trigger == added.trigger
            && !doesSame(standard.value, added.value)
            && removing.contains { stops($0, standard) }
        }
      }
    }
    return KeymapContext.allCases.filter(places.contains).map(\.placeName)
  }

  /// The action that had the new keys in one kind of pane, and still has them in the others.
  private func keptElsewhere(from adding: [KeymapBindingEntry], removing: [KeymapBindingEntry])
    -> String?
  {
    for added in adding {
      // Nearest first, as a key is looked up.
      let kept = [KeymapContext.terminalPane, .pane].lazy
        .filter { self.narrower(than: $0).contains(added.context) }
        .compactMap { place in
          self.live.last {
            $0.entry.context == place && $0.entry.trigger == added.trigger
              && !removing.contains($0.entry)
          }
        }.first
      if let kept, !doesSame(kept.entry.value, added.value) {
        let title = KeybindingList.title(of: kept, registry: registry, programs: list.programs)
        return "\(title) keeps \(text(added.trigger)) elsewhere."
      }
    }
    return nil
  }

  /// A sequence that begins a longer one now needs ↩.
  private func prefixHint(for adding: [KeymapBindingEntry], removing: [KeymapBindingEntry])
    -> String?
  {
    let left = live.map(\.entry).filter { !removing.contains($0) } + adding
    for added in adding {
      guard case .leaderSequence(let sequence) = added.trigger else { continue }
      for other in left {
        guard case .leaderSequence(let otherSequence) = other.trigger,
          other.context.overlaps(added.context),
          sequence.keys.count != otherSequence.keys.count
        else { continue }
        let (short, long) =
          sequence.keys.count < otherSequence.keys.count ? (added, other) : (other, added)
        guard case .leaderSequence(let shortSequence) = short.trigger,
          case .leaderSequence(let longSequence) = long.trigger,
          longSequence.keys.starts(with: shortSequence.keys),
          let actionID = short.value.actionID
        else { continue }
        let title = KeybindingList.title(
          of: LiveEntry(
            position: 0, slot: slot(short), entry: short,
            actionID: registry.canonicalID(for: actionID)), registry: registry,
          programs: list.programs)
        return "Press ↩ after \(text(short.trigger)) to run \(title)."
      }
    }
    return nil
  }

  // MARK: - Reset

  /// What resets together: an action, or one number of an action that takes numbers.
  private struct Unit: Hashable {
    let actionID: ActionID
    let number: Int?
  }

  private struct State {
    let defaults: [KeymapBindingEntry]
    /// The unit's entries in effect that are not defaults.
    let changed: [KeymapBindingEntry]
    /// Its defaults that are not in effect.
    let missing: [KeymapBindingEntry]
  }

  private func unit(of entry: KeymapBindingEntry) -> Unit? {
    entry.value.actionID.map { unit(registry.canonicalID(for: $0), entry.value.payload) }
  }

  private func unit(of row: KeybindingRow) -> Unit {
    unit(row.actionID, row.value.payload)
  }

  private func unit(_ actionID: ActionID, _ payload: [String: ActionPayload]) -> Unit {
    Unit(actionID: actionID, number: KeybindingList.number(actionID, payload))
  }

  private func state(of unit: Unit) -> State? {
    let defaults = defaults.filter { self.unit(of: $0) == unit }
    guard !defaults.isEmpty else { return nil }
    let current = live.map(\.entry).filter { self.unit(of: $0) == unit }
    let changed = current.filter { entry in !defaults.contains { isSame($0, entry) } }
    let missing = defaults.filter { entry in !current.contains { isSame($0, entry) } }
    guard !changed.isEmpty || !missing.isEmpty else { return nil }
    return State(defaults: defaults, changed: changed, missing: missing)
  }

  private func reset(to defaults: [KeymapBindingEntry], title: String) -> KeybindingReset {
    func names(_ keys: (ShortcutDisplay) -> String) -> String {
      guard defaults.count <= 2 else { return "Default" }
      return defaults.map { entry in
        keys(ShortcutDisplay(trigger: entry.trigger, leader: leader))
          + suffix(entry.context)
      }.joined(separator: " and ")
    }
    return KeybindingReset(
      label: "Reset to \(names(\.keysText))",
      accessibilityLabel: "Reset \(title) to \(names(\.spokenText))")
  }

  // MARK: - Entries

  private func entry(
    _ context: KeymapContext, _ trigger: KeymapBindingTrigger, _ value: KeymapBindingValue
  ) -> KeymapBindingEntry {
    switch trigger {
    case .shortcut(let shortcut):
      .regular(KeymapBinding(context: context, shortcut: shortcut, value: value))
    case .leaderSequence(let sequence):
      .leader(LeaderKeymapBinding(context: context, sequence: sequence, value: value))
    }
  }

  private func sendKey(_ key: InputKeyStroke) -> KeymapBindingValue {
    .action("input.send_key", payload: ["key": .string(key.normalized)])
  }

  private func now(_ trigger: KeymapBindingTrigger, in place: KeymapContext) -> String {
    "Now \(text(trigger))\(suffix(place))."
  }

  /// Keys in the floating pane or a popup never meet those of another place, so none is named.
  private func suffix(_ place: KeymapContext) -> String {
    isEverywhere(place) || place.isPaneWindow ? "" : " in \(place.placeName)"
  }

  private func sentence(_ trigger: KeymapBindingTrigger, sends key: InputKeyStroke) -> String {
    "\(text(trigger)) sends \(ShortcutDisplay(sending: key).keysText)."
  }

  /// Everywhere is written as `Workspace`, and a place that does not change keeps its own context.
  private func written(_ place: KeymapContext, keeping original: KeymapContext?) -> KeymapContext {
    if let original, original.placeName == place.placeName { return original }
    return place == .workspaceTab ? .workspace : place
  }

  private func isEverywhere(_ context: KeymapContext) -> Bool {
    context == .workspace || context == .workspaceTab
  }

  private func isSame(_ left: KeymapBindingEntry, _ right: KeymapBindingEntry) -> Bool {
    left.context.placeName == right.context.placeName && left.trigger == right.trigger
      && doesSame(left.value, right.value)
  }

  private func doesSame(_ left: KeymapBindingValue, _ right: KeymapBindingValue) -> Bool {
    left.actionID.map(registry.canonicalID(for:)) == right.actionID.map(registry.canonicalID(for:))
      && left.payload == right.payload
  }

  private func slot(_ entry: KeymapBindingEntry) -> Slot {
    Slot(context: entry.context, trigger: entry.trigger)
  }

  private func text(_ trigger: KeymapBindingTrigger) -> String {
    ShortcutDisplay(trigger: trigger, leader: leader).keysText
  }
}
