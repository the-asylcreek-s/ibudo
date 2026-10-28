import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import Observation

@MainActor
private final class GitFocusedRepoRefreshResolutionState {
  var slices: Set<GitRepositoryRefreshSlice> = []
}

@MainActor
@Observable
final class GitFocusedRepoRuntimeModel {
  private(set) var workspaceID: WorkspaceID
  private(set) var workspaceTabID: WorkspaceTabID
  private(set) var state: GitFocusedRepoState = .unavailable(
    GitFocusedRepoUnavailableState(reason: .noTerminalContext)
  )
  { didSet { reconcileBranchPaletteRevision() } }
  private(set) var commitDraft = ""
  private(set) var lastInlineFailure: GitFocusedRepoInlineFailure?
  private(set) var isClosed = false
  private(set) var isRetargeting = false
  private(set) var repositoryModel: GitRepositoryStoreModel? {
    didSet { reconcileBranchPaletteRevision() }
  }
  private(set) var activeRefreshSlices: Set<GitRepositoryRefreshSlice> = []
  var panelPresentationRevision = 0
  var branchPaletteRevision = 0
  var nativeLatestCommitTarget: GitFocusedRepoHistoryActionTarget?
  var nativeHistoryTargets: [GitFocusedRepoHistoryActionTarget] = []
  var nativeStashTargets: [GitFocusedRepoStashActionTarget] = []
  var gitHubProjection = GitFocusedRepoGitHubProjection()
  var uncertainFailuresByRepository: [GitRepositoryID: GitFocusedRepoInlineFailure] = [:]
  var executionBundle: GitRepositoryServiceBundle?
  var repositoryCandidates: [GitRepositoryID] = []
  var discoveryContext: GitRepositoryDiscoveryContext?
  @ObservationIgnored var executionRuntime: GitRepositoryExecutionRuntime?
  var remoteSyncProjection: GitPanelRemoteSyncProjection?

  @ObservationIgnored private let resolver: GitFocusedRepoRuntimeResolver
  @ObservationIgnored private let cacheLookup: GitFocusedRepoRuntimeCacheLookup
  @ObservationIgnored private let refresher: GitFocusedRepoRuntimeRefresher
  @ObservationIgnored private let coordinatedRefresh: GitFocusedRepoCoordinatedRefresh?
  @ObservationIgnored let beginCoordinatedMutation: GitFocusedRepoCoordinatedMutationBoundary?
  @ObservationIgnored let endCoordinatedMutation: GitFocusedRepoCoordinatedMutationBoundary?
  @ObservationIgnored let mutationCoordinator: GitFocusedRepoMutationCoordinator
  @ObservationIgnored let traceRecorder: RuntimeTraceRecorder?
  @ObservationIgnored let recordActivity: GitFocusedRepoRuntimeActivityRecorder?
  @ObservationIgnored var target: GitFocusedRepoTarget?
  @ObservationIgnored private var currentRequestID: GitRequestID?
  @ObservationIgnored var contextGeneration = 0
  @ObservationIgnored private var commitDraftsByRepository: [GitRepositoryID: String] = [:]
  @ObservationIgnored private var selectedTabsByRepository: [GitRepositoryID: GitFocusedRepoPanelTab] = [:]
  @ObservationIgnored private var selectedPathsByRepository: [GitRepositoryID: String] = [:]
  @ObservationIgnored private var expandedNodeIDsByRepository: [GitRepositoryID: Set<String>] = [:]
  @ObservationIgnored private var customizedExpansionRepositories: Set<GitRepositoryID> = []
  @ObservationIgnored private var scrollAnchorsByRepository: [GitRepositoryID: String] = [:]
  @ObservationIgnored private var activeRefreshSliceCounts: [GitRepositoryRefreshSlice: Int] = [:]
  @ObservationIgnored var nativePresentation = GitFocusedRepoNativePresentation()
  @ObservationIgnored let stashOperationState = GitFocusedRepoStashOperationState()
  @ObservationIgnored let branchOperationState = GitFocusedRepoBranchOperationState()
  @ObservationIgnored var branchPaletteValue = GitBranchPaletteValue()

