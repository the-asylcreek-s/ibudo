import Foundation
import IbudoCore

public struct ShortcutKeyEvent: Equatable, Sendable {
  public let shortcut: Shortcut
  public let isTextInput: Bool

  public init(shortcut: Shortcut, isTextInput: Bool) {
    self.shortcut = shortcut
    self.isTextInput = isTextInput
  }
}

public enum ShortcutModalState: Equatable, Sendable {
  case inactive
  case active
}

public enum ShortcutRouteOwner: Equatable, Sendable {
  case shortcutRecorder
  case modal
  case commandPalette
  case composer
  case leader
  case popup
  case floatingPane
  /// The floating pane's own close. The window that had the key closes itself.
  case floatingPaneClose
}

public struct ShortcutRouteContext: Equatable, Sendable {
  public let activeContexts: [KeymapContext]
  public let shortcutRecorderActive: Bool
  public let modalState: ShortcutModalState
  public let commandPaletteOpen: Bool
  public let composerFocused: Bool
  public let nativeTextInputFocused: Bool
  public let firstResponderHasMarkedText: Bool
  public let paneKeyboardFocused: Bool
  public let terminalFocused: Bool
  public let popupFocused: Bool
  public let floatingPaneFocused: Bool
  /// Whether the pane in the popup or the floating pane is an SSH one.
  public let paneWindowHoldsSSH: Bool
  public let actionContext: ActionContextSnapshot

  public init(
    activeContexts: [KeymapContext],
    shortcutRecorderActive: Bool = false,
    modalState: ShortcutModalState = .inactive,
    commandPaletteOpen: Bool = false,
    composerFocused: Bool = false,
    nativeTextInputFocused: Bool = false,
    firstResponderHasMarkedText: Bool = false,
    paneKeyboardFocused: Bool? = nil,
    terminalFocused: Bool = false,
    popupFocused: Bool = false,
    floatingPaneFocused: Bool = false,
    paneWindowHoldsSSH: Bool = false,
    actionContext: ActionContextSnapshot
  ) {
    self.activeContexts = activeContexts
    self.shortcutRecorderActive = shortcutRecorderActive
    self.modalState = modalState
    self.commandPaletteOpen = commandPaletteOpen
    self.composerFocused = composerFocused
    self.nativeTextInputFocused = nativeTextInputFocused
    self.firstResponderHasMarkedText = firstResponderHasMarkedText
    self.paneKeyboardFocused = paneKeyboardFocused ?? terminalFocused
    self.terminalFocused = terminalFocused
    self.popupFocused = popupFocused
    self.floatingPaneFocused = floatingPaneFocused
    self.paneWindowHoldsSSH = paneWindowHoldsSSH
    self.actionContext = actionContext
  }
}

public enum ShortcutRouteDecision: Equatable, Sendable {
  case handled(ShortcutRouteOwner)
  case dispatch(ActionRequest, ActionContextSnapshot)
  case terminalPassthrough
  case nativeInputPassthrough
  case appKitPassthrough
}

public enum ShortcutRouteEffect: Equatable, Sendable {
  case scheduleLeaderTimeout
  case cancelLeaderTimeout
  /// The key ended the sequence without matching any binding.
  case rejectLeaderKey
}

/// A key that can follow the keys entered so far.
public struct LeaderContinuation: Equatable, Sendable {
  public let key: String
  /// Set when this key completes a binding.
  public let request: ActionRequest?
  /// Actions reached by pressing more keys after this one.
  public let followUpActionIDs: [ActionID]
  /// The keymap's name for the prefix this key opens, if it names one.
  public let groupName: String?

  public init(
    key: String, request: ActionRequest?, followUpActionIDs: [ActionID], groupName: String? = nil
  ) {
    self.key = key
    self.request = request
    self.followUpActionIDs = followUpActionIDs
    self.groupName = groupName
  }
}

public struct LeaderPendingState: Equatable, Sendable {
  public let activeContexts: [KeymapContext]
  public let enteredStrokes: [String]

  public init(activeContexts: [KeymapContext], enteredStrokes: [String]) {
    self.activeContexts = activeContexts
    self.enteredStrokes = enteredStrokes
  }
}

