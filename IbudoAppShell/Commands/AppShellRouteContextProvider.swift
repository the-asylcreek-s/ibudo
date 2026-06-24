import AppKit
import IbudoCommands
import IbudoCore

public enum AppShellRouteContextProvider {
  @MainActor public static var isCommandPaletteOpen: () -> Bool = { false }
  @MainActor public static var isComposerFocused: () -> Bool = { false }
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
    let nativeTextInputFocused = !terminalFocused && firstResponder is NSTextInputClient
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

  @MainActor
  private static func windowHasModalSurface(_ window: NSWindow?) -> Bool {
    guard let window else {
      return false
    }
    return window.attachedSheet != nil || window.sheetParent != nil
  }
}
