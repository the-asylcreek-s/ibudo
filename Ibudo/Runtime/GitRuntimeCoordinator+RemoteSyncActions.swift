import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices

extension GitRuntimeCoordinator {
  func remoteSyncAvailability(
    for model: GitFocusedRepoRuntimeModel
  ) -> GitRemoteSyncActionAvailability? {
    guard let resolved = model.state.resolvedContext,
      let snapshot = resolved.snapshot
    else { return nil }
    return GitRemoteSyncPolicy.availability(
      for: cachedRemoteSyncInput(
        model: model, resolved: resolved, snapshot: snapshot))
  }

  func resolveRemoteSyncAction(
    _ request: ActionRequest,
    context: ActionContextSnapshot
  ) -> GitRemoteSyncActionResolution {
    guard let model = remoteSyncModel(matching: context),
      let resolved = model.state.resolvedContext,
      let snapshot = resolved.snapshot
    else {
      return .rejected(GitRemoteSyncActionHandlers.staleContext())
    }
    let policy = GitRemoteSyncPolicy.availability(
      for: cachedRemoteSyncInput(model: model, resolved: resolved, snapshot: snapshot))
    if request.id == "git.fetch_all" {
      // Needs no remote of its own; it runs whenever Fetch could run.
      if case .unavailable(let reason) = policy.fetch {
        return .rejected(GitRemoteSyncActionHandlers.unavailable(reason))
      }
      return .accepted(.fetchAll)
    }
    let plainID = Self.plainRemoteSyncActionID(request.id)
    let resolution = resolveRemoteSyncAction(
      request, plainID: plainID,
      availability: availability(for: plainID, in: policy),
      configuredRemotes: snapshot.configuredRemoteNames,
      hasUnresolvedBlock: hasUnresolvedBlock(model, repositoryID: resolved.repositoryID))
    guard case .accepted(let action) = resolution else { return resolution }
    return .accepted(Self.variant(of: action, for: request.id))
  }

  /// The ⌘K variants of Fetch, Pull and Publish for the focused repository.
  func remoteSyncVariants(
    for context: ActionContextSnapshot
  ) -> GitRemoteSyncVariantAvailability {
    guard let model = remoteSyncModel(matching: context),
      let resolved = model.state.resolvedContext,
      let snapshot = resolved.snapshot
    else { return .none }
    return GitRemoteSyncPolicy.variants(
      for: cachedRemoteSyncInput(model: model, resolved: resolved, snapshot: snapshot))
  }

  private static func plainRemoteSyncActionID(_ id: ActionID) -> ActionID {
    switch id.rawValue {
    case "git.fetch_prune": "git.fetch"
    case "git.pull_merge", "git.pull_rebase": "git.pull"
    default: id
    }
  }

  private static func variant(
    of action: GitRemoteSyncAction, for id: ActionID
  ) -> GitRemoteSyncAction {
    switch (id.rawValue, action) {
    case ("git.fetch_prune", .fetch(let remote)): .fetchPrune(remote)
    case ("git.pull_merge", .pull): .pullMerge
    case ("git.pull_rebase", .pull): .pullRebase
    default: action
    }
  }

  func dispatchRemoteSyncAction(
    _ action: GitRemoteSyncAction,
    context: ActionContextSnapshot
  ) async -> GitActionResult {
    guard let model = remoteSyncModel(matching: context),
      let captured = model.state.resolvedContext,
      let acquireRemoteSyncAuthority,
      let remoteSyncWorkflowCoordinator
    else {
      return .unavailable(GitRemoteSyncActionHandlers.unavailableRuntime())
    }
    let bundle = model.executionBundle?.receipt != nil ? model.executionBundle : nil
    let authorityAcquirer = bundle?.remoteSyncAuthority ?? acquireRemoteSyncAuthority
    let authority: GitRemoteSyncAuthority
    do {
      authority = try await authorityAcquirer.acquire(
        repoRoot: captured.repoRoot,
        contextGeneration: captured.contextGeneration,
        requestID: GitRequestID(UUID().uuidString))
    } catch {
      return .unavailable(GitRemoteSyncActionHandlers.staleContext())
    }
    guard let liveModel = remoteSyncModel(matching: context),
      let live = liveModel.state.resolvedContext,
      live.contextGeneration == captured.contextGeneration,
      live.repositoryID == authority.repositoryID,
      live.repoRoot == authority.repositoryID.root
    else {
      return .unavailable(GitRemoteSyncActionHandlers.staleContext())
    }
    if let unavailable = freshActionUnavailable(
      action, authority: authority, model: liveModel)
    {
      return .unavailable(unavailable)
    }
    let admission = remoteSyncWorkflowCoordinator.start(
      GitRemoteSyncWorkflowRequest(
        workspaceID: live.workspaceID,
        workspaceTabID: live.workspaceTabID,
        sourcePaneContentID: live.sourcePaneContentID,
        authority: authority,
        action: action, bundle: bundle, executionRuntime: gitFocusedRepoRuntimeStore.executionRuntime))
    guard admission.accepted else {
      return .unavailable(unavailableAdmission(admission.outcome))
    }
    return .succeeded
  }

