import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage

typealias FileSearchRuntimeSnapshotLoader =
  @Sendable (FileTreeRootContext, Int) async throws -> FileSearchStoredSnapshot
typealias FileSearchRuntimeStatusWriter =
  @Sendable (FileSearchRootIdentity, FileSearchIndexStatus) throws -> Void
typealias FileSearchRuntimeRecordReplacer =
  @Sendable (FileSearchRootIdentity, [FileSearchRecord]) throws -> Void
typealias FileSearchRuntimeStatusWriteGateObserver =
  @Sendable (FileSearchRootIdentity, FileSearchIndexStatus) async throws -> Void
typealias FileSearchRuntimeRecordReplaceGateObserver =
  @Sendable (FileSearchRootIdentity, [FileSearchRecord]) async throws -> Void
typealias FileSearchRuntimeRootInvalidationGateObserver =
  @Sendable (FileSearchRootIdentity) -> Void
typealias FileSearchRuntimeRootClearer =
  @Sendable (FileSearchRootIdentity) throws -> Void
typealias FileSearchRuntimeStaleMarker =
  @Sendable (FileSearchRootIdentity, String) async throws -> Void
typealias FileSearchRuntimeIndexer =
  @Sendable (LocalFileSearchIndexRequest) async -> LocalFileSearchIndexResult
typealias FileSearchRuntimeCachedSearcher =
  @Sendable ([FileSearchRecord], FileSearchRootIdentity, FileSearchQuery, Int) async throws
  -> FileSearchQueryResult
typealias FileSearchRuntimeActivityRecorder =
  @Sendable (ActivityEventDraft) -> Void

struct FileSearchPresentationWorkIdentity: Hashable, Sendable {
  let workspaceID: WorkspaceID
  let workspaceTabID: WorkspaceTabID
  let rootPath: String
  let sourcePaneContentID: PaneContentID
  let rootGeneration: FileTreeContextGeneration

  init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    rootPath: String,
    sourcePaneContentID: PaneContentID,
    rootGeneration: FileTreeContextGeneration
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.rootPath = rootPath
    self.sourcePaneContentID = sourcePaneContentID
    self.rootGeneration = rootGeneration
  }

  init(_ root: FileSearchRootIdentity) {
    self.init(
      workspaceID: root.workspaceID,
      workspaceTabID: root.workspaceTabID,
      rootPath: root.rootPath,
      sourcePaneContentID: root.sourcePaneContentID,
      rootGeneration: root.rootGeneration
    )
  }

  init(_ target: FileSearchSnapshotReconciler.Target) {
    self.init(
      workspaceID: target.workspaceID,
      workspaceTabID: target.workspaceTabID,
      rootPath: target.rootPath,
      sourcePaneContentID: target.sourcePaneContentID,
      rootGeneration: target.rootGeneration
    )
  }

  func matches(_ context: FileTreeRootContext) -> Bool {
    workspaceID == context.workspaceID
      && workspaceTabID == context.workspaceTabID
      && rootPath == context.rootPath
      && sourcePaneContentID == context.sourcePaneContentID
      && rootGeneration == context.contextGeneration
  }
}

@MainActor
final class FileSearchSnapshotReconciler {
  struct PreparedRebuild: Sendable {
    let root: FileSearchRootIdentity
    let token: Int
    let actionID: ActionID?
    let actionContext: ActionContextSnapshot?
  }

  struct ActiveRebuild: Sendable {
    let prepared: PreparedRebuild
    let storageEpoch: Int
  }

  struct Target: Hashable, Sendable {
    let workspaceID: WorkspaceID
    let workspaceTabID: WorkspaceTabID
    let rootPath: String
    let sourcePaneContentID: PaneContentID
    let rootGeneration: FileTreeContextGeneration

    init(rootContext: FileTreeRootContext) {
      workspaceID = rootContext.workspaceID
      workspaceTabID = rootContext.workspaceTabID
      rootPath = rootContext.rootPath
      sourcePaneContentID = rootContext.sourcePaneContentID
      rootGeneration = rootContext.contextGeneration
    }
  }

  struct PendingLoad {
    let target: Target
    let rootContext: FileTreeRootContext
    let revalidateActiveQueryAfterSnapshot: Bool
    fileprivate let span: RuntimeTraceSpan?
  }

  struct ActiveLoad {
    let target: Target
    let rootContext: FileTreeRootContext
    let activatedRoot: FileSearchRootIdentity
    fileprivate let token: Int
    fileprivate let span: RuntimeTraceSpan?
  }

  enum Preparation {
    case coalesced
    case reused
    case load(PendingLoad)
  }

