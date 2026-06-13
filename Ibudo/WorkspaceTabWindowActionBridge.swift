import AppKit
import IbudoCommands
import IbudoCore

@MainActor
struct WorkspaceTabWindowActionBridge {
  private static let workspaceTabCreateActionID: ActionID = "workspace_tab.create"

  let resolveActiveWindow: () -> NSWindow?
  let createChildWindow: (_ parentWindow: NSWindow) -> NSWindow?
  let onMissingActiveWindow: () -> Void

  init(
    resolveActiveWindow: @escaping () -> NSWindow?,
    createChildWindow: @escaping (_ parentWindow: NSWindow) -> NSWindow?,
    onMissingActiveWindow: @escaping () -> Void = {}
  ) {
    self.resolveActiveWindow = resolveActiveWindow
    self.createChildWindow = createChildWindow
    self.onMissingActiveWindow = onMissingActiveWindow
  }

  func createWindowIfNeeded(
    _ request: ActionRequest,
    after result: ActionDispatchResult
  ) {
    guard request.id == Self.workspaceTabCreateActionID else {
      return
    }
    guard case .succeeded = result else {
      return
    }
    guard let parentWindow = resolveActiveWindow() else {
      onMissingActiveWindow()
      return
    }

    _ = createChildWindow(parentWindow)
  }

  func dispatchNativeTabCreate(
    dispatch: (ActionRequest) -> ActionDispatchResult
  ) -> ActionDispatchResult {
    dispatch(ActionRequest(id: Self.workspaceTabCreateActionID))
  }
}
