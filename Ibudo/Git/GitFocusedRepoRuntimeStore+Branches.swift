import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices

@MainActor
final class GitFocusedRepoBranchOperationLifetime {
  private var completed = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    guard !completed else { return }
    await withCheckedContinuation { waiters.append($0) }
  }

  func complete() {
    guard !completed else { return }
    completed = true
    waiters.forEach { $0.resume() }
    waiters.removeAll()
  }
}

@MainActor
extension GitFocusedRepoRuntimeStore {
  func shutdownBranchRuntime() {
    branchRuntimeIsTerminating = true
    branchPresentationHandler = nil
    followedWorkspaceTabID = nil
    branchWorkflowCoordinator?.cancelDeleteConfirmations()
    for model in models.values {
      model.close()
    }
    models.removeAll()
  }

  func waitForBranchRuntimeTermination() async {
    for lifetime in branchOperationLifetimes.values {
      await lifetime.wait()
    }
  }

  func recoverUnavailableBranchMutation(
    request: ActionRequest,
    context: ActionContextSnapshot,
    unavailable: ActionUnavailable
  ) {
    guard let model = currentActionModel(context: context),
      let resolved = model.state.resolvedContext,
      context.repo?.contextGeneration == resolved.contextGeneration,
      let target = rejectedBranchTarget(request, context: context),
      target.repositoryID == resolved.repositoryID
    else {
      return
    }
    model.prepareRejectedBranchSubmission(
      target: target,
      capturedContext: context,
      actionID: request.id,
      unavailable: unavailable
    )
  }

  func branchActionAvailability(
    request: ActionRequest,
    context: ActionContextSnapshot
  ) -> ActionAvailability {
    guard let model = currentActionModel(context: context),
      let resolved = model.state.resolvedContext,
      context.repo?.contextGeneration == resolved.contextGeneration
    else {
      return .unavailable(GitBranchActionHandlers.staleContext())
    }
    guard branchWorkflowCoordinator != nil else {
      return .unavailable(GitBranchActionHandlers.unavailableRuntime())
    }
    guard branchWorkflowCoordinator?.isPending(resolved.repositoryID) == false else {
      return .unavailable(GitBranchActionHandlers.mutationPending())
    }
    if let unavailable = branchTargetUnavailability(request, snapshot: resolved.snapshot) {
      return .unavailable(unavailable)
    }
    return .available
  }

  func openRenameCurrentBranchModal(
    target: GitCurrentBranchTarget,
    context: ActionContextSnapshot
  ) -> GitActionResult {
    guard let model = validatedBranchModel(target.repositoryID, context: context),
      let resolved = model.state.resolvedContext,
      resolved.snapshot?.branch.currentName.map({ "refs/heads/\($0)" }) == target.fullRefName
    else {
      return .unavailable(branchTargetStale())
    }
    model.presentBranchWorkflow(.rename(target), capturedContext: context)
    if let presentation = model.branchPresentation {
      branchPresentationHandler?(presentation)
    }
    return .succeeded
  }

  func openCheckoutRemoteBranchModal(
    target: GitRemoteBranchTarget,
    context: ActionContextSnapshot
  ) -> GitActionResult {
    guard let model = validatedBranchModel(target.repositoryID, context: context),
      model.state.resolvedContext?.snapshot?.branches.contains(where: {
        $0.kind == .remoteTracking && $0.fullRefName == target.fullRefName
      }) == true
    else {
      return .unavailable(branchTargetStale())
    }
    model.presentBranchWorkflow(.checkoutRemote(target), capturedContext: context)
    if let presentation = model.branchPresentation {
      branchPresentationHandler?(presentation)
    }
    return .succeeded
  }

  func createBranch(
    target: GitCreateBranchTarget,
    context: ActionContextSnapshot
  ) async -> GitActionResult {
    await performBranchMutation(
      .create(target),
      actionID: ActionID(GitBranchActionID.createBranch.rawValue),
      context: context
    )
  }

  func renameCurrentBranch(
    target: GitRenameCurrentBranchTarget,
    context: ActionContextSnapshot
  ) async -> GitActionResult {
    await performBranchMutation(
      .rename(target),
      actionID: ActionID(GitBranchActionID.renameCurrentBranch.rawValue),
      context: context
    )
  }