  enum LoadResult {
    case loaded(ActiveLoad, FileSearchStoredSnapshot)
    case failed(FileSearchRootIdentity)
    case stale(FileSearchRootIdentity?)
  }

  private struct ActiveLoadState: Equatable, Sendable {
    let target: Target
    let token: Int
    let activatedRoot: FileSearchRootIdentity
    var revalidateActiveQueryAfterSnapshot: Bool
  }

  private enum State: Equatable, Sendable {
    case loading(ActiveLoadState)
    case loaded(Target)
  }

  private let loadSnapshot: FileSearchRuntimeSnapshotLoader
  private let rebuildDependencies: FileSearchRebuildDependencies
  private let rootInvalidationWillEnterGate: FileSearchRuntimeRootInvalidationGateObserver
  private let clearRoot: FileSearchRuntimeRootClearer
  private let traceRecorder: RuntimeTraceRecorder?
  private let storageGate: FileSearchRuntimeStorageGate
  private var states: [WorkspaceTabID: State] = [:]
  private var scanTasks: [WorkspaceTabID: Task<Void, Never>] = [:]
  private var activeRebuilds: [WorkspaceTabID: PreparedRebuild] = [:]
  private var selectedTarget: Target?
  private var nextLoadToken = 0
  private var nextRebuildToken = 0

  init(
    loadSnapshot: @escaping FileSearchRuntimeSnapshotLoader,
    writeStatus: @escaping FileSearchRuntimeStatusWriter,
    replaceRecords: @escaping FileSearchRuntimeRecordReplacer,
    statusWriteWillEnterGate: @escaping FileSearchRuntimeStatusWriteGateObserver,
    recordReplaceWillEnterGate: @escaping FileSearchRuntimeRecordReplaceGateObserver,
    rootInvalidationWillEnterGate: @escaping FileSearchRuntimeRootInvalidationGateObserver,
    clearRoot: @escaping FileSearchRuntimeRootClearer,
    rebuildIndex: @escaping FileSearchRuntimeIndexer,
    traceRecorder: RuntimeTraceRecorder?
  ) {
    let storageGate = FileSearchRuntimeStorageGate()
    self.loadSnapshot = loadSnapshot
    self.rebuildDependencies = FileSearchRebuildDependencies(
      writeStatus: writeStatus,
      replaceRecords: replaceRecords,
      statusWriteWillEnterGate: statusWriteWillEnterGate,
      recordReplaceWillEnterGate: recordReplaceWillEnterGate,
      rebuildIndex: rebuildIndex,
      storageGate: storageGate
    )
    self.rootInvalidationWillEnterGate = rootInvalidationWillEnterGate
    self.clearRoot = clearRoot
    self.traceRecorder = traceRecorder
    self.storageGate = storageGate
  }

  func prepare(
    rootContext: FileTreeRootContext,
    revalidateActiveQueryAfterSnapshot: Bool,
    canReusePublishedSnapshot: Bool
  ) -> Preparation {
    let target = Target(rootContext: rootContext)
    let span = startTrace(rootContext: rootContext)
    selectedTarget = target

    if case .loading(var activeLoad) = states[target.workspaceTabID],
      activeLoad.target == target
    {
      activeLoad.revalidateActiveQueryAfterSnapshot =
        activeLoad.revalidateActiveQueryAfterSnapshot || revalidateActiveQueryAfterSnapshot
      states[target.workspaceTabID] = .loading(activeLoad)
      span?.finish(attributes: ["reconciliation.disposition": .string("coalesced")])
      return .coalesced
    }

    if case .loaded(let loadedTarget) = states[target.workspaceTabID],
      loadedTarget == target,
      canReusePublishedSnapshot
    {
      span?.finish(attributes: ["reconciliation.disposition": .string("reused")])
      return .reused
    }

    return .load(
      PendingLoad(
        target: target,
        rootContext: rootContext,
        revalidateActiveQueryAfterSnapshot: revalidateActiveQueryAfterSnapshot,
        span: span
      ))
  }

  func activate(_ pendingLoad: PendingLoad, root: FileSearchRootIdentity) -> ActiveLoad {
    let load = ActiveLoad(
      target: pendingLoad.target,
      rootContext: pendingLoad.rootContext,
      activatedRoot: root,
      token: nextLoadToken,
      span: pendingLoad.span
    )
    nextLoadToken += 1
    states[pendingLoad.target.workspaceTabID] = .loading(
      ActiveLoadState(
        target: pendingLoad.target,
        token: load.token,
        activatedRoot: root,
        revalidateActiveQueryAfterSnapshot: pendingLoad.revalidateActiveQueryAfterSnapshot
      ))
    return load
  }

