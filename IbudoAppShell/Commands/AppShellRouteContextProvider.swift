import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics

public enum AppShellRouteContextProvider {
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
    var actionContext = event.window.flatMap(actionContextForWindow) ?? currentActionContext()
    actionContext.focusedWindowID = focusedWindowID
    let activeContexts = activeContexts(for: actionContext)
    let terminalFocused = actionContext.focusedPane?.kind.isTerminalLike == true
    let firstResponderIsNativeTextInput = isNativeTextInput(firstResponder)
    let nativeTextInputFocused = !terminalFocused && firstResponderIsNativeTextInput
    let firstResponderHasMarkedText = ShortcutEventAdapter.responderHasMarkedText(firstResponder)
    let modalState: ShortcutModalState =
      actionContext.modalState == nil && !windowHasModalSurface ? .inactive : .active

    let context = ShortcutRouteContext(
      activeContexts: activeContexts,
      modalState: modalState,
      commandPaletteOpen: isCommandPaletteOpen(),
      composerFocused: isComposerFocused(),
      nativeTextInputFocused: nativeTextInputFocused,
      firstResponderHasMarkedText: firstResponderHasMarkedText,
      terminalFocused: terminalFocused,
      actionContext: actionContext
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

  public static let installedShellContexts: [KeymapContext] = [
    .workspaceTab,
    .workspace,
  ]

  private static func activeContexts(for actionContext: ActionContextSnapshot) -> [KeymapContext] {
    var contexts = ActionContextDeriver.activeContexts(for: actionContext).filter {
      !installedShellContexts.contains($0)
    }
    for context in installedShellContexts where !contexts.contains(context) {
      contexts.append(context)
    }
    return contexts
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
      "appkit.first_responder.class": firstResponder.map { .string(String(describing: type(of: $0))) }
        ?? .null,
      "appkit.first_responder.is_text_input": .bool(firstResponder is NSTextInputClient),
      "appkit.first_responder.is_native_text_input": .bool(firstResponderIsNativeTextInput),
      "appkit.first_responder.has_marked_text": .bool(context.firstResponderHasMarkedText),
      "pane.focused.id": stringOrNull(context.actionContext.focusedPane?.id.rawValue),
      "pane.focused.kind": stringOrNull(context.actionContext.focusedPane?.kind.rawValue),
      "pane.last_terminal_like.id": stringOrNull(
        context.actionContext.lastTerminalLikePane?.id.rawValue
      ),
      "terminal_runtime.focused_pane.id": .null,
      "route.command_palette_open": .bool(context.commandPaletteOpen),
      "route.composer_focused": .bool(context.composerFocused),
      "route.native_text_input_focused": .bool(context.nativeTextInputFocused),
      "route.terminal_focused": .bool(context.terminalFocused),
      "route.modal_active": .bool(context.modalState == .active),
      "diagnostic.code": .null,
    ]
    if context.terminalFocused && firstResponderIsNativeTextInput {
      attributes["diagnostic.code"] = .string("focus_route_platform_disagreement")
    }
    return attributes
  }

  private static func isNativeTextInput(_ responder: NSResponder?) -> Bool {
    guard responder is NSTextInputClient else {
      return false
    }
    return responder.map { String(describing: type(of: $0)) } != "IbudoGhosttyTerminalView"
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
