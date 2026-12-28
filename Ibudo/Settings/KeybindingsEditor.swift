import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoStorage
import Observation

/// The open row of the Keybindings page, the keys recorded into it, and the note with its Undo.
@MainActor @Observable
final class KeybindingsEditor {
  nonisolated static let leaderID = ConfigurationSetting.leader.rawValue
  nonisolated static let newSendID = "input.send_key|add"

  private(set) var open: Open? {
    didSet {
      // Stored apart so that the list does not redraw for each key pressed in the open row.
      if openID != open?.id { openID = open?.id }
      let row: KeybindingRow? = if case .draft(let row)? = open?.target { row } else { nil }
      if draft != row { draft = row }
      if open != nil { startMonitoring() }
    }
  }
  private(set) var openID: String? {
    // The list and every row read this, and SwiftUI can redraw one before the new value is stored.
    // That view is not told again, so announce the change once more.
    didSet { withMutation(keyPath: \.openID) {} }
  }
  /// The row a draft row is being added beside.
  private(set) var draft: KeybindingRow?
  private(set) var note: Note?
  /// The row whose keys button takes keyboard focus back.
  var focusRequest: String?

  @ObservationIgnored private weak var navigation: SettingsNavigationModel?
  @ObservationIgnored private let configuration: AppConfigurationOwner
  @ObservationIgnored private let routing: CommandRoutingRuntime?
  @ObservationIgnored private var monitor: LocalEventMonitor?
  @ObservationIgnored private var isSaving = false
  /// Count closes and page changes, to tell what happened while a save ran.
  @ObservationIgnored private var closes = 0
  @ObservationIgnored private var leaves = 0
  @ObservationIgnored private lazy var shiftedDigits = KeybindingKeyboard.typedShiftedDigits()

  init(
    navigation: SettingsNavigationModel, configuration: AppConfigurationOwner,
    routing: CommandRoutingRuntime?
  ) {
    self.navigation = navigation
    self.configuration = configuration
    self.routing = routing
  }

  private var window: NSWindow? { navigation?.window }

  /// The monitor takes the Settings window's keys while a row is open, and then ignores the ones
  /// still held until the next key press.
  var isMonitoringKeys: Bool { monitor != nil }

  /// The changes the running keymap allows. Nil without one.
  var edits: KeybindingEdits? {
    guard let routing else { return nil }
    // Reading the map is what redraws the page after a reload.
    let leader = routing.shortcutMap.configuredLeader?.shortcut
    guard let keymap = routing.shortcutState.keymap else { return nil }
    let list = KeybindingList(
      keymap: keymap, registry: routing.registry, diagnostics: routing.diagnostics,
      conflicts: routing.conflictDiagnostics, shiftedDigits: shiftedDigits)
    return KeybindingEdits(
      list: list, keymap: keymap, defaults: .defaults, registry: routing.registry,
      leader: leader ?? IbudoConfig.defaults.keymap.leader)
  }

  var leaderKey: Shortcut { configuration.current.config.keymap.leader }
  var isBroken: Bool { configuration.isNotLoaded(.keymap) }

  // MARK: - Rows

  /// A row's keys or Add button. It closes the row when the row is recording keys.
  func record(_ rowID: String) {
    guard !isSaving, !isBroken, let row = edits?.row(rowID) else { return }
    let current = open.flatMap { $0.id == rowID ? $0 : nil }
    if let current, !current.editsSentKey { return cancel(restoringFocus: true) }
    show(recording(.row(row), place: current?.place ?? place(of: row)))
  }

  /// The key a row sends. It closes the row when the row is recording that key.
  func recordSent(_ rowID: String) {
    guard !isSaving, !isBroken, let row = edits?.row(rowID) else { return }
    let current = open.flatMap { $0.id == rowID ? $0 : nil }
    if current?.editsSentKey == true { return cancel(restoringFocus: true) }
    show(Open(target: .row(row), place: current?.place ?? place(of: row), step: .recordSent))
  }

