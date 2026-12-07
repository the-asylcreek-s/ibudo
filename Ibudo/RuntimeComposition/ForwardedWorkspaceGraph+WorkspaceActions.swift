import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

extension ForwardedWorkspaceGraph {
  /// The navigation actions, which change only what this Mac shows.
  func performWorkspaceAction(
    _ request: ActionRequest, context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    let missing = ActionDispatchResult.unavailable(
      ActionUnavailable(
        reason: "The workspace is no longer available.", diagnosticCode: "workspace_not_found"))
    let workspaceID: WorkspaceID? =
      if case .string(let id)? = request.payload["workspace_id"] {
        WorkspaceID(id)
      } else { context.workspace?.id }
    switch request.id {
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
    default: return .unavailable(Self.unsupportedAction)
    }
    return .succeeded(ActionDispatchReceipt(actionID: request.id))
  }

  /// A new workspace is made by the owner's server. It is shown once its rows arrive.
  func createWorkspace(_ request: ActionRequest, creator: SessionCreator) async -> ActionDispatchResult {
    await creator.createWorkspace(
      name: Self.workspaceName(request), actionID: request.id, select: showCreatedWorkspace)
  }

  func startCreateWorkspace(_ request: ActionRequest, creator: SessionCreator) -> ActionDispatchResult {
    creator.startCreateWorkspace(
      name: Self.workspaceName(request), actionID: request.id, select: showCreatedWorkspace)
  }

  private static func workspaceName(_ request: ActionRequest) -> String {
    if case .string(let name)? = request.payload["name"] { name } else { "" }
  }

  private var showCreatedWorkspace: SessionCreator.Select {
    { [weak self] created in
      guard let self, case .selected = workspaceStore.selectWorkspace(created.workspaceID) else {
        return
      }
      refreshManagedSSHViewers()
      _ = claimFocus(created.paneID, in: created.tabID)
      refreshProjection()
    }
  }

  /// The owner's server deletes the workspace and asks first when something would end.
  func deleteWorkspace(
    _ request: ActionRequest, context: ActionContextSnapshot,
    confirmation: ActionDispatchConfirmation, closer: PaneCloser
  ) async -> ActionDispatchResult {
    let id: WorkspaceID? =
      if case .string(let rawID)? = request.payload["workspace_id"] { WorkspaceID(rawID) }
      else { context.workspace?.id }
    guard let id else {
      return .unavailable(ActionUnavailable(
        reason: "The workspace is no longer available.", diagnosticCode: "workspace_not_found"))
    }
    return await closer.deleteWorkspace(id, confirmation: confirmation)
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
}
