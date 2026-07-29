import IbudoCommands
import IbudoCore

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
  completion: @escaping @MainActor (ActionDispatchResult?) -> Void = { _ in }
) -> ActionDispatchResult? {
  guard request.id.rawValue.hasPrefix("git."),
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
    if case .requiresConfirmation(let prompt) = initialResult {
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
