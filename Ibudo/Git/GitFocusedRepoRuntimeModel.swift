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
typealias GitFocusedRepoRuntimeFileMutation =
  @Sendable (GitFocusedRepoRuntimeFileMutationRequest) async throws -> GitOperationCompletion
typealias GitFocusedRepoRuntimeBulkMutation =
  @Sendable (GitFocusedRepoRuntimeBulkMutationRequest) async throws -> GitOperationCompletion
typealias GitFocusedRepoRuntimeCommitMutation =
  @Sendable (GitFocusedRepoRuntimeCommitRequest) async throws -> GitOperationCompletion
typealias GitFocusedRepoRuntimeActivityRecorder =
  @MainActor @Sendable (ActivityEventDraft) -> Void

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

struct GitFocusedRepoRuntimeFileMutationRequest: Sendable, Equatable {
  let repoRoot: String
  let file: GitChangedFile
  let operationID: GitOperationID
  let requestID: GitRequestID
}

struct GitFocusedRepoRuntimeBulkMutationRequest: Sendable, Equatable {
  let repoRoot: String
  let operationID: GitOperationID
  let requestID: GitRequestID
}

struct GitFocusedRepoRuntimeCommitRequest: Sendable, Equatable {
  let repoRoot: String
  let message: String
  let operationID: GitOperationID
  let requestID: GitRequestID
}

struct GitFocusedRepoInlineFailure: Sendable, Equatable {
  let actionID: ActionID
  let diagnosticCode: String
  let message: String
  let recovery: String
}

enum GitFocusedRepoRowOperation: String, Sendable, Codable, Equatable {
  case stage
  case unstage
}

private struct GitFocusedRepoPendingRowOperation: Sendable, Equatable {
  let operation: GitFocusedRepoRowOperation
  let operationID: GitOperationID
  let contextGeneration: Int
}

private struct GitFocusedRepoPendingCommitOperation: Sendable, Equatable {
  let operationID: GitOperationID
  let contextGeneration: Int
}

private struct GitFocusedRepoPendingBulkOperation: Sendable, Equatable {
  let operation: GitFocusedRepoRowOperation
  let operationID: GitOperationID
  let contextGeneration: Int
}

extension GitFocusedRepoState {
  var resolvedContext: GitFocusedRepoContext? {
    switch self {
    case .resolved(let context):
      context
    case .refreshFailed(let context, _):
      context
    case .unavailable, .resolving:
      nil
    }
  }
}

extension GitChangedFile {
  fileprivate var hasConflictState: Bool {
    status == .conflicted
      || stagedState == .conflicted
      || unstagedState == .conflicted
      || bucket == .conflicted
      || conflict != nil
  }
}

@MainActor
@Observable
final class GitFocusedRepoRuntimeModel {
  private(set) var workspaceID: WorkspaceID
  private(set) var workspaceTabID: WorkspaceTabID
  private(set) var state: GitFocusedRepoState = .unavailable(
    GitFocusedRepoUnavailableState(reason: .noTerminalContext)
  )
  private(set) var commitDraft = ""
  private(set) var lastInlineFailure: GitFocusedRepoInlineFailure?
  private(set) var isClosed = false
  private(set) var isRetargeting = false
  private(set) var repositoryModel: GitRepositoryStoreModel?
  private(set) var activeRefreshSlices: Set<GitRepositoryRefreshSlice> = []
  private(set) var panelPresentationRevision = 0

  @ObservationIgnored private let resolver: GitFocusedRepoRuntimeResolver
  @ObservationIgnored private let cacheLookup: GitFocusedRepoRuntimeCacheLookup
  @ObservationIgnored private let refresher: GitFocusedRepoRuntimeRefresher
  @ObservationIgnored private let stageFile: GitFocusedRepoRuntimeFileMutation
  @ObservationIgnored private let unstageFile: GitFocusedRepoRuntimeFileMutation
  @ObservationIgnored private let stageAll: GitFocusedRepoRuntimeBulkMutation
  @ObservationIgnored private let unstageAll: GitFocusedRepoRuntimeBulkMutation
  @ObservationIgnored private let commit: GitFocusedRepoRuntimeCommitMutation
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
  @ObservationIgnored private var invalidatedHistoryRepoRoots: Set<String> = []
  @ObservationIgnored private var activeRefreshSliceCounts: [GitRepositoryRefreshSlice: Int] = [:]
  @ObservationIgnored private var pendingRows: [String: GitFocusedRepoPendingRowOperation] = [:]
  @ObservationIgnored private var pendingCommit: GitFocusedRepoPendingCommitOperation?
  @ObservationIgnored private var pendingBulk: GitFocusedRepoPendingBulkOperation?

