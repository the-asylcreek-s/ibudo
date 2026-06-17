import AppKit
import IbudoCommands
import IbudoCore

public enum AppShellRouteContextProvider {
  @MainActor public static var isCommandPaletteOpen: () -> Bool = { false }
  @MainActor public static var currentActionContext: () -> ActionContextSnapshot = {
    ActionContextSnapshot()
  }
  @MainActor public static var actionContextForWindow: (NSWindow) -> ActionContextSnapshot? = { _ in
    nil
  }

  @MainActor
  public static func routeContext(for event: NSEvent) -> ShortcutRouteContext {
    routeContext(for: event, currentActionContext: currentActionContext)
  }

  @MainActor
  static func routeContext(
    for event: NSEvent,
    currentActionContext: () -> ActionContextSnapshot
  ) -> ShortcutRouteContext {
    var actionContext = event.window.flatMap(actionContextForWindow) ?? currentActionContext()
    actionContext.focusedWindowID = event.window.map { String($0.windowNumber) }
    let firstResponder = event.window?.firstResponder
    let nativeTextInputFocused = firstResponder is NSTextInputClient
    let firstResponderHasMarkedText = ShortcutEventAdapter.responderHasMarkedText(firstResponder)
    let activeContexts = activeContexts(for: actionContext)

    let context = ShortcutRouteContext(
      activeContexts: activeContexts,
      commandPaletteOpen: isCommandPaletteOpen(),
      nativeTextInputFocused: nativeTextInputFocused,
      firstResponderHasMarkedText: firstResponderHasMarkedText,
      terminalFocused: actionContext.focusedPane?.kind.isTerminalLike == true,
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
}
