import IbudoCommands
import IbudoCore

@MainActor
func dispatchCapturedGitPanelAction(
  _ request: ActionRequest,
  context: ActionContextSnapshot,
  runtime: IbudoRuntime,
  tracing: ActionDispatchTraceContext,
  refresh: @escaping @MainActor () -> Void = {},
  completion: @escaping @MainActor @Sendable (ActionDispatchResult) -> Void
) {
  if dispatchGitPanelActionIfAsync(
    request,
    context: context,
    runtime: runtime,
    tracing: tracing,
    refresh: refresh,
    completion: { result in
      completion(
        result
          ?? .unavailable(
            ActionUnavailable(
              reason: "The branch action could not be completed.",
              diagnosticCode: "git_branch_dispatch_failed"
            )
          )
      )
    }
  ) != nil {
    return
  }
  let result = runtime.commandRoutingRuntime
    .dispatchSuppressingActionMediatedObservations(request) {
      RuntimeLaunchBootstrap.dispatchWithTrace(
        request,
        context: context,
        runtime: runtime.commandRoutingRuntime,
        source: "git_panel",
        tracing: tracing
      )
    }
  runtime.postDispatchObserver?(request, result)
  refresh()
  completion(result)
}

@MainActor
func dispatchGitPanelActionIfAsync(
  _ request: ActionRequest,
  context: ActionContextSnapshot,
  runtime: IbudoRuntime,
  tracing: ActionDispatchTraceContext,
  confirmAction: @escaping @MainActor (ActionConfirmationPrompt) -> Bool = {
    RuntimeLaunchBootstrap.confirmAction($0)
  },
  refresh: @escaping @MainActor () -> Void = {},
  completion: @escaping @MainActor @Sendable (ActionDispatchResult?) -> Void = { _ in }
) -> ActionDispatchResult? {
  let isGitAction = request.id.rawValue.hasPrefix("git.")
  let isGitHubAction = request.id.rawValue.hasPrefix("github.")
  guard isGitAction || isGitHubAction,
    runtime.actionDispatcher.requiresAsyncDispatch(request)
  else {
    return nil
  }

  Task { @MainActor in
    let initialResult = try? await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
      request,
      context: context,
      runtime: runtime.commandRoutingRuntime,
      source: "git_panel",
      tracing: tracing
    )
    let result: ActionDispatchResult?
    if isGitAction, case .requiresConfirmation(let prompt) = initialResult {
      if confirmAction(prompt) {
        result = try? await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
          request,
          context: context,
          runtime: runtime.commandRoutingRuntime,
          source: "git_panel",
          confirmation: .confirmed(prompt.id),
          tracing: tracing
        )
      } else {
        await runtime.gitFocusedRepoRuntimeStore.cancelStashConfirmation(prompt.id)
        runtime.gitFocusedRepoRuntimeStore.cancelBranchDeleteConfirmation(prompt.id)
        result = initialResult
      }
    } else {
      result = initialResult
    }
    if let result {
      runtime.postDispatchObserver?(request, result)
    }
    refresh()
    completion(result)
  }
  return .succeeded(ActionDispatchReceipt(actionID: request.id))
}