  func checkoutRemoteBranch(
    target: GitRemoteBranchCheckoutTarget,
    context: ActionContextSnapshot
  ) async -> GitActionResult {
    await performBranchMutation(
      .checkoutRemote(target),
      actionID: ActionID(GitBranchActionID.checkoutRemoteBranch.rawValue),
      context: context
    )
  }

  func switchBranch(
    target: GitLocalBranchTarget,
    context: ActionContextSnapshot
  ) async -> GitActionResult {
    await performBranchMutation(
      .switchLocal(target),
      actionID: ActionID(GitBranchActionID.switchBranch.rawValue),
      context: context
    )
  }

  func fastForwardBranch(
    target: GitLocalBranchTarget,
    context: ActionContextSnapshot
  ) async -> GitActionResult {
    await performBranchMutation(
      .fastForward(target),
      actionID: ActionID(GitBranchActionID.fastForwardBranch.rawValue),
      context: context
    )
  }

  func setBranchUpstream(
    target: GitSetBranchUpstreamTarget,
    context: ActionContextSnapshot
  ) async -> GitActionResult {
    await performBranchMutation(
      .setUpstream(target),
      actionID: ActionID(GitBranchActionID.setUpstream.rawValue),
      context: context
    )
  }

  func unsetBranchUpstream(
    target: GitLocalBranchTarget,
    context: ActionContextSnapshot
  ) async -> GitActionResult {
    await performBranchMutation(
      .unsetUpstream(target),
      actionID: ActionID(GitBranchActionID.unsetUpstream.rawValue),
      context: context
    )
  }

  func deleteBranch(
    target: GitLocalBranchDeleteTarget,
    context: ActionContextSnapshot,
    confirmation: ActionDispatchConfirmation
  ) async -> ActionDispatchResult {
    let actionID = ActionID(GitBranchActionID.deleteBranch.rawValue)
    guard let model = validatedBranchModel(target.repositoryID, context: context),
      let resolved = model.state.resolvedContext,
      let coordinator = branchWorkflowCoordinator
    else {
      if case .confirmed(let id) = confirmation {
        branchWorkflowCoordinator?.cancelDeleteConfirmation(id)
      }
      return .unavailable(GitBranchActionHandlers.staleContext())
    }

    switch confirmation {
    case .none:
      let acceptance = await model.revalidateNativeSlices([.branch])
      guard acceptance.accepted, let snapshot = model.state.resolvedContext?.snapshot else {
        return .unavailable(branchTargetStale())
      }
      let currentFullRefName = authoritativeCurrentFullRef(in: snapshot)
      guard
        let live = snapshot.branches.first(where: {
          $0.kind == .local
            && $0.fullRefName == target.fullRefName
            && $0.objectID == target.objectID
            && currentFullRefName != $0.fullRefName
            && $0.checkedOutWorktreePath == nil
        })
      else {
        return .unavailable(branchTargetStale())
      }
      let binding = coordinator.issueDeleteConfirmation(
        target: GitLocalBranchDeleteTarget(
          repositoryID: target.repositoryID,
          fullRefName: live.fullRefName,
          objectID: live.objectID
        ),
        actionID: actionID,
        workspaceTabID: resolved.workspaceTabID,
        contextGeneration: resolved.contextGeneration
      )
      return .requiresConfirmation(
        ActionConfirmationPrompt(
          id: binding.id,
          title: "Delete \(live.displayName)?",
          message: "Delete branch \(live.displayName)?",
          destructive: true
        ))
    case .confirmed(let id):
      guard
        coordinator.consumeDeleteConfirmation(
          id,
          target: target,
          actionID: actionID,
          workspaceTabID: resolved.workspaceTabID,
          contextGeneration: resolved.contextGeneration
        )
      else {
        return .unavailable(branchConfirmationInvalid())
      }
      return branchDispatchResult(
        await performBranchMutation(.delete(target), actionID: actionID, context: context),
        actionID: actionID
      )
    }
  }

  func cancelBranchDeleteConfirmation(_ id: ActionConfirmationID) {
    branchWorkflowCoordinator?.cancelDeleteConfirmation(id)
  }

