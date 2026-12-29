import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime

private struct WorkspaceActionRuntimeContext: @unchecked Sendable {
  let runtimeProvider: @MainActor () -> IbudoRuntime?

  @MainActor
  func runtime() -> IbudoRuntime? {
    runtimeProvider()
  }
}

private enum WorkspaceLookup {
  case found(workspace: WorkspaceRecord, serverID: String)
  case refused(ActionUnavailable)
}

private struct WorkspaceActionTarget {
  let id: WorkspaceID
  let cameFromCapturedContext: Bool
}

enum WorkspaceActionResolveResult {
  case success(WorkspaceID)
  case failure(ActionUnavailable)
}

@MainActor
extension WorkspaceActionHandlers {
  static func runtimeBacked(
    runtimeProvider: @escaping @MainActor () -> IbudoRuntime?,
    creator: SessionCreator? = nil,
    closer: PaneCloser? = nil
  ) -> WorkspaceActionHandlers {
    let runtime = WorkspaceActionRuntimeContext(runtimeProvider: runtimeProvider)
    let rename = TitleOrderCommand.handlers(
      prepare: renamePreparation(runtime),
      sender: {
        TitleOrderCommand.sender(
          for: runtimeProvider()?.sessionPersistenceCoordinator?.serverSessionPersistence?
            .sessionCommands)
      })
    return WorkspaceActionHandlers(
      createAvailability: runtimeAvailability(runtime),
      create: createHandler(runtime, creator: creator),
      createAsync: createAsyncHandler(runtime, creator: creator),
      selectAvailability: workspaceIDAvailability(runtime),
      select: selectHandler(runtime),
      renameAvailability: renameAvailability(runtime),
      rename: rename.sync,
      renameAsync: rename.async,
      deleteAvailability: deleteAvailability(runtime),
      delete: deleteHandler(),
      deleteAsync: deleteAsyncHandler(runtime, closer: closer),
      nextAvailability: adjacentAvailability(runtime, offset: 1),
      next: adjacentHandler(runtime, offset: 1, actionID: "workspace.next"),
      previousAvailability: adjacentAvailability(runtime, offset: -1),
      previous: adjacentHandler(runtime, offset: -1, actionID: "workspace.previous"),
      openRenameModalAvailability: openRenameModalAvailability(runtime),
      openRenameModal: openRenameModalHandler(runtime),
      revealPaneAvailability: runtimeAvailability(runtime),
      revealPane: revealPaneHandler(runtime),
      revealNextAttentionAvailability: revealNextAttentionAvailability(runtime),
      revealNextAttention: revealNextAttentionHandler(runtime),
      focusSidebarAvailability: { _, context in
        switch context.activePanelMode {
        case .ports, .activity:
          .unavailable(
            ActionUnavailable(
              reason: "This sidebar has nothing to type in.",
              diagnosticCode: "sidebar_focus_unavailable"))
        case .files, .git, .snippets, .ssh, nil: .available
        }
      },
      focusSidebar: { request, _, _ in
        MainActor.assumeIsolated {
          guard let runtime = runtime.runtime() else { return missingRuntime(request) }
          runtime.sidebarFocusRequest.send()
          return succeeded(request.id)
        }
      }
    )
  }

  private static func createHandler(
    _ runtime: WorkspaceActionRuntimeContext, creator: SessionCreator?
  ) -> ActionHandler {
    { request, _, _ in
      guard Thread.isMainThread else {
        return failure(
          actionID: "workspace.create",
          message: "Workspace actions must run on the main thread.",
          diagnosticCode: "workspace_runtime_off_main_thread"
        )
      }
      return MainActor.assumeIsolated {
        guard let runtime = runtime.runtime() else { return missingRuntime(request) }
        guard let creator else { return creationUnavailable() }
        return creator.startCreateWorkspace(
          name: payloadString("name", in: request) ?? "", actionID: "workspace.create",
          select: selectCreated(in: runtime))
      }
    }
  }

