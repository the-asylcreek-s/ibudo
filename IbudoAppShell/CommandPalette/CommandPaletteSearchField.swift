import AppKit
import IbudoCore
import IbudoDiagnostics
import SwiftUI

public struct CommandPaletteShortcut: Equatable, Sendable {
  public let shortcut: Shortcut

  public init(_ rawValue: String) {
    shortcut = Shortcut(rawValue)
  }

  public func matches(_ event: NSEvent) -> Bool {
    ShortcutEventAdapter.keyEvent(from: event)?.shortcut == shortcut
  }
}

public enum CommandPaletteShortcuts {
  public static let actions = CommandPaletteShortcut("cmd-k")

  /// The zero-based row index for ⌘1…⌘9, matched the way the router sees the event.
  public static func runRow(for event: NSEvent) -> Int? {
    guard let shortcut = ShortcutEventAdapter.keyEvent(from: event)?.shortcut.normalized,
      shortcut.hasPrefix("cmd-"), let digit = Int(shortcut.dropFirst(4)), (1...9).contains(digit)
    else { return nil }
    return digit - 1
  }
}

public enum CommandPaletteFocusDiagnostics {
  @MainActor
  public static var recordLifecycle: (String, [String: RuntimeTraceAttributeValue]) -> Void = { _, _ in }

  @MainActor
  public static var recordFirstResponderRequest:
    ([String: RuntimeTraceAttributeValue], RuntimeTraceStatus) -> Void = { _, _ in }
}

public struct CommandPaletteSearchField: NSViewRepresentable {
  @Binding var text: String
  let placeholder: String
  let focusRequestToken: Int
  let isFocusActive: Bool
  let onTextChange: (String) -> Void
  let onSubmit: () -> Void
  let onEscape: () -> Void
  let onTab: () -> Void
  let onBackspaceEmpty: () -> Bool
  let onNavigation: (CommandPaletteNavigationIntent) -> Void
  let onActions: () -> Void
  let onRunRow: (Int) -> Void

  public init(
    text: Binding<String>,
    placeholder: String = "Search commands, files, branches…",
    focusRequestToken: Int = 0,
    isFocusActive: Bool = true,
    onTextChange: @escaping (String) -> Void,
    onSubmit: @escaping () -> Void,
    onEscape: @escaping () -> Void,
    onTab: @escaping () -> Void = {},
    onBackspaceEmpty: @escaping () -> Bool = { false },
    onNavigation: @escaping (CommandPaletteNavigationIntent) -> Void,
    onActions: @escaping () -> Void,
    onRunRow: @escaping (Int) -> Void = { _ in }
  ) {
    _text = text
    self.placeholder = placeholder
    self.focusRequestToken = focusRequestToken
    self.isFocusActive = isFocusActive
    self.onTextChange = onTextChange
    self.onSubmit = onSubmit
    self.onEscape = onEscape
    self.onTab = onTab
    self.onBackspaceEmpty = onBackspaceEmpty
    self.onNavigation = onNavigation
    self.onActions = onActions
    self.onRunRow = onRunRow
  }

  public func makeNSView(context: Context) -> NSTextField {
    let field = CommandPaletteNSTextField()
    field.delegate = context.coordinator
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.applyThemeStyling()
    field.placeholderString = placeholder
    field.onSubmit = onSubmit
    field.onEscape = onEscape
    field.onNavigation = onNavigation
    field.onActions = onActions
    field.onRunRow = onRunRow
    context.coordinator.lastFocusRequestToken = focusRequestToken

    field.isFocusActive = isFocusActive
    field.requestInitialFocus()

    return field
  }

  public func updateNSView(_ nsView: NSTextField, context: Context) {
    context.coordinator.parent = self
    if nsView.stringValue != text {
      nsView.stringValue = text
    }
    if let field = nsView as? CommandPaletteNSTextField {
      field.isFocusActive = isFocusActive
      if field.placeholderString != placeholder { field.placeholderString = placeholder }
      field.applyThemeStyling()
      field.onSubmit = onSubmit
      field.onEscape = onEscape
      field.onNavigation = onNavigation
      field.onActions = onActions
      field.onRunRow = onRunRow
      if context.coordinator.lastFocusRequestToken != focusRequestToken {
        context.coordinator.lastFocusRequestToken = focusRequestToken
        field.requestFocus()
      }
      field.requestInitialFocus()
    }
  }

  public static func dismantleNSView(_ nsView: NSTextField, coordinator: Coordinator) {
    (nsView as? CommandPaletteFocusableNSTextField)?.isFocusActive = false
    nsView.delegate = nil
  }

