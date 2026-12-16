import Foundation
import IbudoCommands
import IbudoCore

/// The Neovim actions of local panes, answered from the server's tool snapshots.
extension IbudoRuntime {
  private static let nvimUnavailable = ActionUnavailable(
    reason: "Nvim instance is unavailable.", diagnosticCode: "nvim_instance_missing")

  /// An addressed pane is read when the action runs, so only a pane the context points at is checked here.
  func nvimToolOpenFileAvailability(
    paneID: String?, context: ActionContextSnapshot
  ) -> ActionAvailability {
    guard let tools = ordinaryTerminalTools else { return .unavailable(Self.nvimUnavailable) }
    if let paneID {
      return paneOwner(for: PaneContentID(paneID)) == nil
        ? .unavailable(Self.nvimUnavailable) : .available
    }
    let snapshot = RemoteToolActions.snapshot(in: context, paneKind: .terminal)
    return tools.nvimOpenRegistration(in: snapshot) == nil
      ? .unavailable(Self.nvimUnavailable) : .available
  }

  func openFileInNvimTool(
    _ request: NvimOpenFileRequest, context: ActionContextSnapshot
  ) async -> ActionDispatchResult {
    guard let tools = ordinaryTerminalTools,
      let paneID = request.paneID.map({ PaneContentID($0) }) ?? nvimToolPane(in: context)
    else { return .unavailable(Self.nvimUnavailable) }
    return await tools.openNvimFile(path: request.path, mode: request.mode, in: paneID)
  }

  func nvimToolOpenInIbudoAvailability(context: ActionContextSnapshot) -> ActionAvailability {
    nvimToolRegistration(in: context) == nil ? .unavailable(Self.nvimUnavailable) : .available
  }

  /// Opens a file Neovim reported (its cwd, buffers, current file or this repository) in a preview.
  func openFilePreviewFromNvimTool(
    _ request: NvimOpenInIbudoRequest, context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    let actionID: ActionID = "tool.nvim.open_file_in_ibudo"
    guard let paneID = nvimToolPane(in: context), let nvim = nvimToolRegistration(in: context)
    else { return .unavailable(Self.nvimUnavailable) }
    let policy = NvimTrustedFilePolicy(
      registeredCWD: nvim.cwd, acceptedWorkspaceRoots: context.repo.map { [$0.root] } ?? [],
      currentFilePath: nvim.currentFile, bufferFilePaths: nvim.buffers)
    guard policy.accepts(request.path) else {
      let code = NvimTerminalContextDiagnosticCode.pathOutsideTrustedContext.rawValue
      let message = "Nvim file path is outside the trusted context."
      return .failed(
        ActionDispatchFailure(
          message: message,
          diagnostic: ActionDispatchDiagnostic(
            actionID: actionID, domain: .terminal, severity: .error, recovery: .needsUserAction,
            message: message, diagnosticCode: code)))
    }
    let preview = ActionRequest(id: "file_preview.open", payload: ["path": .string(request.path)])
    let result = ToolOpenRuntime.$sourcePaneID.withValue(paneID) {
      terminalToolRuntimeCoordinator.dispatchObservedAction(preview, context: context)
    }
    guard case .succeeded = result else { return result }
    return .succeeded(ActionDispatchReceipt(actionID: actionID))
  }

  private func nvimToolPane(in context: ActionContextSnapshot) -> PaneContentID? {
    (context.commandDeliveryTargetPane?.id ?? context.lastTerminalLikePane?.id)
  }

  private func nvimToolRegistration(in context: ActionContextSnapshot) -> RemoteToolRegistration? {
    ordinaryTerminalTools?.nvimOpenRegistration(
      in: RemoteToolActions.snapshot(in: context, paneKind: .terminal))
  }
}