  init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    resolver: @escaping GitFocusedRepoRuntimeResolver,
    cacheLookup: @escaping GitFocusedRepoRuntimeCacheLookup,
    refresher: @escaping GitFocusedRepoRuntimeRefresher,
    coordinatedRefresh: GitFocusedRepoCoordinatedRefresh? = nil,
    beginCoordinatedMutation: GitFocusedRepoCoordinatedMutationBoundary? = nil,
    endCoordinatedMutation: GitFocusedRepoCoordinatedMutationBoundary? = nil,
    stageFile: @escaping GitFocusedRepoRuntimeFileMutation,
    unstageFile: @escaping GitFocusedRepoRuntimeFileMutation,
    stageFiles: @escaping GitFocusedRepoRuntimeFileBatchMutation,
    unstageFiles: @escaping GitFocusedRepoRuntimeFileBatchMutation,
    stageAll: @escaping GitFocusedRepoRuntimeBulkMutation,
    unstageAll: @escaping GitFocusedRepoRuntimeBulkMutation,
    commit: @escaping GitFocusedRepoRuntimeCommitMutation,
    traceRecorder: RuntimeTraceRecorder?,
    recordActivity: GitFocusedRepoRuntimeActivityRecorder?
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.resolver = resolver
    self.cacheLookup = cacheLookup
    self.refresher = refresher
    self.coordinatedRefresh = coordinatedRefresh
    self.beginCoordinatedMutation = beginCoordinatedMutation
    self.endCoordinatedMutation = endCoordinatedMutation
    self.mutationCoordinator = GitFocusedRepoMutationCoordinator(
      stageFile: stageFile,
      unstageFile: unstageFile,
      stageFiles: stageFiles,
      unstageFiles: unstageFiles,
      stageAll: stageAll,
      unstageAll: unstageAll,
      commit: commit
    )
    self.traceRecorder = traceRecorder
    self.recordActivity = recordActivity
  }

  func markUnavailable(
    _ reason: GitFocusedRepoUnavailableReason,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    target = nil
    executionBundle = nil
    repositoryCandidates = []
    discoveryContext = nil
    executionRuntime?.publish(nil, for: workspaceTabID)
    currentRequestID = nil
    mutationCoordinator.reset()
    commitDraft = ""
    lastInlineFailure = nil
    isRetargeting = false
    repositoryModel = nil
    activeRefreshSlices = []
    activeRefreshSliceCounts = [:]
    stashOperationState.reset()
    detachBranchProjection()
    resetNativePresentation()
    gitHubProjection = GitFocusedRepoGitHubProjection()
    remoteSyncProjection = nil
    state = .unavailable(GitFocusedRepoUnavailableState(reason: reason))
    traceState(.unavailable(reason), target: nil, requestID: nil, repoRoot: nil)
  }

  func close() {
    isClosed = true
    target = nil
    currentRequestID = nil
    mutationCoordinator.reset()
    commitDraft = ""
    commitDraftsByRepository = [:]
    uncertainFailuresByRepository = [:]
    selectedTabsByRepository = [:]
    selectedPathsByRepository = [:]
    expandedNodeIDsByRepository = [:]
    customizedExpansionRepositories = []
    scrollAnchorsByRepository = [:]
    lastInlineFailure = nil
    isRetargeting = false
    repositoryModel = nil
    activeRefreshSlices = []
    activeRefreshSliceCounts = [:]
    stashOperationState.reset()
    detachBranchProjection()
    resetNativePresentation()
    gitHubProjection = GitFocusedRepoGitHubProjection()
    remoteSyncProjection = nil
    state = .unavailable(GitFocusedRepoUnavailableState(reason: .noTerminalContext))
  }

  #if DEBUG
    func replaceStateForTesting(_ state: GitFocusedRepoState) {
      self.state = state
    }
  #endif

  func updateCommitDraft(_ draft: String) {
    commitDraft = draft
    if let repositoryID = state.resolvedContext?.repositoryID {
      commitDraftsByRepository[repositoryID] = draft
    }
  }

  var selectedPanelTab: GitFocusedRepoPanelTab {
    _ = panelPresentationRevision
    guard let repositoryID = state.resolvedContext?.repositoryID else {
      return .changes
    }
    return selectedTabsByRepository[repositoryID] ?? .changes
  }

  var usesCoordinatedRefresh: Bool {
    coordinatedRefresh != nil
  }

  var isStashMutationPending: Bool {
    _ = panelPresentationRevision
    return mutationCoordinator.isStashMutationPending
  }

  var selectedPanelPath: String? {
    _ = panelPresentationRevision
    return state.resolvedContext.flatMap { selectedPathsByRepository[$0.repositoryID] }
  }

  var expandedPanelNodeIDs: Set<String>? {
    _ = panelPresentationRevision
    guard let repositoryID = state.resolvedContext?.repositoryID,
      customizedExpansionRepositories.contains(repositoryID)
    else {
      return nil
    }
    return expandedNodeIDsByRepository[repositoryID] ?? []
  }

  var panelScrollAnchor: String? {
    _ = panelPresentationRevision
    return state.resolvedContext.flatMap { scrollAnchorsByRepository[$0.repositoryID] }
  }

  func selectPanelTab(_ tab: GitFocusedRepoPanelTab) {
    guard let repositoryID = state.resolvedContext?.repositoryID else {
      return
    }
    if selectedTabsByRepository[repositoryID] != tab {
      panelPresentationRevision += 1
    }
    selectedTabsByRepository[repositoryID] = tab
    guard tab == .history, coordinatedRefresh == nil else {
      return
    }
    Task { @MainActor in
      let latestModel = await cacheLookup(repositoryID)
      guard state.resolvedContext?.repositoryID == repositoryID else { return }
      repositoryModel = latestModel ?? repositoryModel
      let slices = historyRefreshSlices(repositoryModel)
      guard slices.isEmpty == false else { return }
      await refreshSnapshot(
        kind: .history,
        operationID: nil,
        slices: slices
      )
    }
  }

  func selectPanelPath(_ path: String?) {
    guard let repositoryID = state.resolvedContext?.repositoryID else {
      return
    }
    if selectedPathsByRepository[repositoryID] != path {
      panelPresentationRevision += 1
    }
    selectedPathsByRepository[repositoryID] = path
  }

  func setExpandedPanelNodeIDs(_ nodeIDs: Set<String>) {
    guard let repositoryID = state.resolvedContext?.repositoryID else {
      return
    }
    if !customizedExpansionRepositories.contains(repositoryID)
      || expandedNodeIDsByRepository[repositoryID] != nodeIDs
    {
      panelPresentationRevision += 1
    }
    customizedExpansionRepositories.insert(repositoryID)
    expandedNodeIDsByRepository[repositoryID] = nodeIDs
  }

  func toggleExpandedPanelNodeID(_ nodeID: String, defaultNodeIDs: Set<String>) {
    var nodeIDs = expandedPanelNodeIDs ?? defaultNodeIDs
    if nodeIDs.contains(nodeID) {
      nodeIDs.remove(nodeID)
    } else {
      nodeIDs.insert(nodeID)
    }
    setExpandedPanelNodeIDs(nodeIDs)
  }

  func setPanelScrollAnchor(_ anchor: String?) {
    guard let repositoryID = state.resolvedContext?.repositoryID else {
      return
    }
    if scrollAnchorsByRepository[repositoryID] != anchor {
      panelPresentationRevision += 1
    }
    scrollAnchorsByRepository[repositoryID] = anchor
  }

  func retargetAndResolve(
    _ target: GitFocusedRepoTarget, selecting repositoryID: GitRepositoryID? = nil
  ) async -> Bool {
    isClosed = false
    workspaceID = target.workspaceID
    workspaceTabID = target.workspaceTabID

    if let currentTarget = self.target, currentTarget.hasSameRetargetIdentity(as: target) {
      self.target = target
      if let updated = stateUpdatingSourceDisplayMetadata(from: target) {
        state = updated
      }
      return false
    }

    let retainedExecution = repositoryID == nil && self.target != nil && !isRetargeting && state.resolvedContext != nil
      ? executionRuntime?.retainedExecution(for: target, using: executionBundle) : nil
    #if DEBUG
      traceRetargetDifference(from: self.target, to: target)
    #endif
    let previousRepositoryID = state.resolvedContext?.repositoryID
    self.target = target
    contextGeneration += 1
    detachBranchProjection()
    mutationCoordinator.reset()
    lastInlineFailure = nil
    activeRefreshSlices = []
    activeRefreshSliceCounts = [:]
    stashOperationState.reset()
    resetNativePresentation()
    let requestID = GitRequestID(UUID().uuidString)
    currentRequestID = requestID
    isRetargeting = retainedExecution == nil && state.resolvedContext != nil
    projectRemoteSync(nil)
    if !isRetargeting && retainedExecution == nil {
      state = .resolving(target: target, requestID: requestID)
    }
    traceState(.resolving, target: target, requestID: requestID, repoRoot: nil)

    let result: GitRepositoryResolution
    var execution: GitFocusedRepositoryExecution?
    if let retainedExecution, let repositoryID = retainedExecution.discovery.selectedRepositoryID {
      execution = retainedExecution
      result = .resolved(root: repositoryID.root, originalPath: target.localCWD,
        pathKind: state.resolvedContext?.pathKind.flatMap { GitRepositoryResolvedPathKind(rawValue: $0.rawValue) },
        endpoint: repositoryID.endpoint)
    } else if let executionRuntime {
      do {
        execution = try await executionRuntime.resolve(target, selecting: repositoryID, requestID: requestID)
        if let repositoryID = execution?.discovery.selectedRepositoryID {
          let pathKind: GitRepositoryResolvedPathKind?
          if repositoryID.endpoint == .local {
            var directory: ObjCBool = false
            _ = FileManager.default.fileExists(atPath: target.localCWD, isDirectory: &directory)
            pathKind = GitRepositoryPath.canonicalRoot(target.localCWD) == repositoryID.root
              ? .repositoryRoot : (directory.boolValue ? .directory : .file)
          } else { pathKind = nil }
          result = .resolved(root: repositoryID.root, originalPath: target.localCWD,
            pathKind: pathKind, endpoint: repositoryID.endpoint)
        } else {
          result = .unavailable(error: execution?.discovery.error ?? GitContractError(
            code: .notARepository, diagnosticCode: "git_not_a_repository",
            retrySuitability: .retryable, message: "No repository found."))
        }
      } catch {
        result = .unavailable(error: GitContractError(
          code: .remoteGitUnavailable, diagnosticCode: "git_execution_unavailable",
          retrySuitability: .retryable, message: "Repository execution is unavailable."))
      }
    } else {
      result = await resolver(target.localCWD, requestID)
    }
    guard currentRequestID == requestID else {
      traceState(.stale, target: target, requestID: requestID, repoRoot: result.repoRoot)
      return false
    }
    let cachedModel: GitRepositoryStoreModel? =
      if retainedExecution != nil {
        repositoryModel
      } else if let repositoryID = result.repositoryID {
        await cacheLookup(repositoryID)
      } else {
        nil
      }
    guard currentRequestID == requestID else { return false }
    if let bundle = execution?.bundle, executionRuntime?.isCurrent(bundle) == false { return false }
    if repositoryID != nil, let resolvedRepositoryID = result.repositoryID {
      selectedTabsByRepository[resolvedRepositoryID] = selectedPanelTab
    }
    executionBundle = execution?.bundle
    repositoryCandidates = execution?.discovery.repositories ?? []
    discoveryContext = execution?.discovery.context
    executionRuntime?.publish(executionBundle, for: workspaceTabID)
    let resolved = apply(
      result,
      target: self.target ?? target,
      requestID: requestID,
      contextGeneration: contextGeneration,
      previousRepositoryID: previousRepositoryID,
      cachedModel: cachedModel
    )
    if resolved, coordinatedRefresh == nil {
      await refreshSnapshot(kind: .automatic, operationID: nil)
    }
    return resolved
  }

  func invalidateBranchActionContextEpoch() {
    contextGeneration += 1
    target = nil
    currentRequestID = nil
    isRetargeting = false
    detachBranchProjection()
  }

  func refreshFromUserAction() {
    Task { @MainActor in
      if coordinatedRefresh != nil {
        let effect = GitRefreshRoutingPolicy.manualFullRefreshEffect()
        guard let generation = state.resolvedContext?.contextGeneration else { return }
        traceAction("git.sidebar.refresh_requested", actionID: "git.refresh", rowPath: nil)
        let resolution = GitFocusedRepoRefreshResolutionState()
        _ = await requestCoordinatedRefresh(
          effect: effect,
          onResolvedSlices: { [weak self] slices in
            resolution.slices = slices
            self?.traceAction(
              "git.sidebar.slice_refresh_started",
              actionID: "git.refresh",
              rowPath: nil,
              refreshSlices: slices
            )
            self?.beginActiveRefresh(slices)
          }
        )
        if state.resolvedContext?.contextGeneration == generation {
          endActiveRefresh(resolution.slices)
        }
      } else {
        let slices: Set<GitRepositoryRefreshSlice> =
          selectedPanelTab == .history
          ? Set(GitRepositoryRefreshSlice.allCases)
          : [.branch, .workingTree]
        await refreshSnapshot(kind: .manual, operationID: nil, slices: slices)
      }
    }
  }

  enum RefreshKind {
    case automatic
    case manual
    case mutation(GitOperationID)
    case history

    var publishesRefreshActivity: Bool {
      switch self {
      case .automatic, .manual, .history:
        true
      case .mutation:
        false
      }
    }
  }

  @discardableResult
  func refreshSnapshot(
    kind: RefreshKind,
    operationID: GitOperationID?,
    slices: Set<GitRepositoryRefreshSlice> = [.branch, .workingTree]
  ) async -> Bool {
    guard let context = state.resolvedContext else {
      return false
    }
    if case .manual = kind {
      traceAction("git.sidebar.refresh_requested", actionID: "git.refresh", rowPath: nil)
    }
    traceAction(
      "git.sidebar.slice_refresh_started",
      actionID: "git.refresh",
      rowPath: nil,
      refreshSlices: slices
    )
    let generation = context.contextGeneration
    if kind.publishesRefreshActivity {
      beginActiveRefresh(slices)
    }
    let outcome = await refresher(
      GitFocusedRepoRuntimeRefreshRequest(
        repoRoot: context.repoRoot,
        slices: slices,
        operationID: operationID,
        workspaceID: context.workspaceID,
        workspaceTabID: context.workspaceTabID,
        sourcePaneContentID: context.sourcePaneContentID,
        panelMode: .git,
        diffSource: nil
      )
    )
    if kind.publishesRefreshActivity,
      state.resolvedContext?.contextGeneration == generation
    {
      endActiveRefresh(slices)
    }
    applyRefreshOutcome(
      outcome,
      contextGeneration: generation,
      userAction: kind,
      slices: slices
    )
    return outcome.error == nil && outcome.snapshot != nil
      && state.resolvedContext?.contextGeneration == generation
  }

  private func historyRefreshSlices(
    _ model: GitRepositoryStoreModel?
  ) -> Set<GitRepositoryRefreshSlice> {
    guard let model else { return [.history, .stash] }
    var slices = model.invalidatedSlices.intersection([.history, .stash])
    if !model.historyRefresh.hasSuccessfulValue || model.historyRefresh.state == .failed {
      slices.insert(.history)
    }
    if !model.stashRefresh.hasSuccessfulValue || model.stashRefresh.state == .failed {
      slices.insert(.stash)
    }
    return slices
  }

  func setCoordinatedRefreshActivity(
    _ isActive: Bool, receipt: GitSidebarRefreshReceipt, slices: Set<GitRepositoryRefreshSlice>
  ) {
    guard matches(receipt) else { return }
    if isActive { beginActiveRefresh(slices) } else { endActiveRefresh(slices) }
  }

  private func beginActiveRefresh(_ slices: Set<GitRepositoryRefreshSlice>) {
    for slice in slices {
      activeRefreshSliceCounts[slice, default: 0] += 1
    }
    activeRefreshSlices = Set(activeRefreshSliceCounts.keys)
  }

  private func endActiveRefresh(_ slices: Set<GitRepositoryRefreshSlice>) {
    for slice in slices {
      let remaining = (activeRefreshSliceCounts[slice] ?? 1) - 1
      activeRefreshSliceCounts[slice] = remaining > 0 ? remaining : nil
    }
    activeRefreshSlices = Set(activeRefreshSliceCounts.keys)
  }

  private func apply(
    _ result: GitRepositoryResolution,
    target: GitFocusedRepoTarget,
    requestID: GitRequestID,
    contextGeneration: Int,
    previousRepositoryID: GitRepositoryID?,
    cachedModel: GitRepositoryStoreModel?
  ) -> Bool {
    guard
      !isClosed,
      currentRequestID == requestID,
      self.contextGeneration == contextGeneration,
      self.target?.hasSameRetargetIdentity(as: target) == true
    else {
      traceState(.stale, target: target, requestID: requestID, repoRoot: result.repoRoot)
      return false
    }

    guard
      result.availability.state == .available,
      let repositoryID = result.repositoryID,
      result.repoRoot != nil
    else {
      let reason =
        result.error?.focusedRepoUnavailableReason
        ?? result.availability.reason?.focusedRepoUnavailableReason
        ?? .repoUnavailable
      currentRequestID = nil
      commitDraft = ""
      isRetargeting = false
      state = .unavailable(
        GitFocusedRepoUnavailableState(
          reason: reason,
          target: target,
          requestID: requestID,
          diagnosticCode: result.error?.diagnosticCode ?? reason.rawValue
        )
      )
      traceState(.unavailable(reason), target: target, requestID: requestID, repoRoot: nil)
      return false
    }

    currentRequestID = nil
    isRetargeting = false
    let canonicalRepoRoot = repositoryID.root
    if previousRepositoryID != repositoryID {
      commitDraft = commitDraftsByRepository[repositoryID] ?? ""
    }
    let cachedSnapshot = cachedModel.flatMap { model in
      let snapshot = model.lastKnownGoodSnapshot ?? model.currentSnapshot
      return snapshot.availability.state == .available ? snapshot : nil
    }
    let retainedSnapshot =
      previousRepositoryID == repositoryID
      ? state.resolvedContext?.snapshot
      : nil
    repositoryModel = cachedModel ?? (previousRepositoryID == repositoryID ? repositoryModel : nil)
    let context = GitFocusedRepoContext(
      workspaceID: target.workspaceID,
      workspaceTabID: target.workspaceTabID,
      sourcePaneContentID: target.sourcePaneContentID,
      sourcePaneTitle: target.sourcePaneTitle,
      sourcePaneIndex: target.sourcePaneIndex,
      localCWD: target.localCWD,
      cwdSource: target.cwdSource,
      terminalProviderGeneration: target.terminalProviderGeneration,
      repositoryID: repositoryID,
      repoRoot: canonicalRepoRoot,
      pathKind: result.pathKind.map(GitFocusedRepoPathKind.init),
      snapshot: cachedSnapshot ?? retainedSnapshot,
      resolvedAt: Date(),
      requestID: requestID,
      contextGeneration: contextGeneration
    )
    state = .resolved(context)
    lastInlineFailure = uncertainFailuresByRepository[repositoryID]
    reconcileNativePresentation(with: context.snapshot)
    traceState(.resolved, target: target, requestID: requestID, repoRoot: context.repoRoot)
    traceAction(
      "git.sidebar.retarget_resolved",
      actionID: "git.refresh",
      rowPath: nil,
      retargetKind: previousRepositoryID == repositoryID ? "same_root" : "root_switch",
      cacheHit: cachedSnapshot != nil,
      retainedStaleData: retainedSnapshot != nil
    )
    return true
  }

  private func applyRefreshOutcome(
    _ outcome: GitRepositoryRefreshOutcome,
    contextGeneration: Int,
    userAction: RefreshKind,
    slices: Set<GitRepositoryRefreshSlice>
  ) {
    guard executionBundle.map({ executionRuntime?.isCurrent($0) ?? true }) ?? true,
      let context = state.resolvedContext,
      context.contextGeneration == contextGeneration,
      outcome.request.repositoryID == context.repositoryID
    else {
      traceAction(
        "git.sidebar.stale_result_discarded",
        actionID: "git.refresh",
        rowPath: nil,
        refreshSlices: slices,
        staleResultReason: "context_mismatch"
      )
      return
    }

    if let error = outcome.error, error.code == .staleResult {
      traceAction(
        "git.sidebar.stale_result_discarded",
        actionID: "git.refresh",
        rowPath: nil,
        refreshSlices: slices,
        staleResultReason: "service_stale_result"
      )
      return
    }
    if let error = outcome.error {
      repositoryModel = outcome.model ?? repositoryModel
      traceAction(
        "git.sidebar.slice_refresh_failed",
        actionID: "git.refresh",
        rowPath: nil,
        diagnosticCode: error.diagnosticCode,
        refreshSlices: slices
      )
      if let retainedSnapshot = outcome.snapshot ?? context.snapshot {
        state = .resolved(context.replacingSnapshot(retainedSnapshot))
        reconcileNativePresentation(with: retainedSnapshot)
      } else if error.operationFamily == .status || error.operationFamily == .refresh {
        state = .refreshFailed(context: context, error: error)
      }
      if case .manual = userAction {
        setFailure(
          actionID: "git.refresh",
          eventType: "git.refresh.failed",
          diagnosticCode: error.diagnosticCode,
          message: "Git refresh failed.",
          context: context,
          rowPath: nil
        )
      }
      return
    }
    guard let snapshot = outcome.snapshot else {
      return
    }
    let updated = context.replacingSnapshot(snapshot)
    state = .resolved(updated)
    repositoryModel = outcome.model
    reconcileNativePresentation(with: snapshot)
    switch userAction {
    case .manual, .mutation:
      lastInlineFailure = nil
    case .automatic, .history:
      if lastInlineFailure?.actionID == "git.refresh"
        || ["git_mutation_refresh_failed", "git_outcome_uncertain"].contains(lastInlineFailure?.diagnosticCode ?? "") {
        lastInlineFailure = nil
      }
    }
    uncertainFailuresByRepository[context.repositoryID] = nil
    traceAction(
      "git.sidebar.snapshot_refreshed",
      actionID: "git.refresh",
      rowPath: nil,
      refreshSlices: slices
    )
  }

  func publishMutationRequested(_ mutation: GitFocusedRepoMutation) {
    lastInlineFailure = nil
    traceAction(
      "\(mutation.actionID.rawValue).requested",
      actionID: mutation.actionID,
      rowPath: mutation.rowPath,
      mutation: mutation
    )
  }

  func mutationIsCurrent(_ mutation: GitFocusedRepoMutation) -> Bool {
    mutationCoordinator.contextIsCurrent(mutation, currentContext: state.resolvedContext)
  }

  func clearSubmittedCommitDraft(_ mutation: GitFocusedRepoMutation) {
    guard case .commit(let commit) = mutation, let submitted = commit.submittedDraft,
      submitted.trimmingCharacters(in: .whitespacesAndNewlines) == commit.message,
      commitDraftsByRepository[commit.context.repositoryID] == submitted else { return }
    commitDraftsByRepository[commit.context.repositoryID] = ""
    if state.resolvedContext?.repositoryID == commit.context.repositoryID { commitDraft = "" }
  }

  func publishSuccessfulMutation(_ mutation: GitFocusedRepoMutation) {
    clearSubmittedCommitDraft(mutation)
    if case .hunk = mutation { return }
    if case .commit(let value) = mutation, value.amend { return }
    traceAction(
      "\(mutation.actionID.rawValue).succeeded",
      actionID: mutation.actionID,
      rowPath: mutation.rowPath,
      mutation: mutation
    )
  }

  func refreshAfterMutation(
    _ mutation: GitFocusedRepoMutation,
    completion: GitOperationCompletion
  ) async {
    let effect = GitRefreshRoutingPolicy.effect(
      for: completion.refreshDomains,
      operationID: mutation.operationID,
      operationFamily: mutation.operationFamily
    )
    if let coordinatedRefresh {
      let receipt = try? GitSidebarRefreshReceipt(
        workspaceID: mutation.context.workspaceID,
        workspaceTabID: mutation.context.workspaceTabID,
        sourcePaneContentID: mutation.context.sourcePaneContentID,
        resolvedContextGeneration: mutation.context.contextGeneration,
        terminalProviderGeneration: mutation.context.terminalProviderGeneration,
        repositoryID: mutation.context.repositoryID,
        repoRoot: mutation.context.repoRoot
      )
      let acceptance = await coordinatedRefresh(mutation.context.repositoryID, effect, receipt, { _ in })
      if !acceptance.accepted, acceptance != .superseded {
        publishMutationRefreshFailure(mutation, completion: completion)
      }
      return
    }
    let materializedSlices: Set<GitRepositoryRefreshSlice> =
      selectedPanelTab == .history ? [.history, .stash] : []
    let slices = effect.requestedSlices(materializedSlices: materializedSlices)
    guard slices.isEmpty == false else { return }
    let refreshed = await refreshSnapshot(
      kind: .mutation(mutation.operationID),
      operationID: mutation.operationID,
      slices: slices
    )
    if !refreshed { publishMutationRefreshFailure(mutation, completion: completion) }
  }

  private func publishMutationRefreshFailure(_ mutation: GitFocusedRepoMutation, completion: GitOperationCompletion) {
    guard mutationIsCurrent(mutation) else { return }
    if case .failed = completion.commandStartedDisposition { return }
    let message = "Git completed the operation, but the panel could not refresh."
    setFailure(actionID: mutation.actionID, eventType: "git.mutation.refresh_failed",
      diagnosticCode: "git_mutation_refresh_failed", message: message, context: mutation.context,
      rowPath: mutation.rowPath,
      recovery: "Refresh Git status to see the result. Do not repeat the operation.")
    traceAction("git.mutation.refresh_failed", actionID: mutation.actionID,
      rowPath: mutation.rowPath, diagnosticCode: "git_mutation_refresh_failed")
  }

  func matches(_ receipt: GitSidebarRefreshReceipt) -> Bool {
    guard let context = state.resolvedContext else { return false }
    return receipt.workspaceID == context.workspaceID
      && receipt.workspaceTabID == context.workspaceTabID
      && receipt.sourcePaneContentID == context.sourcePaneContentID
      && receipt.resolvedContextGeneration == context.contextGeneration
      && receipt.terminalProviderGeneration == context.terminalProviderGeneration
      && receipt.repositoryID == context.repositoryID
      && receipt.repoRoot == context.repoRoot
  }

  func publishCoordinatedRefresh(
    _ outcome: GitRepositoryRefreshOutcome,
    receipt: GitSidebarRefreshReceipt,
    effect: GitRepositoryRefreshEffect,
    slices: Set<GitRepositoryRefreshSlice>
  ) {
    guard matches(receipt) else { return }
    let userAction: RefreshKind
    if effect.triggers.contains(.manual) {
      userAction = .manual
    } else if effect.triggers.contains(.mutation), let operationID = effect.operationIDs.first {
      userAction = .mutation(operationID)
    } else {
      userAction = .automatic
    }
    applyRefreshOutcome(
      outcome,
      contextGeneration: receipt.resolvedContextGeneration,
      userAction: userAction,
      slices: slices
    )
  }

  func requestCoordinatedRefresh(
    effect: GitRepositoryRefreshEffect,
    originatingPresentationGeneration: Int? = nil,
    originatingReceipt: GitSidebarRefreshReceipt? = nil,
    onResolvedSlices: @escaping GitFocusedRepoRefreshResolution = { _ in }
  ) async -> GitFocusedRepoRefreshAcceptance {
    guard let coordinatedRefresh else {
      return .unavailable
    }
    let receipt: GitSidebarRefreshReceipt
    if let originatingReceipt {
      receipt = originatingReceipt
    } else if let context = state.resolvedContext,
      let currentReceipt = try? GitSidebarRefreshReceipt(
        workspaceID: context.workspaceID,
        workspaceTabID: context.workspaceTabID,
        sourcePaneContentID: context.sourcePaneContentID,
        resolvedContextGeneration: context.contextGeneration,
        terminalProviderGeneration: context.terminalProviderGeneration,
        repositoryID: context.repositoryID,
        repoRoot: context.repoRoot
      )
    {
      receipt = currentReceipt
    } else {
      return .unavailable
    }
    let originatingPresentationWasCurrent =
      originatingPresentationGeneration.map { nativePresentation.generation == $0 } ?? true
    let originatingReceiptWasCurrent = matches(receipt)
    let resolveSlicesIfCurrent: GitFocusedRepoRefreshResolution = { [weak self] slices in
      guard self?.matches(receipt) == true else { return }
      onResolvedSlices(slices)
    }
    let acceptance = await coordinatedRefresh(
      receipt.repositoryID,
      effect,
      receipt,
      resolveSlicesIfCurrent
    )
    guard originatingPresentationWasCurrent, originatingReceiptWasCurrent else {
      return .superseded
    }
    return acceptance
  }

  func publishFailedMutation(
    _ mutation: GitFocusedRepoMutation,
    error: GitContractError
  ) {
    setFailure(
      actionID: mutation.actionID,
      eventType: "\(mutation.actionID.rawValue).failed",
      diagnosticCode: error.diagnosticCode,
      message: GitDiagnosticText.domainMessage(error.message),
      context: mutation.context,
      rowPath: mutation.rowPath,
      recovery: error.diagnosticCode == "git_outcome_uncertain"
        ? "Refresh Git status and inspect the result before another operation."
        : "Resolve the reported issue, refresh Git status, and retry.",
      activityMessage: error.diagnosticCode == "git_outcome_uncertain"
        ? "Git completion is uncertain. Refresh repository state before another operation."
        : mutation.failureMessage,
      mutation: mutation
    )
    if case .hunk = mutation { return }
    if case .commit(let value) = mutation, value.amend { return }
    traceAction(
      "\(mutation.actionID.rawValue).failed",
      actionID: mutation.actionID,
      rowPath: mutation.rowPath,
      diagnosticCode: error.diagnosticCode,
      mutation: mutation
    )
  }

  func publishStaleMutation(_ mutation: GitFocusedRepoMutation) {
    traceAction(
      "\(mutation.actionID.rawValue).stale_result_discarded",
      actionID: mutation.actionID,
      rowPath: mutation.rowPath,
      mutation: mutation
    )
  }

  func updateStashInlineFailure(_ failure: GitFocusedRepoInlineFailure?) {
    if let failure, failure.diagnosticCode == "git_outcome_uncertain", let id = state.resolvedContext?.repositoryID {
      uncertainFailuresByRepository[id] = failure
    }
    lastInlineFailure = failure
  }

  private func setFailure(
    actionID: ActionID,
    eventType: String,
    diagnosticCode: String,
    message: String,
    context: GitFocusedRepoContext,
    rowPath: String?,
    recovery: String = "Refresh Git status and retry.",
    activityMessage: String? = nil,
    mutation: GitFocusedRepoMutation? = nil
  ) {
    lastInlineFailure = GitFocusedRepoInlineFailure(
      actionID: actionID,
      diagnosticCode: diagnosticCode,
      message: message,
      recovery: recovery
    )
    if diagnosticCode == "git_outcome_uncertain" {
      uncertainFailuresByRepository[context.repositoryID] = lastInlineFailure
    }
    if case .hunk = mutation { return } // Recorded once by recordMutationActivity, independently of presentation.
    if case .commit(let value) = mutation, value.amend { return }
    let isReadbackFailure = eventType == "git.mutation.refresh_failed"
    guard context.repositoryID.endpoint == .local || actionID == "git.refresh" || isReadbackFailure else { return }
    let activityText = context.repositoryID.endpoint == .local || isReadbackFailure
      ? (activityMessage ?? message) : "Git operation failed."
    recordActivity?(
      ActivityEventDraft(
        category: .git,
        eventType: eventType,
        severity: .error,
        status: .failed,
        summary: activityText,
        message: activityText,
        actionID: actionID,
        diagnosticCode: diagnosticCode,
        recovery: diagnosticCode == "git_outcome_uncertain" ? .needsUserAction : .retryable,
        attentionState: .unread,
        context: ActivityEventContext(
          workspaceID: context.workspaceID,
          workspaceTabID: context.workspaceTabID,
          paneID: context.sourcePaneContentID,
          repoPath: context.repositoryID.endpoint == .local ? displayPath(context.repoRoot) : nil,
          scopeType: .panel,
          scopeID: PanelModeID.git.rawValue
        ),
        metadata: [
          "repo_root": context.repositoryID.endpoint == .local ? .string(displayPath(context.repoRoot)) : .null,
          "request_id": .string(context.requestID.rawValue),
          "operation_id": mutation.map { .string($0.operationID.rawValue) } ?? .null,
          "context_generation": .number(Double(context.contextGeneration)),
          "file_path": context.repositoryID.endpoint == .local ? rowPath.map { .string(String($0.prefix(160))) } ?? .null : .null,
        ]
      )
    )
  }


}

extension GitFocusedRepoContext {
  fileprivate func replacingSnapshot(_ snapshot: GitRepositorySnapshot?) -> GitFocusedRepoContext {
    GitFocusedRepoContext(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      sourcePaneContentID: sourcePaneContentID,
      sourcePaneTitle: sourcePaneTitle,
      sourcePaneIndex: sourcePaneIndex,
      localCWD: localCWD,
      cwdSource: cwdSource,
      terminalProviderGeneration: terminalProviderGeneration,
      repositoryID: repositoryID,
      repoRoot: repoRoot,
      pathKind: pathKind,
      snapshot: snapshot,
      resolvedAt: resolvedAt,
      requestID: requestID,
      contextGeneration: contextGeneration
    )
  }
}