  public func makeCoordinator() -> Coordinator {
    Coordinator(parent: self)
  }

  public final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: CommandPaletteSearchField
    var lastFocusRequestToken: Int
    var currentEvent: @MainActor () -> NSEvent?

    init(parent: CommandPaletteSearchField) {
      self.parent = parent
      lastFocusRequestToken = parent.focusRequestToken
      currentEvent = { NSApp?.currentEvent }
    }

    public func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else {
        return
      }
      parent.onTextChange(field.stringValue)
    }

    public func control(
      _ control: NSControl,
      textView: NSTextView,
      doCommandBy commandSelector: Selector
    ) -> Bool {
      guard !textView.hasMarkedText() else { return false }
      if let intent = commandPaletteNavigationIntent(
        commandSelector: commandSelector,
        currentEvent: currentEvent()
      ) {
        parent.onNavigation(intent)
        return true
      }

      switch commandSelector {
      case #selector(NSResponder.insertTab(_:)):
        parent.onTab()
        return true
      case #selector(NSResponder.insertBacktab(_:)):
        return true
      case #selector(NSResponder.cancelOperation(_:)):
        parent.onEscape()
        return true
      case #selector(NSResponder.insertNewline(_:)):
        parent.onSubmit()
        return true
      case #selector(NSResponder.deleteBackward(_:)):
        return textView.string.isEmpty && parent.onBackspaceEmpty()
      default:
        return false
      }
    }
  }
}

public struct CommandPaletteActionListSearchField: NSViewRepresentable {
  @Binding var text: String
  let onTextChange: (String) -> Void
  let onSubmit: () -> Void
  let onEscape: () -> Void
  let onNavigation: (CommandPaletteNavigationIntent) -> Void

  public init(
    text: Binding<String>,
    onTextChange: @escaping (String) -> Void,
    onSubmit: @escaping () -> Void,
    onEscape: @escaping () -> Void,
    onNavigation: @escaping (CommandPaletteNavigationIntent) -> Void
  ) {
    _text = text
    self.onTextChange = onTextChange
    self.onSubmit = onSubmit
    self.onEscape = onEscape
    self.onNavigation = onNavigation
  }

  public func makeNSView(context: Context) -> NSTextField {
    let field = CommandPaletteActionListNSTextField()
    field.delegate = context.coordinator
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.placeholderString = "Search actions"
    field.applyThemeStyling()
    field.onNavigation = onNavigation

    field.requestInitialFocus()

    return field
  }

  public func updateNSView(_ nsView: NSTextField, context: Context) {
    context.coordinator.parent = self
    if nsView.stringValue != text {
      nsView.stringValue = text
    }
    if let field = nsView as? CommandPaletteActionListNSTextField {
      field.applyThemeStyling()
      field.onNavigation = onNavigation
      field.requestInitialFocus()
    }
  }

  public static func dismantleNSView(_ nsView: NSTextField, coordinator: Coordinator) {
    (nsView as? CommandPaletteFocusableNSTextField)?.isFocusActive = false
    nsView.delegate = nil
  }

  public func makeCoordinator() -> Coordinator {
    Coordinator(parent: self)
  }

  @MainActor
  public final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: CommandPaletteActionListSearchField
    var currentEvent: @MainActor () -> NSEvent?

    init(parent: CommandPaletteActionListSearchField) {
      self.parent = parent
      currentEvent = { NSApp?.currentEvent }
    }

    public func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else {
        return
      }
      parent.onTextChange(field.stringValue)
    }

    public func control(
      _ control: NSControl,
      textView: NSTextView,
      doCommandBy commandSelector: Selector
    ) -> Bool {
      guard !textView.hasMarkedText() else { return false }
      if let intent = commandPaletteNavigationIntent(
        commandSelector: commandSelector,
        currentEvent: currentEvent()
      ) {
        parent.onNavigation(intent)
        return true
      }

      switch commandSelector {
      case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
        return true
      case #selector(NSResponder.cancelOperation(_:)):
        parent.onEscape()
        return true
      case #selector(NSResponder.insertNewline(_:)):
        parent.onSubmit()
        return true
      default:
        return false
      }
    }
  }
}

class CommandPaletteFocusableNSTextField: NSTextField, ThemeRefreshing {
  func refreshTheme() { applyThemeStyling() }