  func failActivation(_ pendingLoad: PendingLoad, error: Error) {
    pendingLoad.span?.fail(
      error: error,
      attributes: ["reconciliation.disposition": .string("failed")]
    )
  }

  func load(
    _ load: ActiveLoad,
    selectedWorkspaceTabID: WorkspaceTabID?,
    acceptsActivatedRoot: @MainActor () -> Bool
  ) async -> LoadResult {
    let snapshot: FileSearchStoredSnapshot
    do {
      snapshot = try await loadSnapshot(
        load.rootContext,
        FileSearchPolicy.defaultScannerRecordLimit
      )
    } catch {
      guard isCurrent(load, selectedWorkspaceTabID: selectedWorkspaceTabID),
        acceptsActivatedRoot()
      else {
        load.span?.cancel(
          attributes: ["reconciliation.disposition": .string("stale_discarded")]
        )
        return .stale(rootIdentity(for: load.rootContext))
      }
      states[load.target.workspaceTabID] = nil
      load.span?.fail(
        error: error,
        attributes: ["reconciliation.disposition": .string("failed")]
      )
      return .failed(load.activatedRoot)
    }

    guard isCurrent(load, selectedWorkspaceTabID: selectedWorkspaceTabID),
      acceptsActivatedRoot()
    else {
      load.span?.cancel(
        attributes: ["reconciliation.disposition": .string("stale_discarded")]
      )
      return .stale(snapshot.root)
    }
    guard snapshot.root.matches(load.target) else {
      states[load.target.workspaceTabID] = nil
      load.span?.cancel(
        attributes: ["reconciliation.disposition": .string("stale_discarded")]
      )
      return .stale(snapshot.root)
    }
    return .loaded(load, snapshot)
  }

  func didPublish(
    _ load: ActiveLoad,
    recordCount: Int,
    targetActivated: Bool
  ) -> Bool {
    let shouldRevalidateActiveQuery: Bool
    if case .loading(let activeLoad) = states[load.target.workspaceTabID] {
      shouldRevalidateActiveQuery =
        targetActivated || activeLoad.revalidateActiveQueryAfterSnapshot
    } else {
      shouldRevalidateActiveQuery = targetActivated
    }
    states[load.target.workspaceTabID] = .loaded(load.target)
    load.span?.finish(
      attributes: [
        "reconciliation.disposition": .string("loaded"),
        "record_count": .number(Double(recordCount)),
      ]
    )
    return shouldRevalidateActiveQuery
  }

  func activeWorkIdentities(for tabID: WorkspaceTabID)
    -> Set<FileSearchPresentationWorkIdentity>
  {
    var identities = Set<FileSearchPresentationWorkIdentity>()
    if case .loading(let load) = states[tabID] {
      identities.insert(FileSearchPresentationWorkIdentity(load.target))
    }
    if let rebuild = activeRebuilds[tabID] {
      identities.insert(FileSearchPresentationWorkIdentity(rebuild.root))
    }
    return identities
  }

  var activeTabIDs: Set<WorkspaceTabID> {
    Set(scanTasks.keys).union(states.keys)
  }

  func clearSelectedTarget() {
    selectedTarget = nil
  }

  func isLoading(tabID: WorkspaceTabID) -> Bool {
    if case .loading = states[tabID] { return true }
    return false
  }

  func clearLoadingState(for tabID: WorkspaceTabID) {
    if case .loading = states[tabID] {
      states[tabID] = nil
    }
  }

  func cancel(tabID: WorkspaceTabID, invalidating root: FileSearchRootIdentity?) {
    if let root {
      rootInvalidationWillEnterGate(root)
      storageGate.invalidate(root: root)
    }
    scanTasks[tabID]?.cancel()
    scanTasks[tabID] = nil
    activeRebuilds[tabID] = nil
    states[tabID] = nil
  }

  func stop() {
    selectedTarget = nil
    states = [:]
    scanTasks = [:]
    activeRebuilds = [:]
  }

  func invalidateStorage(for root: FileSearchRootIdentity) {
    storageGate.invalidate(root: root)
  }

  func resetStorage(for root: FileSearchRootIdentity) throws {
    try storageGate.reset(root: root, clearRoot: clearRoot)
  }

  func prepareRebuild(
    root: FileSearchRootIdentity,
    actionID: ActionID?,
    actionContext: ActionContextSnapshot?
  ) -> PreparedRebuild {
    let rebuild = PreparedRebuild(
      root: root,
      token: nextRebuildToken,
      actionID: actionID,
      actionContext: actionContext
    )
    nextRebuildToken += 1
    scanTasks[root.workspaceTabID]?.cancel()
    activeRebuilds[root.workspaceTabID] = rebuild
    return rebuild
  }

