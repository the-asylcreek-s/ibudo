import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

extension ForwardedWorkspaceGraph {
  func performWorkspaceAction(
    _ request: ActionRequest, context: ActionContextSnapshot,
    confirmation: ActionDispatchConfirmation
  ) -> ActionDispatchResult {
    let success = ActionDispatchResult.succeeded(ActionDispatchReceipt(actionID: request.id))
    let missing = ActionDispatchResult.unavailable(
      ActionUnavailable(
        reason: "The workspace is no longer available.", diagnosticCode: "workspace_not_found"))
    let workspaceID: WorkspaceID? =
      if case .string(let id)? = request.payload["workspace_id"] {
        WorkspaceID(id)
      } else { context.workspace?.id }
    let name: String? = if case .string(let name)? = request.payload["name"] { name } else { nil }
    switch request.id {
    case "workspace.create":
      _ = workspaceActions.createWorkspace(name: name, didActivateSelectedWorkspace: {})
    case "workspace.select":
      guard let workspaceID else { return missing }
      if workspaceStore.selectedWorkspaceID != workspaceID,
        case .notFound = workspaceStore.selectWorkspace(workspaceID)
      {
        return missing
      }
    case "workspace.next", "workspace.previous":
      switch WorkspaceActionHandlers.adjacentWorkspaceID(
        in: workspaceStore, from: workspaceID ?? workspaceStore.selectedWorkspaceID,
        offset: request.id == "workspace.next" ? 1 : -1
      ) {
      case .success(let id): workspaceStore.selectWorkspace(id)
      case .failure(let unavailable): return .unavailable(unavailable)
      }
    case "workspace.delete":
      guard let workspaceID else { return missing }
      switch workspaceActions.deleteWorkspace(
        workspaceID, confirmation: confirmation, removeTerminalContextProviders: { _ in },
        didActivateSelectedWorkspace: {}, didDeleteWorkspace: {}
      ) {
      case .deleted: break
      case .requiresConfirmation(let prompt): return .requiresConfirmation(prompt)
      case .protectedDefault:
        return .unavailable(
          ActionUnavailable(
            reason: "The default workspace cannot be deleted.",
            diagnosticCode: "protected_workspace"))
      default: return missing
      }
    default: return .unavailable(Self.unsupportedAction)
    }
    return success
  }

  /// A rename goes to the owner's server. The renamed row comes back on the session stream.
  func prepareWorkspaceRename(
    _ request: ActionRequest, context: ActionContextSnapshot
  ) -> TitleOrderPreparation {
    let workspaceID: WorkspaceID? =
      if case .string(let id)? = request.payload["workspace_id"] { WorkspaceID(id) } else { context.workspace?.id }
    guard let workspaceID, case .string(let name)? = request.payload["name"] else {
      return .refused(.unavailable(Self.workspaceNotFound))
    }
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return .refused(
        .unavailable(
          ActionUnavailable(
            reason: "Workspace name cannot be empty.", diagnosticCode: "invalid_workspace_name")))
    }
    guard let workspace = workspaceStore.workspaces.first(where: { $0.id == workspaceID }) else {
      return .refused(.unavailable(Self.workspaceNotFound))
    }
    guard !workspace.isDefault else {
      return .refused(
        .unavailable(
          ActionUnavailable(
            reason: "The default workspace cannot be changed.",
            diagnosticCode: "protected_default_workspace")))
    }
    return .send(.renameWorkspace(workspaceID, name: name))
  }

  private static let workspaceNotFound = ActionUnavailable(
    reason: "The workspace is no longer available.", diagnosticCode: "workspace_not_found")

  func workspaceRequiresAcknowledgedDeletion(_ workspaceID: WorkspaceID) -> Bool {
    !workspaceActions.managedSSHPaneIDs(in: workspaceID).isEmpty
  }

  func performWorkspaceDeletionAcknowledged(
    _ request: ActionRequest, context: ActionContextSnapshot, confirmation: ActionDispatchConfirmation
  ) async -> ActionDispatchResult {
    let id: WorkspaceID? =
      if case .string(let rawID)? = request.payload["workspace_id"] { WorkspaceID(rawID) }
      else { context.workspace?.id }
    guard let id else {
      return .unavailable(ActionUnavailable(
        reason: "The workspace is no longer available.", diagnosticCode: "workspace_not_found"))
    }
    let result = await workspaceActions.deleteWorkspaceAcknowledged(
      id, confirmation: confirmation, removeTerminalContextProviders: { _ in },
      didActivateSelectedWorkspace: {}, didDeleteWorkspace: {}, canCommit: { servicesAvailable })
    return WorkspaceActionHandlers.deletionDispatchResult(result)
  }
}
