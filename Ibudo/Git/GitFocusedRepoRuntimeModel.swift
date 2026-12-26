import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import Observation

enum GitFocusedRepoAdoption {
  case adopted, superseded, retarget
}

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
  var scopeData = GitFocusedRepoScopeData()
  var uncertainFailuresByRepository: [GitRepositoryID: GitFocusedRepoInlineFailure] = [:]
  var executionBundle: GitRepositoryServiceBundle?
  var repositoryCandidates: [GitRepositoryID] = []
  var discoveryContext: GitRepositoryDiscoveryContext?
  @ObservationIgnored var executionRuntime: GitRepositoryExecutionRuntime?
  var remoteSyncProjection: GitPanelRemoteSyncProjection?

  @ObservationIgnored private let resolver: GitFocusedRepoRuntimeResolver
  @ObservationIgnored private let cacheLookup: GitFocusedRepoRuntimeCacheLookup
  @ObservationIgnored private let refresher: GitFocusedRepoRuntimeRefresher
  @ObservationIgnored let coordinatedRefresh: GitFocusedRepoCoordinatedRefresh?
  @ObservationIgnored let beginCoordinatedMutation: GitFocusedRepoCoordinatedMutationBoundary?
  @ObservationIgnored let endCoordinatedMutation: GitFocusedRepoCoordinatedMutationBoundary?
  @ObservationIgnored let mutationCoordinator: GitFocusedRepoMutationCoordinator
  @ObservationIgnored let traceRecorder: RuntimeTraceRecorder?
  @ObservationIgnored let recordActivity: GitFocusedRepoRuntimeActivityRecorder?
  @ObservationIgnored var target: GitFocusedRepoTarget?
  @ObservationIgnored private var currentRequestID: GitRequestID?
  @ObservationIgnored var contextGeneration = 0
  /// Counts `retargetAndResolve` calls, so a slow same-repository check can tell it was superseded.
  @ObservationIgnored private var requestSequence = 0
  /// The pane that started the current target (see `sidebarReceipt(for:)`).
  @ObservationIgnored var receiptOrigin: (pane: PaneContentID, providerGeneration: UInt64?)?
  @ObservationIgnored let memory: GitPanelTabMemory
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
    recordActivity: GitFocusedRepoRuntimeActivityRecorder?,
    memory: GitPanelTabMemory = GitPanelTabMemory()
  ) {
    self.memory = memory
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

  /// Keeps the repository on screen while its SSH connection is down. With no target and
  /// `isRetargeting`, nothing acts on it and the next connection resolves it again.
  func holdDisconnected() {
    guard target != nil || !isRetargeting, let context = state.resolvedContext else { return }
    target = nil
    currentRequestID = nil
    executionRuntime?.publish(nil, for: workspaceTabID)
    activeRefreshSlices = []
    activeRefreshSliceCounts = [:]
    detachBranchProjection()
    projectRemoteSync(nil)
    isRetargeting = true
    state = .refreshFailed(context: context, error: Self.executionUnavailableError)
    traceState(.unavailable(.remoteGitUnavailable), target: nil, requestID: nil, repoRoot: nil)
  }

  /// An SSH session can end before the pane stops reporting its folder.
  private func keepsShownRepository(
    after result: GitRepositoryResolution, for target: GitFocusedRepoTarget
  ) -> Bool {
    guard result.error?.focusedRepoUnavailableReason == .remoteGitUnavailable,
      let shown = state.resolvedContext
    else { return false }
    return shown.sourcePaneContentID == target.sourcePaneContentID
      && shown.repositoryID.endpoint == target.endpoint && shown.localCWD == target.localCWD
  }

  private static let executionUnavailableError = GitContractError(
    code: .remoteGitUnavailable, diagnosticCode: "git_execution_unavailable",
    retrySuitability: .retryable, message: "Repository execution is unavailable.")

  func close() {
    isClosed = true
    target = nil
    currentRequestID = nil
    mutationCoordinator.reset()
    uncertainFailuresByRepository = [:]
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

  var commitDraft: String {
    state.resolvedContext.flatMap { memory.commitDrafts[$0.repositoryID] } ?? ""
  }

  func updateCommitDraft(_ draft: String) {
    if let repositoryID = state.resolvedContext?.repositoryID {
      memory.commitDrafts[repositoryID] = draft
    }
  }

  var selectedPanelTab: GitFocusedRepoPanelTab {
    _ = panelPresentationRevision
    guard let repositoryID = state.resolvedContext?.repositoryID else {
      return .diff
    }
    return memory.selectedTabs[repositoryID] ?? .diff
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
    return state.resolvedContext.flatMap { memory.selectedPaths[$0.repositoryID] }
  }

  var expandedPanelNodeIDs: Set<String>? {
    _ = panelPresentationRevision
    return state.resolvedContext.flatMap { memory.expandedNodeIDs[$0.repositoryID] }
  }

  var panelScrollAnchor: String? {
    _ = panelPresentationRevision
    return state.resolvedContext.flatMap { memory.scrollAnchors[$0.repositoryID] }
  }

  func selectPanelTab(_ tab: GitFocusedRepoPanelTab) {
    guard let repositoryID = state.resolvedContext?.repositoryID else {
      return
    }
    if memory.selectedTabs[repositoryID] != tab {
      panelPresentationRevision += 1
    }
    memory.selectedTabs[repositoryID] = tab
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
    if memory.selectedPaths[repositoryID] != path {
      panelPresentationRevision += 1
    }
    memory.selectedPaths[repositoryID] = path
  }

  func setExpandedPanelNodeIDs(_ nodeIDs: Set<String>) {
    guard let repositoryID = state.resolvedContext?.repositoryID else {
      return
    }
    if memory.expandedNodeIDs[repositoryID] != nodeIDs {
      panelPresentationRevision += 1
    }
    memory.expandedNodeIDs[repositoryID] = nodeIDs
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
    if memory.scrollAnchors[repositoryID] != anchor {
      panelPresentationRevision += 1
    }
    memory.scrollAnchors[repositoryID] = anchor
  }

  /// Focus moving to another pane of the repository on screen keeps the panel as it is, even when
  /// that pane shows another folder of it. The new folder is resolved beside the current state, so
  /// nothing resets when it turns out to be the same repository; a different one retargets.
  func adoptsSameLocalRepository(
    _ target: GitFocusedRepoTarget, sequence: Int
  ) async -> GitFocusedRepoAdoption {
    guard let current = self.target, !isRetargeting, let context = state.resolvedContext,
      context.repositoryID.endpoint == .local,
      current.endpoint == target.endpoint, current.executionID == target.executionID,
      current.workspaceID == target.workspaceID, current.workspaceTabID == target.workspaceTabID,
      current.sourcePaneContentID != target.sourcePaneContentID
    else { return .retarget }
    let generation = contextGeneration
    let requestID = GitRequestID(UUID().uuidString)
    var discovery: GitRepositoryDiscoveryResult?
    let resolvedID: GitRepositoryID?
    if let executionRuntime {
      discovery = try? await executionRuntime.resolveForRead(target, requestID: requestID).discovery
      resolvedID = discovery?.selectedRepositoryID
    } else {
      resolvedID = await resolver(target.localCWD, requestID).repositoryID
    }
    // A newer call or any other change to the model owns the target now: drop this one entirely.
    guard sequence == requestSequence, !isClosed, contextGeneration == generation,
      !isRetargeting, self.target == current
    else { return .superseded }
    guard resolvedID == context.repositoryID else { return .retarget }
    self.target = target
    if let discovery {
      repositoryCandidates = discovery.repositories
      discoveryContext = discovery.context
      executionRuntime?.adoptDiscovery(discovery, for: target)
    }
    if let updated = stateUpdatingSourceMetadata(from: target) { state = updated }
    return .adopted
  }

  func retargetAndResolve(
    _ target: GitFocusedRepoTarget, selecting repositoryID: GitRepositoryID? = nil
  ) async -> Bool {
    requestSequence += 1
    let sequence = requestSequence
    isClosed = false
    workspaceID = target.workspaceID
    workspaceTabID = target.workspaceTabID

    if let currentTarget = self.target, currentTarget.hasSameRetargetIdentity(as: target) {
      self.target = target
      if let updated = stateUpdatingSourceMetadata(from: target) {
        state = updated
      }
      return false
    }

    if repositoryID == nil {
      switch await adoptsSameLocalRepository(target, sequence: sequence) {
      case .adopted, .superseded: return false
      case .retarget: break
      }
    }

    let retainedExecution =
      repositoryID == nil && self.target != nil && !isRetargeting && state.resolvedContext != nil
      ? executionRuntime?.retainedExecution(for: target, using: executionBundle) : nil
    #if DEBUG
      traceRetargetDifference(from: self.target, to: target)
    #endif
    let previousRepositoryID = state.resolvedContext?.repositoryID
    self.target = target
    receiptOrigin = (target.sourcePaneContentID, target.terminalProviderGeneration)
    contextGeneration += 1
    detachBranchProjection()
    mutationCoordinator.reset()
    lastInlineFailure = nil
    activeRefreshSlices = []
    activeRefreshSliceCounts = [:]
    stashOperationState.reset()
    let requestID = GitRequestID(UUID().uuidString)
    currentRequestID = requestID
    isRetargeting = retainedExecution == nil && state.resolvedContext != nil
    projectRemoteSync(nil)
    if !isRetargeting && retainedExecution == nil && !isRechecking(target) {
      state = .resolving(target: target, requestID: requestID)
    }
    traceState(.resolving, target: target, requestID: requestID, repoRoot: nil)

    let result: GitRepositoryResolution
    var execution: GitFocusedRepositoryExecution?
    if let retainedExecution, let repositoryID = retainedExecution.discovery.selectedRepositoryID {
      execution = retainedExecution
      result = .resolved(
        repositoryID: repositoryID, originalPath: target.localCWD,
        pathKind: state.resolvedContext?.pathKind.flatMap {
          GitRepositoryResolvedPathKind(rawValue: $0.rawValue)
        })
    } else if let executionRuntime {
      do {
        execution = try await executionRuntime.resolve(
          target, selecting: repositoryID, requestID: requestID)
        if let repositoryID = execution?.discovery.selectedRepositoryID {
          let pathKind: GitRepositoryResolvedPathKind?
          if execution?.bundle?.serverBinding != nil {
            pathKind =
              GitRepositoryPath.lexicalRoot(target.localCWD) == repositoryID.root
              ? .repositoryRoot : nil
          } else if repositoryID.endpoint == .local {
            var directory: ObjCBool = false
            _ = FileManager.default.fileExists(atPath: target.localCWD, isDirectory: &directory)
            pathKind =
              GitRepositoryPath.canonicalRoot(target.localCWD) == repositoryID.root
              ? .repositoryRoot : (directory.boolValue ? .directory : .file)
          } else {
            pathKind = nil
          }
          result = .resolved(
            repositoryID: repositoryID, originalPath: target.localCWD,
            pathKind: pathKind)
        } else {
          result = .unavailable(
            error: execution?.discovery.error
              ?? GitContractError(
                code: .notARepository, diagnosticCode: "git_not_a_repository",
                retrySuitability: .retryable, message: "No repository found."))
        }
      } catch {
        result = .unavailable(error: Self.executionUnavailableError)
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
    if keepsShownRepository(after: result, for: target) {
      holdDisconnected()
      return false
    }
    if repositoryID != nil, let resolvedRepositoryID = result.repositoryID {
      memory.selectedTabs[resolvedRepositoryID] = selectedPanelTab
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

  /// Drops a resolve in flight, whose late answer must not apply.
  func discardResolve() {
    requestSequence += 1
    // With the target kept, the next reconcile would take the unfinished folder as resolved.
    if state.resolvedContext == nil || currentRequestID != nil { target = nil }
    currentRequestID = nil
    isRetargeting = false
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

  func historyRefreshSlices(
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
      isRetargeting = false
      resetNativePresentation()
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
    let cachedSnapshot = cachedModel.flatMap { model in
      let snapshot = model.lastKnownGoodSnapshot ?? model.currentSnapshot
      return snapshot.availability.state == .available ? snapshot : nil
    }
    let retainedSnapshot =
      previousRepositoryID == repositoryID
      ? state.resolvedContext?.snapshot
      : nil
    repositoryModel = cachedModel ?? (previousRepositoryID == repositoryID ? repositoryModel : nil)
    let retainedContentChanges =
      previousRepositoryID == repositoryID ? state.resolvedContext?.contentChanges : nil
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
      contextGeneration: contextGeneration,
      contentChanges: retainedContentChanges ?? GitContentChangeLog()
    )
    state = .resolved(context)
    lastInlineFailure = uncertainFailuresByRepository[repositoryID]
    // The commit and stash rows act on the context they were made for.
    resetNativePresentation()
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

  /// A discarded refresh may have seen files change that no later scoped refresh names.
  func recordDiscardedRefresh(slices: Set<GitRepositoryRefreshSlice>) {
    state = stateRecordingContentChange(.all, slices: slices)
  }

  func applyRefreshOutcome(
    _ outcome: GitRepositoryRefreshOutcome,
    contextGeneration: Int,
    userAction: RefreshKind,
    slices: Set<GitRepositoryRefreshSlice>,
    changedPaths: GitChangedPaths = .all
  ) {
    guard executionBundle.map({ executionRuntime?.isCurrent($0) ?? true }) ?? true,
      let resolvedContext = state.resolvedContext,
      resolvedContext.contextGeneration == contextGeneration,
      outcome.request.repositoryID == resolvedContext.repositoryID
    else {
      recordDiscardedRefresh(slices: slices)
      traceAction(
        "git.sidebar.stale_result_discarded",
        actionID: "git.refresh",
        rowPath: nil,
        refreshSlices: slices,
        staleResultReason: "context_mismatch"
      )
      return
    }
    state = stateRecordingContentChange(changedPaths, slices: slices)
    let context = state.resolvedContext ?? resolvedContext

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
        || ["git_mutation_refresh_failed", "git_outcome_uncertain"].contains(
          lastInlineFailure?.diagnosticCode ?? "")
      {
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
      memory.commitDrafts[commit.context.repositoryID] == submitted
    else { return }
    memory.commitDrafts[commit.context.repositoryID] = ""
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
      let receipt = sidebarReceipt(for: mutation.context)
      let acceptance = await coordinatedRefresh(
        mutation.context.repositoryID, effect, receipt, { _ in })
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

  private func publishMutationRefreshFailure(
    _ mutation: GitFocusedRepoMutation, completion: GitOperationCompletion
  ) {
    guard mutationIsCurrent(mutation) else { return }
    if case .failed = completion.commandStartedDisposition { return }
    let message = "Git completed the operation, but the panel could not refresh."
    setFailure(
      actionID: mutation.actionID, eventType: "git.mutation.refresh_failed",
      diagnosticCode: "git_mutation_refresh_failed", message: message, context: mutation.context,
      rowPath: mutation.rowPath,
      recovery: "Refresh Git status to see the result. Do not repeat the operation.")
    traceAction(
      "git.mutation.refresh_failed", actionID: mutation.actionID,
      rowPath: mutation.rowPath, diagnosticCode: "git_mutation_refresh_failed")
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
    if let failure, failure.diagnosticCode == "git_outcome_uncertain",
      let id = state.resolvedContext?.repositoryID
    {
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
    // Recorded once by recordMutationActivity, independently of presentation.
    if case .hunk = mutation { return }
    if case .commit(let value) = mutation, value.amend { return }
    let isReadbackFailure = eventType == "git.mutation.refresh_failed"
    guard context.repositoryID.endpoint == .local || actionID == "git.refresh" || isReadbackFailure
    else { return }
    let activityText =
      context.repositoryID.endpoint == .local || isReadbackFailure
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
          "repo_root": context.repositoryID.endpoint == .local
            ? .string(displayPath(context.repoRoot)) : .null,
          "request_id": .string(context.requestID.rawValue),
          "operation_id": mutation.map { .string($0.operationID.rawValue) } ?? .null,
          "context_generation": .number(Double(context.contextGeneration)),
          "file_path": context.repositoryID.endpoint == .local
            ? rowPath.map { .string(String($0.prefix(160))) } ?? .null : .null,
        ]
      )
    )
  }

}