  private func performBranchMutation(
    _ target: GitBranchWorkflowTarget,
    actionID: ActionID,
    context: ActionContextSnapshot
  ) async -> GitActionResult {
    guard !branchRuntimeIsTerminating,
      let model = validatedBranchModel(target.repositoryID, context: context),
      let resolved = model.state.resolvedContext,
      let coordinator = branchWorkflowCoordinator
    else {
      return .unavailable(GitBranchActionHandlers.staleContext())
    }
    let operationID = GitOperationID(UUID().uuidString)
    guard coordinator.claim(resolved.repositoryID, operationID: operationID) else {
      return .unavailable(branchMutationPending())
    }
    let lifetime = GitFocusedRepoBranchOperationLifetime()
    branchOperationLifetimes[operationID] = lifetime
    let run = GitBellRun(target, actionID: actionID, operationID: operationID, context: resolved)
    run.began()
    model.prepareBranchSubmission(target: target, capturedContext: context)
    projectBranchOperation(operationID, repositoryID: resolved.repositoryID)
    let boundService = model.executionBundle?.mutation
    executionRuntime?.bindOperation(operationID, bundle: model.executionBundle)
    defer { executionRuntime?.bindOperation(operationID, bundle: nil) }
    await beginCoordinatedMutation?(resolved.repositoryID, operationID)
    defer {
      coordinator.release(resolved.repositoryID, operationID: operationID)
      finishBranchOperation(operationID)
      lifetime.complete()
      branchOperationLifetimes[operationID] = nil
    }

    let result = await coordinator.perform(
      target,
      repoRoot: resolved.repoRoot,
      operationID: operationID,
      boundService: boundService,
      authorization: branchAuthorization(
        workspaceTabID: resolved.workspaceTabID,
        repositoryID: resolved.repositoryID,
        contextGeneration: resolved.contextGeneration
      )
    )
    var actionResult = await finishBranchResult(
      result,
      actionID: actionID,
      operationID: operationID,
      model: model,
      resolved: resolved,
      displayName: target.activityDisplayName
    )
    if let error = result.failure {
      // Any tab on this repository draws the failure, so ask whichever is showing.
      let told = run.failed(
        error,
        shownElsewhere: GitBellRun.sheetShowsFailure()
          || models.values.contains { $0.panelShowsFailure(actionID, error.diagnosticCode) })
      if case .failed(var failure) = actionResult {
        failure.isAlreadyTold = told
        actionResult = .failed(failure)
      }
    } else {
      run.succeeded()
    }
    await endCoordinatedMutation?(resolved.repositoryID, operationID)
    return actionResult
  }

  private func finishBranchResult(
    _ result: GitBranchMutationResult,
    actionID: ActionID,
    operationID: GitOperationID,
    model: GitFocusedRepoRuntimeModel,
    resolved: GitFocusedRepoContext,
    displayName: String? = nil
  ) async -> GitActionResult {
    switch result {
    case .refused(let error):
      publishBranchFailure(
        repositoryID: resolved.repositoryID,
        operationID: operationID,
        actionID: actionID,
        diagnosticCode: error.diagnosticCode,
        message: error.message
      )
      if branchRefusalNeedsRefresh(error) {
        _ = await revalidateBranchRepository(
          branchRefusalSlices(error),
          operationID: operationID,
          repositoryID: resolved.repositoryID,
          fallbackModel: model,
          trigger: .mutation
        )
      }
      recordBranchTrace(
        actionID: actionID,
        operationID: operationID,
        context: resolved,
        result: "refused",
        diagnosticCode: error.diagnosticCode,
        refreshSlices: branchRefusalSlices(error)
      )
      return .failed(branchFailure(actionID: actionID, error: error))
    case .commandStarted(let disposition, let refreshDomains),
      .possiblyDispatched(let disposition, let refreshDomains):
      let slices = GitRefreshRoutingPolicy.effect(
        for: refreshDomains,
        operationID: operationID,
        operationFamily: .branch
      ).requestedSlices(materializedSlices: [.history])
      let acceptance = await revalidateBranchRepository(
        slices,
        operationID: operationID,
        repositoryID: resolved.repositoryID,
        fallbackModel: model,
        trigger: .mutation
      )
      switch disposition {
      case .succeeded where acceptance.accepted:
        recordBranchActivity(
          actionID: actionID,
          operationID: operationID,
          context: resolved,
          succeeded: true,
          diagnosticCode: nil,
          displayName: displayName
        )
        recordBranchTrace(
          actionID: actionID,
          operationID: operationID,
          context: resolved,
          result: "succeeded",
          diagnosticCode: nil,
          refreshSlices: slices
        )
        return .succeeded
      case .succeeded:
        let error = branchRefreshFailure(resolved.repoRoot, acceptance: acceptance)
        publishBranchReconciliationFailure(
          repositoryID: resolved.repositoryID,
          operationID: operationID,
          actionID: actionID,
          diagnosticCode: error.diagnosticCode,
          message: error.message
        )
        recordBranchActivity(
          actionID: actionID,
          operationID: operationID,
          context: resolved,
          succeeded: true,
          diagnosticCode: nil,
          displayName: displayName
        )
        recordBranchTrace(
          actionID: actionID,
          operationID: operationID,
          context: resolved,
          result: "succeeded",
          diagnosticCode: error.diagnosticCode,
          refreshSlices: slices
        )
        return .succeeded
      case .failed(let error):
        publishBranchFailure(
          repositoryID: resolved.repositoryID,
          operationID: operationID,
          actionID: actionID,
          diagnosticCode: error.diagnosticCode,
          message: error.message
        )
        recordBranchActivity(
          actionID: actionID,
          operationID: operationID,
          context: resolved,
          succeeded: false,
          diagnosticCode: error.diagnosticCode,
          displayName: displayName
        )
        recordBranchTrace(
          actionID: actionID,
          operationID: operationID,
          context: resolved,
          result: "failed",
          diagnosticCode: error.diagnosticCode,
          refreshSlices: slices
        )
        return .failed(branchFailure(actionID: actionID, error: error))
      }
    }
  }

