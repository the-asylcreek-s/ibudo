import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import SwiftUI

extension PaneActionContext {
  var reportedSSHFolder: String? {
    guard kind == .sshTerminal, let location = resolvedTerminalContext?.remoteCWD,
      location.trust == .reported
    else { return nil }
    return location.path
  }
}

struct UploadPickerOrigin {
  let owner: CopyPickerOwner
  let pane: PaneActionContext?
  var explicitPane: PaneContentID?
  var profileID: UUID?
  var folder: String?

  var sshPane: PaneContentID? {
    if profileID != nil { return explicitPane }
    return pane?.kind == .sshTerminal ? pane?.id : nil
  }

  var endpoint: CopyPickerEndpoint { owner.endpoint(sshPane: sshPane) }
}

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
    destination = Self.folder(in: request)
  }

  static func folder(in request: ActionRequest) -> String? {
    guard case .string(let path) = request.payload["destination"], path.hasPrefix("/")
    else { return nil }
    return path
  }
}

extension IbudoRuntime {
  @MainActor
  func prepareUploadPicker(
    _ request: ActionRequest, context: ActionContextSnapshot,
    owner graph: ForwardedWorkspaceGraph? = nil
  ) -> (@MainActor () -> Void)? {
    let origin: UploadPickerOrigin?
    if let graph {
      guard remoteServers.isCurrent(graph) else { return nil }
      origin = graph.uploadPickerOrigin(request, context: context)
    } else {
      origin = localUploadPickerOrigin(request, context: context)
    }
    guard let origin else { return nil }
    return { [weak self] in
      guard let self else { return }
      let servers = remoteServers.copyPickerServers(origin: origin)
      let coordinator = resolveUploadPickerCoordinator()
      let parent =
        NSApp.keyWindowExceptPopup ?? graph?.terminalRuntimeRegistry.mainWindow
        ?? terminalRuntimeRegistry.mainWindow ?? NSApp.mainWindow
      Task { @MainActor [weak self] in
        await Task.yield()
        guard let self else { return }
        await coordinator.present(
          context: context, parent: parent, origin: origin, servers: servers,
          localSSH: managedSSHCopyInventory, finishFocus: claimUploadPickerFocus())
      }
    }
  }

  @MainActor
  private func localUploadPickerOrigin(
    _ request: ActionRequest, context: ActionContextSnapshot
  ) -> UploadPickerOrigin? {
    let pane = context.commandDeliveryTargetPane ?? context.selectedPane
    if request.payload.isEmpty {
      return UploadPickerOrigin(
        owner: .local, pane: pane, folder: pane?.kind == .sshTerminal ? pane?.reportedSSHFolder : pane?.localCWD)
    }
    guard let target = UploadPickerTarget(request: request),
      managedSSHCopyInventory.matches(target.paneID, profileID: target.profileID)
        || terminalRuntimeRegistry.uploadSessionOptions().contains(where: {
          $0.id == target.paneID && $0.profileID == target.profileID
        })
    else { return nil }
    return UploadPickerOrigin(
      owner: .local, pane: nil, explicitPane: target.paneID, profileID: target.profileID,
      folder: target.destination ?? (pane?.id == target.paneID ? pane?.reportedSSHFolder : nil))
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
    coordinator.noiseNames = { [weak self] in
      self?.filesSettings.noise ?? FileTreePolicy.defaultNoiseNames
    }
    uploadPickerCoordinator = coordinator
    return coordinator
  }
}

#if !IBUDO_COMPONENT_TESTS
  extension IbudoApp {
    var uploadFilesMenuButton: some View {
      let request = ActionRequest(id: "ssh.upload_files")
      return Button("Copy Files…") {
        guard let runtime else { return }
        let context = AppShellRouteContextProvider.currentActionContext()
        _ = runtime.actionDispatcher.dispatch(request, context: context)
      }.disabled(
        runtime?.actionDispatcher.canDispatch(
          request, context: AppShellRouteContextProvider.currentActionContext()) != true)
    }
  }
#endif
