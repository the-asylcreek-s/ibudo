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
  nonisolated static let newSendID = KeybindingEdits.addSendKeyRowID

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
  /// A row of the action that gets another keybinding.
  private(set) var draft: KeybindingRow?
  private(set) var note: Note? {
    // The list and the leader key's row read this, with the same trouble as `openID`.
    didSet { withMutation(keyPath: \.note) {} }
  }
  /// The row whose keys button takes keyboard focus back.
  var focusRequest: String?

  @ObservationIgnored private weak var navigation: SettingsNavigationModel?
  @ObservationIgnored private let configuration: AppConfigurationOwner
  @ObservationIgnored private let routing: CommandRoutingRuntime?
  @ObservationIgnored private var monitor: LocalEventMonitor?
  @ObservationIgnored private(set) var isSaving = false
  /// Count closes and page changes, to tell what happened while a save ran.
  @ObservationIgnored private var closes = 0
  @ObservationIgnored private var leaves = 0
  /// How to undo the last change, which ⌘Z still does once its note has gone.
  @ObservationIgnored private var lastChange: (undo: Undo, rowID: String?)?
  @ObservationIgnored private var noteExpiry: Task<Void, Never>?
  @ObservationIgnored var noteDuration = Duration.seconds(8)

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
      keymap: keymap, registry: routing.registry,
      programs: configuration.current.config.terminal.programs, diagnostics: routing.diagnostics,
      conflicts: routing.conflictDiagnostics)
    return KeybindingEdits(
      list: list, keymap: keymap, defaults: .defaults, registry: routing.registry,
      leader: leader ?? IbudoConfig.defaults.keymap.leader)
  }

  /// The open row's action, or the open row itself when it has none.
  var openActionID: String? {
    (draft?.id ?? openID).flatMap { edits?.actionID(with: $0) } ?? openID
  }

  var leaderKey: Shortcut { configuration.current.config.keymap.leader }
  /// The leader the running keymap has, which keys are drawn with.
  var configuredLeader: ConfiguredLeaderShortcut? { routing?.shortcutMap.configuredLeader }
  var isBroken: Bool { configuration.isNotLoaded(.keymap) }

  // MARK: - Rows

  /// A row's keys or Add button. It closes the row when the row is recording keys.
  func record(_ rowID: String) {
    guard !isSaving, !isBroken, let row = edits?.row(rowID) else { return }
    let current = open.flatMap { $0.id == rowID ? $0 : nil }
    if let current, !current.editsSentKey { return cancel(restoringFocus: true) }
    show(recording(.row(row), place: current?.place ?? row.context ?? row.defaultPlace))
  }

  /// Records keys for the row that `find` returns, unless the page was left in the meantime.
  func record(after find: @escaping @MainActor () async -> String?) {
    let closes = closes
    Task {
      guard let rowID = await find(), self.closes == closes else { return }
      record(rowID)
    }
  }

  /// The key a row sends. It closes the row when the row is recording that key.
  func recordSent(_ rowID: String) {
    guard !isSaving, !isBroken, let row = edits?.row(rowID) else { return }
    let current = open.flatMap { $0.id == rowID ? $0 : nil }
    if current?.editsSentKey == true { return cancel(restoringFocus: true) }
    let place = current?.place ?? row.context ?? row.defaultPlace
    show(Open(target: .row(row), place: place, step: .recordSent))
  }

  /// The Add a key row, which asks for the key to send and then the keys to press.
  func addSendKey() {
    guard !isSaving, !isBroken else { return }
    guard openID != Self.newSendID else { return cancel(restoringFocus: true) }
    show(Open(target: .newSend, place: .terminalPane, step: .recordSent))
  }

  /// Another keybinding for what the row runs.
  func addAnother(_ rowID: String, in place: KeymapContext) {
    guard !isSaving, !isBroken, let row = edits?.row(rowID) else { return }
    show(recording(.draft(row), place: place))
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
    var state = recording(.row(row), place: row.context ?? row.defaultPlace)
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
    finish(nil)
  }

  private func close(restoringFocus: Bool) {
    closes += 1
    guard let open else { return }
    self.open = nil
    guard restoringFocus else { return }
    // The line for another keybinding is gone once it closes.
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
      guard let now = edits?.row(row.id), now.entry == row.entry else { return cancel() }
    case .newSend, .leader: break
    }
    // A question was asked of the old keymap, and a recorder knows the old leader.
    switch current.step {
    case .ask: current = retrying(current)
    case .record(let recorder) where recorder.leaderKeys == nil:
      current.step = .record(self.recorder(for: current.target, in: current.place))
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
    Open(target: target, place: place, step: .record(recorder(for: target, in: place)))
  }

  private func recorder(for target: Open.Target, in place: KeymapContext) -> KeybindingRecorder {
    let kind: KeybindingRecorder.Kind =
      switch target {
      case .leader: .leaderKey
      case .row, .draft, .newSend: place.isPaneWindow ? .withoutLeader : .any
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
      state.step = .record(recorder(for: state.target, in: state.place))
      state.pressed = nil
    }
    return state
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
      let outcome = recorder.press(key ?? Shortcut(""))
      var state = current
      state.held = []
      state.step = .record(recorder)
      state.message = nil
      if case .refused(let message) = outcome { state.message = message }
      open = state
      switch outcome {
      case .more: announce("Press one or two more keys.")
      case .refused(let message): announce(message)
      case .finished(let trigger): finished(trigger)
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
      current.step = .record(recorder(for: current.target, in: current.place))
      show(current)
    case .row(let row):
      open = current
      guard let edits else { return }
      apply(edits.change(row, keys: nil, place: current.place, sending: key), keys: nil)
    case .draft, .leader: break
    }
  }

  private func finished(_ keys: KeymapBindingTrigger) {
    guard var current = open else { return }
    current.pressed = ShortcutDisplay(
      trigger: keys, leader: routing?.shortcutMap.configuredLeader)
    open = current
    if case .leader = current.target {
      if case .shortcut(let shortcut) = keys { saveLeader(shortcut.normalized) }
      return
    }
    guard let edits, let proposal = proposal(for: current, keys: keys, edits: edits) else { return }
    apply(proposal, keys: keys)
  }

  private func proposal(for state: Open, keys: KeymapBindingTrigger?, edits: KeybindingEdits)
    -> KeybindingProposal?
  {
    switch state.target {
    case .row(let row) where row.entry != nil:
      edits.change(row, keys: keys, place: state.place, sending: state.sent)
    case .row(let row), .draft(let row):
      keys.map { edits.add(row, keys: $0, place: state.place) }
    case .newSend:
      if let keys, let sent = state.sent {
        edits.add(sending: sent, trigger: keys, place: state.place)
      } else {
        nil
      }
    case .leader: nil
    }
  }

  private func apply(_ proposal: KeybindingProposal, keys: KeymapBindingTrigger?) {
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
    let text: String
    let undo: Undo
    let rowID: String?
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
        text: proposal.note(returned: save.returnedDefaults), undo: .keymap(save),
        rowID: rowID(after: proposal, of: state.target))
    }
  }

  /// The row that says what a change did: the one with the new keys, or what is left of the old one.
  private func rowID(after proposal: KeybindingProposal, of target: Open.Target) -> String? {
    if let added = proposal.adding.first, let id = edits?.rowID(holding: added) { return id }
    guard case .row(let row) = target else { return nil }
    if let same = edits?.row(row.id) { return same.id }
    return row.topic == .sendKeys ? Self.newSendID : edits?.rowID(replacing: row)
  }

  /// Nil resets the leader key.
  func saveLeader(_ value: String?) {
    guard !isSaving else { return }
    let shortcut = value.map { Shortcut($0) } ?? IbudoConfig.defaults.keymap.leader
    if value != nil && shortcut == leaderKey { return close(restoringFocus: true) }
    var state =
      open.flatMap { $0.id == Self.leaderID ? $0 : nil } ?? recording(.leader, place: .workspace)
    if let clash = edits?.leaderClash(shortcut) {
      state.step = .record(recorder(for: .leader, in: state.place))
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
        text: "Now \(keys).", undo: .leader(old: old, saved: shortcut), rowID: Self.leaderID)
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
          restoreFocus(to: saved.rowID)
        }
        guard self.leaves == leaves else { return }
        finish(Note(rowID: saved.rowID, text: saved.text, canUndo: true), undo: saved.undo)
        announce("\(state.name): \(saved.text)")
      } else if !closedMeanwhile {
        var failed = retrying(state)
        failed.message = configuration.takeSaveFailureMessage()
        show(failed)
      }
    }
  }

  // MARK: - Note

  func undo() {
    guard !isSaving, let lastChange else { return }
    isSaving = true
    let leaves = leaves
    Task {
      var isSaved = true
      var reason: String?
      switch lastChange.undo {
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
      finish(reason.map { Note(rowID: lastChange.rowID, text: $0, canUndo: false) })
      announce(reason ?? "Undone.")
    }
  }

  /// Ends a change, or the undo of one.
  private func finish(_ note: Note?, undo: Undo? = nil) {
    self.note = note
    lastChange = undo.map { ($0, note?.rowID) }
    noteExpiry?.cancel()
    if note != nil {
      noteExpiry = Task { [noteDuration] in
        try? await Task.sleep(for: noteDuration)
        if !Task.isCancelled { self.note = nil }
      }
    }
    // ⌘Z reaches this through Edit > Undo, after anything typed into a field since.
    let undoManager = window?.undoManager
    undoManager?.removeAllActions(withTarget: self)
    if undo != nil {
      undoManager?.registerUndo(withTarget: self) { editor in
        MainActor.assumeIsolated { editor.undo() }
      }
    }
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
