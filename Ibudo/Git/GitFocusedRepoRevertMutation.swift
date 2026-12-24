import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore

struct GitFocusedRepoRevertMutation {
  let context: GitFocusedRepoContext
  let files: [GitChangedFile]
  let operationID: GitOperationID
  let requestID: GitRequestID
}

func gitMutationFailure(_ actionID: ActionID, _ message: String) -> ActionDispatchFailure {
  ActionDispatchFailure(
    message: message,
    diagnostic: ActionDispatchDiagnostic(
      actionID: actionID, domain: .git, severity: .error, recovery: .needsUserAction,
      message: message, diagnosticCode: "git_mutation_failed"))
}

extension GitFocusedRepoRuntimeStore {
  /// `git.revert_all`: the first dispatch returns the confirmation prompt, the confirmed one reverts.
  func revertAll(
    context: ActionContextSnapshot, confirmation: ActionDispatchConfirmation
  ) -> ActionDispatchResult {
    let actionID: ActionID = "git.revert_all"
    guard let tabID = context.workspaceTab?.id, let model = model(for: tabID),
      actionContext(context, matches: model), let resolved = model.state.resolvedContext
    else { return .unavailable(GitActionHandlers.missingResolvedRepo()) }
    guard let selection = GitSidebarRevertSelection.make(context: resolved) else {
      return .failed(gitMutationFailure(actionID, GitSidebarRevertSelection.refusal))
    }
    guard case .confirmed = confirmation else { return .requiresConfirmation(selection.prompt) }
    if let message = revertSidebarFiles(resolved, files: selection.files) {
      return .failed(gitMutationFailure(actionID, message))
    }
    return .succeeded(ActionDispatchReceipt(actionID: actionID))
  }

  func revertSidebarFiles(_ context: GitFocusedRepoContext, files: [GitChangedFile]) -> String? {
    guard (try? sidebarBundle(context)) != nil, let model = model(for: context.workspaceTabID) else {
      return sidebarRefusal(context, next: "Open Revert again from the current file list.")
    }
    let result = model.startMutation(model.mutationCoordinator.prepareRevert(
      context: model.state.resolvedContext, files: files))
    switch result {
    case .succeeded: return nil
    case .unavailable(let reason): return reason.reason
    case .failed(let error): return error.message
    }
  }
}
