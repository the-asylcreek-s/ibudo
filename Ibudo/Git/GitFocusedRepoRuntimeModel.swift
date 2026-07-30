import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import Observation

typealias GitFocusedRepoRuntimeResolver =
  @Sendable (String, GitRequestID) async -> GitRepositoryResolution
typealias GitFocusedRepoRuntimeRefresher =
  @Sendable (GitFocusedRepoRuntimeRefreshRequest) async -> GitRepositoryRefreshOutcome
typealias GitFocusedRepoRuntimeCacheLookup =
  @Sendable (String) async -> GitRepositoryStoreModel?
typealias GitFocusedRepoRefreshResolution =
  @MainActor @Sendable (Set<GitRepositoryRefreshSlice>) -> Void
typealias GitFocusedRepoCoordinatedRefresh =
  @MainActor @Sendable (
    GitRepositoryID,
    GitRepositoryRefreshEffect,
    GitSidebarRefreshReceipt?,
    GitFocusedRepoRefreshResolution
  ) async -> GitFocusedRepoRefreshAcceptance

struct GitFocusedRepoRefreshAcceptance: Sendable, Equatable {
  let accepted: Bool
  let diagnosticCode: String?

  static let unavailable = GitFocusedRepoRefreshAcceptance(
    accepted: false,
    diagnosticCode: "git_refresh_not_accepted"
  )

  static let superseded = GitFocusedRepoRefreshAcceptance(
    accepted: false,
    diagnosticCode: "git_stash_action_superseded"
  )
}

@MainActor
private final class GitFocusedRepoRefreshResolutionState {
  var slices: Set<GitRepositoryRefreshSlice> = []
}

enum GitFocusedRepoPanelTab: String, Sendable, Codable, Equatable {
  case changes
  case history
}

struct GitFocusedRepoRuntimeRefreshRequest: Sendable, Equatable {
  let repoRoot: String
  let slices: Set<GitRepositoryRefreshSlice>
  let operationID: GitOperationID?
  let workspaceID: WorkspaceID
  let workspaceTabID: WorkspaceTabID
  let sourcePaneContentID: PaneContentID
  let panelMode: PanelModeID
  let diffSource: String?
}

@MainActor
@Observable
final class GitFocusedRepoRuntimeModel {
  private(set) var workspaceID: WorkspaceID
  private(set) var workspaceTabID: WorkspaceTabID
  private(set) var state: GitFocusedRepoState = .unavailable(
    GitFocusedRepoUnavailableState(reason: .noTerminalContext)
  ) { didSet { reconcileBranchPaletteRevision() } }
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
  var nativeHistoryTargets: [GitFocusedRepoHistoryActionTarget] = []
  var nativeStashTargets: [GitFocusedRepoStashActionTarget] = []