  private func revalidateBranchRepository(
    _ slices: Set<GitRepositoryRefreshSlice>,
    operationID: GitOperationID,
    repositoryID: GitRepositoryID,
    fallbackModel: GitFocusedRepoRuntimeModel,
    trigger: GitRepositoryRefreshTrigger
  ) async -> GitFocusedRepoRefreshAcceptance {
    guard let coordinatedRefresh else {
      return await fallbackModel.revalidateNativeSlices(
        slices,
        trigger: trigger
      )
    }
    return await coordinatedRefresh(
      repositoryID,
      GitRepositoryRefreshEffect(
        repositorySlices: slices,
        invalidatesActiveDiffs: slices.contains(.workingTree),
        operationIDs: [operationID],
        operationFamilies: [.branch],
        triggers: [trigger],
        requestCount: 1
      ),
      nil,
      { _ in }
    )
  }

  private func publishBranchFailure(
    repositoryID: GitRepositoryID,
    operationID: GitOperationID,
    actionID: ActionID,
    diagnosticCode: String,
    message: String
  ) {
    for model in models.values
    where model.state.resolvedContext?.repositoryID == repositoryID {
      model.publishBranchFailure(
        operationID: operationID,
        actionID: actionID,
        diagnosticCode: diagnosticCode,
        message: message
      )
    }
  }

  private func publishBranchReconciliationFailure(
    repositoryID: GitRepositoryID,
    operationID: GitOperationID,
    actionID: ActionID,
    diagnosticCode: String,
    message: String
  ) {
    for model in models.values
    where model.state.resolvedContext?.repositoryID == repositoryID {
      model.publishBranchReconciliationFailure(
        operationID: operationID,
        actionID: actionID,
        diagnosticCode: diagnosticCode,
        message: message
      )
    }
  }

  func validatedBranchModel(
    _ repositoryID: GitRepositoryID,
    context: ActionContextSnapshot
  ) -> GitFocusedRepoRuntimeModel? {
    guard let model = currentActionModel(context: context),
      let resolved = model.state.resolvedContext,
      resolved.repositoryID == repositoryID,
      context.repo?.contextGeneration == resolved.contextGeneration
    else {
      return nil
    }
    return model
  }

  private func branchAuthorization(
    workspaceTabID: WorkspaceTabID,
    repositoryID: GitRepositoryID,
    contextGeneration: Int
  ) -> @Sendable () async -> Bool {
    { @MainActor [weak self] in
      guard let self,
        self.followedWorkspaceTabID == workspaceTabID,
        let context = self.models[workspaceTabID]?.state.resolvedContext
      else {
        return false
      }
      return context.repositoryID == repositoryID
        && context.contextGeneration == contextGeneration
    }
  }

