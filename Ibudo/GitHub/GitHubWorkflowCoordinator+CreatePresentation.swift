import IbudoCommands
import IbudoCore
import IbudoServices

extension GitHubWorkflowCoordinator {
  static let createRepositoryChangedMessage =
    "The repository changed while loading. Close this dialog and try again."
  static let createLoadFailedMessage =
    "Repository details or branches could not be loaded. Close this dialog and try again."

  /// Opens the sheet from the binding alone. Whether a pull request can be created is decided
  /// while the sheet loads, in `prepareCreatePresentation`.
  func openCreatePullRequest(
    targetID: String, context: ActionContextSnapshot? = nil
  ) -> GitActionResult {
    guard !isTerminating else { return .unavailable(Self.terminationUnavailable()) }
    guard let target = targets[targetID], let binding = target.binding else {
      return .unavailable(GitHubActionHandlers.missingTarget())
    }
    return executorReference.executor.openCreate(
      WorkflowCreatePresentationInvocation(
        targetID: targetID, binding: binding, localFullRef: target.localFullRef,
        context: context,
        prepare: { [weak self] in
          await self?.prepareCreatePresentation(targetID: targetID, target: target)
            ?? .failed(Self.createRepositoryChangedMessage)
        }))
  }

  /// Refreshes what Sync would have refreshed, then applies the same authority rules as before.
  private func prepareCreatePresentation(
    targetID: String, target: Target
  ) async -> CreatePreparation {
    if !GitHubEnvironmentScope.contains(target.localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(
        target.localRepositoryID, backend: await self.backendProvider(target.localRepositoryID),
        leasePurpose: .read
      ) {
        await self.prepareCreatePresentation(targetID: targetID, target: target)
      }
    }
    guard let binding = target.binding else { return .failed(Self.createRepositoryChangedMessage) }
    // A forwarded owner's metadata read resolves the repository and may rebind the target
    // and store. The reads overlap only while the store already holds this binding, which
    // that rebind then leaves untouched; the first load of a binding stays in order.
    let bound = await repositoryStore.model(for: target.localRepositoryID)?.binding == binding
    if !usesForwardedOwner(target.localRepositoryID) || bound {
      // Repository metadata and the current branch's pull request are separate reads.
      async let metadata: Void = refreshCreateMetadata(
        targetID: targetID, target: target, binding: binding)
      async let current: Void = refreshCreateCurrent(
        targetID: targetID, target: target, binding: binding)
      _ = await (metadata, current)
    } else {
      await refreshCreateMetadata(targetID: targetID, target: target, binding: binding)
      await refreshCreateCurrent(targetID: targetID, target: target, binding: binding)
    }
    guard !Task.isCancelled, !isTerminating, isCurrentRepositoryTarget(targetID, target: target)
    else { return .failed(Self.createRepositoryChangedMessage) }
    await reproject(targetID: targetID)
    guard isCurrentRepositoryTarget(targetID, target: target), let live = targets[targetID] else {
      return .failed(Self.createRepositoryChangedMessage)
    }
    guard
      let authority = validatedAuthority(
        for: "github.open_create_pull_request_modal", target: live)
    else { return .failed(Self.createLoadFailedMessage) }
    return .ready(authority)
  }

  private func refreshCreateMetadata(
    targetID: String, target: Target, binding: GitHubRepositoryBinding
  ) async {
    let metadataModel = await repositoryStore.model(for: target.localRepositoryID)
    guard metadataModel.map({ !Self.accepted($0.metadata, runtimeRequired: true) }) ?? true else {
      return
    }
    if !usesForwardedOwner(target.localRepositoryID) {
      _ = try? await trackedRead {
        await self.repositoryStore.refreshMetadata(binding: binding)
      }
    } else {
      _ = try? await preparePullRequestListTarget(targetID: targetID, target: target)
    }
  }

  private func refreshCreateCurrent(
    targetID: String, target: Target, binding: GitHubRepositoryBinding
  ) async {
    guard target.publishedUpstream != nil, let live = targets[targetID] else { return }
    let currentModel = await repositoryStore.model(for: target.localRepositoryID)
    let currentIsFresh =
      live.currentQuery != nil
      && currentModel.map { Self.accepted($0.current, runtimeRequired: true) } == true
    if !currentIsFresh {
      _ = await refreshCurrentAuthority(
        targetID: targetID, target: live, binding: live.binding ?? binding)
    }
  }
}
