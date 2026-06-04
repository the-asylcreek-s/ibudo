import AppKit
import IbudoCommands
import IbudoCore

public enum AppShellRouteContextProvider {
  @MainActor
  public static func routeContext(for event: NSEvent) -> ShortcutRouteContext {
    ShortcutRouteContext(
      activeContexts: installedShellContexts,
      nativeTextInputFocused: event.window?.firstResponder is NSTextInputClient,
      firstResponderHasMarkedText: ShortcutEventAdapter.responderHasMarkedText(
        event.window?.firstResponder
      ),
      actionContext: ActionContextSnapshot(
        focusedWindowID: event.window.map { String($0.windowNumber) }
      )
    )
  }

  public static let installedShellContexts: [KeymapContext] = [
    .workspaceTab,
    .workspace
  ]
}
