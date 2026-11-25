import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices
import IbudoTerminalRuntime

/// The picker keeps this owner and pane even when the viewer selects another workspace.
@MainActor
struct ForwardedUploadPickerTarget {
  nonisolated static let methods = HostFileUpload.methods.union([
    "files.upload.destination", "files.list", "files.page",
  ])
  static let unavailable = ActionUnavailable(
    reason: "Select a connected terminal on the remote server.",
    diagnosticCode: "forwarded_upload_requires_terminal")

  let paneID: PaneContentID
  let workspaceID: WorkspaceID
  let tabID: WorkspaceTabID
  let label: String
  let upload: HostFileUpload
  let files: ServerFilesService
  let identity: ServerIdentity
  let isCurrent: @MainActor @Sendable () -> Bool

  var endpoint: UploadPickerEndpoint { .forwarded(paneID) }

  func list(_ path: String) async throws -> [UploadPickerEntry] {
    guard isCurrent() else { throw SSHFileUploadError.staleSession }
    let reply = await files.list(
      LocalFileTreeListRequest(
        workspaceID: workspaceID, workspaceTabID: tabID, panelMode: .files,
        rootPath: "/", directoryPath: path, sourcePaneContentID: paneID,
        contextGeneration: .initial, requestID: FileTreeRequestID(UUID().uuidString),
        filters: FileTreeFilters(showHiddenDotfiles: true, showStaticNoise: true)),
      owner: identity)
    guard isCurrent() else { throw SSHFileUploadError.staleSession }
    guard case .loaded(let listing, _) = reply.state else {
      throw SSHFileUploadError.destinationUnavailable
    }
    return listing.entries.compactMap { entry in
      guard entry.kind == .file || entry.kind == .directory || entry.kind == .package else {
        return nil
      }
      return UploadPickerEntry(
        path: entry.absolutePath, name: entry.name, isDirectory: entry.kind != .file,
        size: Int64(entry.byteSize ?? 0))
    }
  }
}

extension ForwardedWorkspaceGraph {
  func cancelUploadPicker() {
    guard let coordinator = forwardedUploadPicker else { return }
    forwardedUploadPicker = nil
    coordinator.model?.cancel()
    Task { await coordinator.shutdown() }
  }

  func uploadPickerTarget(
    _ request: ActionRequest, context: ActionContextSnapshot
  ) -> ForwardedUploadPickerTarget? {
    guard isDisplayed, servicesAvailable,
      ForwardedUploadPickerTarget.methods.isSubset(of: handshake.info.methods),
      let workspace = context.workspace, let tab = context.workspaceTab,
      let paneID = uploadPickerPane(request, context: context),
      let owner = workspaceStore.workspace(containingPaneContentID: paneID),
      owner.workspaceID == workspace.id, owner.workspaceTabID == tab.id,
      owner.tabStore.tabs.first(where: { $0.id == tab.id })?.paneContents.first(where: {
        $0.id == paneID
      })?.kind == .terminal,
      let attachment = terminalRuntimeRegistry.forwardedUploadAttachment(paneID, requireInput: true)
    else { return nil }

    let identity = handshake.cursor.identity
    return ForwardedUploadPickerTarget(
      paneID: paneID, workspaceID: owner.workspaceID, tabID: tab.id,
      label: handshake.info.hostname,
      upload: HostFileUpload(client: serviceClient, identity: identity, terminalID: paneID.rawValue),
      files: ServerFilesService(client: serviceClient), identity: identity,
      isCurrent: { [weak self] in
        guard let self, servicesAvailable,
          let owner = workspaceStore.workspace(containingPaneContentID: paneID),
          owner.workspaceID == workspace.id, owner.workspaceTabID == tab.id,
          owner.tabStore.tabs.first(where: { $0.id == tab.id })?.paneContents.first(where: {
            $0.id == paneID
          })?.kind == .terminal
        else { return false }
        return terminalRuntimeRegistry.forwardedUploadAttachment(paneID) == attachment
      })
  }

  private func uploadPickerPane(
    _ request: ActionRequest, context: ActionContextSnapshot
  ) -> PaneContentID? {
    if request.payload.isEmpty {
      let pane = context.commandDeliveryTargetPane ?? context.selectedPane
      return pane?.kind == .terminal ? pane?.id : nil
    }
    guard request.payload.count == 1,
      case .string(let pane) = request.payload["pane_id"], !pane.isEmpty
    else { return nil }
    return PaneContentID(pane)
  }

  func showUploadPicker(
    _ request: ActionRequest, context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    guard let target = uploadPickerTarget(request, context: context)
    else { return .unavailable(ForwardedUploadPickerTarget.unavailable) }
    let parent = NSApp.keyWindow ?? terminalRuntimeRegistry.mainWindow ?? NSApp.mainWindow
    let coordinator = forwardedUploadPicker ?? UploadPickerCoordinator(registry: terminalRuntimeRegistry)
    forwardedUploadPicker = coordinator
    Task { @MainActor [weak self] in
      await Task.yield()
      guard let self else { return }
      let finishFocus = claimUploadPickerFocus()
      await coordinator.presentForwarded(
        target, context: context, parent: parent, finishFocus: finishFocus)
    }
    return .succeeded(ActionDispatchReceipt(actionID: request.id))
  }
}
