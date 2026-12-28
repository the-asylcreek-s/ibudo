import IbudoCommands
import IbudoCore
import IbudoServices

enum GitHubOwnerPollingTiming {
  @MainActor static var intervalForTesting: Duration?
}

extension GitHubWorkflowCoordinator {
  func isOwnerFormRetry(_ request: ActionRequest, targetID: String) -> Bool {
    guard request.id == "github.create_pull_request" || request.id == "github.merge_pull_request",
      case .string(let formID) = request.payload["form_id"]
    else { return false }
    return executorReference.executor.ownerRetryAuthority(formID: formID, targetID: targetID) != nil
  }

  func ownerOwnership(
    checkout: GitRepositoryID, repository: GitHubRepositoryID
  ) -> GitHubOperationOwnership? {
    guard let operation = ownerUnfinished[checkout]?.first else { return nil }
    return try? GitHubOperationOwnership(
      repositoryID: repository, operationID: operation.operationID,
      kind: operation.kind, state: .unresolved)
  }

  func restoreOwnerOperations(targetID: String) async {
    guard !isTerminating, let target = targets[targetID], let ownerMutation,
      target.localRepositoryID.endpoint == .local,
      let operations = try? await ownerMutation.listUnfinished(checkout: target.localRepositoryID),
      !Task.isCancelled, isCurrentRepositoryTarget(targetID, target: target)
    else { return }
    _ = await acceptOwnerOperations(
      operations, checkout: target.localRepositoryID, binding: target.binding)
    if !operations.isEmpty, targets[targetID]?.binding == nil {
      _ = try? await preparePullRequestListTarget(targetID: targetID, target: target)
    }
    watchOwnerOperations(checkout: target.localRepositoryID)
  }

  func refreshOwnerOperations(checkout: GitRepositoryID) async {
    guard !isTerminating, let ownerMutation, checkout.endpoint == .local else { return }
    let binding = await repositoryStore.model(for: checkout)?.binding
    guard let operations = try? await ownerMutation.listUnfinished(checkout: checkout),
      !Task.isCancelled, !isTerminating
    else { return }
    let terminal = await acceptOwnerOperations(operations, checkout: checkout, binding: binding)
    watchOwnerOperations(checkout: checkout)
    for id in localTargets.values where targets[id]?.localRepositoryID == checkout {
      await reproject(targetID: id)
      if terminal { _ = await refresh(targetID: id, recoverUnfinished: false) }
    }
  }

  /// Only repositories on the owner's own machine are resolved by the owner. SSH repositories of a
  /// forwarded workspace resolve through this viewer's SSH sources, like a local workspace does.
  func usesForwardedOwner(_ id: GitRepositoryID) -> Bool {
    forwardedMethods != nil && id.endpoint == .local
  }

  var supportsOwnerRecovery: Bool {
    forwardedMethods.map { ServerGitHubService.recoveryMethods.isSubset(of: $0) } ?? true
  }

  func recoverOwnerOperations(checkout: GitRepositoryID) async -> Bool {
    guard let ownerMutation, checkout.endpoint == .local, supportsOwnerRecovery else { return true }
    let binding = await repositoryStore.model(for: checkout)?.binding
    do {
      let operations = try await ownerMutation.listUnfinished(checkout: checkout)
      guard !isTerminating, !Task.isCancelled else { return false }
      _ = await acceptOwnerOperations(operations, checkout: checkout, binding: binding)
      watchOwnerOperations(checkout: checkout)
      for operation in operations {
        guard !isTerminating, !Task.isCancelled else { return false }
        let receipt = try await ownerMutation.recover(operation.operationID, checkout: checkout)
        if let binding, let result = receipt.result {
          let pullRequestID =
            result.outcome == .notApplied
            ? nil
            : result.pullRequestNumber.flatMap {
              try? GitHubPullRequestID(repositoryID: binding.repositoryID, number: $0)
            }
          await invalidateOwnerMutationProjections(
            binding: binding, pullRequestID: pullRequestID, operationID: receipt.operationID)
        }
      }
      await refreshOwnerOperations(checkout: checkout)
      return ownerUnfinished[checkout]?.isEmpty == true
    } catch ServerGitHubService.Failure.upgradeRequired {
      ownerUnfinished[checkout] = nil
      return true
    } catch {
      return ownerUnfinished[checkout]?.isEmpty != false
    }
  }

  func ownerDidRestart() async {
    let visible = localTargets.values.filter { targets[$0]?.localRepositoryID.endpoint == .local }
    for task in ownerOperationWatches.values { task.cancel() }
    for task in Array(ownerOperationWatches.values) { await task.value }
    ownerUnfinished.removeAll()
    for id in visible {
      await restoreOwnerOperations(targetID: id)
      guard targets[id]?.binding != nil else { continue }
      _ = await refresh(targetID: id, recoverUnfinished: false)
    }
  }

  private func watchOwnerOperations(checkout: GitRepositoryID) {
    guard let ownerMutation, ownerOperationWatches[checkout] == nil,
      ownerUnfinished[checkout]?.contains(where: \.running) == true, !isTerminating
    else { return }
    ownerOperationWatches[checkout] = Task { [weak self] in
      await self?.observeOwnerOperations(checkout: checkout, owner: ownerMutation)
      self?.ownerOperationWatches[checkout] = nil
    }
  }

  private func acceptOwnerOperations(
    _ operations: [ServerGitHubMutationStatus], checkout: GitRepositoryID,
    binding: GitHubRepositoryBinding?
  ) async -> Bool {
    let terminal = ownerUnfinished[checkout]?.contains { previous in
      !operations.contains { $0.operationID == previous.operationID }
    } ?? false
    if terminal, let binding {
      await invalidateOwnerMutationProjections(binding: binding, pullRequestID: nil)
    }
    ownerUnfinished[checkout] = operations
    return terminal
  }

  private func observeOwnerOperations(
    checkout: GitRepositoryID, owner: GitHubOwnerMutationWorkflow
  ) async {
    while !Task.isCancelled, ownerUnfinished[checkout]?.contains(where: \.running) == true,
      localTargets.values.contains(where: { targets[$0]?.localRepositoryID == checkout })
    {
      do {
        try await Task.sleep(for: GitHubOwnerPollingTiming.intervalForTesting ?? .seconds(1))
        let binding = await repositoryStore.model(for: checkout)?.binding
        let operations = try await owner.listUnfinished(checkout: checkout)
        guard !Task.isCancelled, !isTerminating else { return }
        let terminal = await acceptOwnerOperations(operations, checkout: checkout, binding: binding)
        let visible = localTargets.values.filter { targets[$0]?.localRepositoryID == checkout }
        for id in visible {
          await reproject(targetID: id)
          if terminal { _ = await refresh(targetID: id, recoverUnfinished: false) }
        }
      } catch {
        return
      }
    }
  }
}

extension GitHubProductionWorkflowCoordinator {
  static func ownerUpgradeRequired() -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    let upgrade = RemoteServerExplanation(
      code: ServerWireVersionMismatch.remoteLower.rawValue, remoteName: "this Mac")
    return .init(
      dispatchResult: .unavailable(
        ActionUnavailable(
          reason: "\(upgrade.message) \(upgrade.fix)", diagnosticCode: "version_mismatch")),
      outcome: .notApplied, diagnosticCode: "version_mismatch")
  }

  static func mutationExcluded() -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    let code = "github_mutation_excluded"
    return .init(
      dispatchResult: .unavailable(
        ActionUnavailable(
          reason: "GitHub mutations are blocked by an unfinished operation.", diagnosticCode: code)),
      outcome: .notApplied, diagnosticCode: code)
  }
}
