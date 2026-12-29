import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoDiagnostics

@MainActor
func scheduleGitBranchInputModalPresentation(
  _ presentation: GitFocusedRepoBranchPresentation,
  commandPaletteController: CommandPaletteController? = nil,
  coordinator: GitBranchInputModalCoordinator,
  cancelPresentation: @escaping @MainActor () -> Void
) {
  Task { @MainActor in
    await Task.yield()
    let claim = commandPaletteController?.claimTransferredFocus()
    let request = GitBranchInputModalRequest(
      presentation: presentation,
      origin: claim == nil ? .panel : .palette
    )
    let parentWindow: NSWindow?
    let focusCompletion: (@MainActor () -> Void)?
    if let claim {
      parentWindow = NSApp.keyWindowExceptPopup ?? NSApp.mainWindow
      focusCompletion = {
        _ = commandPaletteController?.finishTransferredFocus(claim)
      }
    } else if let origin = takeGitBranchPanelFocusOrigin(
      context: presentation.capturedContext
    ) {
      parentWindow = origin.windowForPresentation
      focusCompletion = {
        _ = origin.restore()
      }
    } else {
      parentWindow = nil
      focusCompletion = nil
    }
    let outcome = await coordinator.present(
      request,
      parentWindow: parentWindow,
      focusCompletion: focusCompletion
    )
    if outcome != .succeeded {
      cancelPresentation()
    }
  }
}

@MainActor
func installGitBranchInputModal(
  runtime: IbudoRuntime,
  recorder: DiagnosticLifecycleRecorder
) -> GitBranchInputModalCoordinator {
  let coordinator = GitBranchInputModalCoordinator(
    dispatch: { request, context in
      guard runtime.workspaceServices.isLocal else {
        return .unavailable(ForwardedWorkspaceGraph.gitUnavailable)
      }
      do {
        let result = try await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
          request,
          context: context,
          runtime: runtime.commandRoutingRuntime,
          source: "git_branch_modal",
          tracing: appActionTraceContext(runtime: runtime, recorder: recorder)
        )
        observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
        return result
      } catch {
        return .failed(
          ActionDispatchFailure(
            message: LaunchFailureDetail.format(error),
            diagnostic: ActionDispatchDiagnostic(
              actionID: request.id,
              domain: .system,
              severity: .error,
              recovery: .needsUserAction,
              message: LaunchFailureDetail.format(error),
              diagnosticCode: "git_branch_modal_dispatch_failed"
            )
          )
        )
      }
    },
    restoreFocus: { _ in },
    isValid: { request in
      guard runtime.workspaceServices.isLocal,
        let workspaceTabID = request.context.workspaceTab?.id,
        let model = runtime.gitFocusedRepoRuntimeStore.model(for: workspaceTabID),
        request.context.repo?.root == request.repositoryID.root
      else {
        return false
      }
      return runtime.gitFocusedRepoRuntimeStore.actionContext(
        request.context,
        matches: model
      )
    }
  )
  runtime.gitFocusedRepoRuntimeStore.branchPresentationHandler = { presentation in
    scheduleGitBranchInputModalPresentation(
      presentation,
      commandPaletteController: runtime.commandPaletteController,
      coordinator: coordinator,
      cancelPresentation: {
        guard let workspaceTabID = presentation.capturedContext.workspaceTab?.id else {
          return
        }
        runtime.gitFocusedRepoRuntimeStore
          .model(for: workspaceTabID)?
          .cancelBranchPresentation()
      }
    )
  }
  return coordinator
}