  /// The Add a key row, which asks for the key to send and then the keys to press.
  func addSendKey() {
    guard !isSaving, !isBroken else { return }
    guard openID != Self.newSendID else { return cancel(restoringFocus: true) }
    show(Open(target: .newSend, place: .terminalPane, step: .recordSent))
  }

  func addAnother() {
    guard !isSaving, !isBroken, case .row(let row)? = open?.target else { return }
    show(recording(.draft(row), place: place(of: row)))
  }

  func recordLeader() {
    guard !isSaving else { return }
    guard openID != Self.leaderID else { return cancel(restoringFocus: true) }
    show(recording(.leader, place: .workspace))
  }

  func setPlace(_ place: KeymapContext, id: String) {
    guard !isSaving, !isBroken, let edits else { return }
    if var current = open, current.id == id {
      guard current.place.placeName != place.placeName else { return }
      current.place = place
      current.message = nil
      open = current
      guard case .ask(let asked, let keys) = current.step else { return }
      if !asked.isReset, let proposal = proposal(for: current, keys: keys, edits: edits) {
        apply(proposal, keys: keys)
      } else {
        open = retrying(current)
      }
      return
    }
    guard let row = edits.row(id), let context = row.context, context.placeName != place.placeName
    else { return }
    var state = recording(.row(row), place: place)
    state.pressed = row.display(leader: routing?.shortcutMap.configuredLeader)
    offer(edits.change(row, keys: nil, place: place), from: state)
  }

  func remove() {
    guard !isSaving, !isBroken, let current = open, case .row(let row) = current.target,
      let edits
    else { return }
    commit(edits.remove(row), from: current)
  }

  func reset(_ rowID: String) {
    guard !isSaving, !isBroken, let edits, let row = edits.row(rowID),
      let proposal = edits.reset(row)
    else { return }
    var state = recording(.row(row), place: place(of: row))
    state.pressed = proposal.adding.first.map {
      ShortcutDisplay(trigger: $0.trigger, leader: routing?.shortcutMap.configuredLeader)
    }
    offer(proposal, from: state)
  }

  func replace() {
    guard !isSaving, let current = open, case .ask(let proposal, _) = current.step else { return }
    commit(proposal, from: current)
  }

  /// Saves at once when nothing stands in the way, and opens the row to say so when something does.
  private func offer(_ proposal: KeybindingProposal, from state: Open) {
    if openID != state.id { close(restoringFocus: false) }
    var state = state
    if let refusal = proposal.refusal {
      state.pressed = nil
      state.message = refusal
      show(state)
    } else if let taken = proposal.taken {
      state.step = .ask(proposal, nil)
      show(state)
      announce(taken.text)
    } else {
      commit(proposal, from: state)
    }
  }

  // MARK: - Closing

  func cancel(restoringFocus: Bool = false) {
    // A save started without an open row must not open one to say that it failed.
    guard open != nil else {
      closes += 1
      return
    }
    close(restoringFocus: restoringFocus)
    announce("Cancelled.")
  }

  /// The page is left, so its note goes with the open row.
  func leave() {
    leaves += 1
    close(restoringFocus: false)
    stopMonitoring()
    focusRequest = nil
    setNote(nil)
  }

  private func close(restoringFocus: Bool) {
    closes += 1
    guard let open else { return }
    self.open = nil
    guard restoringFocus else { return }
    // Add Another's row is gone once it closes.
    if case .draft(let row) = open.target {
      restoreFocus(to: row.id)
    } else {
      restoreFocus(to: open.id)
    }
  }

  /// Without Full Keyboard Access a button takes no focus, and asking moves it to the search box.
  private func restoreFocus(to id: String?) {
    if NSApp.isFullKeyboardAccessEnabled { focusRequest = id }
  }

