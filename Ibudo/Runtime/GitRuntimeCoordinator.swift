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
  private var latestFocusedContext: ActionContextSnapshot?
  /// The palette reads the working tree behind its stage, revert and commit rows.
  private(set) var paletteIsOpen = false
  private var hadWorkingTreeDemand = false
  private var repositoryRecheck: (tabID: WorkspaceTabID, task: Task<Void, Never>)?
  private let workspaceStore: WorkspaceStore
  let gitFocusedRepoRuntimeStore: GitFocusedRepoRuntimeStore
  private let refreshCoordinator: GitRefreshCoordinator
  private let runtimeTraceRecorder: RuntimeTraceRecorder
  private let activityEventStore: (any ActivityEventSink)?
  let remoteSyncWorkflowCoordinator: GitRemoteSyncWorkflowCoordinator?
  let acquireRemoteSyncAuthority: GitRemoteSyncAuthorityAcquiring?
  /// Copies to the pasteboard of the app the user is looking at; nil leaves Copy URL unavailable.
  let copyText: (@Sendable (String) -> Bool)?

  init(
    workspaceStore: WorkspaceStore,
    gitFocusedRepoRuntimeStore: GitFocusedRepoRuntimeStore,
    refreshCoordinator: GitRefreshCoordinator,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    activityEventStore: (any ActivityEventSink)?,
    remoteSyncWorkflowCoordinator: GitRemoteSyncWorkflowCoordinator? = nil,
    acquireRemoteSyncAuthority: GitRemoteSyncAuthorityAcquiring? = nil,
    copyText: (@Sendable (String) -> Bool)? = nil
  ) {
    self.workspaceStore = workspaceStore
    self.gitFocusedRepoRuntimeStore = gitFocusedRepoRuntimeStore
    self.refreshCoordinator = refreshCoordinator
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.activityEventStore = activityEventStore
    self.remoteSyncWorkflowCoordinator = remoteSyncWorkflowCoordinator
    self.acquireRemoteSyncAuthority = acquireRemoteSyncAuthority
    self.copyText = copyText
    gitFocusedRepoRuntimeStore.visibleGitPanelTabID = { [weak self] in
      guard let context = self?.latestFocusedContext, context.activePanelMode == .git else {
        return nil
      }
      return context.workspaceTab?.id
    }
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
      selectedTarget: nil,
      sourcePaneContentID: context.sourcePaneContentID
    )
  }

  private func gitContext(
    _ context: GitFocusedRepoContext,
    matches actionContext: ActionContextSnapshot
  ) -> Bool {
    guard let model = gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID) else {
      return false
    }
    return gitFocusedRepoRuntimeStore.sourceActionContext(actionContext, matches: model)
  }

  func reconcileFocusedRepoRuntime(context: ActionContextSnapshot) async {
    latestFocusedContext = context
    gitFocusedRepoRuntimeStore.executionRuntime?.beginFollowing(
      tabID: context.workspaceTab?.id, polls: context.activePanelMode == .git)
    let liveTabs = workspaceStore.workspaces.flatMap { $0.tabStore.tabs }
    gitFocusedRepoRuntimeStore.executionRuntime?.retain(
      tabs: Set(liveTabs.map(\.id)), panes: Set(liveTabs.flatMap { $0.paneContents.map(\.id) }))
    _ = recheckWhenWorkingTreeDemandStarts(context: context)
    _ = await gitFocusedRepoRuntimeStore.reconcileSelectedTab(
      context: context,
      liveTabIDs: Set(workspaceStore.workspaces.flatMap { $0.tabStore.tabs.map(\.id) })
    )
    await reconcileDemands()
  }

  /// Nothing reports `git init` to a "No repository" folder, so it is looked at again when
  /// something starts showing the repository. Returns whether the folder will be resolved again.
  private func recheckWhenWorkingTreeDemandStarts(context: ActionContextSnapshot) -> Bool {
    let demanded = needsWorkingTree(context)
    defer { hadWorkingTreeDemand = demanded }
    guard demanded, !hadWorkingTreeDemand, let tabID = context.workspaceTab?.id else {
      return false
    }
    return gitFocusedRepoRuntimeStore.model(for: tabID)?.requestRepositoryRecheck() == true
  }

  private func needsWorkingTree(_ context: ActionContextSnapshot) -> Bool {
    context.activePanelMode == .git || paletteIsOpen
  }

  /// The open palette's stage, revert and commit rows read the working tree, so it counts as
  /// demand. Returns whether the folder has to be resolved again, which takes a full reconcile.
  func paletteVisibilityChanged(isOpen: Bool) async -> Bool {
    guard paletteIsOpen != isOpen else { return false }
    paletteIsOpen = isOpen
    if let context = latestFocusedContext, recheckWhenWorkingTreeDemandStarts(context: context) {
      return true
    }
    await reconcileDemands()
    return false
  }

  private func reconcileDemands() async {
    guard let context = latestFocusedContext, gitFocusedRepoRuntimeStore.usesCoordinatedRefresh
    else {
      return
    }
    gitFocusedRepoRuntimeStore.executionRuntime?.followRepositoryStatuses(
      tabID: context.workspaceTab?.id, polls: context.activePanelMode == .git)
    var demands: Set<GitRepositoryDemand> = []
    let sidebarDemand = gitFocusedRepoRuntimeStore.sidebarDemand(
      context: context, needsWorkingTree: needsWorkingTree(context))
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
  }

  /// A finished command in a pane showing "No repository" may have run `git init`. Returns
  /// whether the folder will be resolved again, so the caller reconciles.
  func commandFinished(in paneID: PaneContentID) -> Bool {
    guard let tabID = latestFocusedContext?.workspaceTab?.id,
      let model = gitFocusedRepoRuntimeStore.model(for: tabID),
      model.target?.sourcePaneContentID == paneID
    else { return false }
    return model.requestRepositoryRecheck()
  }

  /// A watch found the focused repository deleted. Returns whether the folder will be resolved
  /// again, so the caller reconciles.
  func repositoryGone(_ repositoryID: GitRepositoryID) -> Bool {
    guard let tabID = latestFocusedContext?.workspaceTab?.id,
      let model = gitFocusedRepoRuntimeStore.model(for: tabID)
    else { return false }
    return model.requestResolveAfterRepositoryGone(repositoryID)
  }

  /// Runs `reconcile` when a watch reports the focused repository deleted.
  func reconcileWhenRepositoryGone(_ reconcile: @escaping @MainActor () -> Void) {
    refreshCoordinator.repositoryGone = { [weak self] repositoryID in
      if self?.repositoryGone(repositoryID) == true { reconcile() }
    }
  }

  func whenConfigChanges(_ read: @escaping @MainActor (GitRepositoryID) -> Void) {
    refreshCoordinator.configChanged = read
  }

  var repositoryRecheckInterval: Duration = .seconds(5)

  /// A finished command reports only `git init` in the panel's own pane, not one from another
  /// pane, another app or a parent folder, so poll while the visible Git panel shows "No repository".
  func scheduleRepositoryRecheck(
    context: ActionContextSnapshot, reconcile: @escaping @MainActor () async -> Void
  ) {
    // A nil focused context means the refresh runtime stopped.
    guard latestFocusedContext != nil, context.activePanelMode == .git,
      let tabID = context.workspaceTab?.id,
      gitFocusedRepoRuntimeStore.model(for: tabID)?.showsRecheckableUnavailable == true
    else {
      cancelRepositoryRecheck()
      return
    }
    guard repositoryRecheck?.tabID != tabID else { return }
    repositoryRecheck?.task.cancel()
    let recheckInterval = repositoryRecheckInterval
    repositoryRecheck = (tabID, Task { @MainActor [weak self] in
      try? await Task.sleep(for: recheckInterval)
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

  /// Stops polling and watching and keeps the models; the next reconcile starts them again.
  func pause() {
    cancelRepositoryRecheck()
    // Cleared before any suspension, so a reconcile in flight cannot demand anything again.
    latestFocusedContext = nil
    // A hidden workspace never hears that the palette closed.
    paletteIsOpen = false
    hadWorkingTreeDemand = false
    gitFocusedRepoRuntimeStore.executionRuntime?.beginFollowing(tabID: nil)
    let store = gitFocusedRepoRuntimeStore
    for model in store.models.values { model.discardResolve() }
    // The models stay, so a prompt opened before the pause could still act on them.
    store.branchWorkflowCoordinator?.cancelDeleteConfirmations()
    for id in store.issuedStashConfirmations.keys {
      Task { await store.cancelStashConfirmation(id) }
    }
    Task {
      // A return before this runs has demands of its own.
      if latestFocusedContext == nil { await refreshCoordinator.reconcile(demands: []) }
    }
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

  /// Starts the open and returns once it is sent: the callers that use this have no use for the
  /// answer, and the keyboard does not move from them. Reports a late refusal.
  func openDiffPaneFromFocusedContext(
    actionContext: ActionContextSnapshot,
    selectedFile: String?,
    opener: DiffPaneOpener
  ) -> GitActionResult {
    guard let open = uncommittedDiffOpen(actionContext: actionContext, selectedFile: selectedFile)
    else { return .unavailable(GitActionHandlers.missingResolvedRepo()) }
    let mayFocus = opener.focusGuard(open.tabID)
    Task { @MainActor [self] in
      let outcome = await opener.open(
        open.context, in: open.tabID, sourcePaneID: actionContext.selectedPane?.id,
        mayFocus: mayFocus)
      guard case .refused(let code) = outcome else { return }
      GestureFailurePresenter.report(code)
      recordDiffPaneCaptureUnavailable(
        actionContext: actionContext, resolvedContext: open.resolvedContext,
        unavailable: DiffPaneOpener.unavailable(code: code))
    }
    return .succeeded
  }

  /// Returns once the pane is in the store and focused, for the palette, which restores the
  /// keyboard to the pane it came from as soon as the handler returns.
  func openDiffPaneFromFocusedContextAsync(
    actionContext: ActionContextSnapshot,
    selectedFile: String?,
    opener: DiffPaneOpener
  ) async -> GitActionResult {
    guard let open = uncommittedDiffOpen(actionContext: actionContext, selectedFile: selectedFile)
    else { return .unavailable(GitActionHandlers.missingResolvedRepo()) }
    let outcome = await opener.open(
      open.context, in: open.tabID, sourcePaneID: actionContext.selectedPane?.id)
    guard case .refused(let code) = outcome else { return .succeeded }
    let unavailable = DiffPaneOpener.unavailable(code: code)
    recordDiffPaneCaptureUnavailable(
      actionContext: actionContext, resolvedContext: open.resolvedContext, unavailable: unavailable)
    return .unavailable(unavailable)
  }

  private func uncommittedDiffOpen(
    actionContext: ActionContextSnapshot, selectedFile: String?
  ) -> (tabID: WorkspaceTabID, resolvedContext: GitFocusedRepoContext, context: DiffPaneContext)? {
    guard
      let workspaceTabID = actionContext.workspaceTab?.id,
      let resolvedContext = resolvedContext(for: workspaceTabID, matching: actionContext)
    else {
      recordDiffPaneCaptureUnavailable(actionContext: actionContext)
      return nil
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
    return (workspaceTabID, resolvedContext, diffContext)
  }

  func openCapturedDiffPaneFromFocusedContext(
    actionContext: ActionContextSnapshot,
    source: CapturedDiffSource,
    selectedFile: String? = nil,
    userReadIntent: CapturedDiffUserReadIntent? = nil,
    opener: DiffPaneOpener
  ) async -> GitActionResult {
    guard isCapturedSource(source),
      let workspaceTabID = actionContext.workspaceTab?.id,
      let context = resolvedContext(for: workspaceTabID, matching: actionContext),
      let snapshot = context.snapshot,
      snapshot.repositoryID == context.repositoryID,
      snapshot.availability.state == .available
    else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    guard capturedSourceIsCurrent(source, in: snapshot) else {
      if case .stash = source {
        await requestCapturedSliceRefresh(.stash, repositoryID: context.repositoryID)
      }
      return capturedSourceStale()
    }
    let diffContext = DiffPaneContext(
      repoRoot: context.repoRoot,
      repositoryID: context.repositoryID,
      sourceWorkspaceID: context.workspaceID,
      sourceWorkspaceTabID: context.workspaceTabID,
      sourcePaneContentID: context.sourcePaneContentID,
      selectedFile: selectedFile,
      capturedSource: source
    )
    let outcome = await opener.open(
      diffContext, in: workspaceTabID, sourcePaneID: actionContext.selectedPane?.id,
      userReadIntent: userReadIntent)
    switch outcome {
    case .opened:
      return .succeeded
    case .refused("stash_not_found"):
      await requestCapturedSliceRefresh(.stash, repositoryID: context.repositoryID)
      return capturedSourceStale(code: "stash_not_found")
    case .refused(let code):
      return .unavailable(DiffPaneOpener.unavailable(code: code))
    }
  }

  func openNativeCommitDiff(
    actionContext: ActionContextSnapshot,
    targetID: String,
    opener: DiffPaneOpener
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
      opener: opener
    )
  }

  func openNativeStashDiff(
    actionContext: ActionContextSnapshot,
    targetID: String,
    opener: DiffPaneOpener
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
      opener: opener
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

  private func capturedSourceStale(code: String = "git_captured_source_stale") -> GitActionResult {
    .unavailable(
      ActionUnavailable(
        reason: "The selected Git item is no longer current. Refresh and use the current row.",
        diagnosticCode: code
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

  private func diffPaneActivityContext(
    actionContext: ActionContextSnapshot,
    resolvedContext: GitFocusedRepoContext?
  ) -> ActivityEventContext {
    // The kind is only known for the selected pane; a remote diff's source is another pane.
    let paneID = resolvedContext?.sourcePaneContentID ?? actionContext.selectedPane?.id
    let paneKind = actionContext.selectedPane?.id == paneID ? actionContext.selectedPane?.kind : nil
    return ActivityEventContext(
      workspaceID: resolvedContext?.workspaceID ?? actionContext.workspace?.id,
      workspaceTabID: resolvedContext?.workspaceTabID ?? actionContext.workspaceTab?.id,
      paneID: paneID,
      paneKind: paneKind,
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
    } else if let pane = actionContext?.selectedPane {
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