public struct ShortcutRouteResult: Equatable, Sendable {
  public let decision: ShortcutRouteDecision
  public let effects: [ShortcutRouteEffect]
  public let pendingState: LeaderPendingState?

  public init(
    decision: ShortcutRouteDecision,
    effects: [ShortcutRouteEffect] = [],
    pendingState: LeaderPendingState? = nil
  ) {
    self.decision = decision
    self.effects = effects
    self.pendingState = pendingState
  }
}

public struct LeaderRoutingSession: Equatable, Sendable {
  public private(set) var pendingState: LeaderPendingState?

  public init(pendingState: LeaderPendingState? = nil) {
    self.pendingState = pendingState
  }

  fileprivate mutating func setPending(_ pendingState: LeaderPendingState?) {
    self.pendingState = pendingState
  }

  fileprivate mutating func clearPending() {
    pendingState = nil
  }
}

public enum LeaderRoutingCancellationContext: Equatable, Sendable {
  case focusChanged
  case shortcutRecorderActivated
  case modalActivated
  case commandPaletteActivated
  case firstResponderMarkedText
  case activeContextsChanged
  case appDeactivated
  case keyWindowChanged
}

public struct ShortcutRouter: Sendable {
  private let map: EffectiveShortcutMap
  private let configuredLeader: ConfiguredLeaderShortcut?

  public init(map: EffectiveShortcutMap) {
    self.map = map
    configuredLeader = map.configuredLeader
  }

  public func route(
    _ event: ShortcutKeyEvent,
    context: ShortcutRouteContext
  ) -> ShortcutRouteDecision {
    preLeaderRoute(event, context: context)
  }

  public func route(
    _ event: ShortcutKeyEvent,
    context: ShortcutRouteContext,
    session: inout LeaderRoutingSession
  ) -> ShortcutRouteResult {
    let preLeaderDecision = preLeaderRoute(event, context: context)

    if let pendingState = session.pendingState {
      return routePendingLeader(
        event,
        context: context,
        pendingState: pendingState,
        preLeaderDecision: preLeaderDecision,
        session: &session
      )
    }

    guard shouldStartLeader(for: event, context: context, preLeaderDecision: preLeaderDecision)
    else {
      return ShortcutRouteResult(decision: preLeaderDecision)
    }

    let pendingState = LeaderPendingState(
      activeContexts: routableActiveContexts(for: context),
      enteredStrokes: []
    )
    session.setPending(pendingState)
    return ShortcutRouteResult(
      decision: .handled(.leader),
      effects: [.scheduleLeaderTimeout],
      pendingState: pendingState
    )
  }

  public func cancelPendingLeader(
    because _: LeaderRoutingCancellationContext,
    session: inout LeaderRoutingSession
  ) -> ShortcutRouteResult {
    guard session.pendingState != nil else {
      return ShortcutRouteResult(decision: .appKitPassthrough)
    }

    session.clearPending()
    return ShortcutRouteResult(
      decision: .handled(.leader),
      effects: [.cancelLeaderTimeout]
    )
  }

  private func preLeaderRoute(
    _ event: ShortcutKeyEvent,
    context: ShortcutRouteContext
  ) -> ShortcutRouteDecision {
    if context.popupFocused || context.floatingPaneFocused {
      return paneWindowRoute(event, context: context)
    }

    if context.commandPaletteOpen {
      if StandardMacCommand(shortcut: event.shortcut) != nil {
        return .appKitPassthrough
      }
      if context.nativeTextInputFocused && context.firstResponderHasMarkedText {
        return .nativeInputPassthrough
      }
      if event.shortcut == Shortcut("tab") || event.shortcut == Shortcut("shift-tab") {
        // The focused search field enters a highlighted scope on Tab and swallows shift-Tab.
        return context.nativeTextInputFocused ? .nativeInputPassthrough : .handled(.commandPalette)
      }
      if context.nativeTextInputFocused
        && (event.isTextInput
          || Self.commandPaletteHandledShortcuts.contains(event.shortcut)
          || Self.nativeInputOwns(event)
          || (event.shortcut.normalized.split(separator: "-").contains("ctrl")
            && !event.shortcut.normalized.split(separator: "-").contains("cmd")))
      {
        return .nativeInputPassthrough
      }
      return .handled(.commandPalette)
    }

    if context.shortcutRecorderActive {
      return .handled(.shortcutRecorder)
    }

    if context.modalState == .active {
      if Self.modalHandledShortcuts.contains(event.shortcut) {
        return .handled(.modal)
      }
      return Self.modalPassthroughDecision(event, context: context)
    }


    if context.firstResponderHasMarkedText {
      return .nativeInputPassthrough
    }

    if context.composerFocused && event.shortcut == Shortcut(ShortcutKeyName.escape) {
      return .nativeInputPassthrough
    }

    if context.nativeTextInputFocused && Self.nativeInputOwns(event) {
      return .nativeInputPassthrough
    }

    // A leader that types or edits keeps that meaning inside a text field.
    if (context.composerFocused || context.nativeTextInputFocused)
      && configuredLeader?.shortcut == event.shortcut
      && (Self.nativeInputOwns(event) || Self.textSystemControlShortcuts.contains(event.shortcut))
    {
      return .nativeInputPassthrough
    }

    if shouldPreviewLeader(for: event, context: context) {
      return .handled(.leader)
    }

    if let binding = map.binding(for: event.shortcut, in: routableActiveContexts(for: context)) {
      return .dispatch(binding.request, context.actionContext)
    }

    if context.terminalFocused {
      return .terminalPassthrough
    }

    return .appKitPassthrough
  }

