import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import SwiftUI

struct UploadPickerTarget: Equatable {
  let paneID: PaneContentID
  let profileID: UUID
  let destination: String?

  init?(request: ActionRequest) {
    guard case .string(let pane) = request.payload["pane_id"], !pane.isEmpty,
      case .string(let profile) = request.payload["profile_id"],
      let profileID = UUID(uuidString: profile)
    else { return nil }
    self.paneID = PaneContentID(pane)
    self.profileID = profileID
    if case .string(let path) = request.payload["destination"], path.hasPrefix("/") {
      destination = path
    } else {
      destination = nil
    }
  }
}

extension IbudoRuntime {
  @MainActor
  @discardableResult
  func openUploadPicker(context: ActionContextSnapshot, request: ActionRequest? = nil) -> Bool {
    guard workspaceServices.isLocal else { return false }
    let target: UploadPickerTarget?
    if let request, !request.payload.isEmpty {
      guard let requestedTarget = UploadPickerTarget(request: request),
        terminalRuntimeRegistry.uploadSessionOptions().contains(where: {
          $0.id == requestedTarget.paneID && $0.profileID == requestedTarget.profileID
        })
      else { return false }
      target = requestedTarget
    } else {
      target = nil
    }
    let uploadPickerCoordinator = resolveUploadPickerCoordinator()
    let parent = NSApp.keyWindow ?? NSApp.mainWindow
    Task { @MainActor [weak self] in
      await Task.yield()
      guard let self, workspaceServices.isLocal else { return }
      uploadPickerCoordinator.present(
        context: context, parent: parent, target: target, finishFocus: claimUploadPickerFocus())
    }
    return true
  }

  @MainActor
  func claimUploadPickerFocus() -> (@MainActor () -> Void)? {
    guard let claim = commandPaletteController.claimTransferredFocus() else { return nil }
    return { [weak self] in
      _ = self?.commandPaletteController.finishTransferredFocus(claim)
    }
  }

  @MainActor
  func resolveUploadPickerCoordinator() -> UploadPickerCoordinator {
    if let uploadPickerCoordinator { return uploadPickerCoordinator }
    let coordinator = UploadPickerCoordinator(registry: terminalRuntimeRegistry)
    coordinator.observation = { [weak self] in self?.uploadActivityOwner?.receive($0) }
    uploadPickerCoordinator = coordinator
    return coordinator
  }

}

#if !IBUDO_COMPONENT_TESTS
  extension IbudoApp {
    var uploadFilesMenuButton: some View {
      let request = ActionRequest(id: "ssh.upload_files")
      let context = AppShellRouteContextProvider.currentActionContext()
      return Button("Copy files…") {
        guard let runtime else { return }
        let context = AppShellRouteContextProvider.currentActionContext()
        if runtime.workspaceServices.isLocal {
          runtime.openUploadPicker(context: context)
        } else {
          _ = runtime.actionDispatcher.dispatch(request, context: context)
        }
      }.disabled(
        runtime == nil || (runtime?.workspaceServices.isLocal == false
          && runtime?.actionDispatcher.canDispatch(request, context: context) != true))
    }
  }

#endif