  /// The running keymap or leader changed.
  func keymapChanged() {
    guard var current = open else { return }
    if case .saving = current.step { return }
    switch current.target {
    case .row(let row), .draft(let row):
      let rows = edits?.list.results(filter: .allActions, search: "").sections.flatMap(\.rows) ?? []
      let inEffect =
        row.entries.isEmpty
        ? rows.contains { $0.id == row.id }
        : rows.contains { $0.entries == row.entries }
      guard inEffect else { return cancel() }
    case .newSend, .leader: break
    }
    // A question was asked of the old keymap, and a recorder knows the old leader.
    switch current.step {
    case .ask: current = retrying(current)
    case .record(let recorder) where recorder.leaderKeys == nil:
      current.step = .record(self.recorder(for: current.target))
    case .record, .recordSent, .saving: break
    }
    open = current
  }

  // MARK: - Recording

  /// Keys go to the open row, and ⌘Z to the last change rather than to the text typed before it.
  private func leaveTextField() {
    if let window, window.firstResponder is NSText { window.makeFirstResponder(nil) }
  }

  private func show(_ state: Open) {
    leaveTextField()
    open = state
    switch state.step {
    case .record: announce(state.message ?? "Recording keys for \(state.name).")
    case .recordSent: announce(state.message ?? "Recording the key to send.")
    case .ask, .saving: break
    }
  }

  private func recording(_ target: Open.Target, place: KeymapContext) -> Open {
    Open(target: target, place: place, step: .record(recorder(for: target)))
  }

  private func recorder(for target: Open.Target) -> KeybindingRecorder {
    let kind: KeybindingRecorder.Kind =
      switch target {
      case .row(let row), .draft(let row): row.isNumbered ? .numbered : .any
      case .newSend: .any
      case .leader: .leaderKey
      }
    return KeybindingRecorder(kind: kind, leader: leaderKey)
  }

  /// The row ready for another press of whichever key was last recorded.
  private func retrying(_ state: Open) -> Open {
    var state = state
    state.held = []
    if state.editsSentKey {
      state.step = .recordSent
      state.sent = nil
    } else {
      state.step = .record(recorder(for: state.target))
      state.pressed = nil
    }
    return state
  }

  private func place(of row: KeybindingRow) -> KeymapContext {
    row.context ?? KeybindingEdits.defaultPlace(for: row.topic)
  }

  private func startMonitoring() {
    guard monitor == nil else { return }
    monitor = LocalEventMonitor(matching: [.keyDown, .flagsChanged, .leftMouseDown]) {
      [weak self] event in
      guard let self else { return event }
      return self.handle(event)
    }
  }

  private func stopMonitoring() {
    monitor?.invalidate()
    monitor = nil
  }

  private func handle(_ event: NSEvent) -> NSEvent? {
    guard let window, event.window === window else { return event }
    guard let current = open else {
      guard event.type == .keyDown else { return event }
      // Keys still held after they closed the row must not go on to run or close the window.
      if event.isARepeat { return nil }
      stopMonitoring()
      return event
    }
    switch event.type {
    case .leftMouseDown:
      if KeybindingKeyboard.isInTextField(event, of: window) { cancel() }
      return event
    case .flagsChanged: return modifiersChanged(event, in: current)
    default: return keyDown(event, in: current)
    }
  }

  private func modifiersChanged(_ event: NSEvent, in current: Open) -> NSEvent? {
    switch current.step {
    case .ask: return event
    case .saving: return nil
    case .record(let recorder) where recorder.leaderKeys != nil: return nil
    case .record, .recordSent:
      var state = current
      state.held = KeybindingKeyboard.heldModifiers(event.modifierFlags)
      open = state
      return nil
    }
  }

