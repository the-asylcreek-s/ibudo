import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import SwiftUI

@MainActor
func nativeWorkspaceTabGitRemoteSyncTraceContext(
  runtime: IbudoRuntime
) -> ActionDispatchTraceContext {
  appActionTraceContext(runtime: runtime, recorder: AppLifecycleLogger.shared)
}

@MainActor
func workspaceTabWindowTitleContext(
  for window: NSWindow,
  windowActionContext: (NSWindow) -> ActionContextSnapshot?,
  currentActionContext: () -> ActionContextSnapshot
) -> ActionContextSnapshot {
  windowActionContext(window) ?? currentActionContext()
}

@MainActor
func workspaceTabWindowBonsplitSurface(
  for window: NSWindow?,
  windowTabID: (NSWindow) -> WorkspaceTabID?,
  bonsplitSurface: (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?,
  selectedBonsplitSurface: () -> BonsplitWorkspaceTabSurface?
) -> BonsplitWorkspaceTabSurface? {
  if let window, let tabID = windowTabID(window) {
    return bonsplitSurface(tabID)
  }
  return selectedBonsplitSurface()
}

@MainActor
func syncNativeWorkspaceTabWindowTitles(
  from model: WorkspaceTabStripModel,
  windowAppearanceController: WindowAppearanceController,
  nativeWindowCoordinator: WorkspaceTabNativeWindowCoordinator
) {
  nativeWindowCoordinator.syncTitles(
    from: model,
    windowAppearanceController: windowAppearanceController
  )
}

@MainActor
func nativeWorkspaceTabGitPanelState(
  tabID: WorkspaceTabID,
  runtime: IbudoRuntime
) -> GitFocusedRepoPanelState {
  guard let state = runtime.gitFocusedRepoRuntimeStore.model(for: tabID)?.state else {
    return .unavailable(GitFocusedRepoUnavailableState(reason: .noTerminalContext))
  }
  return GitFocusedRepoPanelState(state: state)
}

@MainActor
func displayedGitPanelState(runtime: IbudoRuntime?) -> GitFocusedRepoPanelState {
  if let runtime, !runtime.workspaceServices.isLocal {
    let offline = GitFocusedRepoPanelState.unavailable(
      GitFocusedRepoUnavailableState(reason: .workspaceServerUnavailable))
    guard let graph = runtime.remoteServers.displayedGraph, let git = graph.git else {
      return offline
    }
    let model = git.store.model(for: graph.workspaceStore.selectedTabStore.selectedTabID)
    // Offline, a tab whose repository was never found will not find one.
    if !graph.servicesAvailable, model?.state.resolvedContext == nil { return offline }
    return model.map { GitFocusedRepoPanelState(state: $0.state) }
      ?? .unavailable(GitFocusedRepoUnavailableState(reason: .noTerminalContext))
  }
  guard let runtime else {
    return .unavailable(GitFocusedRepoUnavailableState(reason: .noTerminalContext))
  }
  return nativeWorkspaceTabGitPanelState(
    tabID: runtime.workspaceTabStore.selectedTabID, runtime: runtime)
}

@MainActor
func nativeWorkspaceTabGitPanelTransientState(
  tabID: WorkspaceTabID,
  runtime: IbudoRuntime
) -> GitPanelTransientState {
  nativeWorkspaceTabGitPanelTransientState(
    tabID: tabID, store: runtime.gitFocusedRepoRuntimeStore,
    coordinator: runtime.gitRuntimeCoordinator)
}

@MainActor
func nativeWorkspaceTabGitPanelTransientState(
  tabID: WorkspaceTabID,
  store: GitFocusedRepoRuntimeStore,
  coordinator: GitRuntimeCoordinator,
  installationID: String? = nil, forwardedPullRequestActions: Set<ActionID>? = nil
) -> GitPanelTransientState {
  guard let model = store.model(for: tabID) else {
    return GitPanelTransientState()
  }
  let repositoryModel = model.repositoryModel
  let pullRequestsProjection =
    installationID == nil || forwardedPullRequestActions != nil
    ? nativeGitHubPullRequestsProjection(model, forwardedActions: forwardedPullRequestActions) : nil
  let workingTree = model.state.resolvedContext?.snapshot?.workingTree
  let stashCreateTargetAvailability = Dictionary(
    uniqueKeysWithValues: GitStashCreateTarget.allCases.map { target in
      (
        target,
        workingTree.map { GitStashCreateTargetPolicy.availability(of: target, in: $0) }
          ?? .unavailable(.unsupported)
      )
    }
  )
  return GitPanelTransientState(
    repositoryCandidates: model.repositoryCandidates,
    repositoryDiscoveryPath: model.discoveryContext?.path,
    repositoryStatuses: model.executionRuntime?.repositoryStatuses.summaries ?? [:],
    commitDraftProvider: GitCommitDraftProvider(owner: model) { [weak model] in
      model?.commitDraft ?? ""
    },
    pendingRowOperations: model.pendingRowOperations.mapValues {
      GitPanelPendingRowOperation(rawValue: $0.rawValue) ?? .stage
    },
    isBulkOperationPending: model.isBulkOperationPending,
    isCommitPending: model.isCommitPending,
    inlineFailure: model.lastInlineFailure.map {
      GitPanelInlineFailure(
        actionID: $0.actionID,
        message: $0.message,
        recovery: $0.recovery
      )
    },
    stashInlineNotification: model.stashInlineNotification.map {
      GitPanelInlineFailure(
        actionID: $0.actionID,
        message: $0.message,
        recovery: $0.recovery
      )
    },
    ownerRepositoryKey: installationID.flatMap { installationID in
      model.state.resolvedContext.map {
        GitRepositoryKey(installationID: installationID, repositoryID: $0.repositoryID)
      }
    },
    repositoryKey: model.state.resolvedContext?.repoRoot,
    stashPickerOwnerID: model.state.resolvedContext.map {
      "\(tabID.rawValue)|\($0.repoRoot)"
    },
    selectedTab: model.selectedPanelTab == .history ? .history : .diff,
    selectedPath: model.selectedPanelPath,
    expandedNodeIDs: model.expandedPanelNodeIDs,
    scrollAnchor: model.panelScrollAnchor,
    isRetargeting: model.isRetargeting,
    workingTreeRefreshPhase: gitPanelRefreshPhase(
      repositoryModel?.workingTreeRefresh,
      isActive: model.activeRefreshSlices.contains(.workingTree),
      hasSnapshot: model.state.resolvedContext?.snapshot != nil
    ),
    historyRefreshPhase: gitPanelRefreshPhase(
      repositoryModel?.historyRefresh,
      isActive: model.activeRefreshSlices.contains(.history),
      hasSnapshot: repositoryModel?.historyRefresh.hasSuccessfulValue == true
    ),
    stashRefreshPhase: gitPanelRefreshPhase(
      repositoryModel?.stashRefresh,
      isActive: model.activeRefreshSlices.contains(.stash),
      hasSnapshot: model.state.resolvedContext?.snapshot != nil
    ),
    branchRefreshPhase: gitPanelRefreshPhase(
      repositoryModel?.branchRefresh,
      isActive: model.activeRefreshSlices.contains(.branch),
      hasSnapshot: repositoryModel?.branchRefresh.hasSuccessfulValue == true
    ),
    latestCommitTargetID: model.nativeLatestCommitTarget?.id,
    historyTargetIDs: model.nativeHistoryTargets.map(\.id),
    stashTargetIDs: model.nativeStashTargets.map(\.id),
    stashCreateTargetAvailability: stashCreateTargetAvailability,
    isStashOperationPending: model.isStashMutationPending,
    isBranchMutationPending: model.isBranchMutationPending,
    branchInlineNotification: model.branchInlineNotification.map {
      GitPanelInlineFailure(
        actionID: $0.actionID,
        message: $0.message,
        recovery: $0.recovery
      )
    },
    pullRequestsProjection: pullRequestsProjection,
    remoteSyncAvailability: coordinator.remoteSyncAvailability(for: model),
    diffScope: store.sidebarDiffScope(for: tabID),
    diffScopeHistory: model.diffScopeHistory
  )
}

@MainActor
func nativeGitHubPullRequestsProjection(
  _ model: GitFocusedRepoRuntimeModel, forwardedActions: Set<ActionID>? = nil
) -> GitPanelPullRequestsProjection {
  let projection = model.gitHubProjection
  if case .ssh = model.executionBundle?.repositoryID.endpoint
    ?? model.state.resolvedContext?.repositoryID.endpoint,
    !projection.remoteAvailable
  {
    return GitPanelPullRequestsProjection(
      access: .remoteUnavailable, current: .accepted(nil), list: .notLoaded,
      createEligible: false)
  }
  let repository = projection.repository
  let access: GitPanelPullRequestAccess
  if case .unavailable(let unavailable) = model.state,
    unavailable.reason == .remoteGitUnavailable
  {
    access = .remoteUnavailable
  } else if let failure = projection.accessFailure ?? repository?.metadata.lastError {
    access = gitHubPullRequestAccess(failure)
  } else {
    access =
      repository == nil
      ? (projection.repositoryTargetID == nil ? .loading : .notLoaded) : .ready
  }
  let selectedList = repository?.selectedList ?? .initial
  let selectedFilter = selectedList.filter
  let current = GitPanelPullRequestSlice<GitHubPullRequestSummary?>.accepted(nil)
  let list =
    repository.flatMap { $0.lists[selectedList] }.map(gitHubListSlice)
    ?? (projection.repositoryTargetID == nil ? .loading(nil) : .notLoaded)
  let checks = Dictionary(
    uniqueKeysWithValues: (repository?.checks ?? [:]).compactMap {
      id, projection in projection.value.map { (id, $0) }
    })
  let staleCheckIDs = Set(
    (repository?.checks ?? [:]).compactMap { id, value in
      value.freshness == .stale || value.source != .runtime ? id : nil
    })
  let failedCheckIDs = Set(
    (repository?.checks ?? [:]).compactMap { id, value in
      value.lastError != nil || value.refreshState == .failedRetainingData ? id : nil
    })
  let awaitingCheckIDs = repository?.awaitingCheckIDs(now: Date()) ?? []
  let mutationsBlocked = projection.operationOwnership?.excludesMutations == true
  // The Create sheet refreshes stale metadata and current-PR state while it loads.
  let createEligible = repository != nil && !mutationsBlocked
  return GitPanelPullRequestsProjection(
    access: access, repositoryTargetID: projection.repositoryTargetID,
    currentTargetID: nil,
    rowTargetIDs: projection.pullRequestTargetIDs,
    defaultBaseRefName: repository?.metadata.value?.defaultBranch,
    selectedFilter: selectedFilter, showsCurrentBranch: selectedList.showsCurrentBranch,
    supportsCurrentBranchFilter: projection.supportsCurrentBranchFilter,
    current: current, list: list,
    checks: checks, staleCheckIDs: staleCheckIDs, failedCheckIDs: failedCheckIDs,
    awaitingCheckIDs: awaitingCheckIDs,
    createEligible: createEligible,
    requiresRemoteSelection: projection.requiresRemoteSelection,
    operationOwnership: projection.operationOwnership, checkoutProgress: projection.checkoutProgress,
    forwardedActions: forwardedActions, supportsOwnerRecovery: projection.supportsOwnerRecovery
  )
}

private func gitHubPullRequestAccess(_ failure: GitHubFailureClass)
  -> GitPanelPullRequestAccess
{
  switch failure {
  case .unsupportedNetworkConfiguration: .unsupportedNetworkConfiguration
  case .environmentUnavailable: .environmentUnavailable
  case .executableMissing: .executableMissing
  case .repositoryAmbiguous: .repositoryAmbiguous
  case .authenticationRequired: .authenticationRequired
  case .unreachable, .timeout: .unreachable
  case .repositoryUnresolved, .unsupportedRepository: .repositoryUnresolved
  default: .requestFailed
  }
}

private func gitHubCurrentSlice(
  _ projection: GitHubProjection<GitHubPullRequestSummary?>
) -> GitPanelPullRequestSlice<GitHubPullRequestSummary?> {
  switch projection.refreshState {
  case .accepted:
    projection.freshness == .stale
      ? .stale(projection.value ?? nil) : .accepted(projection.value ?? nil)
  case .failedRetainingData:
    if let value = projection.value, let summary = value {
      .failedRetaining(.some(summary))
    } else {
      .failed
    }
  case .pending: .loading(projection.value ?? nil)
  case .idle: .accepted(projection.value ?? nil)
  }
}

private func gitHubListSlice(
  _ projection: GitHubProjection<[GitHubPullRequestSummary]>
) -> GitPanelPullRequestSlice<[GitHubPullRequestSummary]> {
  switch projection.refreshState {
  case .accepted:
    projection.freshness == .stale
      ? .stale(projection.value ?? []) : .accepted(projection.value ?? [])
  case .failedRetainingData:
    if let value = projection.value { .failedRetaining(value) } else { .failed }
  case .pending: .loading(projection.value)
  case .idle: projection.value.map { .stale($0) } ?? .notLoaded
  }
}

func gitPanelRefreshPhase(
  _ state: GitRepositorySliceRefreshState?,
  isActive: Bool,
  hasSnapshot: Bool
) -> GitPanelRefreshPhase {
  if isActive {
    return hasSnapshot ? .revalidating : .loading
  }
  switch state?.state {
  case .loading: return .loading
  case .revalidating: return .revalidating
  case .failed: return .failed
  case .idle, nil: return .idle
  }
}

@MainActor
func nativeWorkspaceTabActionContext(
  tabID: WorkspaceTabID,
  focusedWindowID: String?,
  projection: WorkspaceTabActionContextProjection?,
  tabRuntimeContext: () -> ActionContextSnapshot? = { nil },
  fallbackContext: () -> ActionContextSnapshot
) -> ActionContextSnapshot {
  tabRuntimeContext()
    ?? projection?.actionContext(tabID: tabID, focusedWindowID: focusedWindowID)
    ?? fallbackContext()
}

@MainActor
func installNativeWorkspaceTabActionContextRouting(
  window: NSWindow,
  context: @escaping @MainActor () -> ActionContextSnapshot
) {
  AppShellRouteContextProvider.registerActionContext(for: window, context: context)
}

@MainActor
func nativeWorkspaceTabDispatchAction(
  _ actionRequest: ActionRequest,
  tabID: WorkspaceTabID,
  focusedWindowID: String?,
  projection: WorkspaceTabActionContextProjection?,
  tabRuntimeContext: () -> ActionContextSnapshot? = { nil },
  fallbackContext: () -> ActionContextSnapshot,
  dispatch: (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
) -> ActionDispatchResult {
  let context = nativeWorkspaceTabActionContext(
    tabID: tabID,
    focusedWindowID: focusedWindowID,
    projection: projection,
    tabRuntimeContext: tabRuntimeContext,
    fallbackContext: fallbackContext
  )
  let result = dispatch(actionRequest, context)

  if actionRequest.id.rawValue.hasPrefix("workspace_tab.")
    || actionRequest.id.rawValue.hasPrefix("workspace.")
  {
    projection?.refresh()
    projection?.refreshViewMenuAvailability()
  }

  return result
}
