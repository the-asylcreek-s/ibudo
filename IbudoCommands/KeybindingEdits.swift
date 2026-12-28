import Foundation
import IbudoCore

/// The new keys of a row.
public enum KeybindingKeys: Equatable, Sendable {
  case one(KeymapBindingTrigger)
  /// A 1–9 row's keys by number.
  case numbered([Int: Shortcut])
}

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

  public var isEmpty: Bool { removing.isEmpty && adding.isEmpty }

  /// What the note says once this is saved, given the defaults that came back.
  public func note(returned: [KeymapBindingEntry]) -> String {
    let back = KeybindingList(keymap: IbudoKeymap(bindingEntries: returned), registry: registry)
      .rows
      .compactMap { row in
        row.display(leader: leader).map { "\($0.keysText) is \(row.title) again." }
      }
    let first = returnedReplacesSummary && !back.isEmpty ? [] : [summary]
    return (first + back + [followUp].compactMap { $0 }).joined(separator: " ")
  }

  fileprivate init(
    summary: String, isReset: Bool, leader: ConfiguredLeaderShortcut, registry: ActionRegistry
  ) {
    self.summary = summary
    self.isReset = isReset
    self.leader = leader
    self.registry = registry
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
  private let leader: ConfiguredLeaderShortcut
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

  /// The row that now holds `entry`. `Workspace` and `WorkspaceTab` are one place.
  public func rowID(holding entry: KeymapBindingEntry) -> KeybindingRow.ID? {
    list.rows.first { $0.entries.contains { isSame($0, entry) } }?.id
  }

  public static func defaultPlace(for topic: KeybindingTopic) -> KeymapContext {
    switch topic {
    case .panes: .pane
    case .browser: .browserPane
    case .composer: .composer
    case .filePreview: .filePreviewPane
    default: .workspace
    }
  }

  /// New keys, another place, another key to send, or several of these.
  public func change(
    _ row: KeybindingRow, keys: KeybindingKeys?, place: KeymapContext,
    sending key: InputKeyStroke? = nil
  ) -> KeybindingProposal {
    // The same key is left as it is spelled in the file.
    let sent = key == row.sentKey ? nil : key
    let adding = row.entries.map { entry in
      self.entry(
        written(place, keeping: entry.context), trigger(of: entry, in: keys),
        sent.map(sendKey) ?? entry.value)
    }
    let summary =
      if let key = sent ?? row.sentKey, sent != nil || keys != nil, let added = adding.first {
        sentence(added.trigger, sends: key)
      } else if let keys {
        "\(row.title) is \(text(keys))."
      } else {
        "\(row.title): \(place.placeName)."
      }
    return proposal(removing: row.entries, adding: adding, own: row.entries, summary: summary)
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
  public func add(_ row: KeybindingRow, keys: KeybindingKeys, place: KeymapContext)
    -> KeybindingProposal
  {
    let context = written(place, keeping: nil)
    let adding: [KeymapBindingEntry]
    switch keys {
    case .one(let trigger):
      adding = [entry(context, trigger, row.value)]
    case .numbered(let shortcuts):
      adding = shortcuts.sorted { $0.key < $1.key }.map { number, shortcut in
        entry(
          context, .shortcut(shortcut),
          .action(row.actionID, payload: ["index": .number(Double(number))]))
      }
    }
    return proposal(
      removing: [], adding: adding, own: [], summary: "\(row.title) is \(text(keys)).")
  }

  public func remove(_ row: KeybindingRow) -> KeybindingProposal {
    var proposal = proposal(
      removing: row.entries, adding: [], own: row.entries, summary: "\(row.title) removed.")
    proposal.returnedReplacesSummary = true
    return proposal
  }

  /// Puts back every default of the row's action.
  public func reset(_ row: KeybindingRow) -> KeybindingProposal? {
    let unit = unit(of: row)
    guard let state = state(of: unit) else { return nil }
    let keys = keyNames(of: state.absent)
    let title = title(of: unit)
    let summary =
      keys.map { "\(title) is back to \($0.map(\.keysText).joined(separator: " and "))." }
      ?? "\(title) is back to its default."
    return proposal(
      removing: state.changed, adding: state.missing, own: state.changed, summary: summary,
      isReset: true)
  }

  /// The reset control of each row that has one.
  public func resets() -> [KeybindingRow.ID: KeybindingReset] {
    var resets: [KeybindingRow.ID: KeybindingReset] = [:]
    for unit in Set(defaults.compactMap { unit(of: $0) }) {
      guard let state = state(of: unit) else { continue }
      let keys = keyNames(of: state.absent)
      let reset = KeybindingReset(
        label: "Reset to "
          + (keys?.map(\.keysText).joined(separator: " and ") ?? "Default"),
        accessibilityLabel: "Reset \(title(of: unit)) to "
          + (keys?.map(\.spokenText).joined(separator: " and ") ?? "Default"))
      let rows = list.rows.filter { self.unit(of: $0) == unit }
      var marked = rows.filter { row in
        row.entries.contains(where: state.changed.contains)
      }
      if marked.isEmpty { marked = Array(rows.prefix(1)) }
      for row in marked { resets[row.id] = reset }
    }
    return resets
  }

  /// Why `shortcut` can't be the leader key.
  public func leaderClash(_ shortcut: Shortcut) -> String? {
    let holder = list.rows.first { $0.entries.contains { $0.trigger == .shortcut(shortcut) } }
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
      summary: summary, isReset: isReset, leader: leader, registry: registry)

    if adding.contains(where: { $0.trigger == .shortcut(leader.shortcut) }) {
      let keys = ShortcutDisplayLabel.keys(for: leader.shortcut).joined()
      let advice = isReset ? "Change the leader key first." : "Try another."
      proposal.refusal = "\(keys) is the leader key. \(advice)"
      return proposal
    }

    proposal.taken = question(
      holders: blocking, removing: removing, adding: adding + unchanged, isReset: isReset)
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
    holders: [KeymapBindingEntry], removing: [KeymapBindingEntry], adding: [KeymapBindingEntry],
    isReset: Bool
  ) -> KeybindingQuestion? {
    let rows = list.rows.filter { $0.entries.contains(where: holders.contains) }
    guard !rows.isEmpty else { return nil }
    let held = rows.flatMap(\.entries).filter(holders.contains)
    var triggers: [KeymapBindingTrigger] = []
    for added in adding
    where !triggers.contains(added.trigger) && held.contains(where: { $0.trigger == added.trigger })
    {
      triggers.append(added.trigger)
    }

    // One sentence for each taken key, or one for the numbers of a 1–9 row.
    var taken: [(keys: String, rows: [KeybindingRow])] = triggers.map { trigger in
      let holding = rows.filter { row in
        row.entries.contains { $0.trigger == trigger && holders.contains($0) }
      }
      return (text(trigger), holding)
    }
    let numbers = adding.filter { triggers.contains($0.trigger) }.compactMap(number(of:))
    if !isReset, triggers.count > 1, case .shortcut(let first) = triggers[0],
      let low = numbers.min(), let high = numbers.max()
    {
      let modifiers = ShortcutDisplayLabel.keys(for: first).dropLast().joined()
      taken = [("\(modifiers)\(low)–\(high)", rows)]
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
    let payloads = row.entries.map(\.value.payload)
    let left = live.map(\.entry).filter { !removing.contains($0) } + adding
    return !left.contains { entry in
      entry.value.actionID.map(registry.canonicalID(for:)) == row.actionID
        && payloads.contains(entry.value.payload)
    }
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
        let title = KeybindingList.title(of: kept, registry: registry)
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
            actionID: registry.canonicalID(for: actionID)), registry: registry)
        return "Press ↩ after \(text(short.trigger)) to run \(title)."
      }
    }
    return nil
  }

  // MARK: - Reset

  /// Go to Last Tab resets apart from Go to Tab 1–9.
  private struct Unit: Hashable {
    let actionID: ActionID
    let isLastTab: Bool
  }

  private struct State {
    /// The unit's entries in effect that are not defaults.
    let changed: [KeymapBindingEntry]
    /// Its defaults that are not in effect.
    let missing: [KeymapBindingEntry]
    /// The missing defaults whose keys the unit does not have at all.
    let absent: [KeymapBindingEntry]
  }

  private func unit(of entry: KeymapBindingEntry) -> Unit? {
    entry.value.actionID.map { unit(registry.canonicalID(for: $0), entry.value.payload) }
  }

  private func unit(of row: KeybindingRow) -> Unit {
    unit(row.actionID, row.value.payload)
  }

  private func unit(_ actionID: ActionID, _ payload: [String: ActionPayload]) -> Unit {
    Unit(actionID: actionID, isLastTab: KeybindingList.isLastTab(actionID, payload))
  }

  private func state(of unit: Unit) -> State? {
    let defaults = defaults.filter { self.unit(of: $0) == unit }
    guard !defaults.isEmpty else { return nil }
    let current = live.map(\.entry).filter { self.unit(of: $0) == unit }
    let changed = current.filter { entry in !defaults.contains { isSame($0, entry) } }
    let missing = defaults.filter { entry in !current.contains { isSame($0, entry) } }
    guard !changed.isEmpty || !missing.isEmpty else { return nil }
    let absent = missing.filter { entry in !current.contains { $0.trigger == entry.trigger } }
    return State(changed: changed, missing: missing, absent: absent)
  }

  private func title(of unit: Unit) -> String {
    if unit.isLastTab { return KeybindingList.lastTabTitle }
    if let title = KeybindingList.numberedTitles[unit.actionID] { return "\(title) 1–9" }
    return registry.descriptor(for: unit.actionID)?.title ?? unit.actionID.rawValue
  }

  /// The keys a reset names, with a run of numbers as one. Nil when there are none, or too many.
  private func keyNames(of entries: [KeymapBindingEntry]) -> [ShortcutDisplay]? {
    var names: [ShortcutDisplay] = []
    var run: (modifiers: [String], first: Int, last: Int)?
    for entry in entries {
      let display = ShortcutDisplay(trigger: entry.trigger, leader: leader)
      guard case .shortcut(let shortcut) = entry.trigger,
        let parts = Shortcut.components(from: shortcut.normalized), let number = Int(parts.key)
      else {
        run = nil
        names.append(display)
        continue
      }
      if let current = run, current.modifiers == parts.modifiers, current.last + 1 == number {
        run?.last = number
        names[names.count - 1] = ShortcutDisplay(
          strokes: [display.strokes[0].dropLast() + ["\(current.first)–\(number)"]])
      } else {
        run = (parts.modifiers, number, number)
        names.append(display)
      }
    }
    return (1...2).contains(names.count) ? names : nil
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

  private func sentence(_ trigger: KeymapBindingTrigger, sends key: InputKeyStroke) -> String {
    "\(text(trigger)) sends \(ShortcutDisplay(sending: key).keysText)."
  }

  private func trigger(of entry: KeymapBindingEntry, in keys: KeybindingKeys?)
    -> KeymapBindingTrigger
  {
    switch keys {
    case nil: entry.trigger
    case .one(let trigger): trigger
    case .numbered(let shortcuts):
      number(of: entry).flatMap { shortcuts[$0] }.map(KeymapBindingTrigger.shortcut)
        ?? entry.trigger
    }
  }

  private func number(of entry: KeymapBindingEntry) -> Int? {
    guard case .number(let number) = entry.value.payload["index"] else { return nil }
    return Int(exactly: number)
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

  private func text(_ keys: KeybindingKeys) -> String {
    switch keys {
    case .one(let trigger): text(trigger)
    case .numbered(let shortcuts):
      // The modifiers are the same for every number.
      shortcuts.keys.min().flatMap { low in
        shortcuts[low].map {
          let modifiers = ShortcutDisplayLabel.keys(for: $0).dropLast().joined()
          let high = shortcuts.keys.max() ?? low
          return low == high ? "\(modifiers)\(low)" : "\(modifiers)\(low)–\(high)"
        }
      } ?? ""
    }
  }
}
