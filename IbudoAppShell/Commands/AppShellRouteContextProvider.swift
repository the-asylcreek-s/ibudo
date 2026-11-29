import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics

public enum AppShellRouteContextProvider {
  @MainActor
  private final class WindowActionContextRegistration {
    weak var window: NSWindow?
    let context: @MainActor () -> ActionContextSnapshot
    var closeObserver: NSObjectProtocol?

    init(
      window: NSWindow,
      context: @escaping @MainActor () -> ActionContextSnapshot
    ) {
      self.window = window
      self.context = context
    }
  }

  @MainActor private static var windowActionContextRegistrations:
    [ObjectIdentifier: WindowActionContextRegistration] = [:]
  @MainActor public static var isCommandPaletteOpen: () -> Bool = { false }
  @MainActor public static var isComposerFocused: () -> Bool = { false }
  @MainActor public static var recordRouteContextDiagnostics:
    ([String: RuntimeTraceAttributeValue]) -> Void = { _ in }
  @MainActor public static var currentActionContext: () -> ActionContextSnapshot = {
    ActionContextSnapshot()
  }
  @MainActor public static var actionContextForWindow: (NSWindow) -> ActionContextSnapshot? = { _ in
    nil
  }
  @MainActor public static var focusTransitionCoordinator: FocusTransitionCoordinator?