  private func keyDown(_ event: NSEvent, in current: Open) -> NSEvent? {
    if case .saving = current.step { return nil }
    if event.isARepeat { return nil }
    if case .recordSent = current.step {
      sentKeyPressed(event)
      return nil
    }
    // Escape, whatever is held with it.
    if event.keyCode == 53 {
      cancel(restoringFocus: true)
      return nil
    }
    let key = ShortcutEventAdapter.keyEvent(from: event)?.shortcut
    switch current.step {
    case .ask:
      guard key == Shortcut(ShortcutKeyName.returnKey) else { return event }
      replace()
    case .record(var recorder):
      // These are never a first keybinding, and they reach the row's buttons.
      if recorder.leaderKeys == nil, let key,
        ["tab", "shift-tab", "space"].contains(key.normalized)
      {
        return event
      }
      let digit = ShortcutKeyName.baseKeyName(forKeyCode: event.keyCode).flatMap(Int.init)
      let outcome = recorder.press(key ?? Shortcut(""), digit: digit)
      var state = current
      state.held = []
      state.step = .record(recorder)
      state.message = nil
      if case .refused(let message) = outcome { state.message = message }
      open = state
      switch outcome {
      case .more: announce("Press one or two more keys.")
      case .refused(let message): announce(message)
      case .finished(let trigger): finished(trigger, flags: event.modifierFlags)
      }
    case .recordSent, .saving: break
    }
    return nil
  }

  private func sentKeyPressed(_ event: NSEvent) {
    guard var current = open else { return }
    current.held = []
    current.message = nil
    guard let key = KeybindingKeyboard.sentKey(event) else {
      let refusal = "ibùdó can't send that key."
      current.message = refusal
      open = current
      return announce(refusal)
    }
    current.sent = key
    switch current.target {
    case .newSend:
      current.step = .record(recorder(for: current.target))
      show(current)
    case .row(let row):
      open = current
      guard let edits else { return }
      apply(edits.change(row, keys: nil, place: current.place, sending: key), keys: nil)
    case .draft, .leader: break
    }
  }

  private func finished(_ trigger: KeymapBindingTrigger, flags: NSEvent.ModifierFlags) {
    guard var current = open else { return }
    let leader = routing?.shortcutMap.configuredLeader
    switch current.target {
    case .leader:
      if case .shortcut(let shortcut) = trigger {
        current.pressed = ShortcutDisplay(trigger: trigger, leader: leader)
        open = current
        saveLeader(shortcut.normalized)
      }
    case .row, .draft, .newSend:
      var keys = KeybindingKeys.one(trigger)
      current.pressed = ShortcutDisplay(trigger: trigger, leader: leader)
      if let row = current.target.numberedRow {
        guard let numbered = KeybindingKeyboard.numberedKeys(for: row, flags: flags) else {
          current.message = "ibùdó can't use that key."
          current.pressed = nil
          open = current
          return announce("ibùdó can't use that key.")
        }
        keys = .numbered(numbered.shortcuts)
        current.pressed = numbered.display
      }
      open = current
      guard let edits, let proposal = proposal(for: current, keys: keys, edits: edits) else {
        return
      }
      apply(proposal, keys: keys)
    }
  }

  private func proposal(for state: Open, keys: KeybindingKeys?, edits: KeybindingEdits)
    -> KeybindingProposal?
  {
    switch state.target {
    case .row(let row) where !row.entries.isEmpty:
      edits.change(row, keys: keys, place: state.place, sending: state.sent)
    case .row(let row), .draft(let row):
      keys.map { edits.add(row, keys: $0, place: state.place) }
    case .newSend:
      if case .one(let trigger)? = keys, let sent = state.sent {
        edits.add(sending: sent, trigger: trigger, place: state.place)
      } else {
        nil
      }
    case .leader: nil
    }
  }

  private func apply(_ proposal: KeybindingProposal, keys: KeybindingKeys?) {
    guard var current = open else { return }
    if let refusal = proposal.refusal {
      current = retrying(current)
      current.message = refusal
      open = current
      announce(refusal)
    } else if let taken = proposal.taken {
      current.step = .ask(proposal, keys)
      open = current
      announce(taken.text)
    } else {
      commit(proposal, from: current)
    }
  }

  // MARK: - Saving

  private struct Saved {
    let note: String
    let undo: Note.Undo
    let focus: () -> String?
  }