  private func projectBranchOperation(
    _ operationID: GitOperationID,
    repositoryID: GitRepositoryID
  ) {
    for model in models.values
    where model.state.resolvedContext?.repositoryID == repositoryID {
      model.beginBranchOperation(operationID)
    }
  }

  private func finishBranchOperation(_ operationID: GitOperationID) {
    for model in models.values {
      model.finishBranchOperation(operationID)
    }
  }

  private func branchTargetUnavailability(
    _ request: ActionRequest,
    snapshot: GitRepositorySnapshot?
  ) -> ActionUnavailable? {
    guard let snapshot else { return GitBranchActionHandlers.missingTarget() }
    let payload = request.payload
    switch request.id.rawValue {
    case GitBranchActionID.createBranch.rawValue:
      guard case .string(let name) = payload["name"] else {
        return GitBranchActionHandlers.invalidExplicitName()
      }
      return localNameCollision(name, branches: snapshot.branches)
    case GitBranchActionID.openRenameCurrentBranchModal.rawValue,
      GitBranchActionID.renameCurrentBranch.rawValue:
      guard !snapshot.branch.isDetached else {
        return GitBranchActionHandlers.detachedHead()
      }
      guard case .string(let fullRefName) = payload["current_full_ref_name"],
        snapshot.branch.currentName.map({ "refs/heads/\($0)" }) == fullRefName
      else {
        return GitBranchActionHandlers.missingTarget()
      }
      if request.id.rawValue == GitBranchActionID.renameCurrentBranch.rawValue {
        guard case .string(let name) = payload["new_name"] else {
          return GitBranchActionHandlers.invalidExplicitName()
        }
        return localNameCollision(name, branches: snapshot.branches)
      }
      return nil
    case GitBranchActionID.openCheckoutRemoteBranchModal.rawValue,
      GitBranchActionID.checkoutRemoteBranch.rawValue:
      guard case .string(let fullRefName) = payload["remote_full_ref_name"],
        let remote = snapshot.branches.first(where: {
          $0.kind == .remoteTracking && $0.fullRefName == fullRefName
        })
      else {
        return GitBranchActionHandlers.missingTarget()
      }
      guard request.id.rawValue == GitBranchActionID.checkoutRemoteBranch.rawValue else {
        return nil
      }
      guard case .string(let localName) = payload["local_name"] else {
        return GitBranchActionHandlers.invalidExplicitName()
      }
      guard
        let local = snapshot.branches.first(where: {
          $0.kind == .local && $0.localName == localName
        })
      else {
        return nil
      }
      if localName == remote.localName, GitBranchPolicy.directlyTracks(local, remote: remote) {
        if authoritativeCurrentFullRef(in: snapshot) == local.fullRefName {
          return GitBranchActionHandlers.currentBranch()
        }
        if local.checkedOutWorktreePath != nil {
          return GitBranchActionHandlers.otherWorktree()
        }
        return nil
      }
      return GitBranchActionHandlers.nameCollision()
    case GitBranchActionID.switchBranch.rawValue:
      guard case .string(let fullRefName) = payload["full_ref_name"],
        let branch = snapshot.branches.first(where: {
          $0.kind == .local && $0.fullRefName == fullRefName
        })
      else {
        return GitBranchActionHandlers.missingTarget()
      }
      if authoritativeCurrentFullRef(in: snapshot) == fullRefName {
        return GitBranchActionHandlers.currentBranch()
      }
      return branch.checkedOutWorktreePath == nil
        ? nil : GitBranchActionHandlers.otherWorktree()
    case GitBranchActionID.deleteBranch.rawValue:
      guard case .string(let fullRefName) = payload["full_ref_name"],
        case .string(let rawObjectID) = payload["object_id"],
        let objectID = try? GitObjectID(rawObjectID),
        let branch = snapshot.branches.first(where: {
          $0.kind == .local && $0.fullRefName == fullRefName && $0.objectID == objectID
        })
      else {
        return GitBranchActionHandlers.missingTarget()
      }
      if authoritativeCurrentFullRef(in: snapshot) == fullRefName {
        return GitBranchActionHandlers.currentBranch()
      }
      return branch.checkedOutWorktreePath == nil
        ? nil : GitBranchActionHandlers.otherWorktree()
    case GitBranchActionID.fastForwardBranch.rawValue,
      GitBranchActionID.setUpstream.rawValue,
      GitBranchActionID.unsetUpstream.rawValue:
      return Self.upstreamActionUnavailability(
        request, snapshot: snapshot, currentFullRef: authoritativeCurrentFullRef(in: snapshot))
    case GitBranchActionID.deleteRemoteBranch.rawValue:
      return Self.remoteBranchDeleteUnavailability(request, snapshot: snapshot)
    default:
      return GitBranchActionHandlers.missingTarget()
    }
  }

