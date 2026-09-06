import AppKit
import IbudoCore
import IbudoDiagnostics
import SwiftUI

public struct CommandPaletteShortcut: Equatable, Sendable {
  public let shortcut: Shortcut

  public init(_ rawValue: String) {
    shortcut = Shortcut(rawValue)
  }

  public var displayLabel: String {
    shortcut.normalized
  }

  public func matches(_ event: NSEvent) -> Bool {
    ShortcutEventAdapter.keyEvent(from: event)?.shortcut == shortcut
  }
}

public enum CommandPaletteShortcuts {
  public static let actions = CommandPaletteShortcut("cmd-k")
}

public enum CommandPaletteFocusDiagnostics {
  @MainActor
  public static var recordFirstResponderRequest:
    ([String: RuntimeTraceAttributeValue], RuntimeTraceStatus) -> Void = { _, _ in }
}

public struct CommandPaletteSearchField: NSViewRepresentable {
  @Binding var text: String
  let focusRequestToken: Int
  let isFocusActive: Bool
  let onTextChange: (String) -> Void
  let onSubmit: () -> Void
  let onEscape: () -> Void
  let onNavigation: (CommandPaletteNavigationIntent) -> Void
  let onActions: () -> Void

  public init(
    text: Binding<String>,
    focusRequestToken: Int = 0,
    isFocusActive: Bool = true,
    onTextChange: @escaping (String) -> Void,
    onSubmit: @escaping () -> Void,
    onEscape: @escaping () -> Void,
    onNavigation: @escaping (CommandPaletteNavigationIntent) -> Void,
    onActions: @escaping () -> Void
  ) {
    _text = text
    self.focusRequestToken = focusRequestToken
    self.isFocusActive = isFocusActive
    self.onTextChange = onTextChange
    self.onSubmit = onSubmit
    self.onEscape = onEscape
    self.onNavigation = onNavigation
    self.onActions = onActions
  }

  public func makeNSView(context: Context) -> NSTextField {
    let field = CommandPaletteNSTextField()
    field.delegate = context.coordinator
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.applyThemeStyling()
    field.placeholderString = "Search apps and commands"
    field.onSubmit = onSubmit
    field.onEscape = onEscape
    field.onNavigation = onNavigation
    field.onActions = onActions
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
      field.applyThemeStyling()
      field.onSubmit = onSubmit
      field.onEscape = onEscape
      field.onNavigation = onNavigation
      field.onActions = onActions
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

class CommandPaletteFocusableNSTextField: NSTextField {
  private var requestedInitialFocus = false
  private var focusRequestPending = false
  private var pendingFocusIsInitial = true
  private var hasAttachedToWindow = false
  private var focusGeneration = 0
  var isFocusActive = true {
    didSet {
      if isFocusActive != oldValue { invalidateFocusRequests() }
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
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
  }

  func applyThemeStyling() {
    font = IbudoTheme.uiFont(size: 16, weight: .regular)
    textColor = IbudoTheme.nsForeground
  }

  func requestInitialFocus(attemptsRemaining: Int = 5) {
    requestFocus(onlyIfInitial: true, attemptsRemaining: attemptsRemaining)
  }

  func requestFocus(attemptsRemaining: Int = 5) {
    requestFocus(onlyIfInitial: false, attemptsRemaining: attemptsRemaining)
  }

  private func requestFocus(onlyIfInitial: Bool, attemptsRemaining: Int) {
    guard isFocusActive, attemptsRemaining > 0,
      !(onlyIfInitial && (requestedInitialFocus || focusRequestPending))
    else { return }
    invalidateFocusRequests()
    enqueueFocus(
      onlyIfInitial: onlyIfInitial, attemptsRemaining: attemptsRemaining,
      generation: focusGeneration)
  }

  private func enqueueFocus(onlyIfInitial: Bool, attemptsRemaining: Int, generation: Int) {
    guard attemptsRemaining > 0 else { return }
    focusRequestPending = true
    pendingFocusIsInitial = onlyIfInitial
    let expectedWindow = window
    let expectedResponder = window?.firstResponder
    let expectedEditorOwner = (expectedResponder as? NSTextView)?.delegate
    DispatchQueue.main.async {
      [weak self, weak expectedWindow, weak expectedResponder, weak expectedEditorOwner] in
      guard let self, self.isFocusActive, self.focusGeneration == generation else { return }
      self.focusRequestPending = false
      guard let window = self.window else {
        self.enqueueFocus(
          onlyIfInitial: onlyIfInitial, attemptsRemaining: attemptsRemaining - 1,
          generation: generation)
        return
      }
      guard let expectedWindow, window === expectedWindow,
        window.firstResponder === expectedResponder,
        (window.firstResponder as? NSTextView)?.delegate === expectedEditorOwner
      else { return }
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
    [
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
    ]
  }
}

final class CommandPaletteNSTextField: CommandPaletteFocusableNSTextField {
  var onSubmit: () -> Void = {}
  var onEscape: () -> Void = {}
  var onNavigation: (CommandPaletteNavigationIntent) -> Void = { _ in }
  var onActions: () -> Void = {}

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if CommandPaletteShortcuts.actions.matches(event) {
      onActions()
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
  var onNavigation: (CommandPaletteNavigationIntent) -> Void = { _ in }
  private var keyDownMonitor: Any?

  deinit {
    removeKeyDownMonitor()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    removeKeyDownMonitor()
    guard window != nil else {
      return
    }
    keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, let window = self.window else {
        return event
      }
      let editor = self.currentEditor()
      return self.handleMonitoredKeyDown(
        event,
        ownsFieldEditor: editor != nil && window.firstResponder === editor,
        isEventWindow: event.window === window
      )
    }
  }

  override func applyThemeStyling() {
    font = IbudoTheme.uiFont(
      size: CommandPaletteActionListLayout.searchFontSize,
      weight: .regular
    )
    textColor = IbudoTheme.nsForeground
    if let placeholderString, let font {
      placeholderAttributedString = NSAttributedString(
        string: placeholderString,
        attributes: [
          .font: font,
          .foregroundColor: IbudoTheme.nsForeground.withAlphaComponent(0.50),
        ]
      )
    }
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard let intent = commandPaletteModifiedNavigationIntent(for: event) else {
      return super.performKeyEquivalent(with: event)
    }
    onNavigation(intent)
    return true
  }

  func handleMonitoredKeyDown(
    _ event: NSEvent,
    ownsFieldEditor: Bool,
    isEventWindow: Bool
  ) -> NSEvent? {
    guard ownsFieldEditor, isEventWindow,
      let intent = commandPaletteModifiedNavigationIntent(for: event)
    else {
      return event
    }
    onNavigation(intent)
    return nil
  }

  private func removeKeyDownMonitor() {
    guard let keyDownMonitor else {
      return
    }
    NSEvent.removeMonitor(keyDownMonitor)
    self.keyDownMonitor = nil
  }
}

private func commandPaletteModifiedNavigationIntent(
  for event: NSEvent
) -> CommandPaletteNavigationIntent? {
  let modifiers = event.modifierFlags
    .intersection(.deviceIndependentFlagsMask)
    .subtracting([.function, .numericPad])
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

private func commandPaletteNavigationIntent(
  for event: NSEvent
) -> CommandPaletteNavigationIntent? {
  guard event.type == .keyDown else {
    return nil
  }
  let modifiers = event.modifierFlags
    .intersection(.deviceIndependentFlagsMask)
    .subtracting([.function, .numericPad])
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