  func activateStorage(for rebuild: PreparedRebuild) -> ActiveRebuild {
    ActiveRebuild(
      prepared: rebuild,
      storageEpoch: storageGate.invalidateAndReturnEpoch(root: rebuild.root)
    )
  }

  func startRebuild(
    _ rebuild: ActiveRebuild,
    state: FileSearchRebuildStateContext
  ) {
    let operation = FileSearchRebuildOperation(
      root: rebuild.prepared.root,
      token: rebuild.prepared.token,
      storageEpoch: rebuild.storageEpoch,
      actionID: rebuild.prepared.actionID,
      actionContext: rebuild.prepared.actionContext
    )
    scanTasks[rebuild.prepared.root.workspaceTabID] = FileSearchRebuildCoordinator(
      operation: operation,
      dependencies: rebuildDependencies,
      state: state
    ).start()
  }

  func activeRebuildTask(for tabID: WorkspaceTabID) -> Task<Void, Never>? {
    scanTasks[tabID]
  }

  func activeRebuildRoot(for tabID: WorkspaceTabID) -> FileSearchRootIdentity? {
    activeRebuilds[tabID]?.root
  }

  func finishRebuild(root: FileSearchRootIdentity, token: Int) -> Bool {
    guard activeRebuilds[root.workspaceTabID]?.token == token else {
      return false
    }
    activeRebuilds[root.workspaceTabID] = nil
    scanTasks[root.workspaceTabID] = nil
    return true
  }

  func shouldRebuild(status: FileSearchIndexStatus) -> Bool {
    switch status {
    case .idle, .queued, .indexing, .failed, .unavailable, .stale:
      return true
    case .ready, .limited:
      return false
    }
  }

  func isSearchableStatus(_ status: FileSearchIndexStatus) -> Bool {
    switch status {
    case .ready, .limited, .stale:
      return true
    case .idle, .queued, .indexing, .failed, .unavailable:
      return false
    }
  }

  func summary(_ status: FileSearchIndexStatus, count: Int) -> FileSearchIndexSummary {
    switch status {
    case .indexing(let summary), .ready(let summary), .stale(let summary),
      .limited(let summary):
      return summary
    case .failed(_, let summary):
      return summary ?? FileSearchIndexSummary(indexedCount: count)
    case .idle, .queued, .unavailable:
      return FileSearchIndexSummary()
    }
  }

  private func isCurrent(
    _ load: ActiveLoad,
    selectedWorkspaceTabID: WorkspaceTabID?
  ) -> Bool {
    guard
      selectedWorkspaceTabID == load.target.workspaceTabID,
      selectedTarget == load.target,
      case .loading(let activeLoad) = states[load.target.workspaceTabID]
    else {
      return false
    }
    return activeLoad.token == load.token && activeLoad.activatedRoot == load.activatedRoot
  }

  private func startTrace(rootContext: FileTreeRootContext) -> RuntimeTraceSpan? {
    traceRecorder?.startSpan(
      name: "file.search.snapshot.reconcile",
      category: .startup,
      attributes: [
        "workspace_id": .string(rootContext.workspaceID.rawValue),
        "workspace_tab_id": .string(rootContext.workspaceTabID.rawValue),
        "source_pane_content_id": .string(rootContext.sourcePaneContentID.rawValue),
        "root_generation": .number(Double(rootContext.contextGeneration.rawValue)),
        "root_path": .string(FileSearchDiagnostics.displayPath(rootContext.rootPath)),
      ]
    )
  }

  private func rootIdentity(for rootContext: FileTreeRootContext) -> FileSearchRootIdentity? {
    try? FileSearchRootIdentity(
      workspaceID: rootContext.workspaceID,
      workspaceTabID: rootContext.workspaceTabID,
      rootPath: rootContext.rootPath,
      sourcePaneContentID: rootContext.sourcePaneContentID,
      rootGeneration: rootContext.contextGeneration
    )
  }
}

extension FileSearchRootIdentity {
  func matches(_ target: FileSearchSnapshotReconciler.Target) -> Bool {
    workspaceID == target.workspaceID
      && workspaceTabID == target.workspaceTabID
      && rootPath == target.rootPath
      && sourcePaneContentID == target.sourcePaneContentID
      && rootGeneration == target.rootGeneration
  }

  func matches(rootContext: FileTreeRootContext) -> Bool {
    workspaceID == rootContext.workspaceID
      && workspaceTabID == rootContext.workspaceTabID
      && rootPath == rootContext.rootPath
      && sourcePaneContentID == rootContext.sourcePaneContentID
      && rootGeneration == rootContext.contextGeneration
  }
}