  private func rejectedBranchTarget(_ request: ActionRequest, context: ActionContextSnapshot)
    -> GitBranchWorkflowTarget?
  {
    guard case .string(let root) = request.payload["repository_id"],
      let repositoryID = context.repo?.repositoryID,
      GitRepositoryPath.lexicalRoot(root) == repositoryID.root
    else { return nil }
    switch request.id.rawValue {
    case GitBranchActionID.createBranch.rawValue:
      guard case .string(let name) = request.payload["name"] else { return nil }
      return .create(GitCreateBranchTarget(repositoryID: repositoryID, name: name))
    case GitBranchActionID.renameCurrentBranch.rawValue:
      guard case .string(let currentRef) = request.payload["current_full_ref_name"],
        case .string(let name) = request.payload["new_name"]
      else {
        return nil
      }
      return .rename(
        GitRenameCurrentBranchTarget(
          repositoryID: repositoryID,
          currentFullRefName: currentRef,
          newName: name
        ))
    case GitBranchActionID.checkoutRemoteBranch.rawValue:
      guard case .string(let remoteRef) = request.payload["remote_full_ref_name"],
        case .string(let name) = request.payload["local_name"]
      else {
        return nil
      }
      return .checkoutRemote(
        GitRemoteBranchCheckoutTarget(
          repositoryID: repositoryID,
          remoteFullRefName: remoteRef,
          localName: name
        ))
    case GitBranchActionID.switchBranch.rawValue:
      guard case .string(let ref) = request.payload["full_ref_name"] else { return nil }
      return .switchLocal(
        GitLocalBranchTarget(repositoryID: repositoryID, fullRefName: ref)
      )
    case GitBranchActionID.deleteBranch.rawValue:
      guard case .string(let ref) = request.payload["full_ref_name"],
        case .string(let rawObjectID) = request.payload["object_id"],
        let objectID = try? GitObjectID(rawObjectID)
      else {
        return nil
      }
      return .delete(
        GitLocalBranchDeleteTarget(
          repositoryID: repositoryID,
          fullRefName: ref,
          objectID: objectID
        ))
    default:
      return nil
    }
  }

  private func localNameCollision(
    _ name: String,
    branches: [GitBranchEntry]
  ) -> ActionUnavailable? {
    branches.contains { $0.kind == .local && $0.localName == name }
      ? GitBranchActionHandlers.nameCollision() : nil
  }

  func authoritativeCurrentFullRef(in snapshot: GitRepositorySnapshot) -> String? {
    guard !snapshot.branch.isDetached, let currentName = snapshot.branch.currentName else {
      return nil
    }
    return "refs/heads/\(currentName)"
  }

  private func branchMutationPending() -> ActionUnavailable {
    GitBranchActionHandlers.mutationPending()
  }