  var pendingRowOperations: [String: GitFocusedRepoRowOperation] {
    pendingRows.mapValues(\.operation)
  }

  var isBulkOperationPending: Bool {
    pendingBulk != nil
  }

  init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    resolver: @escaping GitFocusedRepoRuntimeResolver,
    cacheLookup: @escaping GitFocusedRepoRuntimeCacheLookup,
    refresher: @escaping GitFocusedRepoRuntimeRefresher,
    stageFile: @escaping GitFocusedRepoRuntimeFileMutation,
    unstageFile: @escaping GitFocusedRepoRuntimeFileMutation,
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
    self.stageFile = stageFile
    self.unstageFile = unstageFile
    self.stageAll = stageAll
    self.unstageAll = unstageAll
    self.commit = commit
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
    pendingRows = [:]
    pendingCommit = nil
    pendingBulk = nil
    commitDraft = ""
    lastInlineFailure = nil
    isRetargeting = false
    repositoryModel = nil
    activeRefreshSlices = []
    activeRefreshSliceCounts = [:]
    state = .unavailable(GitFocusedRepoUnavailableState(reason: reason))
    traceState(.unavailable(reason), target: nil, requestID: nil, repoRoot: nil)
  }

  func close() {
    isClosed = true
    target = nil
    currentRequestID = nil
    pendingRows = [:]
    pendingCommit = nil
    pendingBulk = nil
    commitDraft = ""
    commitDraftsByRepoRoot = [:]
    selectedTabsByRepoRoot = [:]
    selectedPathsByRepoRoot = [:]
    expandedNodeIDsByRepoRoot = [:]
    customizedExpansionRepoRoots = []
    scrollAnchorsByRepoRoot = [:]
    invalidatedHistoryRepoRoots = []
    lastInlineFailure = nil
    isRetargeting = false
    repositoryModel = nil
    activeRefreshSlices = []
    activeRefreshSliceCounts = [:]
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
    guard tab == .history, historyNeedsRefresh else {
      return
    }
    Task { @MainActor in
      await refreshSnapshot(
        kind: .history,
        operationID: nil,
        slices: [.history, .stash]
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

  func setPanelScrollAnchor(_ anchor: String?) {
    guard let repoRoot = state.resolvedContext?.repoRoot else {
      return
    }
    if scrollAnchorsByRepoRoot[repoRoot] != anchor {
      panelPresentationRevision += 1
    }
    scrollAnchorsByRepoRoot[repoRoot] = anchor
  }

  func retargetAndResolve(_ target: GitFocusedRepoTarget) async {
    isClosed = false
    workspaceID = target.workspaceID
    workspaceTabID = target.workspaceTabID

    if let currentTarget = self.target, currentTarget.hasSameRetargetIdentity(as: target) {
      self.target = target
      return
    }

    let previousRepoRoot = state.resolvedContext?.repoRoot
    self.target = target
    contextGeneration += 1
    pendingRows = [:]
    pendingCommit = nil
    pendingBulk = nil
    lastInlineFailure = nil
    activeRefreshSlices = []
    activeRefreshSliceCounts = [:]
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
    if resolved {
      await refreshSnapshot(kind: .automatic, operationID: nil)
    }
  }

  func refreshFromUserAction() {
    lastInlineFailure = nil
    Task { @MainActor in
      let slices: Set<GitRepositoryRefreshSlice> =
        selectedPanelTab == .history
        ? Set(GitRepositoryRefreshSlice.allCases)
        : [.workingTree]
      await refreshSnapshot(kind: .manual, operationID: nil, slices: slices)
    }
  }

  func stageFileFromUserAction(path: String) -> GitActionResult {
    guard let context = state.resolvedContext else {
      return .unavailable(staleFileSelection())
    }
    switch preflightRow(path: path, operation: .stage) {
    case .allowed(let row):
      let operationID = GitOperationID(UUID().uuidString)
      let requestID = GitRequestID(operationID.rawValue)
      pendingRows[row.path] = GitFocusedRepoPendingRowOperation(
        operation: .stage,
        operationID: operationID,
        contextGeneration: context.contextGeneration
      )
      lastInlineFailure = nil
      traceAction("git.stage_file.requested", actionID: "git.stage_file", rowPath: row.path)
      Task { @MainActor in
        await performFileMutation(
          actionID: "git.stage_file",
          eventType: "git.stage_file.failed",
          operationID: operationID,
          requestID: requestID,
          context: context,
          row: row,
          operation: .stage,
          mutate: stageFile
        )
      }
      return .succeeded
    case .blocked(let unavailable):
      return .unavailable(unavailable)
    }
  }

  func unstageFileFromUserAction(path: String) -> GitActionResult {
    guard let context = state.resolvedContext else {
      return .unavailable(staleFileSelection())
    }
    switch preflightRow(path: path, operation: .unstage) {
    case .allowed(let row):
      let operationID = GitOperationID(UUID().uuidString)
      let requestID = GitRequestID(operationID.rawValue)
      pendingRows[row.path] = GitFocusedRepoPendingRowOperation(
        operation: .unstage,
        operationID: operationID,
        contextGeneration: context.contextGeneration
      )
      lastInlineFailure = nil
      traceAction("git.unstage_file.requested", actionID: "git.unstage_file", rowPath: row.path)
      Task { @MainActor in
        await performFileMutation(
          actionID: "git.unstage_file",
          eventType: "git.unstage_file.failed",
          operationID: operationID,
          requestID: requestID,
          context: context,
          row: row,
          operation: .unstage,
          mutate: unstageFile
        )
      }
      return .succeeded
    case .blocked(let unavailable):
      return .unavailable(unavailable)
    }
  }

  func stageAllFromUserAction() -> GitActionResult {
    bulkMutationFromUserAction(
      actionID: "git.stage_all",
      operation: .stage,
      mutate: stageAll
    )
  }

  func unstageAllFromUserAction() -> GitActionResult {
    bulkMutationFromUserAction(
      actionID: "git.unstage_all",
      operation: .unstage,
      mutate: unstageAll
    )
  }

  func commitFromUserAction(message: String?) -> GitActionResult {
    guard let context = state.resolvedContext,
      context.snapshot?.workingTree.hasStagedChanges == true
    else {
      return .unavailable(GitActionHandlers.missingStagedChanges())
    }
    let trimmedMessage = (message ?? commitDraft).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedMessage.isEmpty else {
      return .unavailable(GitActionHandlers.emptyCommitMessage())
    }
    guard pendingRows.isEmpty else {
      return .unavailable(rowMutationPendingForCommit())
    }
    guard pendingBulk == nil else {
      return .unavailable(rowMutationPendingForCommit())
    }
    guard pendingCommit == nil else {
      return .unavailable(commitAlreadyPending())
    }
    let operationID = GitOperationID(UUID().uuidString)
    let requestID = GitRequestID(operationID.rawValue)
    pendingCommit = GitFocusedRepoPendingCommitOperation(
      operationID: operationID,
      contextGeneration: context.contextGeneration
    )
    lastInlineFailure = nil
    traceAction("git.commit.requested", actionID: "git.commit", rowPath: nil)
    Task { @MainActor in
      await performCommit(
        contextGeneration: context.contextGeneration,
        repoRoot: context.repoRoot,
        message: trimmedMessage,
        operationID: operationID,
        requestID: requestID
      )
    }
    return .succeeded
  }

  private enum RefreshKind {
    case automatic
    case manual
    case mutation(GitOperationID)
    case history
  }

  private func refreshSnapshot(
    kind: RefreshKind,
    operationID: GitOperationID?,
    slices: Set<GitRepositoryRefreshSlice> = [.workingTree]
  ) async {
    guard let context = state.resolvedContext else {
      return
    }
    if case .manual = kind {
      lastInlineFailure = nil
      traceAction("git.sidebar.refresh_requested", actionID: "git.refresh", rowPath: nil)
    }
    traceAction(
      "git.sidebar.slice_refresh_started",
      actionID: "git.refresh",
      rowPath: nil,
      refreshSlices: slices
    )
    let generation = context.contextGeneration
    beginActiveRefresh(slices)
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
    if state.resolvedContext?.contextGeneration == generation {
      endActiveRefresh(slices)
    }
    applyRefreshOutcome(
      outcome,
      contextGeneration: generation,
      userAction: kind,
      slices: slices
    )
  }

  private var historyNeedsRefresh: Bool {
    guard let repositoryModel else {
      return true
    }
    return !repositoryModel.historyRefresh.hasSuccessfulValue
      || !repositoryModel.stashRefresh.hasSuccessfulValue
      || repositoryModel.historyRefresh.state == .failed
      || repositoryModel.stashRefresh.state == .failed
      || state.resolvedContext.map { invalidatedHistoryRepoRoots.contains($0.repoRoot) } == true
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
    if slices.contains(.history) {
      invalidatedHistoryRepoRoots.remove(context.repoRoot)
    }
    lastInlineFailure = nil
    traceAction(
      "git.sidebar.snapshot_refreshed",
      actionID: "git.refresh",
      rowPath: nil,
      refreshSlices: slices
    )
  }

  private func performFileMutation(
    actionID: ActionID,
    eventType: String,
    operationID: GitOperationID,
    requestID: GitRequestID,
    context: GitFocusedRepoContext,
    row: GitChangedFile,
    operation: GitFocusedRepoRowOperation,
    mutate: GitFocusedRepoRuntimeFileMutation
  ) async {
    guard mutationContextIsCurrent(context) else {
      traceAction(
        "\(actionID.rawValue).stale_result_discarded",
        actionID: actionID,
        rowPath: row.path
      )
      return
    }
    do {
      _ = try await mutate(
        GitFocusedRepoRuntimeFileMutationRequest(
          repoRoot: context.repoRoot,
          file: row,
          operationID: operationID,
          requestID: requestID
        )
      )
      guard mutationContextIsCurrent(context) else {
        traceAction(
          "\(actionID.rawValue).stale_result_discarded",
          actionID: actionID,
          rowPath: row.path
        )
        return
      }
      traceAction("\(actionID.rawValue).succeeded", actionID: actionID, rowPath: row.path)
      await refreshSnapshot(kind: .mutation(operationID), operationID: operationID)
      clearPendingRow(
        path: row.path, operationID: operationID, contextGeneration: context.contextGeneration)
    } catch {
      guard mutationContextIsCurrent(context) else {
        traceAction(
          "\(actionID.rawValue).stale_result_discarded",
          actionID: actionID,
          rowPath: row.path
        )
        return
      }
      clearPendingRow(
        path: row.path, operationID: operationID, contextGeneration: context.contextGeneration)
      let contractError = gitContractError(
        error, repoRoot: context.repoRoot, family: operation == .stage ? .stage : .unstage)
      setFailure(
        actionID: actionID,
        eventType: eventType,
        diagnosticCode: contractError.diagnosticCode,
        message:
          "\(operation == .stage ? "Stage" : "Unstage") failed. Retry after refreshing Git status.",
        context: context,
        rowPath: row.path
      )
      traceAction(
        "\(actionID.rawValue).failed",
        actionID: actionID,
        rowPath: row.path,
        diagnosticCode: contractError.diagnosticCode
      )
    }
  }

  private func bulkMutationFromUserAction(
    actionID: ActionID,
    operation: GitFocusedRepoRowOperation,
    mutate: @escaping GitFocusedRepoRuntimeBulkMutation
  ) -> GitActionResult {
    guard let context = state.resolvedContext, let workingTree = context.snapshot?.workingTree
    else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    guard pendingRows.isEmpty, pendingCommit == nil, pendingBulk == nil else {
      return .unavailable(rowMutationAlreadyPending())
    }
    switch operation {
    case .stage:
      guard !workingTree.hasConflicts else {
        return .unavailable(conflictedBulkSelection())
      }
      guard workingTree.hasUnstagedChanges else {
        return .unavailable(GitActionHandlers.missingUnstagedChanges())
      }
    case .unstage:
      guard workingTree.hasStagedChanges else {
        return .unavailable(GitActionHandlers.missingStagedChangesToUnstage())
      }
    }
    let operationID = GitOperationID(UUID().uuidString)
    let requestID = GitRequestID(operationID.rawValue)
    pendingBulk = GitFocusedRepoPendingBulkOperation(
      operation: operation,
      operationID: operationID,
      contextGeneration: context.contextGeneration
    )
    lastInlineFailure = nil
    traceAction("\(actionID.rawValue).requested", actionID: actionID, rowPath: nil)
    Task { @MainActor in
      await performBulkMutation(
        actionID: actionID,
        operationID: operationID,
        requestID: requestID,
        context: context,
        operation: operation,
        mutate: mutate
      )
    }
    return .succeeded
  }

  private func performBulkMutation(
    actionID: ActionID,
    operationID: GitOperationID,
    requestID: GitRequestID,
    context: GitFocusedRepoContext,
    operation: GitFocusedRepoRowOperation,
    mutate: GitFocusedRepoRuntimeBulkMutation
  ) async {
    do {
      _ = try await mutate(
        GitFocusedRepoRuntimeBulkMutationRequest(
          repoRoot: context.repoRoot,
          operationID: operationID,
          requestID: requestID
        )
      )
      guard mutationContextIsCurrent(context) else {
        traceAction(
          "\(actionID.rawValue).stale_result_discarded",
          actionID: actionID,
          rowPath: nil
        )
        return
      }
      traceAction("\(actionID.rawValue).succeeded", actionID: actionID, rowPath: nil)
      await refreshSnapshot(kind: .mutation(operationID), operationID: operationID)
      clearPendingBulk(operationID: operationID, contextGeneration: context.contextGeneration)
    } catch {
      guard mutationContextIsCurrent(context) else {
        traceAction(
          "\(actionID.rawValue).stale_result_discarded",
          actionID: actionID,
          rowPath: nil
        )
        return
      }
      clearPendingBulk(operationID: operationID, contextGeneration: context.contextGeneration)
      let family: GitOperationFamily = operation == .stage ? .stage : .unstage
      let contractError = gitContractError(error, repoRoot: context.repoRoot, family: family)
      setFailure(
        actionID: actionID,
        eventType: "\(actionID.rawValue).failed",
        diagnosticCode: contractError.diagnosticCode,
        message:
          "\(operation == .stage ? "Stage all" : "Unstage all") failed. Refresh Git status and retry.",
        context: context,
        rowPath: nil
      )
      traceAction(
        "\(actionID.rawValue).failed",
        actionID: actionID,
        rowPath: nil,
        diagnosticCode: contractError.diagnosticCode
      )
    }
  }

  private func mutationContextIsCurrent(_ context: GitFocusedRepoContext) -> Bool {
    guard let current = state.resolvedContext else {
      return false
    }
    return current.contextGeneration == context.contextGeneration
      && current.repoRoot == context.repoRoot
      && current.workspaceID == context.workspaceID
      && current.workspaceTabID == context.workspaceTabID
      && current.sourcePaneContentID == context.sourcePaneContentID
      && current.localCWD == context.localCWD
      && current.cwdSource == context.cwdSource
      && current.terminalProviderGeneration == context.terminalProviderGeneration
  }

  private func clearPendingRow(
    path: String,
    operationID: GitOperationID,
    contextGeneration: Int
  ) {
    guard
      let pending = pendingRows[path],
      pending.operationID == operationID,
      pending.contextGeneration == contextGeneration
    else {
      return
    }
    pendingRows[path] = nil
  }

  private func performCommit(
    contextGeneration: Int,
    repoRoot: String,
    message: String,
    operationID: GitOperationID,
    requestID: GitRequestID
  ) async {
    do {
      _ = try await commit(
        GitFocusedRepoRuntimeCommitRequest(
          repoRoot: repoRoot,
          message: message,
          operationID: operationID,
          requestID: requestID
        )
      )
      guard state.resolvedContext?.contextGeneration == contextGeneration else {
        traceAction("git.commit.stale_result_discarded", actionID: "git.commit", rowPath: nil)
        return
      }
      commitDraft = ""
      commitDraftsByRepoRoot[repoRoot] = ""
      invalidatedHistoryRepoRoots.insert(repoRoot)
      traceAction("git.commit.succeeded", actionID: "git.commit", rowPath: nil)
      let refreshSlices: Set<GitRepositoryRefreshSlice> =
        selectedPanelTab == .history ? [.workingTree, .history] : [.workingTree]
      await refreshSnapshot(
        kind: .mutation(operationID),
        operationID: operationID,
        slices: refreshSlices
      )
      clearPendingCommit(operationID: operationID, contextGeneration: contextGeneration)
    } catch {
      guard let context = state.resolvedContext, context.contextGeneration == contextGeneration
      else {
        traceAction("git.commit.stale_result_discarded", actionID: "git.commit", rowPath: nil)
        return
      }
      clearPendingCommit(operationID: operationID, contextGeneration: contextGeneration)
      let contractError = gitContractError(error, repoRoot: context.repoRoot, family: .commit)
      setFailure(
        actionID: "git.commit",
        eventType: "git.commit.failed",
        diagnosticCode: contractError.diagnosticCode,
        message: "Commit failed. Fix the reported issue and retry.",
        context: context,
        rowPath: nil
      )
      traceAction(
        "git.commit.failed", actionID: "git.commit", rowPath: nil,
        diagnosticCode: contractError.diagnosticCode)
    }
  }

  private enum RowPreflightResult {
    case allowed(GitChangedFile)
    case blocked(ActionUnavailable)
  }

  private func preflightRow(
    path: String,
    operation: GitFocusedRepoRowOperation
  ) -> RowPreflightResult {
    guard let files = state.resolvedContext?.snapshot?.workingTree.changedFiles else {
      return .blocked(staleFileSelection())
    }
    guard pendingBulk == nil else {
      return .blocked(rowMutationAlreadyPending())
    }
    let matches = files.filter { $0.path == path }
    guard matches.count == 1, let row = matches.first else {
      return .blocked(staleFileSelection())
    }
    guard pendingRows[row.path] == nil else {
      return .blocked(rowMutationAlreadyPending())
    }
    switch operation {
    case .stage:
      guard
        row.unstagedState != .none
          || row.status == .untracked
          || row.status == .conflicted
          || row.bucket == .unstaged
          || row.bucket == .untracked
          || row.bucket == .partiallyStaged
          || row.bucket == .conflicted
      else {
        return .blocked(staleFileSelection())
      }
    case .unstage:
      guard !row.hasConflictState else {
        return .blocked(conflictedFileSelection())
      }
      guard row.stagedState != .none || row.bucket == .staged || row.bucket == .partiallyStaged
      else {
        return .blocked(staleFileSelection())
      }
    }
    return .allowed(row)
  }

  private func clearPendingCommit(
    operationID: GitOperationID,
    contextGeneration: Int
  ) {
    guard
      pendingCommit?.operationID == operationID,
      pendingCommit?.contextGeneration == contextGeneration
    else {
      return
    }
    pendingCommit = nil
  }

  private func clearPendingBulk(
    operationID: GitOperationID,
    contextGeneration: Int
  ) {
    guard
      pendingBulk?.operationID == operationID,
      pendingBulk?.contextGeneration == contextGeneration
    else {
      return
    }
    pendingBulk = nil
  }

  private func staleFileSelection() -> ActionUnavailable {
    ActionUnavailable(
      reason:
        "The selected Git file no longer matches the latest status snapshot. Refresh Git status and try again.",
      diagnosticCode: "stale_git_file_selection"
    )
  }

  private func conflictedFileSelection() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Resolve the Git conflict before staging or unstaging this file.",
      diagnosticCode: "conflicted_git_file_selection"
    )
  }

  private func conflictedBulkSelection() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Resolve Git conflicts before staging all changes.",
      diagnosticCode: "conflicted_git_bulk_selection"
    )
  }

  private func rowMutationAlreadyPending() -> ActionUnavailable {
    ActionUnavailable(
      reason: "A Git operation is already pending for this file.",
      diagnosticCode: "git_file_operation_pending"
    )
  }

  private func rowMutationPendingForCommit() -> ActionUnavailable {
    ActionUnavailable(
      reason: "A Git file operation is pending. Wait for it to finish before committing.",
      diagnosticCode: "git_file_operation_pending"
    )
  }

  private func commitAlreadyPending() -> ActionUnavailable {
    ActionUnavailable(
      reason: "A Git commit is already pending.",
      diagnosticCode: "git_commit_pending"
    )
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

  private func gitContractError(
    _ error: Error,
    repoRoot: String,
    family: GitOperationFamily
  ) -> GitContractError {
    if let error = error as? GitContractError {
      return error
    }
    return GitContractError(
      code: .commandFailed,
      repoRoot: repoRoot,
      operationFamily: family,
      diagnosticCode: "git_\(family.rawValue)_failed",
      retrySuitability: .retryable,
      message: "Git operation failed."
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

extension GitFocusedRepoTarget {
  fileprivate func hasSameRetargetIdentity(as other: GitFocusedRepoTarget) -> Bool {
    workspaceID == other.workspaceID
      && workspaceTabID == other.workspaceTabID
      && sourcePaneContentID == other.sourcePaneContentID
      && localCWD == other.localCWD
      && cwdSource == other.cwdSource
      && terminalProviderGeneration == other.terminalProviderGeneration
  }
}

extension GitFocusedRepoPathKind {
  fileprivate init(_ pathKind: GitRepositoryResolvedPathKind) {
    switch pathKind {
    case .repositoryRoot:
      self = .repositoryRoot
    case .directory:
      self = .directory
    case .file:
      self = .file
    }
  }
}
