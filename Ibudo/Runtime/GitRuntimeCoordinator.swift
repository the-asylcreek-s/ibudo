import Bonsplit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage

@MainActor
final class GitRuntimeCoordinator {
  typealias StashObjectIDResolver =
    @Sendable (String, String, GitRequestID) async throws -> GitObjectID

  private var latestFocusedContext: ActionContextSnapshot?
  private var repositoryRecheck: (tabID: WorkspaceTabID, task: Task<Void, Never>)?
  private var paletteRefreshInFlight = false
  private let workspaceStore: WorkspaceStore
  let gitFocusedRepoRuntimeStore: GitFocusedRepoRuntimeStore
  private let refreshCoordinator: GitRefreshCoordinator
  private let bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry
  private let runtimeTraceRecorder: RuntimeTraceRecorder
  private let activityEventStore: (any ActivityEventSink)?
  private let resolveStashObjectID: StashObjectIDResolver
  let remoteSyncWorkflowCoordinator: GitRemoteSyncWorkflowCoordinator?
  let acquireRemoteSyncAuthority: GitRemoteSyncAuthorityAcquiring?

  private struct CapturedDiffActivationReceipt: Equatable {
    let workspaceID: WorkspaceID
    let workspaceTabID: WorkspaceTabID
    let sourcePaneContentID: PaneContentID
    let terminalProviderGeneration: UInt64?
    let repositoryID: GitRepositoryID
    let repoRoot: String
    let requestID: GitRequestID
    let contextGeneration: Int

    init(context: GitFocusedRepoContext) {
      workspaceID = context.workspaceID
      workspaceTabID = context.workspaceTabID
      sourcePaneContentID = context.sourcePaneContentID
      terminalProviderGeneration = context.terminalProviderGeneration
      repositoryID = context.repositoryID
      repoRoot = context.repoRoot
      requestID = context.requestID
      contextGeneration = context.contextGeneration
    }
  }

  init(
    workspaceStore: WorkspaceStore,
    gitFocusedRepoRuntimeStore: GitFocusedRepoRuntimeStore,
    refreshCoordinator: GitRefreshCoordinator,
    bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    activityEventStore: (any ActivityEventSink)?,
    remoteSyncWorkflowCoordinator: GitRemoteSyncWorkflowCoordinator? = nil,
    acquireRemoteSyncAuthority: GitRemoteSyncAuthorityAcquiring? = nil,
    resolveStashObjectID: @escaping StashObjectIDResolver = { repoRoot, selector, requestID in
      try await GitCapturedDiffService().resolveStashObjectID(
        repoRoot: repoRoot,
        selector: selector,
        requestID: requestID
      )
    }
  ) {
    self.workspaceStore = workspaceStore
    self.gitFocusedRepoRuntimeStore = gitFocusedRepoRuntimeStore
    self.refreshCoordinator = refreshCoordinator
    self.bonsplitWorkspaceTabSurfaceRegistry = bonsplitWorkspaceTabSurfaceRegistry
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.activityEventStore = activityEventStore
    self.remoteSyncWorkflowCoordinator = remoteSyncWorkflowCoordinator
    self.acquireRemoteSyncAuthority = acquireRemoteSyncAuthority
    self.resolveStashObjectID = resolveStashObjectID
  }

  func actionContextWithRepoContext(
    _ actionContext: ActionContextSnapshot
  ) -> ActionContextSnapshot {
    var updated = actionContext
    updated.repo = repoActionContext(for: actionContext.workspaceTab?.id, matching: actionContext)
    return updated
  }

  private func resolvedContext(
    for tabID: WorkspaceTabID?,
    matching actionContext: ActionContextSnapshot
  ) -> GitFocusedRepoContext? {
    guard
      let tabID,
      let context = gitFocusedRepoRuntimeStore.model(for: tabID)?.state.resolvedContext,
      gitContext(context, matches: actionContext)
    else {
      return nil
    }
    return context
  }

  private func repoActionContext(
    for tabID: WorkspaceTabID?,
    matching actionContext: ActionContextSnapshot
  ) -> RepoActionContext? {
    guard let context = resolvedContext(for: tabID, matching: actionContext) else {
      return nil
    }
    return RepoActionContext(
      root: context.repoRoot,
      repositoryID: context.repositoryID,
      branch: context.snapshot?.branch.currentName,
      contextGeneration: context.contextGeneration,
      hasStagedChanges: context.snapshot?.workingTree.hasStagedChanges ?? false,
      hasUnstagedChanges: context.snapshot?.workingTree.hasUnstagedChanges ?? false,
      selectedTarget: nil
    )
  }