  var onNavigation: (CommandPaletteNavigationIntent) -> Void = { _ in }
  private var requestedInitialFocus = false
  private var focusRequestPending = false
  private var pendingFocusIsInitial = true
  private var hasAttachedToWindow = false
  private var focusGeneration = 0
  private let focusDiagnosticID = UUID().uuidString
  private var lastRequestRejection: String?
  var isFocusActive = true {
    didSet {
      if isFocusActive != oldValue {
        recordFocusLifecycle("active_changed")
        invalidateFocusRequests()
      }
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    recordFocusLifecycle(window == nil ? "detached" : "attached")
    guard window != nil else {
      if hasAttachedToWindow { invalidateFocusRequests() }
      return
    }
    hasAttachedToWindow = true
    guard focusRequestPending else { return }
    let onlyIfInitial = pendingFocusIsInitial
    invalidateFocusRequests()
    requestFocus(onlyIfInitial: onlyIfInitial, attemptsRemaining: 5)
  }

  private func invalidateFocusRequests() {
    focusGeneration += 1
    focusRequestPending = false
    lastRequestRejection = nil
    recordFocusLifecycle("invalidated")
  }

  func applyThemeStyling() {
    font = IbudoTheme.uiFont(size: 14, weight: .regular)
    textColor = IbudoTheme.nsForeground
  }

  func requestInitialFocus(attemptsRemaining: Int = 5) {
    requestFocus(onlyIfInitial: true, attemptsRemaining: attemptsRemaining)
  }

  func requestFocus(attemptsRemaining: Int = 5) {
    requestFocus(onlyIfInitial: false, attemptsRemaining: attemptsRemaining)
  }

  private func requestFocus(onlyIfInitial: Bool, attemptsRemaining: Int) {
    let rejection: String?
    if !isFocusActive { rejection = "inactive" }
    else if attemptsRemaining <= 0 { rejection = "attempts_exhausted" }
    else if onlyIfInitial && requestedInitialFocus { rejection = "initial_already_accepted" }
    else if onlyIfInitial && focusRequestPending { rejection = "initial_pending" }
    else { rejection = nil }
    if let rejection {
      // SwiftUI asks for initial focus on every update. Record each stable rejection once.
      let rejectionKey = "\(onlyIfInitial):\(rejection)"
      if lastRequestRejection != rejectionKey {
        recordFocusLifecycle("request_rejected", attributes: [
          "focus.request.initial": .bool(onlyIfInitial),
          "focus.rejection": .string(rejection),
          "focus.attempts_remaining": .number(Double(attemptsRemaining)),
        ])
        lastRequestRejection = rejectionKey
      }
      return
    }
    recordFocusLifecycle("requested", attributes: ["focus.request.initial": .bool(onlyIfInitial)])
    invalidateFocusRequests()
    enqueueFocus(
      onlyIfInitial: onlyIfInitial, attemptsRemaining: attemptsRemaining,
      generation: focusGeneration)
  }

  private func enqueueFocus(onlyIfInitial: Bool, attemptsRemaining: Int, generation: Int) {
    guard attemptsRemaining > 0 else {
      recordFocusLifecycle("retry_exhausted", attributes: ["focus.request.initial": .bool(onlyIfInitial)])
      return
    }
    focusRequestPending = true
    pendingFocusIsInitial = onlyIfInitial
    let expectedWindow = window
    let expectedResponder = window?.firstResponder
    let expectedEditorOwner = (expectedResponder as? NSTextView)?.delegate
    let scheduledAt = ProcessInfo.processInfo.systemUptime
    var scheduled = focusLifecycleAttributes()
    scheduled["focus.request.initial"] = .bool(onlyIfInitial)
    scheduled["focus.scheduled_generation"] = .number(Double(generation))
    scheduled["focus.attempts_remaining"] = .number(Double(attemptsRemaining))
    scheduled.merge(Self.responderAttributes(
      window: expectedWindow, responder: expectedResponder, prefix: "expected"), uniquingKeysWith: { _, new in new })
    CommandPaletteFocusDiagnostics.recordLifecycle("scheduled", scheduled)
    let scheduledAttributes = scheduled
    DispatchQueue.main.async {
      [weak self, weak expectedWindow, weak expectedResponder, weak expectedEditorOwner] in
      var execution = scheduledAttributes
      execution["focus.queued_ms"] = .number((ProcessInfo.processInfo.systemUptime - scheduledAt) * 1_000)
      guard let self else {
        execution["focus.rejection"] = .string("field_released")
        CommandPaletteFocusDiagnostics.recordLifecycle("execution_rejected", execution)
        return
      }
      self.recordFocusLifecycle("executing", attributes: execution)
      guard self.isFocusActive, self.focusGeneration == generation else {
        execution["focus.rejection"] = .string(self.isFocusActive ? "generation_changed" : "inactive")
        self.recordFocusLifecycle("execution_rejected", attributes: execution)
        return
      }
      self.focusRequestPending = false
      guard let window = self.window else {
        execution["focus.rejection"] = .string("window_missing_retry")
        self.recordFocusLifecycle("execution_rejected", attributes: execution)
        self.enqueueFocus(
          onlyIfInitial: onlyIfInitial, attemptsRemaining: attemptsRemaining - 1,
          generation: generation)
        return
      }
      // AppKit returns focus to the containing window when the previous input resigns or detaches.
      guard let expectedWindow, window === expectedWindow,
        window.firstResponder === window
          || (window.firstResponder === expectedResponder
            && (window.firstResponder as? NSTextView)?.delegate === expectedEditorOwner)
      else {
        let rejection: String
        if expectedWindow == nil { rejection = "expected_window_missing" }
        else if window !== expectedWindow { rejection = "window_changed" }
        else if window.firstResponder !== expectedResponder { rejection = "responder_changed" }
        else { rejection = "editor_owner_changed" }
        execution["focus.rejection"] = .string(rejection)
        self.recordFocusLifecycle("execution_rejected", attributes: execution)
        return
      }
      let focusAccepted =
        self.currentEditor() != nil
        && window.firstResponder === self.currentEditor()
        || window.makeFirstResponder(self)
      CommandPaletteFocusDiagnostics.recordFirstResponderRequest(
        self.firstResponderRequestAttributes(
          onlyIfInitial: onlyIfInitial,
          attemptsRemaining: attemptsRemaining,
          accepted: focusAccepted,
          actualFirstResponder: window.firstResponder,
          window: window
        ),
        focusAccepted ? .succeeded : .failed
      )
      if focusAccepted {
        self.requestedInitialFocus = true
      } else {
        self.enqueueFocus(
          onlyIfInitial: onlyIfInitial, attemptsRemaining: attemptsRemaining - 1,
          generation: generation)
      }
    }
  }

  private func firstResponderRequestAttributes(
    onlyIfInitial: Bool,
    attemptsRemaining: Int,
    accepted: Bool,
    actualFirstResponder: NSResponder?,
    window: NSWindow
  ) -> [String: RuntimeTraceAttributeValue] {
    focusLifecycleAttributes().merging([
      "focus.reason": .string(
        onlyIfInitial ? "command_palette_initial_focus" : "command_palette_focus"
      ),
      "focus.owner.current": .string("command_palette"),
      "focus.owner.captured": .null,
      "focus.owner.restored": .null,
      "window.id": .string(String(window.windowNumber)),
      "appkit.first_responder.class": actualFirstResponder.map {
        .string(String(describing: type(of: $0)))
      } ?? .null,
      "appkit.first_responder.is_text_input": .bool(actualFirstResponder is NSTextInputClient),
      "appkit.first_responder.has_marked_text": .bool(
        ShortcutEventAdapter.responderHasMarkedText(actualFirstResponder)
      ),
      "appkit.first_responder.target.class": .string(String(describing: type(of: self))),
      "appkit.first_responder.target.is_text_input": .bool(true),
      "appkit.first_responder.request.accepted": .bool(accepted),
      "appkit.first_responder.attempts_remaining": .number(Double(attemptsRemaining)),
      "pane.focused.id": .null,
      "pane.focused.kind": .null,
      "pane.last_terminal_like.id": .null,
      "terminal_runtime.focused_pane.id": .null,
      "route.command_palette_open": .bool(true),
      "route.composer_focused": .null,
      "route.native_text_input_focused": .null,
      "route.terminal_focused": .null,
      "route.modal_active": .null,
      "diagnostic.code": .null,
    ], uniquingKeysWith: { _, new in new })
  }

  private func recordFocusLifecycle(
    _ event: String, attributes: [String: RuntimeTraceAttributeValue] = [:]
  ) {
    CommandPaletteFocusDiagnostics.recordLifecycle(
      event, attributes.merging(focusLifecycleAttributes(), uniquingKeysWith: { _, current in current }))
  }

  private func focusLifecycleAttributes() -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "focus.field.id": .string(focusDiagnosticID),
      "focus.field.class": .string(String(describing: type(of: self))),
      "focus.active": .bool(isFocusActive),
      "focus.initial_accepted": .bool(requestedInitialFocus),
      "focus.pending": .bool(focusRequestPending),
      "focus.pending_initial": .bool(pendingFocusIsInitial),
      "focus.generation": .number(Double(focusGeneration)),
    ]
    attributes.merge(Self.responderAttributes(
      window: window, responder: window?.firstResponder, prefix: "current"), uniquingKeysWith: { _, new in new })
    return attributes
  }

  private static func responderAttributes(
    window: NSWindow?, responder: NSResponder?, prefix: String
  ) -> [String: RuntimeTraceAttributeValue] {
    let owner = (responder as? NSTextView)?.delegate
    func identity(_ object: AnyObject?) -> RuntimeTraceAttributeValue {
      object.map { .string(String(describing: ObjectIdentifier($0))) } ?? .null
    }
    func className(_ object: AnyObject?) -> RuntimeTraceAttributeValue {
      object.map { .string(String(describing: type(of: $0))) } ?? .null
    }
    return [
      "focus.\(prefix).window": window.map { .number(Double($0.windowNumber)) } ?? .null,
      "focus.\(prefix).window_identity": identity(window),
      "focus.\(prefix).responder_identity": identity(responder),
      "focus.\(prefix).responder_class": className(responder),
      "focus.\(prefix).editor_owner_identity": identity(owner),
      "focus.\(prefix).editor_owner_class": className(owner),
    ]
  }
}

