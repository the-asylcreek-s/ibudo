import IbudoAppShell
import IbudoCommands
import IbudoCore

@MainActor
func makePaneSurfaceActionDispatcher(
  runtime: IbudoRuntime, tracing: ActionDispatchTraceContext,
  refresh: @escaping @MainActor () -> Void
) -> @MainActor @Sendable (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult {
  { request, confirmation in
    RemoteServersRuntime.$actionTarget.withValue(.local) {
      let context = runtime.currentActionContext(focusedWindowID: "main-window")
      if let result = dispatchCloseActionIfAsync(
        request, context: context, confirmation: confirmation, runtime: runtime,
        source: "pane_surface", tracing: tracing, refresh: refresh)
      {
        return result
      }
      let result = runtime.commandRoutingRuntime.dispatchSuppressingActionMediatedObservations(
        request
      ) {
        RuntimeLaunchBootstrap.dispatchWithTrace(
          request, context: context, runtime: runtime.commandRoutingRuntime,
          source: "pane_surface", confirmation: confirmation, tracing: tracing)
      }
      observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
      refresh()
      return result
    }
  }
}

/// UI callbacks stay synchronous while the action owns acknowledged close and layout mutation.
@MainActor
func dispatchCloseActionIfAsync(
  _ request: ActionRequest, context: ActionContextSnapshot,
  confirmation: ActionDispatchConfirmation = .none, runtime: IbudoRuntime,
  source: String, tracing: ActionDispatchTraceContext,
  refresh: @escaping @MainActor () -> Void,
  confirmAction: @escaping @MainActor (ActionConfirmationPrompt) -> Bool =
    RuntimeLaunchBootstrap.confirmAction,
  showFailure: @escaping @MainActor (String) async -> Void = {
    await ImagePasteNotificationService.shared.notifyCloseFailure(message: $0)
  }
) -> ActionDispatchResult? {
  guard ["pane.close", "workspace_tab.close", "workspace.delete"].contains(request.id.rawValue),
    runtime.actionDispatcher.requiresAsyncDispatch(request)
  else { return nil }
  let target = runtime.remoteServers.routedActionTarget
  let workspaceIdentity = runtime.workspaceServicesIdentity
  // The switcher can address a workspace that is not showing; its confirmation belongs to that request.
  let targetsShownWorkspace = target.isSameOwner(as: runtime.remoteServers.workspaceActionTarget)
  Task { @MainActor in
    await RemoteServersRuntime.$actionTarget.withValue(target) {
      let result: ActionDispatchResult
      do {
        let initial = try await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
          request, context: context, runtime: runtime.commandRoutingRuntime,
          source: source, confirmation: confirmation, tracing: tracing)
        // A confirmation for a workspace that is no longer showing is dropped, not shown over another server's.
        if case .requiresConfirmation(let prompt) = initial,
          !targetsShownWorkspace || runtime.workspaceServicesIdentity == workspaceIdentity,
          confirmAction(prompt)
        {
          result = try await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
            request, context: context, runtime: runtime.commandRoutingRuntime,
            source: source, confirmation: .confirmed(prompt.id), tracing: tracing)
        } else {
          result = initial
        }
      } catch {
        result = .unavailable(
          ActionUnavailable(
            reason: "The close could not be confirmed. Try again.",
            diagnosticCode: "managed_close_unconfirmed"))
      }
      observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
      guard runtime.workspaceServicesIdentity == workspaceIdentity else { return }
      refresh()
      switch result {
      case .unavailable(let unavailable):
        await showFailure(unavailable.reason)
      case .failed(let failure):
        await showFailure(failure.message)
      case .succeeded, .requiresConfirmation:
        break
      }
    }
  }
  return .succeeded(ActionDispatchReceipt(actionID: request.id))
}