  private static func createAsyncHandler(
    _ runtime: WorkspaceActionRuntimeContext, creator: SessionCreator?
  ) -> AsyncActionHandler {
    { request, _, _, _ in
      guard let runtime = runtime.runtime() else { return missingRuntime(request) }
      guard let creator else { return creationUnavailable() }
      return await creator.createWorkspace(
        name: payloadString("name", in: request) ?? "", actionID: "workspace.create",
        select: selectCreated(in: runtime))
    }
  }

  private static func creationUnavailable() -> ActionDispatchResult {
    .unavailable(
      ActionUnavailable(
        reason: "The workspace could not be created.", diagnosticCode: "session_unavailable"))
  }

  /// Shows the new workspace and gives its terminal the keyboard.
  private static func selectCreated(in runtime: IbudoRuntime) -> SessionCreator.Select {
    { [weak runtime] created in
      guard let runtime, case .selected = runtime.selectWorkspace(created.workspaceID) else {
        return
      }
      _ = runtime.focusPaneKeyboardOwner(
        created.paneID, tabID: created.tabID, context: runtime.currentActionContextSnapshot(),
        reason: .paneFocusAction, scheduleFileWatchReconcile: false)
    }
  }

  private static func selectHandler(_ runtime: WorkspaceActionRuntimeContext) -> ActionHandler {
    { request, _, confirmation in
      guard Thread.isMainThread else {
        return failure(
          actionID: "workspace.select",
          message: "Workspace actions must run on the main thread.",
          diagnosticCode: "workspace_runtime_off_main_thread"
        )
      }

      return MainActor.assumeIsolated {
        guard let runtime = runtime.runtime() else {
          return missingRuntime(request)
        }
        guard let workspaceID = payloadWorkspaceID(in: request) else {
          return missingWorkspaceID(actionID: "workspace.select")
        }
        guard let server = payloadString("server", in: request) else {
          return selectLocalWorkspace(workspaceID, runtime: runtime)
        }
        switch runtime.remoteServers.workspaceMachine(named: server) {
        case .local:
          return RemoteServersRuntime.$actionTarget.withValue(.local) {
            let result = selectLocalWorkspace(workspaceID, runtime: runtime)
            if case .succeeded = result { runtime.remoteServers.activateLocal() }
            return result
          }
        case .remote(let graph):
          let target = ServerResourceReference(
            serverID: graph.serverID, resourceID: workspaceID.rawValue)
          return RemoteServersRuntime.$actionTarget.withValue(.forwarded(graph)) {
            runtime.remoteServers.dispatchSwitcherAction(.select(target), confirmation: confirmation)
          }
        case .unavailable(let reason):
          return .unavailable(reason)
        }
      }
    }
  }

  private static func selectLocalWorkspace(
    _ workspaceID: WorkspaceID, runtime: IbudoRuntime
  ) -> ActionDispatchResult {
    if runtime.workspaceStore.selectedWorkspaceID == workspaceID,
      runtime.workspaceStore.workspaces.contains(where: { $0.id == workspaceID })
    {
      runtime.remoteServers.cancelPendingDisplayRestore()
      return succeeded("workspace.select")
    }
    switch runtime.selectWorkspace(workspaceID) {
    case .selected:
      return succeeded("workspace.select")
    case .notFound:
      return workspaceNotFound()
    case .singleWorkspace:
      return singleWorkspace()
    }
  }