  private func gitContext(
    _ context: GitFocusedRepoContext,
    matches actionContext: ActionContextSnapshot
  ) -> Bool {
    guard
      actionContext.workspace?.id == context.workspaceID,
      actionContext.workspaceTab?.id == context.workspaceTabID,
      let pane = actionContext.lastTerminalLikePane,
      pane.id == context.sourcePaneContentID,
      let resolved = pane.resolvedTerminalContext,
      resolved.workspaceID == context.workspaceID,
      resolved.workspaceTabID == context.workspaceTabID,
      resolved.paneContentID == context.sourcePaneContentID,
      (resolved.remoteCWD?.path ?? resolved.localCWD) == context.localCWD,
      let model = gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID),
      gitFocusedRepoRuntimeStore.executionRuntime?.matches(model, context: resolved)
        ?? (resolved.paneKind != .sshTerminal),
      resolved.cwdSource.matchesGitDirectorySource(context.cwdSource),
      resolved.resourceGeneration == context.terminalProviderGeneration
    else {
      return false
    }
    return true
  }

  func reconcileFocusedRepoRuntime(context: ActionContextSnapshot) async {
    latestFocusedContext = context
    gitFocusedRepoRuntimeStore.executionRuntime?.beginFollowing(tabID: context.workspaceTab?.id)
    let liveTabs = workspaceStore.workspaces.flatMap { $0.tabStore.tabs }
    gitFocusedRepoRuntimeStore.executionRuntime?.retain(
      tabs: Set(liveTabs.map(\.id)), panes: Set(liveTabs.flatMap { $0.paneContents.map(\.id) }))
    let didResolveNewContext = await gitFocusedRepoRuntimeStore.reconcileSelectedTab(
      context: context,
      liveTabIDs: Set(workspaceStore.workspaces.flatMap { $0.tabStore.tabs.map(\.id) })
    )
    guard let context = latestFocusedContext, gitFocusedRepoRuntimeStore.usesCoordinatedRefresh
    else {
      return
    }
    gitFocusedRepoRuntimeStore.executionRuntime?.followRepositoryStatuses(
      tabID: context.workspaceTab?.id, polls: context.activePanelMode == .git)
    var demands: Set<GitRepositoryDemand> = []
    let sidebarDemand = gitFocusedRepoRuntimeStore.sidebarDemand(context: context)
    if let sidebar = sidebarDemand {
      demands.insert(sidebar)
    }
    var presentedSlices: [GitRepositoryID: Set<GitRepositoryRefreshSlice>] = [:]
    for demand in demands {
      switch demand.source {
      case .sidebar:
        presentedSlices[demand.repositoryID, default: []].formUnion(
          gitFocusedRepoRuntimeStore.sidebarPresentedSlices(context: context)
        )
      case .diffPane:
        break
      }
    }
    await refreshCoordinator.reconcileSidebarDemands(
      demands,
      presentedSlices: presentedSlices
    )
    guard let currentContext = latestFocusedContext else { return }
    if didResolveNewContext {
      _ = await refreshWithoutVisiblePanel(context: currentContext)
    }
  }

  /// Nothing observes `git add` or `git init` while the Git panel is hidden, so each palette open
  /// re-checks once. A refresh still running from an earlier open is not stacked. Returns whether
  /// anything was refreshed.
  func refreshForPalette(
    context: ActionContextSnapshot, reconcile: @MainActor () async -> Void
  ) async -> Bool {
    guard !paletteRefreshInFlight, gitFocusedRepoRuntimeStore.usesCoordinatedRefresh,
      let tabID = context.workspaceTab?.id
    else { return false }
    paletteRefreshInFlight = true
    defer { paletteRefreshInFlight = false }
    if gitFocusedRepoRuntimeStore.model(for: tabID)?.requestRepositoryRecheck() == true {
      await reconcile()
      return true
    }
    return await refreshWithoutVisiblePanel(context: context)
  }

  /// One-shot branch and working-tree refresh for a resolved repo whose panel is not demanding it.
  private func refreshWithoutVisiblePanel(context: ActionContextSnapshot) async -> Bool {
    guard gitFocusedRepoRuntimeStore.sidebarDemand(context: context) == nil,
      let oneShot = gitFocusedRepoRuntimeStore.sidebarDemand(
        context: context,
        requiresVisiblePanel: false
      ),
      case .sidebar(let receipt) = oneShot.source
    else { return false }
    await refreshCoordinator.submitImmediate(
      repositoryID: oneShot.repositoryID,
      trigger: .context,
      slices: [.branch, .workingTree],
      consumerReceipts: [.sidebar(receipt)]
    )
    return true
  }

  /// Nothing reports a folder becoming a repository (`git init` from any app, or in a parent),
  /// so poll while the visible Git panel shows "No repository".
  func scheduleRepositoryRecheck(
    context: ActionContextSnapshot, reconcile: @escaping @MainActor () async -> Void
  ) {
    // A nil focused context means the refresh runtime stopped.
    guard latestFocusedContext != nil, context.activePanelMode == .git,
      let tabID = context.workspaceTab?.id,
      gitFocusedRepoRuntimeStore.model(for: tabID)?.showsNotARepository == true
    else {
      cancelRepositoryRecheck()
      return
    }
    guard repositoryRecheck?.tabID != tabID else { return }
    repositoryRecheck?.task.cancel()
    repositoryRecheck = (tabID, Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(5))
      guard let self, !Task.isCancelled else { return }
      repositoryRecheck = nil
      guard gitFocusedRepoRuntimeStore.model(for: tabID)?.requestRepositoryRecheck() == true
      else { return }
      // The reconcile reschedules this check while the folder is still not a repository.
      await reconcile()
    })
  }

  private func cancelRepositoryRecheck() {
    repositoryRecheck?.task.cancel()
    repositoryRecheck = nil
  }

  func stopRefreshRuntime() async {
    cancelRepositoryRecheck()
    latestFocusedContext = nil
    gitFocusedRepoRuntimeStore.executionRuntime?.beginFollowing(tabID: nil)
    await refreshCoordinator.stop()
  }

  func beginTermination() {
    remoteSyncWorkflowCoordinator?.beginTermination()
    gitFocusedRepoRuntimeStore.shutdownBranchRuntime()
  }

  func finishTermination() async {
    await remoteSyncWorkflowCoordinator?.terminate()
    await gitFocusedRepoRuntimeStore.waitForBranchRuntimeTermination()
    await stopRefreshRuntime()
  }

  #if DEBUG
    func terminalReceiptPartition(
      _ receipts: Set<GitRefreshConsumerReceipt>,
      repositoryID: GitRepositoryID
    ) -> GitRefreshTerminalReceiptPartition {
      refreshCoordinator.terminalReceiptPartition(receipts, repositoryID: repositoryID)
    }
  #endif

  func openDiffPaneFromFocusedContext(
    actionContext: ActionContextSnapshot,
    selectedFile: String?,
    tabStore: @MainActor (WorkspaceTabID) -> WorkspaceTabStore?,
    focusPane: @MainActor (PaneContentID, WorkspaceTabID, ActionContextSnapshot) -> Void,
    activateFile: @MainActor (PaneContentID, String) -> Void = { _, _ in }
  ) -> GitActionResult {
    guard
      let workspaceTabID = actionContext.workspaceTab?.id,
      let resolvedContext = resolvedContext(for: workspaceTabID, matching: actionContext),
      let workspaceTabStore = tabStore(workspaceTabID)
    else {
      recordDiffPaneCaptureUnavailable(actionContext: actionContext)
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    let fileCount = resolvedContext.snapshot?.workingTree.changedFiles.filter(\.isInUncommittedScope).count ?? 0
    let diffContext = DiffPaneContext(
      repoRoot: resolvedContext.repoRoot,
      repositoryID: resolvedContext.repositoryID,
      sourceWorkspaceID: resolvedContext.workspaceID,
      sourceWorkspaceTabID: resolvedContext.workspaceTabID,
      sourcePaneContentID: resolvedContext.sourcePaneContentID,
      selectedFile: selectedFile,
      fileRailState: .initial(fileCount: fileCount)
    )
    switch createOrFocusDiffPane(
      context: diffContext,
      in: workspaceTabID,
      tabStore: workspaceTabStore
    ) {
    case .created(let paneID), .focusedExisting(let paneID):
      focusPane(paneID, workspaceTabID, actionContext)
      if let selectedFile { activateFile(paneID, selectedFile) }
      recordDiffPaneCaptureSucceeded(resolvedContext: resolvedContext)
      return .succeeded
    case .invalidContext:
      recordDiffPaneCaptureUnavailable(actionContext: actionContext)
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    case .tabNotFound:
      let unavailable = ActionUnavailable(
        reason: "The Git workspace tab is no longer available.",
        diagnosticCode: "git_workspace_tab_missing"
      )
      recordDiffPaneCaptureUnavailable(
        actionContext: actionContext,
        resolvedContext: resolvedContext,
        unavailable: unavailable
      )
      return .unavailable(unavailable)
    case .layoutRejected(let reason):
      let failure = ActionDispatchFailure(
        message: "Diff pane could not be opened.",
        diagnostic: ActionDispatchDiagnostic(
          actionID: "git.open_diff_pane",
          domain: .git,
          severity: .error,
          recovery: .needsUserAction,
          message: "Diff pane could not be opened.",
          diagnosticCode: reason
        )
      )
      recordDiffPaneCaptureFailed(
        failure,
        actionContext: actionContext,
        resolvedContext: resolvedContext
      )
      return .failed(failure)
    }
  }

  func openCapturedDiffPaneFromFocusedContext(
    actionContext: ActionContextSnapshot,
    source: CapturedDiffSource,
    selectedFile: String? = nil,
    userReadIntent: CapturedDiffUserReadIntent? = nil,
    currentActionContext: @MainActor () -> ActionContextSnapshot,
    stashObjectIDResolver: StashObjectIDResolver? = nil,
    tabStore: @MainActor (WorkspaceTabID) -> WorkspaceTabStore?,
    focusPane: @MainActor (PaneContentID, WorkspaceTabID, ActionContextSnapshot) -> Void,
    registerUserReadIntent:
      @MainActor (PaneContentID, CapturedDiffUserReadIntent) -> Void = { _, _ in },
    activateFile: @MainActor (PaneContentID, String) -> Void = { _, _ in }
  ) async -> GitActionResult {
    guard isCapturedSource(source),
      let workspaceTabID = actionContext.workspaceTab?.id,
      let initialContext = resolvedContext(for: workspaceTabID, matching: actionContext),
      let snapshot = initialContext.snapshot,
      snapshot.repositoryID == initialContext.repositoryID,
      snapshot.availability.state == .available
    else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    guard capturedSourceIsCurrent(source, in: snapshot) else {
      if case .stash = source {
        await requestCapturedSliceRefresh(.stash, repositoryID: initialContext.repositoryID)
      }
      return capturedSourceStale()
    }
    let receipt = CapturedDiffActivationReceipt(context: initialContext)
    let resolvedStashObjectID: GitObjectID?
    do {
      switch source {
      case .uncommitted, .branch:
        return .unavailable(GitActionHandlers.missingResolvedRepo())
      case .commit:
        resolvedStashObjectID = nil
      case .stash(let ref, _):
        if stashObjectIDResolver == nil,
          let bundle = gitFocusedRepoRuntimeStore.model(for: workspaceTabID)?.executionBundle
        {
          resolvedStashObjectID = try await bundle.capturedDiff.resolveStashObjectID(
            repoRoot: initialContext.repoRoot, selector: ref,
            requestID: GitRequestID(UUID().uuidString))
        } else {
          resolvedStashObjectID = try await (stashObjectIDResolver ?? resolveStashObjectID)(
            initialContext.repoRoot, ref, GitRequestID(UUID().uuidString))
        }
      }
    } catch {
      await requestCapturedSliceRefresh(.stash, repositoryID: initialContext.repositoryID)
      return capturedSourceStale()
    }
    let liveActionContext = currentActionContext()
    guard
      let liveContext = resolvedContext(for: workspaceTabID, matching: liveActionContext),
      CapturedDiffActivationReceipt(context: liveContext) == receipt,
      let liveSnapshot = liveContext.snapshot,
      liveSnapshot.availability.state == .available
    else {
      return capturedSourceStale()
    }
    guard capturedSourceIsCurrent(source, in: liveSnapshot),
      stashResolution(resolvedStashObjectID, matches: source)
    else {
      if case .stash = source {
        await requestCapturedSliceRefresh(.stash, repositoryID: liveContext.repositoryID)
      }
      return capturedSourceStale()
    }
    guard let workspaceTabStore = tabStore(workspaceTabID) else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    let finalActionContext = currentActionContext()
    guard
      let finalContext = resolvedContext(for: workspaceTabID, matching: finalActionContext),
      CapturedDiffActivationReceipt(context: finalContext) == receipt,
      let finalSnapshot = finalContext.snapshot,
      finalSnapshot.availability.state == .available
    else {
      return capturedSourceStale()
    }
    guard capturedSourceIsCurrent(source, in: finalSnapshot) else {
      if case .stash = source {
        await requestCapturedSliceRefresh(.stash, repositoryID: finalContext.repositoryID)
      }
      return capturedSourceStale()
    }
    let diffContext = DiffPaneContext(
      repoRoot: finalContext.repoRoot,
      repositoryID: finalContext.repositoryID,
      sourceWorkspaceID: finalContext.workspaceID,
      sourceWorkspaceTabID: finalContext.workspaceTabID,
      sourcePaneContentID: finalContext.sourcePaneContentID,
      selectedFile: selectedFile,
      capturedSource: source
    )
    switch createOrFocusDiffPane(
      context: diffContext,
      in: workspaceTabID,
      tabStore: workspaceTabStore
    ) {
    case .created(let paneID):
      if let userReadIntent {
        registerUserReadIntent(paneID, userReadIntent)
      }
      focusPane(paneID, workspaceTabID, actionContext)
      if let selectedFile { activateFile(paneID, selectedFile) }
      return .succeeded
    case .focusedExisting(let paneID):
      focusPane(paneID, workspaceTabID, actionContext)
      if let selectedFile { activateFile(paneID, selectedFile) }
      return .succeeded
    case .invalidContext:
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    case .tabNotFound:
      return .unavailable(
        ActionUnavailable(
          reason: "The Git workspace tab is no longer available.",
          diagnosticCode: "git_workspace_tab_missing"
        )
      )
    case .layoutRejected(let reason):
      return .failed(
        ActionDispatchFailure(
          message: "Diff pane could not be opened.",
          diagnostic: ActionDispatchDiagnostic(
            actionID: "git.open_captured_diff_pane",
            domain: .git,
            severity: .error,
            recovery: .needsUserAction,
            message: "Diff pane could not be opened.",
            diagnosticCode: reason
          )
        )
      )
    }
  }

  func openNativeCommitDiff(
    actionContext: ActionContextSnapshot,
    targetID: String,
    currentActionContext: @MainActor () -> ActionContextSnapshot,
    tabStore: @MainActor (WorkspaceTabID) -> WorkspaceTabStore?,
    focusPane: @MainActor (PaneContentID, WorkspaceTabID, ActionContextSnapshot) -> Void,
    registerUserReadIntent:
      @MainActor (PaneContentID, CapturedDiffUserReadIntent) -> Void = { _, _ in }
  ) async -> GitActionResult {
    guard
      let source = await gitFocusedRepoRuntimeStore.nativeHistorySource(
        targetID: targetID,
        context: actionContext
      )
    else {
      return capturedSourceStale()
    }
    return await openCapturedDiffPaneFromFocusedContext(
      actionContext: actionContext,
      source: source,
      userReadIntent: nativeUserReadIntent(
        actionID: "git.open_commit_diff",
        sourceKind: "commit",
        targetID: targetID,
        context: actionContext
      ),
      currentActionContext: currentActionContext,
      tabStore: tabStore,
      focusPane: focusPane,
      registerUserReadIntent: registerUserReadIntent
    )
  }

  func openNativeStashDiff(
    actionContext: ActionContextSnapshot,
    targetID: String,
    currentActionContext: @MainActor () -> ActionContextSnapshot,
    tabStore: @MainActor (WorkspaceTabID) -> WorkspaceTabStore?,
    focusPane: @MainActor (PaneContentID, WorkspaceTabID, ActionContextSnapshot) -> Void,
    registerUserReadIntent:
      @MainActor (PaneContentID, CapturedDiffUserReadIntent) -> Void = { _, _ in }
  ) async -> GitActionResult {
    guard
      let target = await gitFocusedRepoRuntimeStore.nativeStashTarget(
        targetID: targetID,
        context: actionContext
      )
    else {
      return capturedSourceStale()
    }
    return await openCapturedDiffPaneFromFocusedContext(
      actionContext: actionContext,
      source: target.source,
      userReadIntent: nativeUserReadIntent(
        actionID: "git.open_stash_diff",
        sourceKind: "stash",
        targetID: targetID,
        context: actionContext
      ),
      currentActionContext: currentActionContext,
      tabStore: tabStore,
      focusPane: focusPane,
      registerUserReadIntent: registerUserReadIntent
    )
  }

  private func nativeUserReadIntent(
    actionID: ActionID,
    sourceKind: String,
    targetID: String,
    context: ActionContextSnapshot
  ) -> CapturedDiffUserReadIntent? {
    guard let resolved = resolvedContext(for: context.workspaceTab?.id, matching: context) else {
      return nil
    }
    return CapturedDiffUserReadIntent(
      actionID: actionID,
      sourceKind: sourceKind,
      opaqueSourceFingerprint: DiffPaneRuntimeDiagnostic.repositoryIdentity(for: targetID),
      repositoryIdentity: diffRepositoryIdentity(resolved.repoRoot),
      surfaceReceipt:
        "\(resolved.workspaceTabID.rawValue):\(resolved.sourcePaneContentID.rawValue)",
      contextGeneration: resolved.contextGeneration,
      workspaceID: resolved.workspaceID,
      workspaceTabID: resolved.workspaceTabID,
      sourcePaneContentID: resolved.sourcePaneContentID
    )
  }

  private func isCapturedSource(_ source: CapturedDiffSource) -> Bool {
    if case .uncommitted = source { return false }
    return true
  }

  private func capturedSourceIsCurrent(
    _ source: CapturedDiffSource,
    in snapshot: GitRepositorySnapshot
  ) -> Bool {
    switch source {
    case .uncommitted, .branch:
      return false
    case .commit(let objectID):
      return snapshot.branch.latestCommit?.objectID == objectID
        || snapshot.recentHistory.contains { $0.objectID == objectID }
    case .stash(let ref, let objectID):
      return snapshot.stashes.contains { $0.ref == ref && $0.objectID == objectID }
    }
  }

  private func stashResolution(
    _ resolvedObjectID: GitObjectID?,
    matches source: CapturedDiffSource
  ) -> Bool {
    switch source {
    case .uncommitted, .branch:
      false
    case .commit:
      resolvedObjectID == nil
    case .stash(_, let objectID):
      resolvedObjectID == objectID
    }
  }

  private func capturedSourceStale() -> GitActionResult {
    .unavailable(
      ActionUnavailable(
        reason: "The selected Git item is no longer current. Refresh and use the current row.",
        diagnosticCode: "git_captured_source_stale"
      )
    )
  }

  private func requestCapturedSliceRefresh(
    _ slice: GitRepositoryRefreshSlice,
    repositoryID: GitRepositoryID
  ) async {
    await refreshCoordinator.submitImmediate(
      repositoryID: repositoryID,
      effect: GitRepositoryRefreshEffect(
        repositorySlices: [slice],
        triggers: [.context],
        requestCount: 1
      )
    )
  }

  func createOrFocusDiffPane(
    context diffContext: DiffPaneContext,
    in workspaceTabID: WorkspaceTabID,
    tabStore: WorkspaceTabStore
  ) -> WorkspaceTabDiffPaneCreateResult {
    guard let surface = bonsplitWorkspaceTabSurfaceRegistry.surface(for: workspaceTabID) else {
      return tabStore.createOrFocusDiffPane(context: diffContext, in: workspaceTabID)
    }
    guard tabStore.tabs.contains(where: { $0.id == workspaceTabID }) else {
      return .tabNotFound(workspaceTabID)
    }
    if var existingPane = tabStore.preferredDiffPane(
      matching: diffContext,
      in: workspaceTabID
    ) {
      if let existingContext = existingPane.diffContext {
        existingPane.diffContext = mergedDiffContext(
          existingContext,
          activating: diffContext
        )
        switch tabStore.replacePaneContent(
          existingPane.id,
          with: existingPane,
          in: workspaceTabID
        ) {
        case .replaced:
          guard
            let updatedPane = tabStore.tabs.first(where: { $0.id == workspaceTabID })?
              .paneContents.first(where: { $0.id == existingPane.id })
          else {
            return .layoutRejected("diff_context_update_missing")
          }
          existingPane = updatedPane
          surface.updatePaneContent(updatedPane)
        case .tabNotFound(let tabID):
          return .tabNotFound(tabID)
        case .paneNotFound:
          return .layoutRejected("diff_context_update_missing")
        case .duplicatePaneContentID:
          return .layoutRejected("diff_context_update_duplicate")
        }
      }
      switch surface.performFocus(paneContentID: existingPane.id) {
      case .succeeded:
        return .focusedExisting(existingPane.id)
      case .unavailable("pane_not_found"):
        return appendExistingDiffPane(existingPane, through: surface)
      case .unavailable(let reason), .rejected(let reason):
        return .layoutRejected(reason)
      }
    }
    guard
      let paneContent = tabStore.reserveDiffPaneContent(
        context: diffContext,
        in: workspaceTabID
      )
    else {
      return .tabNotFound(workspaceTabID)
    }
    switch surface.performAppendPaneContent(paneContent) {
    case .succeeded:
      return .created(paneContent.id)
    case .unavailable(let reason), .rejected(let reason):
      return .layoutRejected(reason)
    }
  }

  private func mergedDiffContext(
    _ existing: DiffPaneContext,
    activating incoming: DiffPaneContext
  ) -> DiffPaneContext {
    DiffPaneContext(
      repoRoot: existing.repoRoot,
      repositoryID: existing.repositoryID,
      sourceWorkspaceID: existing.sourceWorkspaceID,
      sourceWorkspaceTabID: existing.sourceWorkspaceTabID,
      sourcePaneContentID: existing.sourcePaneContentID,
      openedFromPanelMode: existing.openedFromPanelMode,
      selectedFile: incoming.selectedFile ?? existing.selectedFile,
      displayMode: existing.displayMode,
      fileRailState: existing.fileRailState,
      rendererRestoreState: existing.rendererRestoreState,
      capturedSource: incoming.capturedSource
    )
  }

  private func appendExistingDiffPane(
    _ paneContent: PaneContentRecord,
    through surface: BonsplitWorkspaceTabSurface
  ) -> WorkspaceTabDiffPaneCreateResult {
    switch surface.performAppendPaneContent(paneContent) {
    case .succeeded:
      return .focusedExisting(paneContent.id)
    case .unavailable(let reason), .rejected(let reason):
      return .layoutRejected(reason)
    }
  }

  private func recordDiffPaneCaptureSucceeded(resolvedContext: GitFocusedRepoContext) {
    runtimeTraceRecorder.startSpan(
      name: "git.diff_pane.capture_succeeded",
      category: .action,
      attributes: diffPaneTraceAttributes(
        actionContext: nil,
        resolvedContext: resolvedContext,
        diagnosticCode: nil
      )
    ).finish(status: .succeeded)
  }

  func recordDiffPaneCaptureUnavailable(
    actionContext: ActionContextSnapshot,
    resolvedContext: GitFocusedRepoContext? = nil,
    unavailable: ActionUnavailable = GitActionHandlers.missingResolvedRepo()
  ) {
    runtimeTraceRecorder.startSpan(
      name: "git.diff_pane.capture_unavailable",
      category: .action,
      attributes: diffPaneTraceAttributes(
        actionContext: actionContext,
        resolvedContext: resolvedContext,
        diagnosticCode: unavailable.diagnosticCode
      )
    ).finish(status: .failed)
    try? activityEventStore?.submit(
      ActivityEventDraft(
        category: .git,
        eventType: "git.diff_pane.open.unavailable",
        severity: .warning,
        status: .blocked,
        summary: "Diff pane could not be opened.",
        message: unavailable.reason,
        actionID: "git.open_diff_pane",
        diagnosticCode: unavailable.diagnosticCode,
        recovery: .needsUserAction,
        attentionState: .unread,
        context: diffPaneActivityContext(
          actionContext: actionContext,
          resolvedContext: resolvedContext
        ),
        metadata: diffPaneActivityMetadata(resolvedContext: resolvedContext)
      ))
  }

  private func recordDiffPaneCaptureFailed(
    _ failure: ActionDispatchFailure,
    actionContext: ActionContextSnapshot,
    resolvedContext: GitFocusedRepoContext
  ) {
    runtimeTraceRecorder.startSpan(
      name: "git.diff_pane.capture_failed",
      category: .action,
      attributes: diffPaneTraceAttributes(
        actionContext: actionContext,
        resolvedContext: resolvedContext,
        diagnosticCode: failure.diagnostic.diagnosticCode
      )
    ).finish(status: .failed)
    try? activityEventStore?.submit(
      ActivityEventDraft(
        category: .git,
        eventType: "git.diff_pane.open.failed",
        severity: .error,
        status: .failed,
        summary: failure.message,
        message: failure.diagnostic.message,
        actionID: "git.open_diff_pane",
        diagnosticCode: failure.diagnostic.diagnosticCode,
        recovery: failure.diagnostic.recovery,
        attentionState: .unread,
        context: ActivityEventContext(
          workspaceID: resolvedContext.workspaceID,
          workspaceTabID: resolvedContext.workspaceTabID,
          paneID: resolvedContext.sourcePaneContentID,
          scopeType: .panel,
          scopeID: PanelModeID.git.rawValue
        ),
        metadata: [
          "repository_identity": .string(diffRepositoryIdentity(resolvedContext.repoRoot)),
          "request_id": .string(resolvedContext.requestID.rawValue),
          "context_generation": .number(Double(resolvedContext.contextGeneration)),
        ]
      ))
  }

  private func diffPaneActivityContext(
    actionContext: ActionContextSnapshot,
    resolvedContext: GitFocusedRepoContext?
  ) -> ActivityEventContext {
    let pane = actionContext.lastTerminalLikePane
    return ActivityEventContext(
      workspaceID: resolvedContext?.workspaceID ?? actionContext.workspace?.id,
      workspaceTabID: resolvedContext?.workspaceTabID ?? actionContext.workspaceTab?.id,
      paneID: resolvedContext?.sourcePaneContentID ?? pane?.id,
      paneKind: pane?.resolvedTerminalContext?.paneKind,
      scopeType: .panel,
      scopeID: PanelModeID.git.rawValue
    )
  }

  private func diffPaneActivityMetadata(
    resolvedContext: GitFocusedRepoContext?
  ) -> [String: ActivityMetadataValue] {
    guard let resolvedContext else { return [:] }
    return [
      "repository_identity": .string(diffRepositoryIdentity(resolvedContext.repoRoot)),
      "request_id": .string(resolvedContext.requestID.rawValue),
      "context_generation": .number(Double(resolvedContext.contextGeneration)),
    ]
  }

  private func diffPaneTraceAttributes(
    actionContext: ActionContextSnapshot?,
    resolvedContext: GitFocusedRepoContext?,
    diagnosticCode: String?
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "panel.mode": .string(PanelModeID.git.rawValue)
    ]
    if let workspaceID = resolvedContext?.workspaceID ?? actionContext?.workspace?.id {
      attributes["workspace.id"] = .string(workspaceID.rawValue)
    }
    if let workspaceTabID = resolvedContext?.workspaceTabID ?? actionContext?.workspaceTab?.id {
      attributes["workspace_tab.id"] = .string(workspaceTabID.rawValue)
    }
    if let resolvedContext {
      attributes["pane.id"] = .string(resolvedContext.sourcePaneContentID.rawValue)
      if resolvedContext.repositoryID.endpoint == .local,
        let providerGeneration = resolvedContext.terminalProviderGeneration
      {
        attributes["provider.generation"] = .number(Double(providerGeneration))
      }
      attributes["repository.identity"] = .string(
        diffRepositoryIdentity(resolvedContext.repoRoot))
      attributes["request.id"] = .string(resolvedContext.requestID.rawValue)
      attributes["context.generation"] = .number(Double(resolvedContext.contextGeneration))
    } else if let pane = actionContext?.lastTerminalLikePane {
      attributes["pane.id"] = .string(pane.id.rawValue)
      if let resolved = pane.resolvedTerminalContext {
        if resolved.paneKind != .sshTerminal, let providerGeneration = resolved.providerGeneration {
          attributes["provider.generation"] = .number(Double(providerGeneration))
        }
      }
    }
    if let diagnosticCode {
      attributes["diagnostic.code"] = .string(diagnosticCode)
    }
    return attributes
  }

  private func diffRepositoryIdentity(_ repoRoot: String) -> String {
    DiffPaneRuntimeDiagnostic.repositoryIdentity(for: repoRoot)
  }

  private func boundedGitPath(_ path: String) -> String {
    let canonical = URL(fileURLWithPath: path).standardizedFileURL.path
    guard canonical.count > 160 else { return canonical }
    return "..." + canonical.suffix(157)
  }

  private func boundedRemotePath(_ path: String) -> String {
    guard path.count > 160 else { return path }
    return "..." + path.suffix(157)
  }
}
