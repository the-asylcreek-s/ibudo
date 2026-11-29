import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import SwiftUI

struct NativeWorkspaceTabWindowRequest {
  let parentWindow: NSWindow
  let runtime: IbudoRuntime
  let workspaceTabActionContextProjection: WorkspaceTabActionContextProjection?
  let windowAppearanceController: WindowAppearanceController
  let nativeWindowCoordinator: WorkspaceTabNativeWindowCoordinator
  let workspaceTabID: WorkspaceTabID
}

@MainActor
func nativeWorkspaceTabGitRemoteSyncTraceContext(
  runtime: IbudoRuntime
) -> ActionDispatchTraceContext {
  appActionTraceContext(runtime: runtime, recorder: AppLifecycleLogger.shared)
}

@MainActor
func workspaceTabWindowTitle(from context: ActionContextSnapshot, fallback: String) -> String {
  guard let title = context.workspaceTab?.title.trimmingCharacters(in: .whitespacesAndNewlines),
    !title.isEmpty
  else {
    return fallback
  }
  return title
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
func nativeWorkspaceTabComposerProjection(
  tabID: WorkspaceTabID,
  store: WorkspaceTabStore?
) -> WorkspaceTabComposerProjection? {
  guard let store,
    let tab = store.tabs.first(where: { $0.id == tabID })
  else {
    return nil
  }
  return WorkspaceTabComposerProjection(
    workspaceTabID: tabID,
    composerDraft: tab.composerState.composerDraft,
    presentation: tab.composerState.presentation,
    targetAvailability: store.composerTargetAvailability(for: tabID)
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
    commitDraft: model.commitDraft,
    pendingRowOperations: model.pendingRowOperations.mapValues {
      GitPanelPendingRowOperation(rawValue: $0.rawValue) ?? .stage
    },
    isBulkOperationPending: model.isBulkOperationPending,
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
    selectedTab: model.selectedPanelTab == .history ? .history : .changes,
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
      hasSnapshot: model.state.resolvedContext?.snapshot != nil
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
    remoteSyncProjection: model.remoteSyncProjection,
    remoteSyncAvailability: coordinator.remoteSyncAvailability(for: model),
    remoteSyncHasTrackingAuthority:
      coordinator.remoteSyncHasTrackingAuthority(for: model)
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
  let mutationsBlocked = projection.operationOwnership?.excludesMutations == true
  let createEligible =
    repository.map {
      gitHubRuntimeAuthorityIsFresh($0.metadata)
        && gitHubRuntimeAuthorityIsFresh($0.current)
        && !mutationsBlocked
    } ?? false
  return GitPanelPullRequestsProjection(
    access: access, repositoryTargetID: projection.repositoryTargetID,
    currentTargetID: nil,
    rowTargetIDs: projection.pullRequestTargetIDs,
    defaultBaseRefName: repository?.metadata.value?.defaultBranch,
    selectedFilter: selectedFilter, showsCurrentBranch: selectedList.showsCurrentBranch,
    supportsCurrentBranchFilter: projection.supportsCurrentBranchFilter,
    current: current, list: list,
    checks: checks, staleCheckIDs: staleCheckIDs, failedCheckIDs: failedCheckIDs,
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
  default: .repositoryUnresolved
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

func gitHubRuntimeAuthorityIsFresh<Value>(
  _ projection: GitHubProjection<Value>
) -> Bool {
  projection.refreshState == .accepted && projection.lastError == nil
    && projection.freshness == .fresh && projection.source == .runtime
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

@MainActor
func createNativeWorkspaceTabWindow(_ request: NativeWorkspaceTabWindowRequest) -> NSWindow {
  let child = NSWindow(
    contentRect: request.parentWindow.frame,
    styleMask: request.parentWindow.styleMask,
    backing: .buffered,
    defer: false
  )
  request.nativeWindowCoordinator.register(child, tabID: request.workspaceTabID)
  let currentActionContext: @MainActor @Sendable () -> ActionContextSnapshot = { [weak child] in
    guard let child else {
      return request.runtime.currentActionContext(focusedWindowID: nil)
    }
    return nativeWorkspaceTabActionContext(
      tabID: request.workspaceTabID,
      focusedWindowID: String(child.windowNumber),
      projection: request.workspaceTabActionContextProjection,
      tabRuntimeContext: {
        request.runtime.actionContext(
          tabID: request.workspaceTabID,
          focusedWindowID: String(child.windowNumber)
        )
      },
      fallbackContext: {
        request.runtime.currentActionContext(focusedWindowID: String(child.windowNumber))
      }
    )
  }
  let windowID = String(child.windowNumber)
  request.runtime.nativeComposerTabs[windowID] = request.workspaceTabID
  request.runtime.observeOwnerComposerTabs()
  AppShellRouteContextProvider.registerActionContext(
    for: child,
    onClose: { [weak runtime = request.runtime] in
      runtime?.nativeComposerTabs[windowID] = nil
      runtime?.observeOwnerComposerTabs()
    },
    context: currentActionContext
  )
  let workspaceTabStripModel: @MainActor @Sendable () -> WorkspaceTabStripModel = {
    request.workspaceTabActionContextProjection?.model
      ?? request.runtime.selectedWorkspaceTabStore.workspaceTabStripModel()
  }
  let composerProjection: @MainActor @Sendable () -> WorkspaceTabComposerProjection? = {
    guard let projection = request.workspaceTabActionContextProjection?.composerProjection(for: request.workspaceTabID)
      ?? nativeWorkspaceTabComposerProjection(
        tabID: request.workspaceTabID,
        store: request.runtime.tabStore(containing: request.workspaceTabID)
      )
    else { return nil }
    return request.runtime.composerCommentObserver?.updatingCommentReadiness(projection) ?? projection
  }
  let updateComposerDraft: @MainActor @Sendable (String) -> Void = { bodyText in
    updateNativeWorkspaceTabComposerDraft(
      bodyText,
      tabID: request.workspaceTabID,
      store: request.runtime.tabStore(containing: request.workspaceTabID),
      refresh: { request.workspaceTabActionContextProjection?.refresh() }
    )
  }
  let removeAllComposerSourceComments: @MainActor @Sendable (WorkspaceTabID) -> Void = { tabID in
    guard tabID == request.workspaceTabID else { return }
    removeAllMainWorkspaceTabComposerSourceComments(
      tabID, runtime: request.runtime,
      refresh: { request.workspaceTabActionContextProjection?.refresh() })
  }
  let dispatchWorkspaceTabAction: @MainActor @Sendable (ActionRequest) -> ActionDispatchResult = {
    [weak child] actionRequest in
    guard let child else {
      return .unavailable(
        ActionUnavailable(
          reason: "Detached workspace window is no longer available.",
          diagnosticCode: "detached_window_unavailable"
        )
      )
    }
    let focusedWindowID = String(child.windowNumber)
    let actionContext =
      nativeWorkspaceTabActionContext(
        tabID: request.workspaceTabID,
        focusedWindowID: focusedWindowID,
        projection: request.workspaceTabActionContextProjection,
        tabRuntimeContext: {
          request.runtime.actionContext(
            tabID: request.workspaceTabID,
            focusedWindowID: focusedWindowID
          )
        },
        fallbackContext: currentActionContext
      )
    if let result = dispatchGitPanelActionIfAsync(
      actionRequest,
      context: actionContext,
      runtime: request.runtime,
      tracing: ActionDispatchTraceContext(
        runtimeTraceRecorder: request.runtime.runtimeTraceRecorder
      ),
      refresh: { request.workspaceTabActionContextProjection?.refresh() }
    ) {
      return result
    }
    let result = request.runtime.commandRoutingRuntime
      .dispatchSuppressingActionMediatedObservations(actionRequest) {
        nativeWorkspaceTabDispatchAction(
          actionRequest,
          tabID: request.workspaceTabID,
          focusedWindowID: focusedWindowID,
          projection: request.workspaceTabActionContextProjection,
          tabRuntimeContext: {
            request.runtime.actionContext(
              tabID: request.workspaceTabID,
              focusedWindowID: focusedWindowID
            )
          },
          fallbackContext: currentActionContext
        ) { actionRequest, context in
          request.runtime.actionDispatcher.dispatch(actionRequest, context: context)
        }
      }
    request.runtime.postDispatchObserver?(actionRequest, result)
    return result
  }
  let dispatchGitBranchAction: GitBranchPickerDispatch = {
    actionRequest, actionContext, focusOrigin, completion in
    registerGitBranchPanelFocusOrigin(
      focusOrigin,
      context: actionContext,
      request: actionRequest
    )
    dispatchCapturedGitPanelAction(
      actionRequest,
      context: actionContext,
      runtime: request.runtime,
      tracing: ActionDispatchTraceContext(
        runtimeTraceRecorder: request.runtime.runtimeTraceRecorder
      ),
      refresh: { request.workspaceTabActionContextProjection?.refresh() },
      completion: completion
    )
  }
  let dispatchGitRemoteSyncAction: GitPanelRemoteSyncDispatch = {
    actionRequest, actionContext, completion in
    dispatchCapturedGitPanelAction(
      actionRequest,
      context: actionContext,
      runtime: request.runtime,
      tracing: nativeWorkspaceTabGitRemoteSyncTraceContext(runtime: request.runtime),
      refresh: { request.workspaceTabActionContextProjection?.refresh() },
      completion: completion
    )
  }
  let dispatchComposerAction: @MainActor @Sendable (ActionRequest) -> ActionDispatchResult = {
    actionRequest in
    let result = request.runtime.commandRoutingRuntime
      .dispatchSuppressingActionMediatedObservations(actionRequest) {
        RuntimeLaunchBootstrap.dispatchWithTrace(
          actionRequest,
          context: currentActionContext(),
          runtime: request.runtime.commandRoutingRuntime,
          source: "composer_drawer",
          tracing: ActionDispatchTraceContext(
            runtimeTraceRecorder: request.runtime.runtimeTraceRecorder
          )
        )
      }
    request.runtime.postDispatchObserver?(actionRequest, result)
    request.workspaceTabActionContextProjection?.refresh()
    return result
  }
  let recordComposerFocusTrace:
    @MainActor @Sendable ([String: RuntimeTraceAttributeValue], RuntimeTraceStatus) -> Void = {
      attributes, status in
      let span = request.runtime.runtimeTraceRecorder.startSpan(
        name: "focus.transition.composer_responder",
        category: .diagnostics,
        attributes: attributes
      )
      span.finish(status: status)
    }
  child.title = workspaceTabWindowTitle(
    from: currentActionContext(),
    fallback: request.parentWindow.title
  )
  child.contentView = NSHostingView(
    rootView: MainWindowView(
      commandPaletteController: request.runtime.commandPaletteController,
      currentActionContext: currentActionContext,
      sidebarActionContext: currentActionContext,
      leaderKeyIsPending: request.runtime.commandRoutingRuntime.leaderRoutingState.isPending(in:),
      composerProjection: composerProjection,
      updateComposerDraft: updateComposerDraft,
      removeComposerSourceComment: { tabID, commentID in
        guard tabID == request.workspaceTabID else { return }
        removeWorkspaceTabComposerSourceComment(
          tabID: tabID, commentID: commentID, runtime: request.runtime,
          refresh: { request.workspaceTabActionContextProjection?.refresh() })
      },
      openComposerSourceComment: { tabID, commentID in
        guard tabID == request.workspaceTabID else { return }
        openWorkspaceTabComposerSourceComment(
          tabID: tabID, commentID: commentID, runtime: request.runtime,
          projection: request.workspaceTabActionContextProjection)
      },
      removeAllComposerSourceComments: removeAllComposerSourceComments,
      dispatchComposerAction: dispatchComposerAction,
      recordComposerFocusTrace: recordComposerFocusTrace,
      currentBonsplitSurface: { _ in
        request.workspaceTabActionContextProjection?.bonsplitSurface(for: request.workspaceTabID)
      },
      workspaceTabStripModel: workspaceTabStripModel,
      fileTreePanelPresentation: {
        request.runtime.fileTreePanelPresentation(tabID: request.workspaceTabID)
      },
      gitPanelState: {
        nativeWorkspaceTabGitPanelState(
          tabID: request.workspaceTabID,
          runtime: request.runtime
        )
      },
      gitSidebarDiffProvider: request.runtime.gitFocusedRepoRuntimeStore.sidebarDiffProvider,
      gitPanelTransientState: {
        nativeWorkspaceTabGitPanelTransientState(
          tabID: request.workspaceTabID,
          runtime: request.runtime
        )
      },
      updateGitCommitDraft: { draft in
        _ = request.runtime.gitFocusedRepoRuntimeStore.updateCommitDraft(
          draft,
          context: currentActionContext()
        )
        request.workspaceTabActionContextProjection?.refresh()
      },
      updateGitPanelInteraction: { interaction in
        let context = currentActionContext()
        switch interaction {
        case .selectRepository(let repositoryID, let capturedContext):
          Task { await request.runtime.selectGitRepository(repositoryID, context: capturedContext) }
        case .selectTab(let tab):
          request.runtime.selectGitPanelTab(tab, context: context)
        case .selectPath(let path):
          _ = request.runtime.gitFocusedRepoRuntimeStore.selectPanelPath(path, context: context)
        case .setExpandedNodeIDs(let nodeIDs):
          _ = request.runtime.gitFocusedRepoRuntimeStore.setExpandedPanelNodeIDs(
            nodeIDs,
            context: context
          )
        case .toggleExpandedNodeID(let nodeID, let defaultNodeIDs):
          _ = request.runtime.gitFocusedRepoRuntimeStore.toggleExpandedPanelNodeID(
            nodeID,
            defaultNodeIDs: defaultNodeIDs,
            context: context
          )
        case .setScrollAnchor(let anchor):
          _ = request.runtime.gitFocusedRepoRuntimeStore.setPanelScrollAnchor(
            anchor,
            context: context
          )
        case .selectPullRequestFilter(let filter):
          guard
            let targetID = request.runtime.gitFocusedRepoRuntimeStore
              .currentActionGitHubProjection(context: context)?.repositoryTargetID
          else { break }
          _ = dispatchWorkspaceTabAction(
            ActionRequest(
              id: "github.select_pull_request_list",
              payload: [
                "target_id": .string(targetID),
                "filter": .string(filter.rawValue),
                "current_branch": .string(
                  String(
                    request.runtime.gitFocusedRepoRuntimeStore
                      .currentActionGitHubProjection(context: context)?
                      .repository?.selectedList.showsCurrentBranch ?? false)),
              ]))
        }
        request.workspaceTabActionContextProjection?.refresh()
      },
      selectFileTreeEntry: { entryID in
        request.runtime.selectFileTreeEntry(entryID, tabID: request.workspaceTabID)
      },
      updateFileTreeSearchQuery: { identity, query in
        request.runtime.updateFileTreePanelSearchQuery(query, expectedIdentity: identity)
      },
      dispatchWorkspaceTabAction: dispatchWorkspaceTabAction,
      dispatchGitBranchAction: dispatchGitBranchAction,
      dispatchGitRemoteSyncAction: dispatchGitRemoteSyncAction,
      focusTransitionCoordinator: request.runtime.focusTransitionCoordinator,
      makeDiagnosticsController: { request.runtime.makeActivityDiagnosticsPanelController() },
      onWindowResolved: { window in
        request.nativeWindowCoordinator.register(window, tabID: request.workspaceTabID)
        request.windowAppearanceController.apply(
          to: window,
          workspaceTabStripModel: workspaceTabStripModel,
          dispatchWorkspaceTabAction: dispatchWorkspaceTabAction
        )
        (NSApp.delegate as? AppDelegate)?.observeMainWindow(window)
      }
    )
    .claimToolOpens(
      runtime: request.runtime,
      display: ToolOpenRuntime.Display(graphID: request.runtime.localGraphID, tabID: request.workspaceTabID),
      window: { [weak child] in child },
      isCurrent: { [weak runtime = request.runtime] in
        runtime?.tabStore(containing: request.workspaceTabID) != nil
      })
    .environment(\.gitAuthorAvatarProvider, request.runtime.gitAuthorAvatarProvider)
  )

  request.windowAppearanceController.apply(
    to: child,
    workspaceTabStripModel: workspaceTabStripModel,
    dispatchWorkspaceTabAction: dispatchWorkspaceTabAction
  )
  request.parentWindow.addTabbedWindow(child, ordered: .above)
  if let model = request.workspaceTabActionContextProjection?.model {
    request.nativeWindowCoordinator.syncTitles(
      from: model,
      windowAppearanceController: request.windowAppearanceController
    )
  }
  child.makeKeyAndOrderFront(nil)
  return child
}