  @ObservationIgnored private let resolver: GitFocusedRepoRuntimeResolver
  @ObservationIgnored private let cacheLookup: GitFocusedRepoRuntimeCacheLookup
  @ObservationIgnored private let refresher: GitFocusedRepoRuntimeRefresher
  @ObservationIgnored private let coordinatedRefresh: GitFocusedRepoCoordinatedRefresh?
  @ObservationIgnored let mutationCoordinator: GitFocusedRepoMutationCoordinator
  @ObservationIgnored private let traceRecorder: RuntimeTraceRecorder?
  @ObservationIgnored private let recordActivity: GitFocusedRepoRuntimeActivityRecorder?
  @ObservationIgnored private var target: GitFocusedRepoTarget?
  @ObservationIgnored private var currentRequestID: GitRequestID?
  @ObservationIgnored private var contextGeneration = 0
  @ObservationIgnored private var commitDraftsByRepoRoot: [String: String] = [:]
  @ObservationIgnored private var selectedTabsByRepoRoot: [String: GitFocusedRepoPanelTab] = [:]
  @ObservationIgnored private var selectedPathsByRepoRoot: [String: String] = [:]
  @ObservationIgnored private var expandedNodeIDsByRepoRoot: [String: Set<String>] = [:]
  @ObservationIgnored private var customizedExpansionRepoRoots: Set<String> = []
  @ObservationIgnored private var scrollAnchorsByRepoRoot: [String: String] = [:]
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
    state = .unavailable(GitFocusedRepoUnavailableState(reason: reason))
    traceState(.unavailable(reason), target: nil, requestID: nil, repoRoot: nil)
  }

  func close() {
    isClosed = true
    target = nil
    currentRequestID = nil
    mutationCoordinator.reset()
    commitDraft = ""
    commitDraftsByRepoRoot = [:]
    selectedTabsByRepoRoot = [:]
    selectedPathsByRepoRoot = [:]
    expandedNodeIDsByRepoRoot = [:]
    customizedExpansionRepoRoots = []
    scrollAnchorsByRepoRoot = [:]
    lastInlineFailure = nil
    isRetargeting = false
    repositoryModel = nil
    activeRefreshSlices = []
    activeRefreshSliceCounts = [:]
    stashOperationState.reset()
    detachBranchProjection()
    resetNativePresentation()
    state = .unavailable(GitFocusedRepoUnavailableState(reason: .noTerminalContext))
  }

  #if DEBUG
    func replaceStateForTesting(_ state: GitFocusedRepoState) {
      self.state = state
    }
  #endif

  func updateCommitDraft(_ draft: String) {
    commitDraft = draft
    if let repoRoot = state.resolvedContext?.repoRoot {
      commitDraftsByRepoRoot[repoRoot] = draft
    }
  }

  var selectedPanelTab: GitFocusedRepoPanelTab {
    _ = panelPresentationRevision
    guard let repoRoot = state.resolvedContext?.repoRoot else {
      return .changes
    }
    return selectedTabsByRepoRoot[repoRoot] ?? .changes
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
    return state.resolvedContext.flatMap { selectedPathsByRepoRoot[$0.repoRoot] }
  }

  var expandedPanelNodeIDs: Set<String>? {
    _ = panelPresentationRevision
    guard let repoRoot = state.resolvedContext?.repoRoot,
      customizedExpansionRepoRoots.contains(repoRoot)
    else {
      return nil
    }
    return expandedNodeIDsByRepoRoot[repoRoot] ?? []
  }

  var panelScrollAnchor: String? {
    _ = panelPresentationRevision
    return state.resolvedContext.flatMap { scrollAnchorsByRepoRoot[$0.repoRoot] }
  }

  func selectPanelTab(_ tab: GitFocusedRepoPanelTab) {
    guard let repoRoot = state.resolvedContext?.repoRoot else {
      return
    }
    if selectedTabsByRepoRoot[repoRoot] != tab {
      panelPresentationRevision += 1
    }
    selectedTabsByRepoRoot[repoRoot] = tab
    guard tab == .history, coordinatedRefresh == nil else {
      return
    }
    Task { @MainActor in
      let latestModel = await cacheLookup(repoRoot)
      guard state.resolvedContext?.repoRoot == repoRoot else { return }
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
    guard let repoRoot = state.resolvedContext?.repoRoot else {
      return
    }
    if selectedPathsByRepoRoot[repoRoot] != path {
      panelPresentationRevision += 1
    }
    selectedPathsByRepoRoot[repoRoot] = path
  }

  func setExpandedPanelNodeIDs(_ nodeIDs: Set<String>) {
    guard let repoRoot = state.resolvedContext?.repoRoot else {
      return
    }
    if !customizedExpansionRepoRoots.contains(repoRoot)
      || expandedNodeIDsByRepoRoot[repoRoot] != nodeIDs
    {
      panelPresentationRevision += 1
    }
    customizedExpansionRepoRoots.insert(repoRoot)
    expandedNodeIDsByRepoRoot[repoRoot] = nodeIDs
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
    guard let repoRoot = state.resolvedContext?.repoRoot else {
      return
    }
    if scrollAnchorsByRepoRoot[repoRoot] != anchor {
      panelPresentationRevision += 1
    }
    scrollAnchorsByRepoRoot[repoRoot] = anchor
  }

  func retargetAndResolve(_ target: GitFocusedRepoTarget) async -> Bool {
    isClosed = false
    workspaceID = target.workspaceID
    workspaceTabID = target.workspaceTabID

    if let currentTarget = self.target, currentTarget.hasSameRetargetIdentity(as: target) {
      self.target = target
      return false
    }

    let previousRepoRoot = state.resolvedContext?.repoRoot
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
    isRetargeting = state.resolvedContext != nil
    if !isRetargeting {
      state = .resolving(target: target, requestID: requestID)
    }
    traceState(.resolving, target: target, requestID: requestID, repoRoot: nil)

    let result = await resolver(target.localCWD, requestID)
    let cachedModel: GitRepositoryStoreModel? =
      if let repoRoot = result.repoRoot {
        await cacheLookup(GitRepositoryPath.canonicalRoot(repoRoot))
      } else {
        nil
      }
    let resolved = apply(
      result,
      target: target,
      requestID: requestID,
      contextGeneration: contextGeneration,
      previousRepoRoot: previousRepoRoot,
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
          : [.workingTree]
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

  func refreshSnapshot(
    kind: RefreshKind,
    operationID: GitOperationID?,
    slices: Set<GitRepositoryRefreshSlice> = [.workingTree]
  ) async {
    guard let context = state.resolvedContext else {
      return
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
    previousRepoRoot: String?,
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
      let repoRoot = result.repoRoot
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
    let canonicalRepoRoot = GitRepositoryPath.canonicalRoot(repoRoot)
    if previousRepoRoot != canonicalRepoRoot {
      commitDraft = commitDraftsByRepoRoot[canonicalRepoRoot] ?? ""
    }
    let cachedSnapshot = cachedModel.flatMap { model in
      let snapshot = model.lastKnownGoodSnapshot ?? model.currentSnapshot
      return snapshot.availability.state == .available ? snapshot : nil
    }
    let retainedSnapshot =
      previousRepoRoot == canonicalRepoRoot
      ? state.resolvedContext?.snapshot
      : nil
    repositoryModel = cachedModel ?? (previousRepoRoot == canonicalRepoRoot ? repositoryModel : nil)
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
    reconcileNativePresentation(with: context.snapshot)
    traceState(.resolved, target: target, requestID: requestID, repoRoot: context.repoRoot)
    traceAction(
      "git.sidebar.retarget_resolved",
      actionID: "git.refresh",
      rowPath: nil,
      retargetKind: previousRepoRoot == canonicalRepoRoot ? "same_root" : "root_switch",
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
    guard
      let context = state.resolvedContext,
      context.contextGeneration == contextGeneration,
      GitRepositoryPath.canonicalRoot(outcome.request.repoRoot) == context.repoRoot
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
    lastInlineFailure = nil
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
      rowPath: mutation.rowPath
    )
  }

  func mutationIsCurrent(_ mutation: GitFocusedRepoMutation) -> Bool {
    mutationCoordinator.contextIsCurrent(mutation, currentContext: state.resolvedContext)
  }

  func publishSuccessfulMutation(_ mutation: GitFocusedRepoMutation) {
    if mutation.clearsCommitDraft {
      commitDraft = ""
      commitDraftsByRepoRoot[mutation.context.repoRoot] = ""
    }
    traceAction(
      "\(mutation.actionID.rawValue).succeeded",
      actionID: mutation.actionID,
      rowPath: mutation.rowPath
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
      _ = await coordinatedRefresh(mutation.context.repositoryID, effect, receipt, { _ in })
      return
    }
    let materializedSlices: Set<GitRepositoryRefreshSlice> =
      selectedPanelTab == .history ? [.history, .stash] : []
    let slices = effect.requestedSlices(materializedSlices: materializedSlices)
    guard slices.isEmpty == false else { return }
    await refreshSnapshot(
      kind: .mutation(mutation.operationID),
      operationID: mutation.operationID,
      slices: slices
    )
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
      message: mutation.failureMessage,
      context: mutation.context,
      rowPath: mutation.rowPath
    )
    traceAction(
      "\(mutation.actionID.rawValue).failed",
      actionID: mutation.actionID,
      rowPath: mutation.rowPath,
      diagnosticCode: error.diagnosticCode
    )
  }

  func publishStaleMutation(_ mutation: GitFocusedRepoMutation) {
    traceAction(
      "\(mutation.actionID.rawValue).stale_result_discarded",
      actionID: mutation.actionID,
      rowPath: mutation.rowPath
    )
  }

  func updateStashInlineFailure(_ failure: GitFocusedRepoInlineFailure?) {
    lastInlineFailure = failure
  }

  private func setFailure(
    actionID: ActionID,
    eventType: String,
    diagnosticCode: String,
    message: String,
    context: GitFocusedRepoContext,
    rowPath: String?
  ) {
    lastInlineFailure = GitFocusedRepoInlineFailure(
      actionID: actionID,
      diagnosticCode: diagnosticCode,
      message: message,
      recovery: "Refresh Git status and retry."
    )
    recordActivity?(
      ActivityEventDraft(
        category: .git,
        eventType: eventType,
        severity: .error,
        status: .failed,
        summary: message,
        message: message,
        actionID: actionID,
        diagnosticCode: diagnosticCode,
        recovery: .retryable,
        attentionState: .unread,
        context: ActivityEventContext(
          workspaceID: context.workspaceID,
          workspaceTabID: context.workspaceTabID,
          paneID: context.sourcePaneContentID,
          repoPath: displayPath(context.repoRoot),
          scopeType: .panel,
          scopeID: PanelModeID.git.rawValue
        ),
        metadata: [
          "repo_root": .string(displayPath(context.repoRoot)),
          "request_id": .string(context.requestID.rawValue),
          "context_generation": .number(Double(context.contextGeneration)),
          "file_path": rowPath.map { .string(String($0.prefix(160))) } ?? .null,
        ]
      )
    )
  }

  private enum TraceState {
    case resolving
    case resolved
    case unavailable(GitFocusedRepoUnavailableReason)
    case stale

    var name: String {
      switch self {
      case .resolving:
        "git.focused_repo.resolving"
      case .resolved:
        "git.focused_repo.resolved"
      case .unavailable:
        "git.focused_repo.unavailable"
      case .stale:
        "git.focused_repo.stale_result_discarded"
      }
    }
  }

  private func traceState(
    _ traceState: TraceState,
    target: GitFocusedRepoTarget?,
    requestID: GitRequestID?,
    repoRoot: String?
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "panel.mode": .string(PanelModeID.git.rawValue),
      "workspace.id": .string(workspaceID.rawValue),
      "workspace_tab.id": .string(workspaceTabID.rawValue),
    ]
    if let target {
      attributes["pane.id"] = .string(target.sourcePaneContentID.rawValue)
      attributes["cwd.path"] = .string(displayPath(target.localCWD))
      attributes["cwd.source"] = .string(target.cwdSource.rawValue)
      if let providerGeneration = target.terminalProviderGeneration {
        attributes["provider.generation"] = .number(Double(providerGeneration))
      }
    }
    if let requestID {
      attributes["request.id"] = .string(requestID.rawValue)
    }
    attributes["context.generation"] = .number(Double(contextGeneration))
    if let repoRoot {
      attributes["repo.root"] = .string(displayPath(repoRoot))
    }
    if case .unavailable(let reason) = traceState {
      attributes["diagnostic.code"] = .string(reason.rawValue)
    }
    traceRecorder?.startSpan(
      name: traceState.name,
      category: .asyncService,
      attributes: attributes
    ).finish()
  }

  private func traceAction(
    _ name: String,
    actionID: ActionID,
    rowPath: String?,
    diagnosticCode: String? = nil,
    refreshSlices: Set<GitRepositoryRefreshSlice>? = nil,
    retargetKind: String? = nil,
    cacheHit: Bool? = nil,
    retainedStaleData: Bool? = nil,
    staleResultReason: String? = nil
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "action.id": .string(actionID.rawValue),
      "panel.mode": .string(PanelModeID.git.rawValue),
      "workspace.id": .string(workspaceID.rawValue),
      "workspace_tab.id": .string(workspaceTabID.rawValue),
    ]
    if let context = state.resolvedContext {
      attributes["pane.id"] = .string(context.sourcePaneContentID.rawValue)
      attributes["repo.root"] = .string(displayPath(context.repoRoot))
      attributes["request.id"] = .string(context.requestID.rawValue)
      attributes["context.generation"] = .number(Double(context.contextGeneration))
    }
    if let rowPath {
      attributes["file.path"] = .string(String(rowPath.prefix(160)))
    }
    if let diagnosticCode {
      attributes["diagnostic.code"] = .string(diagnosticCode)
    }
    if let refreshSlices {
      attributes["refresh.slices"] = .string(
        refreshSlices.map(\.rawValue).sorted().joined(separator: ",")
      )
      attributes["refresh.mode"] = .string(
        state.resolvedContext?.snapshot == nil ? "cold_load" : "revalidation"
      )
      attributes["cache.hit"] = .bool(repositoryModel != nil)
      attributes["retargeting"] = .bool(isRetargeting)
    }
    if let retargetKind {
      attributes["retarget.kind"] = .string(retargetKind)
    }
    if let cacheHit {
      attributes["cache.hit"] = .bool(cacheHit)
    }
    if let retainedStaleData {
      attributes["stale_data.retained"] = .bool(retainedStaleData)
    }
    if let staleResultReason {
      attributes["stale_result.reason"] = .string(staleResultReason)
    }
    traceRecorder?.startSpan(name: name, category: .action, attributes: attributes)
      .finish(status: diagnosticCode == nil ? .succeeded : .failed)
  }

  private func displayPath(_ path: String) -> String {
    let canonical = URL(fileURLWithPath: path).standardizedFileURL.path
    guard canonical.count > 160 else {
      return canonical
    }
    return "..." + canonical.suffix(157)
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