  private func remoteSyncModel(
    matching context: ActionContextSnapshot
  ) -> GitFocusedRepoRuntimeModel? {
    guard let tabID = context.workspaceTab?.id,
      let model = gitFocusedRepoRuntimeStore.model(for: tabID),
      gitFocusedRepoRuntimeStore.actionContext(context, matches: model)
    else { return nil }
    return model
  }

  private func cachedRemoteSyncInput(
    model: GitFocusedRepoRuntimeModel,
    resolved: GitFocusedRepoContext,
    snapshot: GitRepositorySnapshot
  ) -> GitRemoteSyncPolicyInput {
    let current = snapshot.branches.first { $0.kind == .local && $0.isCurrent }
    let upstream = current.flatMap { cachedUpstream(for: $0, snapshot: snapshot) }
    let localRef =
      current.flatMap { try? GitFullRef($0.fullRefName) }
      ?? snapshot.branch.currentName.flatMap { try? GitFullRef("refs/heads/\($0)") }
    let authority = GitRemoteSyncCachedAuthority(
      repositoryID: resolved.repositoryID,
      contextGeneration: resolved.contextGeneration,
      localFullRef: localRef,
      localObjectID: current?.objectID,
      configuredRemoteNames: snapshot.configuredRemoteNames,
      upstream: upstream,
      aheadCount: snapshot.branch.aheadCount,
      behindCount: snapshot.branch.behindCount)
    let hasPendingRemoteOperation = model.remoteSyncProjection?.projection.pending != nil
    let isStale =
      snapshot.availability.state != .available
      || snapshot.repositoryID != resolved.repositoryID
      || (current?.upstreamFullRefName != nil && upstream == nil)
    return .localRepository(
      authority,
      isBusy: hasPendingRemoteOperation,
      isAuthorityStale: isStale,
      unresolvedBlock: model.remoteSyncProjection?.projection.unresolvedBlock)
  }

  private func cachedUpstream(
    for local: GitBranchEntry,
    snapshot: GitRepositorySnapshot
  ) -> GitRemoteSyncUpstream? {
    guard let trackingRef = snapshot.branch.upstreamTrackingFullRef,
      local.upstreamFullRefName == trackingRef.rawValue,
      let remoteName = snapshot.branch.upstreamRemoteName,
      let remoteFullRef = snapshot.branch.upstreamRemoteFullRef
    else { return nil }
    return GitRemoteSyncUpstream(
      remoteName: remoteName, remoteFullRef: remoteFullRef,
      remoteTrackingFullRef: trackingRef,
      remoteTrackingObjectID: snapshot.branch.upstreamTrackingObjectID)
  }

  private func availability(
    for actionID: ActionID,
    in policy: GitRemoteSyncActionAvailability
  ) -> GitRemoteSyncAvailability {
    switch actionID.rawValue {
    case "git.fetch": policy.fetch
    case "git.pull": policy.pull
    case "git.push": policy.push
    case "git.publish": policy.publish
    default: .unavailable(.staleAuthority)
    }
  }

