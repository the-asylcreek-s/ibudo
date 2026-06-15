import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import SwiftUI

struct NativeWorkspaceTabWindowRequest {
  let parentWindow: NSWindow
  let runtime: IbudoRuntime
  let workspaceTabActionContextProjection: WorkspaceTabActionContextProjection?
  let windowAppearanceController: WindowAppearanceController
  let nativeWindowCoordinator: WorkspaceTabNativeWindowCoordinator
  let workspaceTabID: WorkspaceTabID
}

@MainActor
func workspaceTabWindowTitle(from context: ActionContextSnapshot, fallback: String) -> String {
  guard let title = context.workspaceTab?.title.trimmingCharacters(in: .whitespacesAndNewlines),
    !title.isEmpty
  else {
    return fallback
  }
  return title
}

@MainActor
func workspaceTabWindowTitleContext(
  for window: NSWindow,
  windowActionContext: (NSWindow) -> ActionContextSnapshot?,
  currentActionContext: () -> ActionContextSnapshot
) -> ActionContextSnapshot {
  windowActionContext(window) ?? currentActionContext()
}

@MainActor
func workspaceTabWindowBonsplitSurface(
  for window: NSWindow?,
  windowTabID: (NSWindow) -> WorkspaceTabID?,
  bonsplitSurface: (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?,
  selectedBonsplitSurface: () -> BonsplitWorkspaceTabSurface?
) -> BonsplitWorkspaceTabSurface? {
  if let window, let tabID = windowTabID(window) {
    return bonsplitSurface(tabID)
  }
  return selectedBonsplitSurface()
}

@MainActor
func syncNativeWorkspaceTabWindowTitles(
  from model: WorkspaceTabStripModel,
  windowAppearanceController: WindowAppearanceController,
  nativeWindowCoordinator: WorkspaceTabNativeWindowCoordinator
) {
  nativeWindowCoordinator.syncTitles(
    from: model,
    windowAppearanceController: windowAppearanceController
  )
}

@MainActor
func createNativeWorkspaceTabWindow(_ request: NativeWorkspaceTabWindowRequest) -> NSWindow {
  let child = NSWindow(
    contentRect: request.parentWindow.frame,
    styleMask: request.parentWindow.styleMask,
    backing: .buffered,
    defer: false
  )
  request.nativeWindowCoordinator.register(child, tabID: request.workspaceTabID)
  let currentActionContext = {
    request.workspaceTabActionContextProjection?.actionContext(
      tabID: request.workspaceTabID,
      focusedWindowID: String(child.windowNumber)
    ) ?? request.runtime.currentActionContext(focusedWindowID: String(child.windowNumber))
  }
  child.title = workspaceTabWindowTitle(
    from: currentActionContext(),
    fallback: request.parentWindow.title
  )
  child.contentView = NSHostingView(
    rootView: MainWindowView(
      commandPaletteController: request.runtime.commandPaletteController,
      currentActionContext: currentActionContext,
      currentBonsplitSurface: { _ in
        request.workspaceTabActionContextProjection?.bonsplitSurface(for: request.workspaceTabID)
      },
      onWindowResolved: { window in
        request.nativeWindowCoordinator.register(window, tabID: request.workspaceTabID)
        request.windowAppearanceController.apply(to: window)
        (NSApp.delegate as? AppDelegate)?.observeMainWindow(window)
      }
    )
  )

  request.windowAppearanceController.apply(to: child)
  request.parentWindow.addTabbedWindow(child, ordered: .above)
  if let model = request.workspaceTabActionContextProjection?.model {
    request.nativeWindowCoordinator.syncTitles(
      from: model,
      windowAppearanceController: request.windowAppearanceController
    )
  }
  child.makeKeyAndOrderFront(nil)
  return child
}
