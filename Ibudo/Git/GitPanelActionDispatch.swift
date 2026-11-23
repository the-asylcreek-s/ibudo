import IbudoCommands
import IbudoCore

@MainActor
func dispatchCapturedGitPanelAction(
  _ request: ActionRequest,
  context: ActionContextSnapshot,
  runtime: IbudoRuntime,
  tracing: ActionDispatchTraceContext,
  localPresentationIsCurrent: (@MainActor @Sendable () -> Bool)? = nil,
  refresh: @escaping @MainActor () -> Void = {},
  completion: @escaping @MainActor @Sendable (ActionDispatchResult) -> Void
) {
  if dispatchGitPanelActionIfAsync(
    request,
    context: context,
    runtime: runtime,
    tracing: tracing,
    localPresentationIsCurrent: localPresentationIsCurrent,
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
  let isCurrent = localPresentationIsCurrent ?? runtime.workspaceGitPresentationIsCurrent
  guard isCurrent() else { return }
  let target = gitPanelActionTarget(runtime, useLocalPresentation: localPresentationIsCurrent != nil)
  let result = RemoteServersRuntime.$actionTarget.withValue(target) {
    return runtime.commandRoutingRuntime
      .dispatchSuppressingActionMediatedObservations(request) {
        RuntimeLaunchBootstrap.dispatchWithTrace(
          request,
          context: context,
          runtime: runtime.commandRoutingRuntime,
          source: "git_panel",
          tracing: tracing
        )
      }
  }
  if target?.isLocal == true { runtime.postDispatchObserver?(request, result) }
  refresh()
  completion(result)
}

@MainActor
func dispatchGitPanelActionIfAsync(
  _ request: ActionRequest,
  context: ActionContextSnapshot,
  runtime: IbudoRuntime,
  tracing: ActionDispatchTraceContext,
  localPresentationIsCurrent: (@MainActor @Sendable () -> Bool)? = nil,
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

  let isCurrent = localPresentationIsCurrent ?? runtime.workspaceGitPresentationIsCurrent
  let target = gitPanelActionTarget(runtime, useLocalPresentation: localPresentationIsCurrent != nil)
  let store = target?.isLocal == true ? runtime.gitFocusedRepoRuntimeStore : runtime.workspaceGitStore
  Task { @MainActor in
    guard isCurrent() else { return }
    await RemoteServersRuntime.$actionTarget.withValue(target) {
      let initialResult = try? await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
        request,
        context: context,
        runtime: runtime.commandRoutingRuntime,
        source: "git_panel",
        tracing: tracing
      )
      guard isCurrent() else { return }
      let result: ActionDispatchResult?
      if isGitAction, case .requiresConfirmation(let prompt) = initialResult {
        if confirmAction(prompt) {
          guard isCurrent() else { return }
          result = try? await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
            request,
            context: context,
            runtime: runtime.commandRoutingRuntime,
            source: "git_panel",
            confirmation: .confirmed(prompt.id),
            tracing: tracing
          )
        } else {
          await store?.cancelStashConfirmation(prompt.id)
          store?.cancelBranchDeleteConfirmation(prompt.id)
          result = initialResult
        }
      } else {
        result = initialResult
      }
      guard isCurrent() else { return }
      if let result, target?.isLocal == true {
        runtime.postDispatchObserver?(request, result)
      }
      refresh()
      completion(result)
    }
  }
  return .succeeded(ActionDispatchReceipt(actionID: request.id))
}

@MainActor
private func gitPanelActionTarget(
  _ runtime: IbudoRuntime, useLocalPresentation: Bool
) -> RemoteServersRuntime.ActionTarget? {
  if useLocalPresentation { return .local }
  return RemoteServersRuntime.actionTarget ?? runtime.commandRoutingRuntime.captureWorkspaceActionTarget()
}