  private func resolveRemoteSyncAction(
    _ request: ActionRequest,
    plainID: ActionID,
    availability: GitRemoteSyncAvailability,
    configuredRemotes: [GitRemoteName],
    hasUnresolvedBlock: Bool
  ) -> GitRemoteSyncActionResolution {
    let selectedRemote: GitRemoteName?
    if case .string(let rawValue) = request.payload["remote"] {
      selectedRemote = try? GitRemoteName(rawValue)
    } else {
      selectedRemote = nil
    }
    switch availability {
    case .available(let action):
      guard let selectedRemote else { return .accepted(action) }
      if action.remoteName == selectedRemote { return .accepted(action) }
      // Policy picked a remote (upstream or the only one). Fetch may still name any configured
      // remote unless an unresolved outcome pins the fetch to another one.
      guard plainID == "git.fetch", configuredRemotes.contains(selectedRemote),
        !hasUnresolvedBlock
      else { return .rejected(GitRemoteSyncActionHandlers.remoteNotConfigured()) }
      return .accepted(.fetch(selectedRemote))
    case .requiresRemoteSelection(let picker, let remotes):
      guard let selectedRemote,
        configuredRemotes.contains(selectedRemote),
        remotes.contains(selectedRemote)
      else {
        return .rejected(GitRemoteSyncActionHandlers.remoteSelectionRequired())
      }
      switch picker {
      case .fetch: return .accepted(.fetch(selectedRemote))
      case .publish: return .accepted(.publish(selectedRemote))
      }
    case .unavailable(let reason):
      return .rejected(GitRemoteSyncActionHandlers.unavailable(reason))
    }
  }

  private func freshActionUnavailable(
    _ action: GitRemoteSyncAction,
    authority: GitRemoteSyncAuthority,
    model: GitFocusedRepoRuntimeModel
  ) -> ActionUnavailable? {
    let cached = GitRemoteSyncCachedAuthority(
      repositoryID: authority.repositoryID,
      contextGeneration: authority.contextGeneration,
      localFullRef: authority.localFullRef,
      localObjectID: authority.localObjectID,
      configuredRemoteNames: authority.configuredRemoteNames,
      upstream: authority.upstream,
      aheadCount: 0,
      behindCount: 0)
    let input = GitRemoteSyncPolicyInput.localRepository(
      cached,
      isBusy: model.remoteSyncProjection?.projection.pending != nil,
      isAuthorityStale: false,
      unresolvedBlock: model.remoteSyncProjection?.projection.unresolvedBlock)
    let policy = GitRemoteSyncPolicy.availability(for: input)
    // The variants share their plain action's availability.
    let plain: GitRemoteSyncAction
    switch action {
    case .fetchPrune(let remote): plain = .fetch(remote)
    case .pullMerge, .pullRebase: plain = .pull
    default: plain = action
    }
    let available: GitRemoteSyncAvailability
    switch plain {
    case .fetch: available = policy.fetch
    case .fetchAll:
      if case .unavailable(let reason) = policy.fetch {
        return GitRemoteSyncActionHandlers.unavailable(reason)
      }
      return nil
    case .pull: available = policy.pull
    case .push: available = policy.push
    case .publish: available = policy.publish
    case .deleteRemoteBranch(let remote, _, _):
      return GitRemoteSyncPolicy.deleteRemoteBranchUnavailableReason(remote: remote, for: input)
        .map(GitRemoteSyncActionHandlers.unavailable)
    case .fetchPrune, .pullMerge, .pullRebase:
      return GitRemoteSyncActionHandlers.staleContext()
    }
    switch available {
    case .available(let exact):
      if exact == plain { return nil }
      if case .fetch(let remote) = plain, authority.configuredRemoteNames.contains(remote),
        !hasUnresolvedBlock(model, repositoryID: authority.repositoryID)
      {
        return nil
      }
      return GitRemoteSyncActionHandlers.staleContext()
    case .requiresRemoteSelection(_, let remotes):
      guard let remote = action.remoteName,
        remotes.contains(remote),
        authority.configuredRemoteNames.contains(remote)
      else { return GitRemoteSyncActionHandlers.staleContext() }
      return nil
    case .unavailable(let reason):
      return GitRemoteSyncActionHandlers.unavailable(reason)
    }
  }

  private func hasUnresolvedBlock(
    _ model: GitFocusedRepoRuntimeModel, repositoryID: GitRepositoryID
  ) -> Bool {
    model.remoteSyncProjection?.projection.unresolvedBlock?.repositoryID == repositoryID
  }

  private func unavailableAdmission(_ outcome: GitRemoteSyncOutcome?) -> ActionUnavailable {
    switch outcome {
    case .stale:
      return GitRemoteSyncActionHandlers.staleContext()
    case .unresolved:
      return GitRemoteSyncActionHandlers.unavailable(.unresolvedOutcome)
    case .cancelled:
      return GitRemoteSyncActionHandlers.unavailableRuntime()
    case .none, .succeeded, .notApplied, .authenticationRequired, .needsUserAction, .timedOut:
      return GitRemoteSyncActionHandlers.unavailable(.busy)
    }
  }
}