  @MainActor
  public static func registerActionContext(
    for window: NSWindow,
    onClose: @escaping @MainActor @Sendable () -> Void = {},
    context: @escaping @MainActor () -> ActionContextSnapshot
  ) {
    let identifier = ObjectIdentifier(window)
    unregisterActionContext(identifier: identifier)
    windowActionContextRegistrations = windowActionContextRegistrations.filter {
      $0.value.window != nil
    }
    let registration = WindowActionContextRegistration(window: window, context: context)
    registration.closeObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification,
      object: window,
      queue: .main
    ) { _ in
      MainActor.assumeIsolated {
        unregisterActionContext(identifier: identifier)
        onClose()
      }
    }
    windowActionContextRegistrations[identifier] = registration
  }

  @MainActor
  public static func actionContext(for window: NSWindow) -> ActionContextSnapshot? {
    let identifier = ObjectIdentifier(window)
    if let registration = windowActionContextRegistrations[identifier] {
      guard registration.window === window else {
        unregisterActionContext(identifier: identifier)
        return actionContextForWindow(window)
      }
      return registration.context()
    }
    return actionContextForWindow(window)
  }

  @MainActor
  private static func unregisterActionContext(identifier: ObjectIdentifier) {
    guard let registration = windowActionContextRegistrations.removeValue(forKey: identifier)
    else {
      return
    }
    if let closeObserver = registration.closeObserver {
      NotificationCenter.default.removeObserver(closeObserver)
    }
  }

  @MainActor
  public static func routeContext(for event: NSEvent) -> ShortcutRouteContext {
    let window = event.window
    return routeContext(
      for: event,
      currentActionContext: currentActionContext,
      firstResponder: window?.firstResponder,
      focusedWindowID: window.map { String($0.windowNumber) },
      windowHasModalSurface: windowHasModalSurface(window)
    )
  }

  @MainActor
  static func routeContext(
    for event: NSEvent,
    currentActionContext: () -> ActionContextSnapshot
  ) -> ShortcutRouteContext {
    routeContext(
      for: event,
      currentActionContext: currentActionContext,
      firstResponder: nil,
      focusedWindowID: nil,
      windowHasModalSurface: false
    )
  }

  @MainActor
  static func routeContext(
    for event: NSEvent,
    currentActionContext: () -> ActionContextSnapshot,
    firstResponder: NSResponder?,
    focusedWindowID: String?,
    windowHasModalSurface: Bool = false
  ) -> ShortcutRouteContext {
    var actionContext = event.window.flatMap(actionContext(for:)) ?? currentActionContext()
    actionContext.focusedWindowID = focusedWindowID
    let firstResponderIsNativeTextInput = isNativeTextInput(firstResponder)
    let firstResponderIsComposer = isComposerTextInput(firstResponder)
    let firstResponderHasMarkedText = ShortcutEventAdapter.responderHasMarkedText(firstResponder)
    let context =
      focusTransitionCoordinator?.routeContext(
        for: event,
        currentActionContext: currentActionContext,
        firstResponder: firstResponder,
        focusedWindowID: focusedWindowID,
        windowHasModalSurface: windowHasModalSurface
      )
      ?? fallbackRouteContext(
        actionContext: actionContext,
        firstResponderIsComposer: firstResponderIsComposer,
        firstResponderIsNativeTextInput: firstResponderIsNativeTextInput,
        firstResponderHasMarkedText: firstResponderHasMarkedText,
        windowHasModalSurface: windowHasModalSurface,
        paletteOpen: CommandPaletteKeyboardInput.owns(event.window),
        paletteEditorFocused: CommandPaletteKeyboardInput.hasActiveEditor(in: event.window)
      )
    recordRouteContextDiagnostics(
      diagnosticAttributes(
        context: context,
        firstResponder: firstResponder,
        firstResponderIsNativeTextInput: firstResponderIsNativeTextInput,
        focusedWindowID: focusedWindowID
      )
    )
    return context
  }

  @MainActor
  private static func fallbackRouteContext(
    actionContext: ActionContextSnapshot,
    firstResponderIsComposer: Bool,
    firstResponderIsNativeTextInput: Bool,
    firstResponderHasMarkedText: Bool,
    windowHasModalSurface: Bool,
    paletteOpen: Bool,
    paletteEditorFocused: Bool
  ) -> ShortcutRouteContext {
    let modalState: ShortcutModalState =
      actionContext.modalState == nil && !windowHasModalSurface ? .inactive : .active
    let composerFocused = firstResponderIsComposer || isComposerFocused()
    let terminalFocused =
      !paletteOpen
      && !composerFocused
      && modalState == .inactive
      && !firstResponderIsNativeTextInput
      && actionContext.keyboardOwnerPane?.kind.isTerminalLike == true
    let paneKeyboardFocused =
      !paletteOpen
      && !composerFocused
      && modalState == .inactive
      && !firstResponderIsNativeTextInput
      && actionContext.keyboardOwnerPane != nil
    let nativeTextInputFocused =
      !paletteOpen
      && !composerFocused
      && modalState == .inactive
      && firstResponderIsNativeTextInput
    var routedActionContext = actionContext
    if !paneKeyboardFocused {
      routedActionContext.keyboardOwnerPane = nil
    }
    routedActionContext.composerFocused = composerFocused
    return ShortcutRouteContext(
      activeContexts: activeContexts(for: routedActionContext, composerFocused: composerFocused),
      modalState: modalState,
      commandPaletteOpen: paletteOpen,
      composerFocused: composerFocused,
      nativeTextInputFocused: paletteEditorFocused || nativeTextInputFocused,
      firstResponderHasMarkedText: firstResponderHasMarkedText,
      paneKeyboardFocused: paneKeyboardFocused,
      terminalFocused: terminalFocused,
      actionContext: routedActionContext
    )
  }

  public static let installedShellContexts: [KeymapContext] = [
    .workspaceTab,
    .workspace,
  ]

  private static func activeContexts(
    for actionContext: ActionContextSnapshot,
    composerFocused: Bool = false
  ) -> [KeymapContext] {
    var contexts = ActionContextDeriver.activeContexts(for: actionContext).filter {
      !installedShellContexts.contains($0)
    }
    if composerFocused {
      contexts.insert(.composer, at: 0)
    }
    for context in installedShellContexts where !contexts.contains(context) {
      contexts.append(context)
    }
    return contexts
  }

  static func activeContextsForCoordinator(
    _ actionContext: ActionContextSnapshot,
    composerFocused: Bool = false
  )
    -> [KeymapContext]
  {
    activeContexts(for: actionContext, composerFocused: composerFocused)
  }

  private static func diagnosticAttributes(
    context: ShortcutRouteContext,
    firstResponder: NSResponder?,
    firstResponderIsNativeTextInput: Bool,
    focusedWindowID: String?
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "focus.reason": .string("route_context"),
      "focus.owner.current": routeOwnerAttribute(for: context),
      "focus.owner.captured": .null,
      "focus.owner.restored": .null,
      "window.id": stringOrNull(focusedWindowID),
      "appkit.first_responder.class": firstResponder.map {
        .string(String(describing: type(of: $0)))
      }
        ?? .null,
      "appkit.first_responder.is_text_input": .bool(firstResponder is NSTextInputClient),
      "appkit.first_responder.is_native_text_input": .bool(firstResponderIsNativeTextInput),
      "appkit.first_responder.has_marked_text": .bool(context.firstResponderHasMarkedText),
      "pane.focused.id": stringOrNull(routeKeyboardOwnerPane(for: context)?.id.rawValue),
      "pane.focused.kind": stringOrNull(routeKeyboardOwnerPane(for: context)?.kind.rawValue),
      "pane.selected.id": stringOrNull(context.actionContext.selectedPane?.id.rawValue),
      "pane.selected.kind": stringOrNull(context.actionContext.selectedPane?.kind.rawValue),
      "pane.delivery_target.id": stringOrNull(
        context.actionContext.deliveryTargetPane?.id.rawValue
      ),
      "pane.delivery_target.kind": stringOrNull(
        context.actionContext.deliveryTargetPane?.kind.rawValue
      ),
      "pane.last_terminal_like.id": stringOrNull(
        context.actionContext.lastTerminalLikePane?.id.rawValue
      ),
      "route.command_palette_open": .bool(context.commandPaletteOpen),
      "route.composer_focused": .bool(context.composerFocused),
      "route.native_text_input_focused": .bool(context.nativeTextInputFocused),
      "route.pane_keyboard_focused": .bool(context.paneKeyboardFocused),
      "route.terminal_focused": .bool(context.terminalFocused),
      "route.modal_active": .bool(context.modalState == .active),
      "diagnostic.code": .null,
    ]
    if context.terminalFocused && firstResponderIsNativeTextInput && !context.commandPaletteOpen {
      attributes["diagnostic.code"] = .string("focus_route_platform_disagreement")
    }
    return attributes
  }

  private static func routeKeyboardOwnerPane(for context: ShortcutRouteContext)
    -> PaneActionContext?
  {
    if !context.paneKeyboardFocused {
      return nil
    }
    return context.actionContext.keyboardOwnerPane
  }

  @MainActor
  private static func isNativeTextInput(_ responder: NSResponder?) -> Bool {
    guard responder is NSTextInputClient else {
      return false
    }
    if isPaneOwnedTextInput(responder) {
      return false
    }
    if responder is ComposerOwnedTextInputResponder {
      return false
    }
    return responder.map { String(describing: type(of: $0)) } != "IbudoGhosttyTerminalView"
  }

  @MainActor
  private static func isPaneOwnedTextInput(_ responder: NSResponder?) -> Bool {
    guard let responder else {
      return false
    }
    if responder is PaneOwnedTextInputResponder || responder is BrowserOwnedTextInputResponder {
      return true
    }
    if let responderView = responder as? NSView {
      var ancestor = responderView.superview
      while let view = ancestor {
        if view is PaneOwnedTextInputResponder || view is BrowserOwnedTextInputResponder {
          return true
        }
        ancestor = view.superview
      }
    }
    guard
      let fieldEditor = responder as? NSTextView,
      fieldEditor.isFieldEditor
    else {
      return false
    }
    return fieldEditor.delegate is PaneOwnedTextInputResponder
      || fieldEditor.delegate is BrowserOwnedTextInputResponder
  }

  private static func isComposerTextInput(_ responder: NSResponder?) -> Bool {
    responder is ComposerOwnedTextInputResponder
  }

  private static func routeOwnerAttribute(for context: ShortcutRouteContext)
    -> RuntimeTraceAttributeValue
  {
    if context.commandPaletteOpen {
      return .string("command_palette")
    }
    if context.composerFocused {
      return .string("composer")
    }
    if context.nativeTextInputFocused {
      return .string("native_text_input")
    }
    if context.terminalFocused {
      return .string("terminal")
    }
    if context.paneKeyboardFocused {
      return .string("pane")
    }
    if context.modalState == .active {
      return .string("modal")
    }
    return .null
  }

  private static func stringOrNull(_ value: String?) -> RuntimeTraceAttributeValue {
    value.map(RuntimeTraceAttributeValue.string) ?? .null
  }

  @MainActor
  private static func windowHasModalSurface(_ window: NSWindow?) -> Bool {
    guard let window else {
      return false
    }
    return window.attachedSheet != nil || window.sheetParent != nil
  }
}