  /// The popup and the floating pane hold one terminal each. Their keys never start the leader or
  /// act on the main window.
  private func paneWindowRoute(
    _ event: ShortcutKeyEvent,
    context: ShortcutRouteContext
  ) -> ShortcutRouteDecision {
    if context.firstResponderHasMarkedText {
      return .nativeInputPassthrough
    }
    if StandardMacCommand(shortcut: event.shortcut) != nil {
      return .appKitPassthrough
    }
    let contexts = (context.paneWindowHoldsSSH ? [.sshPane] : []) + Self.paneWindowContexts
    guard let binding = map.binding(for: event.shortcut, in: contexts) else {
      return .terminalPassthrough
    }
    if binding.request.id == "input.send_key" {
      return .dispatch(binding.request, context.actionContext)
    }
    if context.floatingPaneFocused {
      if binding.request.id == "pane.close" {
        return .handled(.floatingPaneClose)
      }
      if binding.request.id == "terminal.dock_floating_pane" {
        return .dispatch(binding.request, context.actionContext)
      }
      if let place = FloatingPaneDock.allCases.first(where: {
        [$0.actionID, $0.openingActionID].contains(binding.request.id)
      }) {
        return .dispatch(ActionRequest(id: place.actionID), context.actionContext)
      }
      // A key with ⌘ is consumed, so the menu cannot run it on the main window. The rest is the
      // program's.
      return event.shortcut.normalized.split(separator: "-").contains("cmd")
        ? .handled(.floatingPane) : .terminalPassthrough
    }
    if binding.request.id.rawValue.hasPrefix("popup.") {
      return .dispatch(binding.request, context.actionContext)
    }
    if binding.request.id == "pane.close" {
      return .dispatch(ActionRequest(id: "popup.put_back"), context.actionContext)
    }
    // Consumed, so the menu cannot run it on the main window instead.
    return .handled(.popup)
  }