  private static func renamePreparation(_ runtime: WorkspaceActionRuntimeContext) -> TitleOrderPrepare {
    { request, _ in
      guard let runtime = runtime.runtime() else { return .refused(missingRuntime(request)) }
      guard let workspaceID = payloadWorkspaceID(in: request) else {
        return .refused(missingWorkspaceID(actionID: request.id))
      }
      guard let name = payloadString("name", in: request) else {
        return .refused(
          failure(
            actionID: request.id, message: "Missing workspace name.",
            diagnosticCode: "missing_workspace_name"))
      }
      if let remote = dispatchToRemote(
        request, runtime: runtime, confirmation: .none,
        action: { .rename($0, name: name, graphID: $1.connectionID) })
      {
        return .done(remote)
      }
      guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return .refused(.unavailable(invalidWorkspaceName()))
      }
      guard let workspace = runtime.workspaceStore.workspaces.first(where: { $0.id == workspaceID })
      else { return .refused(workspaceNotFound()) }
      guard !workspace.isDefault else { return .refused(.unavailable(protectedDefault("renamed"))) }
      return .send(.renameWorkspace(workspaceID, name: name))
    }
  }

  /// A delete is a server command and so always dispatched async; the dispatch sites pick the
  /// async path from the descriptor.
  private static func deleteHandler() -> ActionHandler {
    { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Delete needs the async dispatch.", diagnosticCode: "delete_requires_async"))
    }
  }

  private static func deleteAsyncHandler(
    _ runtime: WorkspaceActionRuntimeContext, closer: PaneCloser?
  ) -> AsyncActionHandler {
    { request, _, confirmation, _ in
      guard let runtime = runtime.runtime() else { return missingRuntime(request) }
      guard let workspaceID = payloadWorkspaceID(in: request) else {
        return missingWorkspaceID(actionID: "workspace.delete")
      }
      if let remote = dispatchToRemote(
        request, runtime: runtime, confirmation: confirmation,
        action: { .delete($0, graphID: $1.connectionID) })
      {
        return remote
      }
      guard let closer else {
        return .unavailable(
          ActionUnavailable(
            reason: "Delete is unavailable.", diagnosticCode: "delete_unavailable"))
      }
      return await closer.deleteWorkspace(workspaceID, confirmation: confirmation)
    }
  }

  private static func adjacentHandler(
    _ runtime: WorkspaceActionRuntimeContext,
    offset: Int,
    actionID: ActionID
  ) -> ActionHandler {
    { request, context, _ in
      guard Thread.isMainThread else {
        return failure(
          actionID: actionID,
          message: "Workspace actions must run on the main thread.",
          diagnosticCode: "workspace_runtime_off_main_thread"
        )
      }

      return MainActor.assumeIsolated {
        guard let runtime = runtime.runtime() else {
          return missingRuntime(request)
        }
        switch adjacentWorkspaceID(
          request: request, context: context, runtime: runtime, offset: offset)
        {
        case .success(let workspaceID):
          switch runtime.selectWorkspace(workspaceID) {
          case .selected:
            return succeeded(actionID)
          case .singleWorkspace:
            return .unavailable(singleWorkspaceUnavailable())
          case .notFound:
            return workspaceNotFound()
          }
        case .failure(let unavailable):
          return .unavailable(unavailable)
        }
      }
    }
  }

  private static func runtimeAvailability(
    _ runtime: WorkspaceActionRuntimeContext
  ) -> ActionAvailabilityEvaluator {
    { request, _ in
      MainActor.assumeIsolated {
        runtime.runtime() == nil ? .unavailable(missingRuntimeUnavailable(request)) : .available
      }
    }
  }

  private static func workspaceIDAvailability(
    _ runtime: WorkspaceActionRuntimeContext
  ) -> ActionAvailabilityEvaluator {
    { request, _ in
      MainActor.assumeIsolated {
        guard let runtime = runtime.runtime() else {
          return .unavailable(missingRuntimeUnavailable(request))
        }
        guard let workspaceID = payloadWorkspaceID(in: request) else {
          return .unavailable(missingWorkspaceIDUnavailable())
        }
        switch workspace(workspaceID, request: request, runtime: runtime) {
        case .refused(let reason): return .unavailable(reason)
        case .found: return .available
        }
      }
    }
  }

  /// Finds the workspace on the machine named by the request's optional `server`.
  private static func workspace(
    _ workspaceID: WorkspaceID, request: ActionRequest, runtime: IbudoRuntime
  ) -> WorkspaceLookup {
    let store: WorkspaceStore
    let serverID: String
    switch payloadString("server", in: request).map(runtime.remoteServers.workspaceMachine(named:))
      ?? .local
    {
    case .local:
      store = runtime.workspaceStore
      serverID = store.workspaceSwitcherModel().local.id
    case .remote(let graph):
      store = graph.workspaceStore
      serverID = graph.serverID
    case .unavailable(let reason): return .refused(reason)
    }
    guard let workspace = store.workspaces.first(where: { $0.id == workspaceID }) else {
      return .refused(workspaceNotFoundUnavailable())
    }
    return .found(workspace: workspace, serverID: serverID)
  }

  /// The workspace to rename: the one the request names, or else the one being shown.
  private static func workspaceToRename(
    _ request: ActionRequest, runtime: IbudoRuntime
  ) -> WorkspaceLookup {
    var payload = request.payload
    if payload["workspace_id"] == nil {
      switch runtime.remoteServers.workspaceServices {
      case .local:
        payload["workspace_id"] = .string(runtime.workspaceStore.selectedWorkspaceID.rawValue)
      case .forwarded(let graph):
        payload["workspace_id"] = .string(graph.workspaceStore.selectedWorkspaceID.rawValue)
        payload["server"] = .string(graph.serverID)
      case .unavailable: return .refused(ForwardedWorkspaceGraph.offlineAction)
      }
    }
    let named = ActionRequest(id: request.id, payload: payload)
    guard let workspaceID = payloadWorkspaceID(in: named) else {
      return .refused(missingWorkspaceIDUnavailable())
    }
    let lookup = workspace(workspaceID, request: named, runtime: runtime)
    if case .found(let workspace, _) = lookup, workspace.isDefault {
      return .refused(protectedDefault("renamed"))
    }
    return lookup
  }

  private static func openRenameModalAvailability(
    _ runtime: WorkspaceActionRuntimeContext
  ) -> ActionAvailabilityEvaluator {
    { request, _ in
      MainActor.assumeIsolated {
        guard let runtime = runtime.runtime() else {
          return .unavailable(missingRuntimeUnavailable(request))
        }
        switch workspaceToRename(request, runtime: runtime) {
        case .refused(let reason): return .unavailable(reason)
        case .found: return .available
        }
      }
    }
  }

  /// The rename sheet belongs to the status-bar switcher, which every main window mounts.
  private static func openRenameModalHandler(_ runtime: WorkspaceActionRuntimeContext)
    -> ActionHandler
  {
    { request, _, _ in
      MainActor.assumeIsolated {
        guard let runtime = runtime.runtime() else { return missingRuntime(request) }
        switch workspaceToRename(request, runtime: runtime) {
        case .refused(let reason): return .unavailable(reason)
        case .found(let workspace, let serverID):
          runtime.workspaceRenameIntent.request(
            ServerResourceReference(serverID: serverID, resourceID: workspace.id.rawValue))
          return succeeded("workspace.open_rename_modal")
        }
      }
    }
  }

  private static func revealPaneHandler(_ runtime: WorkspaceActionRuntimeContext) -> ActionHandler {
    { request, _, _ in
      guard Thread.isMainThread else {
        return failure(
          actionID: "pane.reveal",
          message: "Workspace actions must run on the main thread.",
          diagnosticCode: "workspace_runtime_off_main_thread"
        )
      }

      return MainActor.assumeIsolated {
        guard let runtime = runtime.runtime() else { return missingRuntime(request) }
        guard let paneID = payloadString("pane_id", in: request) else {
          return failure(
            actionID: "pane.reveal", message: "Missing pane ID.",
            diagnosticCode: "missing_pane_id")
        }
        let result = runtime.revealPane(
          PaneContentID(rawValue: paneID), server: payloadString("server", in: request))
        guard case .succeeded = result else { return result }
        return succeeded("pane.reveal")
      }
    }
  }

  private static func revealNextAttentionAvailability(
    _ runtime: WorkspaceActionRuntimeContext
  ) -> ActionAvailabilityEvaluator {
    { request, _ in
      MainActor.assumeIsolated {
        guard let runtime = runtime.runtime() else {
          return .unavailable(missingRuntimeUnavailable(request))
        }
        return runtime.hasOtherPaneNeedingAttention()
          ? .available : .unavailable(noOtherPaneNeedsYou)
      }
    }
  }

  private static func revealNextAttentionHandler(
    _ runtime: WorkspaceActionRuntimeContext
  ) -> ActionHandler {
    { request, _, _ in
      MainActor.assumeIsolated {
        guard let runtime = runtime.runtime() else { return missingRuntime(request) }
        guard let paneID = runtime.nextPaneNeedingAttention() else {
          return .unavailable(noOtherPaneNeedsYou)
        }
        let result = runtime.revealPane(paneID)
        guard case .succeeded = result else { return result }
        return succeeded("pane.reveal_next_attention")
      }
    }
  }

  private static let noOtherPaneNeedsYou = ActionUnavailable(
    reason: "No other pane needs you.", diagnosticCode: "no_pane_needs_attention")

  /// Dispatches to the owner when the request names a remote machine; nil means act locally.
  private static func dispatchToRemote(
    _ request: ActionRequest, runtime: IbudoRuntime, confirmation: ActionDispatchConfirmation,
    action: (ServerResourceReference, ForwardedWorkspaceGraph) -> WorkspaceSwitcherAction
  ) -> ActionDispatchResult? {
    guard let server = payloadString("server", in: request),
      let workspaceID = payloadWorkspaceID(in: request)
    else { return nil }
    switch runtime.remoteServers.workspaceMachine(named: server) {
    case .local: return nil
    case .unavailable(let reason): return .unavailable(reason)
    case .remote(let graph):
      let target = ServerResourceReference(
        serverID: graph.serverID, resourceID: workspaceID.rawValue)
      return RemoteServersRuntime.$actionTarget.withValue(.forwarded(graph)) {
        runtime.remoteServers.dispatchSwitcherAction(
          action(target, graph), confirmation: confirmation)
      }
    }
  }

  private static func renameAvailability(
    _ runtime: WorkspaceActionRuntimeContext
  ) -> ActionAvailabilityEvaluator {
    { request, _ in
      MainActor.assumeIsolated {
        guard let runtime = runtime.runtime() else {
          return .unavailable(missingRuntimeUnavailable(request))
        }
        guard let workspaceID = payloadWorkspaceID(in: request) else {
          return .unavailable(missingWorkspaceIDUnavailable())
        }
        guard let name = payloadString("name", in: request),
          !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
          return .unavailable(invalidWorkspaceName())
        }
        switch workspace(workspaceID, request: request, runtime: runtime) {
        case .refused(let reason): return .unavailable(reason)
        case .found(let workspace, _):
          return workspace.isDefault ? .unavailable(protectedDefault("renamed")) : .available
        }
      }
    }
  }

  private static func deleteAvailability(
    _ runtime: WorkspaceActionRuntimeContext
  ) -> ActionAvailabilityEvaluator {
    { request, _ in
      MainActor.assumeIsolated {
        guard let runtime = runtime.runtime() else {
          return .unavailable(missingRuntimeUnavailable(request))
        }
        guard let workspaceID = payloadWorkspaceID(in: request) else {
          return .unavailable(missingWorkspaceIDUnavailable())
        }
        switch workspace(workspaceID, request: request, runtime: runtime) {
        case .refused(let reason): return .unavailable(reason)
        case .found(let workspace, _):
          return workspace.isDefault ? .unavailable(protectedDefault("deleted")) : .available
        }
      }
    }
  }

  private static func adjacentAvailability(
    _ runtime: WorkspaceActionRuntimeContext,
    offset: Int
  ) -> ActionAvailabilityEvaluator {
    { request, context in
      MainActor.assumeIsolated {
        guard let runtime = runtime.runtime() else {
          return .unavailable(missingRuntimeUnavailable(request))
        }
        switch adjacentWorkspaceID(
          request: request, context: context, runtime: runtime, offset: offset)
        {
        case .success:
          return .available
        case .failure(let unavailable):
          return .unavailable(unavailable)
        }
      }
    }
  }

  private static func adjacentWorkspaceID(
    request: ActionRequest,
    context: ActionContextSnapshot,
    runtime: IbudoRuntime,
    offset: Int
  ) -> WorkspaceActionResolveResult {
    adjacentWorkspaceID(
      in: runtime.workspaceStore, from: navigationTarget(context: context, runtime: runtime).id,
      offset: offset)
  }

  static func adjacentWorkspaceID(
    in store: WorkspaceStore, from workspaceID: WorkspaceID, offset: Int
  ) -> WorkspaceActionResolveResult {
    let workspaces = store.workspaces
    guard workspaces.count > 1 else {
      return .failure(singleWorkspaceUnavailable())
    }
    guard let selectedIndex = workspaces.firstIndex(where: { $0.id == workspaceID }) else {
      return .failure(workspaceNotFoundUnavailable())
    }
    let nextIndex = (selectedIndex + offset + workspaces.count) % workspaces.count
    return .success(workspaces[nextIndex].id)
  }

  private static func navigationTarget(
    context: ActionContextSnapshot,
    runtime: IbudoRuntime
  ) -> WorkspaceActionTarget {
    if let workspaceID = context.workspace?.id {
      return WorkspaceActionTarget(id: workspaceID, cameFromCapturedContext: true)
    }
    return WorkspaceActionTarget(
      id: runtime.workspaceStore.selectedWorkspaceID,
      cameFromCapturedContext: false
    )
  }

  private static func payloadWorkspaceID(in request: ActionRequest) -> WorkspaceID? {
    payloadString("workspace_id", in: request).map(WorkspaceID.init(rawValue:))
  }

  private static func payloadString(_ key: String, in request: ActionRequest) -> String? {
    guard case .string(let value)? = request.payload[key] else {
      return nil
    }
    return value
  }

  private static func succeeded(_ actionID: ActionID) -> ActionDispatchResult {
    .succeeded(ActionDispatchReceipt(actionID: actionID))
  }

  private static func missingRuntime(_ request: ActionRequest) -> ActionDispatchResult {
    .unavailable(missingRuntimeUnavailable(request))
  }

  private static func missingRuntimeUnavailable(_ request: ActionRequest) -> ActionUnavailable {
    ActionUnavailable(
      reason: "Workspace runtime is not available for \(request.id.rawValue).",
      diagnosticCode: "missing_workspace_runtime"
    )
  }

  private static func workspaceNotFound() -> ActionDispatchResult {
    .unavailable(workspaceNotFoundUnavailable())
  }

  private static func workspaceNotFoundUnavailable() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Workspace was not found.",
      diagnosticCode: "workspace_not_found"
    )
  }

  private static func missingWorkspaceID(actionID: ActionID) -> ActionDispatchResult {
    failure(
      actionID: actionID,
      message: "Missing workspace ID.",
      diagnosticCode: "missing_workspace_id"
    )
  }

  private static func missingWorkspaceIDUnavailable() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Missing workspace ID.",
      diagnosticCode: "missing_workspace_id"
    )
  }

  private static func invalidWorkspaceName() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Workspace name cannot be empty.",
      diagnosticCode: "invalid_workspace_name"
    )
  }

  private static func protectedDefault(_ change: String) -> ActionUnavailable {
    ActionUnavailable(
      reason: "The default workspace cannot be \(change).",
      diagnosticCode: "protected_default_workspace"
    )
  }

  private static func singleWorkspace() -> ActionDispatchResult {
    .unavailable(singleWorkspaceUnavailable())
  }

  private static func singleWorkspaceUnavailable() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Only one workspace is available.",
      diagnosticCode: "single_workspace"
    )
  }

  private nonisolated static func failure(
    actionID: ActionID,
    message: String,
    diagnosticCode: String
  ) -> ActionDispatchResult {
    .failed(
      ActionDispatchFailure(
        message: message,
        diagnostic: ActionDispatchDiagnostic(
          actionID: actionID,
          domain: .system,
          severity: .error,
          recovery: .retryable,
          message: message,
          diagnosticCode: diagnosticCode
        )
      ))
  }
}