  func branchTargetStale() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The selected branch is no longer current.",
      diagnosticCode: "git_branch_target_stale"
    )
  }

  func branchConfirmationInvalid() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The branch deletion confirmation is invalid or already used.",
      diagnosticCode: "git_branch_confirmation_invalid"
    )
  }

  func branchDispatchResult(
    _ result: GitActionResult,
    actionID: ActionID
  ) -> ActionDispatchResult {
    switch result {
    case .succeeded:
      .succeeded(ActionDispatchReceipt(actionID: actionID))
    case .unavailable(let unavailable):
      .unavailable(unavailable)
    case .failed(let failure):
      .failed(failure)
    }
  }

  private func branchRefusalNeedsRefresh(_ error: GitContractError) -> Bool {
    error.diagnosticCode.contains("branch")
  }

  private func branchRefusalSlices(
    _ error: GitContractError
  ) -> Set<GitRepositoryRefreshSlice> {
    if error.diagnosticCode.contains("dirty") {
      return [.workingTree]
    }
    return [.branch]
  }

  private func branchRefreshFailure(
    _ repoRoot: String,
    acceptance: GitFocusedRepoRefreshAcceptance
  ) -> GitContractError {
    GitContractError(
      code: .commandFailed,
      repoRoot: repoRoot,
      operationFamily: .branch,
      diagnosticCode: acceptance.diagnosticCode ?? "git_branch_refresh_not_accepted",
      retrySuitability: .retryable,
      message: "The branch changed, but the Git panel could not refresh.",
      redactedCommandSummary: nil
    )
  }

  private func branchFailure(
    actionID: ActionID,
    error: GitContractError
  ) -> ActionDispatchFailure {
    ActionDispatchFailure(
      message: error.message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID,
        domain: .git,
        severity: .error,
        recovery: .retryable,
        message: error.message,
        diagnosticCode: error.diagnosticCode
      )
    )
  }

  private func recordBranchActivity(
    actionID: ActionID,
    operationID: GitOperationID,
    context: GitFocusedRepoContext,
    succeeded: Bool,
    diagnosticCode: String?,
    displayName: String? = nil
  ) {
    let operation: String = switch actionID.rawValue {
    case "git.create_branch": "Create branch"
    case "git.rename_current_branch": "Rename branch"
    case "git.checkout_remote_branch": "Check out remote branch"
    case "git.switch_branch": "Switch branch"
    case "git.delete_branch": "Delete branch"
    case "git.fast_forward_branch": "Fast-forward branch"
    case "git.set_upstream": "Set upstream"
    case "git.unset_upstream": "Unset upstream"
    default: "Git branch operation"
    }
    recordActivity?(
      ActivityEventDraft(
        category: .git,
        eventType: "\(actionID.rawValue).\(succeeded ? "succeeded" : "failed")",
        severity: succeeded ? .info : .error,
        status: succeeded ? .succeeded : .failed,
        summary: "\(operation): \(succeeded ? "completed" : "failed").",
        actionID: actionID,
        diagnosticCode: diagnosticCode,
        recovery: succeeded ? nil : .retryable,
        attentionState: succeeded ? .none : .unread,
        context: ActivityEventContext(
          workspaceID: context.workspaceID,
          workspaceTabID: context.workspaceTabID,
          paneID: context.sourcePaneContentID,
          paneTitle: context.repositoryID.endpoint == .local ? context.sourcePaneTitle : nil,
          repoPath: context.repositoryID.endpoint == .local ? context.repoRoot : nil,
          scopeType: .panel,
          scopeID: PanelModeID.git.rawValue
        ),
        metadata: [
          "operation_id": .string(operationID.rawValue),
          "display_name": context.repositoryID.endpoint == .local
            ? displayName.map(ActivityMetadataValue.string) ?? .null : .null,
          "repository_identity": .string(
            DiffPaneRuntimeDiagnostic.repositoryIdentity(for: context.repoRoot)
          ),
        ]
      ))
  }

  private func recordBranchTrace(
    actionID: ActionID,
    operationID: GitOperationID,
    context: GitFocusedRepoContext,
    result: String,
    diagnosticCode: String?,
    refreshSlices: Set<GitRepositoryRefreshSlice>
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "action.id": .string(actionID.rawValue),
      "operation.id": .string(operationID.rawValue),
      "operation.family": .string(GitOperationFamily.branch.rawValue),
      "repository.identity": .string(
        DiffPaneRuntimeDiagnostic.repositoryIdentity(for: context.repoRoot)
      ),
      "context.generation": .number(Double(context.contextGeneration)),
      "result": .string(result),
      "refresh.slices": .string(
        refreshSlices.map(\.rawValue).sorted().joined(separator: ",")
      ),
    ]
    if let diagnosticCode {
      attributes["diagnostic.code"] = .string(diagnosticCode)
    }
    let span = traceRecorder?.startSpan(
      name: "git.branch.operation",
      category: .action,
      attributes: attributes
    )
    result == "succeeded" ? span?.finish(status: .succeeded) : span?.finish(status: .failed)
  }
}