  private func routePendingLeader(
    _ event: ShortcutKeyEvent,
    context: ShortcutRouteContext,
    pendingState: LeaderPendingState,
    preLeaderDecision: ShortcutRouteDecision,
    session: inout LeaderRoutingSession
  ) -> ShortcutRouteResult {
    if context.commandPaletteOpen {
      session.clearPending()
      return ShortcutRouteResult(
        decision: preLeaderDecision,
        effects: [.cancelLeaderTimeout]
      )
    }

    if context.firstResponderHasMarkedText {
      session.clearPending()
      return ShortcutRouteResult(
        decision: .nativeInputPassthrough,
        effects: [.cancelLeaderTimeout]
      )
    }

    if let takeoverDecision = pendingLeaderTakeoverDecision(
      context: context,
      preLeaderDecision: preLeaderDecision
    ) {
      session.clearPending()
      return ShortcutRouteResult(
        decision: takeoverDecision,
        effects: [.cancelLeaderTimeout]
      )
    }

    if event.shortcut == Shortcut(ShortcutKeyName.escape) {
      session.clearPending()
      return ShortcutRouteResult(
        decision: .handled(.leader),
        effects: [.cancelLeaderTimeout]
      )
    }

    // A key the keymap binds next wins over its editing meaning below.
    let boundNext = activeLeaderSequences(in: pendingState.activeContexts).contains {
      $0.keys.starts(with: pendingState.enteredStrokes + [event.shortcut.normalized])
    }

    if event.shortcut == Shortcut(ShortcutKeyName.backspace), !boundNext {
      guard !pendingState.enteredStrokes.isEmpty else {
        session.clearPending()
        return ShortcutRouteResult(decision: .handled(.leader), effects: [.cancelLeaderTimeout])
      }
      let previous = LeaderPendingState(
        activeContexts: pendingState.activeContexts,
        enteredStrokes: Array(pendingState.enteredStrokes.dropLast()))
      session.setPending(previous)
      return ShortcutRouteResult(
        decision: .handled(.leader), effects: [.scheduleLeaderTimeout], pendingState: previous)
    }

    // Enter picks a binding that is also the prefix of a longer one.
    if event.shortcut == Shortcut(ShortcutKeyName.returnKey), !boundNext,
      let binding = map.leaderBinding(
        for: LeaderSequence(keys: pendingState.enteredStrokes), in: pendingState.activeContexts)
    {
      session.clearPending()
      return ShortcutRouteResult(
        decision: .dispatch(binding.request, context.actionContext),
        effects: [.cancelLeaderTimeout])
    }

    let strokes = pendingState.enteredStrokes + [event.shortcut.normalized]
    let sequence = LeaderSequence(keys: strokes)
    let exactBinding = map.leaderBinding(for: sequence, in: pendingState.activeContexts)
    let hasLongerMatch = activeLeaderSequences(in: pendingState.activeContexts)
      .contains { candidate in
        candidate.keys.starts(with: strokes) && candidate.keys.count > strokes.count
      }

    if let exactBinding, !hasLongerMatch {
      session.clearPending()
      return ShortcutRouteResult(
        decision: .dispatch(exactBinding.request, context.actionContext),
        effects: [.cancelLeaderTimeout]
      )
    }

    guard exactBinding != nil || hasLongerMatch else {
      session.clearPending()
      return ShortcutRouteResult(
        decision: .handled(.leader),
        effects: [.cancelLeaderTimeout, .rejectLeaderKey]
      )
    }

    let nextPendingState = LeaderPendingState(
      activeContexts: pendingState.activeContexts,
      enteredStrokes: strokes
    )
    session.setPending(nextPendingState)
    return ShortcutRouteResult(
      decision: .handled(.leader),
      effects: [.scheduleLeaderTimeout],
      pendingState: nextPendingState
    )
  }

  private func pendingLeaderTakeoverDecision(
    context: ShortcutRouteContext,
    preLeaderDecision: ShortcutRouteDecision
  ) -> ShortcutRouteDecision? {
    switch preLeaderDecision {
    case .handled(.shortcutRecorder),
      .handled(.modal),
      .handled(.commandPalette),
      .handled(.composer),
      .handled(.popup),
      .handled(.floatingPane),
      .handled(.floatingPaneClose):
      return preLeaderDecision
    case .appKitPassthrough where context.modalState == .active || context.commandPaletteOpen:
      return preLeaderDecision
    case .nativeInputPassthrough where context.modalState == .active:
      return preLeaderDecision
    case .handled(.leader),
      .dispatch,
      .terminalPassthrough,
      .nativeInputPassthrough,
      .appKitPassthrough:
      return nil
    }
  }

  private func shouldStartLeader(
    for event: ShortcutKeyEvent,
    context: ShortcutRouteContext,
    preLeaderDecision: ShortcutRouteDecision
  ) -> Bool {
    guard preLeaderDecision == .handled(.leader) else {
      return false
    }
    return shouldPreviewLeader(for: event, context: context)
  }

  private func shouldPreviewLeader(
    for event: ShortcutKeyEvent,
    context: ShortcutRouteContext
  ) -> Bool {
    guard configuredLeader?.shortcut == event.shortcut else {
      return false
    }
    return !activeLeaderSequences(in: routableActiveContexts(for: context)).isEmpty
  }

