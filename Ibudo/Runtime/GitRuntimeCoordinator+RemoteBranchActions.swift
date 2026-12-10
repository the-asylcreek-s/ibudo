import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices

/// Palette actions on a remote: copy its URL, and delete one of its branches after confirmation.
extension GitRuntimeCoordinator {
  func copyRemoteURL(
    _ remote: GitRemoteName, context: ActionContextSnapshot
  ) async -> GitActionResult {
    let store = gitFocusedRepoRuntimeStore
    guard let copyText else { return .unavailable(GitRemoteSyncActionHandlers.unavailableRuntime()) }
    guard let model = remoteSyncModel(matching: context),
      let resolved = model.state.resolvedContext,
      let bundle = model.executionBundle, bundle.repositoryID == resolved.repositoryID,
      store.executionRuntime?.isCurrent(bundle) != false
    else { return .unavailable(GitRemoteSyncActionHandlers.staleContext()) }
    guard resolved.snapshot?.configuredRemoteNames.contains(remote) == true else {
      return .unavailable(GitRemoteSyncActionHandlers.remoteNotConfigured())
    }
    let url = await GitRemoteURLReader(runner: bundle.commandRunner)
      .read(remote: remote, repositoryID: bundle.repositoryID)
    guard let url else { return .failed(Self.copyRemoteURLFailure()) }
    guard model.state.resolvedContext?.contextGeneration == resolved.contextGeneration else {
      return .unavailable(GitRemoteSyncActionHandlers.staleContext())
    }
    return copyText(url) ? .succeeded : .failed(Self.copyRemoteURLFailure())
  }

  func deleteRemoteBranch(
    target: GitRemoteBranchDeleteTarget,
    context: ActionContextSnapshot,
    confirmation: ActionDispatchConfirmation
  ) async -> ActionDispatchResult {
    let store = gitFocusedRepoRuntimeStore
    let actionID = ActionID(GitBranchActionID.deleteRemoteBranch.rawValue)
    // The binding is the local delete's: repository, ref, oid, action, tab and generation.
    let bindingTarget = GitLocalBranchDeleteTarget(
      repositoryID: target.repositoryID, fullRefName: target.fullRefName,
      objectID: target.objectID)
    guard let branchCoordinator = store.branchWorkflowCoordinator,
      let model = store.validatedBranchModel(target.repositoryID, context: context),
      let resolved = model.state.resolvedContext
    else {
      if case .confirmed(let id) = confirmation {
        store.branchWorkflowCoordinator?.cancelDeleteConfirmation(id)
      }
      return .unavailable(GitBranchActionHandlers.staleContext())
    }

    switch confirmation {
    case .none:
      let acceptance = await model.revalidateNativeSlices([.branch])
      guard acceptance.accepted, let snapshot = model.state.resolvedContext?.snapshot,
        let live = snapshot.branches.first(where: {
          $0.kind == .remoteTracking && $0.fullRefName == target.fullRefName
            && $0.objectID == target.objectID
        }),
        let remote = live.remoteName.flatMap({ try? GitRemoteName($0) })
      else { return .unavailable(store.branchTargetStale()) }
      if live.isRemoteDefault { return .unavailable(GitBranchActionHandlers.remoteDefaultBranch()) }
      let input = cachedRemoteSyncInput(
        model: model, resolved: resolved, snapshot: snapshot)
      if let reason = GitRemoteSyncPolicy.deleteRemoteBranchUnavailableReason(
        remote: remote, for: input)
      {
        return .unavailable(GitRemoteSyncActionHandlers.unavailable(reason))
      }
      let binding = branchCoordinator.issueDeleteConfirmation(
        target: bindingTarget, actionID: actionID, workspaceTabID: resolved.workspaceTabID,
        contextGeneration: resolved.contextGeneration)
      return .requiresConfirmation(
        ActionConfirmationPrompt(
          id: binding.id,
          title: "Delete \(live.remoteQualifiedDisplayName) from remote?",
          message: Self.remoteDeleteMessage(live, snapshot: snapshot),
          destructive: true))
    case .confirmed(let id):
      guard
        branchCoordinator.consumeDeleteConfirmation(
          id, target: bindingTarget, actionID: actionID,
          workspaceTabID: resolved.workspaceTabID, contextGeneration: resolved.contextGeneration),
        let snapshot = resolved.snapshot,
        let live = snapshot.branches.first(where: {
          $0.kind == .remoteTracking && $0.fullRefName == target.fullRefName
            && $0.objectID == target.objectID
        }),
        let remote = live.remoteName.flatMap({ try? GitRemoteName($0) }),
        let ref = try? GitFullRef("refs/heads/\(live.localName)")
      else { return .unavailable(store.branchConfirmationInvalid()) }
      return store.branchDispatchResult(
        await dispatchRemoteSyncAction(
          .deleteRemoteBranch(remote, ref, target.objectID), context: context),
        actionID: actionID)
    }
  }

  private static func remoteDeleteMessage(
    _ branch: GitBranchEntry, snapshot: GitRepositorySnapshot
  ) -> String {
    var message = "This deletes \(branch.localName) on \(branch.remoteName ?? "the remote")."
    if let current = snapshot.branches.first(where: { $0.kind == .local && $0.isCurrent }),
      current.upstreamFullRefName == branch.fullRefName
    {
      message += "\n\n\(branch.remoteQualifiedDisplayName) is the upstream of the current branch "
        + "\(current.displayName)."
    }
    return message
  }

  private static func copyRemoteURLFailure() -> ActionDispatchFailure {
    let message = "The remote URL could not be copied."
    return ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: "git.copy_remote_url", domain: .git, severity: .error,
        recovery: .retryable, message: message, diagnosticCode: "git_remote_url_copy_failed"))
  }
}
