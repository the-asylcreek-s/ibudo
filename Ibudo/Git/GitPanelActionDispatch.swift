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
  let result = RuntimeLaunchBootstrap.dispatchWithTrace(
    request,
    context: context,
    runtime: runtime.commandRoutingRuntime,
    source: "git_panel",
    tracing: tracing
  )
  if runtime.workspaceServices.isLocal { runtime.postDispatchObserver?(request, result) }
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
  // A branch in another worktree opens by connecting there, which only the async path can do.
  guard isGitAction || isGitHubAction || request.id == "ssh.connect_profile",
    runtime.actionDispatcher.requiresAsyncDispatch(request)
  else {
    return nil
  }

  let isCurrent = runtime.workspaceGitPresentationIsCurrent
  let isStillShown = runtime.stillShowsServer
  let report: @MainActor (ActionDispatchResult?) -> Void = { result in
    guard let result, isStillShown() else { return }
    // The panel no longer takes this result, so nothing on screen says why. GitHub reports its own.
    if isGitAction, !isCurrent() { return GestureFailurePresenter.reportReason(result) }
    GestureFailurePresenter.reportDispatch(
      result, action: request.id, source: "git_panel", reportsRemoteRefusal: false)
  }
  let target = RemoteServersRuntime.actionTarget ?? runtime.commandRoutingRuntime.captureWorkspaceActionTarget()
  let store = runtime.workspaceGitStore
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
      guard isCurrent() else { return report(initialResult) }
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
      report(result)
      guard isCurrent() else { return }
      if let result, runtime.workspaceServices.isLocal {
        runtime.postDispatchObserver?(request, result)
      }
      refresh()
      completion(result)
    }
  }
  return .succeeded(ActionDispatchReceipt(actionID: request.id))
}