  private func routableActiveContexts(for context: ShortcutRouteContext) -> [KeymapContext] {
    guard !context.paneKeyboardFocused else {
      return context.activeContexts
    }
    return context.activeContexts.filter { !Self.paneKeymapContexts.contains($0) }
  }

  public func leaderContinuations(for pendingState: LeaderPendingState) -> [LeaderContinuation] {
    let entered = pendingState.enteredStrokes
    let longer = activeLeaderSequences(in: pendingState.activeContexts)
      .filter { $0.keys.count > entered.count && $0.keys.starts(with: entered) }
    var keys: [String] = []
    for sequence in longer where !keys.contains(sequence.keys[entered.count]) {
      keys.append(sequence.keys[entered.count])
    }
    return keys.map { key in
      let next = entered + [key]
      return LeaderContinuation(
        key: key,
        request: map.leaderBinding(
          for: LeaderSequence(keys: next), in: pendingState.activeContexts)?.request,
        followUpActionIDs: longer
          .filter { $0.keys.count > next.count && $0.keys.starts(with: next) }
          .compactMap { map.leaderBinding(for: $0, in: pendingState.activeContexts)?.request.id },
        groupName: map.leaderGroupName(
          for: LeaderSequence(keys: next), in: pendingState.activeContexts))
    }
  }

  private func activeLeaderSequences(in contexts: [KeymapContext]) -> [LeaderSequence] {
    var sequences: [LeaderSequence] = []
    for binding in map.allLeaderBindings() {
      guard map.leaderBinding(for: binding.sequence, in: contexts) != nil else {
        continue
      }
      if !sequences.contains(binding.sequence) {
        sequences.append(binding.sequence)
      }
    }
    return sequences
  }

  private static let commandPaletteHandledShortcuts: Set<Shortcut> = Set(
    [
      Shortcut("cmd-k"),
      Shortcut(ShortcutKeyName.upArrow),
      Shortcut(ShortcutKeyName.downArrow),
      Shortcut(ShortcutKeyName.returnKey),
      Shortcut(ShortcutKeyName.escape),
    ] + (1...9).map { Shortcut("cmd-\($0)") })

  /// The Control keys macOS binds to text editing.
  private static let textSystemControlShortcuts: Set<Shortcut> = Set(
    "abdefhklnoptvy".map { Shortcut("ctrl-\($0)") })

  private static let nativeInputOwnedShortcuts = ShortcutKeyName.nativeTextInputOwnedShortcuts

  /// The contexts that can act on a terminal pane or its window. Panel and palette contexts stay
  /// out: they bind plain keys such as Return.
  private static let paneWindowContexts: [KeymapContext] = [
    .terminalPane, .pane, .workspaceTab, .workspace,
  ]

  private static let paneKeymapContexts: Set<KeymapContext> = [
    .browserPane,
    .diffPane,
    .filePreviewPane,
    .pane,
    .sshPane,
    .terminalPane,
  ]

  private static let modalHandledShortcuts: Set<Shortcut> = [
    Shortcut(ShortcutKeyName.escape),
    Shortcut(ShortcutKeyName.returnKey),
  ]

  private static func modalPassthroughDecision(
    _ event: ShortcutKeyEvent,
    context: ShortcutRouteContext
  ) -> ShortcutRouteDecision {
    if context.firstResponderHasMarkedText {
      return .nativeInputPassthrough
    }
    if context.nativeTextInputFocused && nativeInputOwns(event) {
      return .nativeInputPassthrough
    }
    return .appKitPassthrough
  }

  private static func nativeInputOwns(_ event: ShortcutKeyEvent) -> Bool {
    event.isTextInput
      || nativeInputOwnedShortcuts.contains(event.shortcut)
      || isOptionTextInputShortcut(event.shortcut)
  }

  private static func isOptionTextInputShortcut(_ shortcut: Shortcut) -> Bool {
    let parts = shortcut.normalized.split(separator: "-").map(String.init)
    guard let key = parts.last else {
      return false
    }

    let modifiers = Array(parts.dropLast())
    guard
      modifiers == [ShortcutModifierName.option]
        || modifiers == [ShortcutModifierName.option, ShortcutModifierName.shift]
    else {
      return false
    }

    return key.count == 1 || key == ShortcutKeyName.space
  }
}