  private func commit(_ proposal: KeybindingProposal, from state: Open) {
    guard !proposal.isEmpty else {
      close(restoringFocus: true)
      return
    }
    save(from: state) { [self] in
      let edit = KeymapEdit(removing: proposal.removing, adding: proposal.adding)
      guard let save = await configuration.saveKeymap(edit) else { return nil }
      return Saved(
        note: proposal.note(returned: save.returnedDefaults), undo: .keymap(save),
        focus: {
          proposal.adding.first.flatMap { self.edits?.rowID(holding: $0) } ?? state.id
        })
    }
  }

  /// Nil resets the leader key.
  func saveLeader(_ value: String?) {
    guard !isSaving else { return }
    let shortcut = value.map { Shortcut($0) } ?? IbudoConfig.defaults.keymap.leader
    if value != nil && shortcut == leaderKey { return close(restoringFocus: true) }
    var state =
      open.flatMap { $0.id == Self.leaderID ? $0 : nil } ?? recording(.leader, place: .workspace)
    if let clash = edits?.leaderClash(shortcut) {
      state.step = .record(recorder(for: .leader))
      state.pressed = nil
      state.message = clash
      if openID != state.id { close(restoringFocus: false) }
      return show(state)
    }
    let isWritten = configuration.current.configSourcePresence.contains(
      ConfigurationSetting.leader.rawValue)
    let old = isWritten ? leaderKey.normalized : nil
    save(from: state) { [self] in
      guard await configuration.save(.leader, value: value) else { return nil }
      let keys = ShortcutDisplayLabel.keys(for: shortcut).joined()
      return Saved(
        note: "The leader key is \(keys).", undo: .leader(old: old, saved: shortcut),
        focus: { Self.leaderID })
    }
  }

  /// Runs one write. The row it came from closes when it works, and says why when it does not.
  private func save(from state: Open, write: @escaping @MainActor () async -> Saved?) {
    isSaving = true
    leaveTextField()
    if openID != state.id { close(restoringFocus: false) }
    if open != nil {
      var saving = state
      saving.step = .saving
      saving.held = []
      saving.message = nil
      open = saving
    }
    let (closes, leaves) = (closes, leaves)
    Task {
      let saved = await write()
      isSaving = false
      let closedMeanwhile = self.closes != closes
      if let saved {
        if !closedMeanwhile {
          open = nil
          restoreFocus(to: saved.focus())
        }
        guard self.leaves == leaves else { return }
        setNote(Note(text: saved.note, undo: saved.undo))
        announce(saved.note)
      } else if !closedMeanwhile {
        var failed = retrying(state)
        failed.message = configuration.takeSaveFailureMessage()
        show(failed)
      }
    }
  }

  // MARK: - Note

  func undo() {
    guard !isSaving, let undo = note?.undo else { return }
    isSaving = true
    let leaves = leaves
    Task {
      var isSaved = true
      var reason: String?
      switch undo {
      case .keymap(let save): isSaved = await configuration.undoKeymap(save)
      case .leader(let old, let saved):
        if leaderKey == saved {
          isSaved = await configuration.save(.leader, value: old)
        } else {
          reason = "The leader key changed after that save, so it can't be undone."
        }
      }
      isSaving = false
      guard self.leaves == leaves else { return }
      if !isSaved { reason = configuration.takeSaveFailureMessage() }
      setNote(reason.map { Note(text: $0) })
      announce(reason ?? "Undone.")
    }
  }

  private func setNote(_ value: Note?) {
    note = value
    // ⌘Z reaches this through Edit > Undo, after anything typed into a field since.
    let undoManager = window?.undoManager
    undoManager?.removeAllActions(withTarget: self)
    if value?.undo != nil {
      undoManager?.registerUndo(withTarget: self) { editor in
        MainActor.assumeIsolated { editor.undo() }
      }
    }
    navigation?.changed?()
  }

  private func announce(_ text: String) {
    guard let window else { return }
    NSAccessibility.post(
      element: window, notification: .announcementRequested,
      userInfo: [
        .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
      ])
  }
}