final class CommandPaletteNSTextField: CommandPaletteFocusableNSTextField {
  var onSubmit: () -> Void = {}
  var onEscape: () -> Void = {}
  var onActions: () -> Void = {}
  var onRunRow: (Int) -> Void = { _ in }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if CommandPaletteShortcuts.actions.matches(event) {
      onActions()
      return true
    }
    if let index = CommandPaletteShortcuts.runRow(for: event) {
      onRunRow(index)
      return true
    }
    if let intent = commandPaletteModifiedNavigationIntent(for: event) {
      onNavigation(intent)
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

}

final class CommandPaletteActionListNSTextField: CommandPaletteFocusableNSTextField {

  override func applyThemeStyling() {
    font = IbudoTheme.uiFont(
      size: CommandPaletteActionListLayout.searchFontSize,
      weight: .regular
    )
    textColor = IbudoTheme.nsForeground
    if let placeholder = placeholderString ?? placeholderAttributedString?.string, let font {
      placeholderAttributedString = NSAttributedString(
        string: placeholder,
        attributes: [
          .font: font,
          .foregroundColor: IbudoTheme.nsForeground.withAlphaComponent(0.50),
        ]
      )
    }
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    // ⌘1…⌘9 run root rows only; the action list swallows them instead of typing.
    if CommandPaletteShortcuts.runRow(for: event) != nil { return true }
    guard let intent = commandPaletteModifiedNavigationIntent(for: event) else {
      return super.performKeyEquivalent(with: event)
    }
    onNavigation(intent)
    return true
  }
}

private func commandPaletteModifiedNavigationIntent(
  for event: NSEvent
) -> CommandPaletteNavigationIntent? {
  let modifiers = event.modifierFlags
    .intersection(.deviceIndependentFlagsMask)
    .subtracting([.capsLock, .function, .numericPad])
  guard modifiers == [.option] || modifiers == [.command] else {
    return nil
  }
  return commandPaletteNavigationIntent(for: event)
}

private func commandPaletteNavigationIntent(
  commandSelector: Selector,
  currentEvent: NSEvent?
) -> CommandPaletteNavigationIntent? {
  if let currentEvent {
    return commandPaletteNavigationIntent(for: currentEvent)
  }

  switch commandSelector {
  case #selector(NSResponder.moveUp(_:)):
    return .previous
  case #selector(NSResponder.moveDown(_:)):
    return .next
  default:
    return nil
  }
}

func commandPaletteNavigationIntent(
  for event: NSEvent
) -> CommandPaletteNavigationIntent? {
  guard event.type == .keyDown else {
    return nil
  }
  let modifiers = event.modifierFlags
    .intersection(.deviceIndependentFlagsMask)
    .subtracting([.capsLock, .function, .numericPad])
  switch (event.charactersIgnoringModifiers, modifiers) {
  case ("\u{F700}", []):
    return .previous
  case ("\u{F701}", []):
    return .next
  case ("\u{F700}", [.option]):
    return .pageUp
  case ("\u{F701}", [.option]):
    return .pageDown
  case ("\u{F700}", [.command]):
    return .first
  case ("\u{F701}", [.command]):
    return .last
  default:
    return nil
  }
}
