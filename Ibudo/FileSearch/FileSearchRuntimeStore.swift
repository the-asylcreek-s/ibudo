import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import Observation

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

private struct FileSearchReconciliationTarget: Hashable, Sendable {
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

private struct FileSearchRootInvalidationKey: Hashable, Sendable {
  let workspaceID: WorkspaceID
  let workspaceTabID: WorkspaceTabID
  let rootPath: String
  let sourcePaneContentID: PaneContentID
  let rootGeneration: FileTreeContextGeneration

  init(root: FileSearchRootIdentity) {
    workspaceID = root.workspaceID
    workspaceTabID = root.workspaceTabID
    rootPath = root.rootPath
    sourcePaneContentID = root.sourcePaneContentID
    rootGeneration = root.rootGeneration
  }
}

private struct FileSearchActiveRebuild: Sendable {
  let root: FileSearchRootIdentity
  let token: Int
}

private struct FileSearchActiveSnapshotLoad: Equatable, Sendable {
  let target: FileSearchReconciliationTarget
  let token: Int
  let activatedRoot: FileSearchRootIdentity
  var revalidateActiveQueryAfterSnapshot: Bool
}

private enum FileSearchSnapshotReconciliationState: Equatable, Sendable {
  case loading(FileSearchActiveSnapshotLoad)
  case loaded(FileSearchReconciliationTarget)
}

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

  fileprivate init(_ target: FileSearchReconciliationTarget) {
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

private final class FileSearchRuntimeStorageGate: @unchecked Sendable {
  private let lock = NSLock()
  private var rootInvalidationEpochs: [FileSearchRootInvalidationKey: Int] = [:]

  func currentEpoch(for root: FileSearchRootIdentity) -> Int {
    lock.withLock {
      rootInvalidationEpochs[FileSearchRootInvalidationKey(root: root), default: 0]
    }
  }

  func reset(root: FileSearchRootIdentity, clearRoot: (FileSearchRootIdentity) throws -> Void)
    throws
  {
    try lock.withLock {
      let key = FileSearchRootInvalidationKey(root: root)
      try clearRoot(root)
      rootInvalidationEpochs[key, default: 0] += 1
    }
  }

  func invalidate(root: FileSearchRootIdentity) {
    lock.withLock {
      let key = FileSearchRootInvalidationKey(root: root)
      rootInvalidationEpochs[key, default: 0] += 1
    }
  }

  func invalidateAndReturnEpoch(root: FileSearchRootIdentity) -> Int {
    lock.withLock {
      let key = FileSearchRootInvalidationKey(root: root)
      rootInvalidationEpochs[key, default: 0] += 1
      return rootInvalidationEpochs[key, default: 0]
    }
  }

  func writeStatusIfCurrent(
    root: FileSearchRootIdentity,
    epoch: Int,
    status: FileSearchIndexStatus,
    writer: (FileSearchRootIdentity, FileSearchIndexStatus) throws -> Void
  ) throws -> Bool {
    try lock.withLock {
      guard rootInvalidationEpochs[FileSearchRootInvalidationKey(root: root), default: 0] == epoch
      else {
        return false
      }
      try writer(root, status)
      return true
    }
  }

  func replaceRecordsIfCurrent(
    root: FileSearchRootIdentity,
    epoch: Int,
    records: [FileSearchRecord],
    replacer: (FileSearchRootIdentity, [FileSearchRecord]) throws -> Void
  ) throws -> Bool {
    try lock.withLock {
      guard rootInvalidationEpochs[FileSearchRootInvalidationKey(root: root), default: 0] == epoch
      else {
        return false
      }
      try replacer(root, records)
      return true
    }
  }
}

@MainActor
@Observable
final class FileSearchRuntimeStore {
  private var models: [WorkspaceTabID: FileSearchRuntimeModel] = [:]
  @ObservationIgnored private let loadSnapshot: FileSearchRuntimeSnapshotLoader
  @ObservationIgnored private let writeStatus: FileSearchRuntimeStatusWriter
  @ObservationIgnored private let replaceRecords: FileSearchRuntimeRecordReplacer
  @ObservationIgnored private let statusWriteWillEnterGate: FileSearchRuntimeStatusWriteGateObserver
  @ObservationIgnored private let recordReplaceWillEnterGate:
    FileSearchRuntimeRecordReplaceGateObserver
  @ObservationIgnored private let rootInvalidationWillEnterGate:
    FileSearchRuntimeRootInvalidationGateObserver
  @ObservationIgnored private let clearRoot: FileSearchRuntimeRootClearer
  @ObservationIgnored private let markStoredStale: FileSearchRuntimeStaleMarker
  @ObservationIgnored private let rebuildIndex: FileSearchRuntimeIndexer
  @ObservationIgnored private let searchRecords: FileSearchRuntimeCachedSearcher
  @ObservationIgnored private let recordActivity: FileSearchRuntimeActivityRecorder?
  @ObservationIgnored private let traceRecorder: RuntimeTraceRecorder?
  @ObservationIgnored private var selectedWorkspaceTabID: WorkspaceTabID?
  @ObservationIgnored private var scanTasks: [WorkspaceTabID: Task<Void, Never>] = [:]
  @ObservationIgnored private var searchTasks: [WorkspaceTabID: Task<Void, Never>] = [:]
  @ObservationIgnored private var staleMarkerTasks: [WorkspaceTabID: Task<Void, Never>] = [:]
  @ObservationIgnored private var activeRebuilds: [WorkspaceTabID: FileSearchActiveRebuild] = [:]
  @ObservationIgnored private var snapshotReconciliationStates:
    [WorkspaceTabID: FileSearchSnapshotReconciliationState] = [:]
  @ObservationIgnored private var activeSearches: [WorkspaceTabID: FileSearchRequestIdentity] = [:]
  @ObservationIgnored private var nextRebuildToken = 0
  @ObservationIgnored private var nextSnapshotLoadToken = 0
  @ObservationIgnored private var selectedReconciliationTarget: FileSearchReconciliationTarget?
  @ObservationIgnored private let storageGate = FileSearchRuntimeStorageGate()

  init(
    indexStore: FileSearchIndexStore,
    indexService: LocalFileSearchIndexService = LocalFileSearchIndexService(),
    searchRecords overrideSearchRecords: FileSearchRuntimeCachedSearcher? = nil,
    recordActivity: FileSearchRuntimeActivityRecorder? = nil,
    traceRecorder: RuntimeTraceRecorder?
  ) {
    self.loadSnapshot = { rootContext, limit in
      if let snapshot = try indexStore.latestSnapshotForRootScope(
        rootContext: rootContext, limit: limit)
      {
        return snapshot
      }
      let root = try FileSearchRootIdentity(
        workspaceID: rootContext.workspaceID,
        workspaceTabID: rootContext.workspaceTabID,
        rootPath: rootContext.rootPath,
        sourcePaneContentID: rootContext.sourcePaneContentID,
        rootGeneration: rootContext.contextGeneration
      )
      return try indexStore.recordsForRoot(root: root, limit: limit)
    }
    self.writeStatus = { root, status in
      try indexStore.upsertRootStatus(
        root: root,
        status: status,
        generation: root.indexGeneration,
        contentRevision: root.contentRevision
      )
    }
    self.replaceRecords = { root, records in
      try Task.checkCancellation()
      try indexStore.replaceRecords(root: root, generation: root.indexGeneration, records: records)
    }
    self.statusWriteWillEnterGate = { _, _ in }
    self.recordReplaceWillEnterGate = { _, _ in }
    self.rootInvalidationWillEnterGate = { _ in }
    self.clearRoot = { root in try indexStore.clearRootScope(root: root) }
    self.markStoredStale = { root, reason in try indexStore.markStale(root: root, reason: reason) }
    self.rebuildIndex = { request in await indexService.rebuild(request) }
    self.searchRecords =
      overrideSearchRecords ?? { records, root, query, limit in
        try await FileSearchQueryService().query(
          records: records, root: root, query: query, limit: limit)
      }
    self.recordActivity = recordActivity
    self.traceRecorder = traceRecorder
  }

  init(
    loadSnapshot: @escaping FileSearchRuntimeSnapshotLoader,
    writeStatus: @escaping FileSearchRuntimeStatusWriter = { _, _ in },
    replaceRecords: @escaping FileSearchRuntimeRecordReplacer = { _, _ in },
    statusWriteWillEnterGate: @escaping FileSearchRuntimeStatusWriteGateObserver = { _, _ in },
    recordReplaceWillEnterGate: @escaping FileSearchRuntimeRecordReplaceGateObserver = { _, _ in },
    rootInvalidationWillEnterGate: @escaping FileSearchRuntimeRootInvalidationGateObserver = { _ in
    },
    clearRoot: @escaping FileSearchRuntimeRootClearer = { _ in },
    markStoredStale: @escaping FileSearchRuntimeStaleMarker = { _, _ in },
    rebuildIndex: @escaping FileSearchRuntimeIndexer,
    searchRecords: @escaping FileSearchRuntimeCachedSearcher = { records, root, query, limit in
      try await FileSearchQueryService().query(
        records: records, root: root, query: query, limit: limit)
    },
    recordActivity: FileSearchRuntimeActivityRecorder? = nil,
    traceRecorder: RuntimeTraceRecorder? = nil
  ) {
    self.loadSnapshot = loadSnapshot
    self.writeStatus = writeStatus
    self.replaceRecords = replaceRecords
    self.statusWriteWillEnterGate = statusWriteWillEnterGate
    self.recordReplaceWillEnterGate = recordReplaceWillEnterGate
    self.rootInvalidationWillEnterGate = rootInvalidationWillEnterGate
    self.clearRoot = clearRoot
    self.markStoredStale = markStoredStale
    self.rebuildIndex = rebuildIndex
    self.searchRecords = searchRecords
    self.recordActivity = recordActivity
    self.traceRecorder = traceRecorder
  }

  func model(for tabID: WorkspaceTabID) -> FileSearchRuntimeModel? {
    models[tabID]
  }

  func currentRootSnapshot(for tabID: WorkspaceTabID) -> FileSearchRuntimeSnapshot? {
    models[tabID]?.snapshot
  }

  func activePresentationWorkIdentities(for tabID: WorkspaceTabID)
    -> Set<FileSearchPresentationWorkIdentity>
  {
    var identities = Set<FileSearchPresentationWorkIdentity>()
    if case .loading(let load) = snapshotReconciliationStates[tabID] {
      identities.insert(FileSearchPresentationWorkIdentity(load.target))
    }
    if let search = activeSearches[tabID] {
      identities.insert(FileSearchPresentationWorkIdentity(search.rootIdentity))
    }
    if let rebuild = activeRebuilds[tabID] {
      identities.insert(FileSearchPresentationWorkIdentity(rebuild.root))
    }
    return identities
  }

  func hasActivePresentationWork(for tabID: WorkspaceTabID) -> Bool {
    !activePresentationWorkIdentities(for: tabID).isEmpty
  }

  func currentRootSearchCandidates(
    for tabID: WorkspaceTabID,
    matching rawQuery: String,
    limit: Int = FileSearchPolicy.defaultQueryLimit
  ) -> (root: FileSearchRootIdentity, records: [FileSearchRecord])? {
    guard let model = models[tabID], let root = model.rootIdentity else {
      return nil
    }
    return (root, model.rootSearchCandidateRecords(matching: rawQuery, limit: limit))
  }

  func reconcileSelectedTab(
    context: ActionContextSnapshot,
    fileTreePanelState: FileTreePanelState?,
    liveTabIDs: Set<WorkspaceTabID>,
    revalidateActiveQueryAfterSnapshot: Bool = false
  ) async {
    closeRemovedModels(liveTabIDs: liveTabIDs)

    guard
      let workspaceID = context.workspace?.id,
      let workspaceTabID = context.workspaceTab?.id
    else {
      deactivateSelectedModel()
      selectedWorkspaceTabID = nil
      selectedReconciliationTarget = nil
      cancelAll()
      return
    }
    guard liveTabIDs.contains(workspaceTabID) else {
      deactivateSelectedModel()
      selectedWorkspaceTabID = nil
      selectedReconciliationTarget = nil
      cancelWork(for: workspaceTabID)
      return
    }
    select(workspaceTabID)

    let model = model(workspaceID: workspaceID, workspaceTabID: workspaceTabID)
    guard let rootContext = fileTreePanelState?.rootContext else {
      let previousRoot = model.rootIdentity
      cancelWork(for: workspaceTabID, invalidating: previousRoot)
      selectedReconciliationTarget = nil
      model.markUnavailable(
        unavailableReason(from: context),
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID
      )
      trace("file.search.root_unavailable", root: nil, status: .succeeded)
      return
    }

    let previousRoot = model.rootIdentity
    let targetActivated =
      !model.isRootActive || previousRoot?.matches(rootContext: rootContext) != true
    if let previousRoot, !previousRoot.matches(rootContext: rootContext) {
      cancelWork(for: workspaceTabID, invalidating: previousRoot)
    }

    let reconciliationTarget = FileSearchReconciliationTarget(rootContext: rootContext)
    let reconciliationSpan = startReconciliationTrace(rootContext: rootContext)
    selectedReconciliationTarget = reconciliationTarget
    if case .loading(var activeSnapshotLoad) = snapshotReconciliationStates[workspaceTabID],
      activeSnapshotLoad.target == reconciliationTarget
    {
      activeSnapshotLoad.revalidateActiveQueryAfterSnapshot =
        activeSnapshotLoad.revalidateActiveQueryAfterSnapshot || revalidateActiveQueryAfterSnapshot
      snapshotReconciliationStates[workspaceTabID] = .loading(activeSnapshotLoad)
      reconciliationSpan?.finish(
        attributes: ["reconciliation.disposition": .string("coalesced")]
      )
      return
    }
    if case .loaded(let loadedTarget) = snapshotReconciliationStates[workspaceTabID],
      loadedTarget == reconciliationTarget,
      model.isRootActive,
      model.rootIdentity?.matches(reconciliationTarget) == true
    {
      reconciliationSpan?.finish(
        attributes: ["reconciliation.disposition": .string("reused")]
      )
      return
    }

    let activatedRoot: FileSearchRootIdentity
    do {
      activatedRoot = try model.retarget(rootContext: rootContext)
    } catch {
      reconciliationSpan?.fail(
        error: error,
        attributes: ["reconciliation.disposition": .string("failed")]
      )
      cancelWork(for: workspaceTabID, invalidating: previousRoot)
      model.markUnavailable(
        .invalidPath, workspaceID: workspaceID, workspaceTabID: workspaceTabID)
      trace("file.search.root_unavailable", root: nil, status: .failed)
      return
    }
    let returnedFromInactiveRoot = model.restoredInactiveRoot
    let snapshotLoad = FileSearchActiveSnapshotLoad(
      target: reconciliationTarget,
      token: nextSnapshotLoadToken,
      activatedRoot: activatedRoot,
      revalidateActiveQueryAfterSnapshot: revalidateActiveQueryAfterSnapshot
    )
    nextSnapshotLoadToken += 1
    snapshotReconciliationStates[workspaceTabID] = .loading(snapshotLoad)

    let snapshot: FileSearchStoredSnapshot
    do {
      snapshot = try await loadSnapshot(rootContext, FileSearchPolicy.defaultScannerRecordLimit)
    } catch {
      guard isCurrentSnapshotLoad(snapshotLoad) else {
        reconciliationSpan?.cancel(
          attributes: ["reconciliation.disposition": .string("stale_discarded")]
        )
        trace(
          "file.search.result_stale_discarded",
          root: try? FileSearchRootIdentity(
            workspaceID: rootContext.workspaceID,
            workspaceTabID: rootContext.workspaceTabID,
            rootPath: rootContext.rootPath,
            sourcePaneContentID: rootContext.sourcePaneContentID,
            rootGeneration: rootContext.contextGeneration
          ),
          status: .succeeded
        )
        return
      }
      snapshotReconciliationStates[workspaceTabID] = nil
      reconciliationSpan?.fail(
        error: error,
        attributes: ["reconciliation.disposition": .string("failed")]
      )
      model.publishStored(
        root: activatedRoot, status: .unavailable(.storageUnavailable), records: [])
      trace("file.search.index_failed", root: activatedRoot, status: .failed)
      return
    }
    guard isCurrentSnapshotLoad(snapshotLoad) else {
      reconciliationSpan?.cancel(
        attributes: ["reconciliation.disposition": .string("stale_discarded")]
      )
      trace("file.search.result_stale_discarded", root: snapshot.root, status: .succeeded)
      return
    }
    guard snapshot.root.matches(reconciliationTarget) else {
      snapshotReconciliationStates[workspaceTabID] = nil
      reconciliationSpan?.cancel(
        attributes: ["reconciliation.disposition": .string("stale_discarded")]
      )
      trace("file.search.result_stale_discarded", root: snapshot.root, status: .succeeded)
      return
    }
    let shouldRevalidateActiveQuery: Bool
    if case .loading(let activeSnapshotLoad) = snapshotReconciliationStates[workspaceTabID] {
      shouldRevalidateActiveQuery =
        targetActivated || activeSnapshotLoad.revalidateActiveQueryAfterSnapshot
    } else {
      shouldRevalidateActiveQuery = targetActivated
    }
    let root = model.retarget(rootIdentity: snapshot.root)

    trace("file.search.root_resolved", root: root, status: .succeeded)

    model.publishStored(root: root, status: snapshot.status, records: snapshot.records)
    snapshotReconciliationStates[workspaceTabID] = .loaded(reconciliationTarget)
    reconciliationSpan?.finish(
      attributes: [
        "reconciliation.disposition": .string("loaded"),
        "record_count": .number(Double(snapshot.records.count)),
      ]
    )
    trace("file.search.index_loaded", root: root, status: .succeeded)
    if shouldRevalidateActiveQuery,
      isSearchableStatus(snapshot.status),
      root.matches(rootContext: rootContext),
      !model.query.normalizedText.isEmpty
    {
      searchCurrentRootIfInactive(tabID: workspaceTabID, root: root, query: model.query)
    }
    if returnedFromInactiveRoot || shouldRebuild(status: snapshot.status, records: snapshot.records)
    {
      guard !hasActiveRebuild(for: root) else {
        return
      }
      enqueueRebuild(root: root, reason: "reconcile")
    }
  }

  func searchCurrentRoot(
    tabID: WorkspaceTabID,
    query: FileSearchQuery,
    preservingAcceptedPresentation: Bool = false
  ) {
    guard selectedWorkspaceTabID == tabID, let model = models[tabID], let root = model.rootIdentity
    else {
      return
    }
    searchTasks[tabID]?.cancel()
    guard
      let requestIdentity = model.beginSearch(
        root: root,
        query: query,
        preservingAcceptedPresentation: preservingAcceptedPresentation
      )
    else {
      activeSearches[tabID] = nil
      searchTasks[tabID] = nil
      return
    }
    let records = model.records
    let status = model.status
    activeSearches[tabID] = requestIdentity
    trace("file.search.query_started", root: root, status: .succeeded)
    searchTasks[tabID] = Task { [searchRecords, weak self] in
      defer {
        Task { @MainActor [weak self] in
          if self?.activeSearches[tabID] == requestIdentity {
            self?.activeSearches[tabID] = nil
            self?.searchTasks[tabID] = nil
          }
        }
      }
      do {
        let result = try await searchRecords(records, root, query, query.limit)
        guard !Task.isCancelled else {
          return
        }
        await MainActor.run {
          guard
            result.root == requestIdentity.rootIdentity,
            self?.models[tabID]?.applySearchResult(
              requestIdentity: requestIdentity,
              query: result.query,
              status: status,
              results: result.results
            ) == true
          else {
            self?.trace("file.search.result_stale_discarded", root: root, status: .succeeded)
            return
          }
          self?.trace("file.search.query_completed", root: root, status: .succeeded)
        }
      } catch {
        guard !Task.isCancelled else {
          await MainActor.run {
            self?.trace("file.search.result_stale_discarded", root: root, status: .succeeded)
          }
          return
        }
        await MainActor.run {
          guard
            self?.selectedWorkspaceTabID == tabID,
            self?.models[tabID]?.applySearchFailure(
              requestIdentity: requestIdentity,
              query: query
            ) == true
          else {
            self?.trace("file.search.result_stale_discarded", root: root, status: .succeeded)
            return
          }
          self?.trace("file.search.query_failed", root: root, status: .failed)
        }
      }
    }
  }

  func retryFailedActiveRoot(
    rootContext: FileTreeRootContext,
    context: ActionContextSnapshot? = nil,
    fileTreePanelState: FileTreePanelState? = nil,
    liveTabIDs: Set<WorkspaceTabID> = []
  ) {
    let tabID = rootContext.workspaceTabID
    guard
      selectedWorkspaceTabID == tabID,
      let model = models[tabID],
      let root = model.rootIdentity,
      root.matches(rootContext: rootContext)
    else {
      return
    }
    if case .failed(let reason, _) = model.status, reason == .failedQuery {
      _ = model.applyIndexResult(
        root: root,
        status: .ready(.init(indexedCount: model.records.count)),
        records: model.records
      )
      searchCurrentRootIfInactive(
        tabID: tabID,
        root: root,
        query: model.query,
        preservingAcceptedPresentation: true
      )
      return
    }
    if case .failed = model.status {
      enqueueRebuild(root: root, reason: "file_tree_refresh_retry")
      return
    }
    guard model.status == .unavailable(.storageUnavailable),
      let context,
      let fileTreePanelState,
      !liveTabIDs.isEmpty
    else {
      return
    }
    Task { @MainActor [weak self] in
      await self?.reconcileSelectedTab(
        context: context,
        fileTreePanelState: fileTreePanelState,
        liveTabIDs: liveTabIDs,
        revalidateActiveQueryAfterSnapshot: true
      )
    }
  }

  private func searchCurrentRootIfInactive(
    tabID: WorkspaceTabID,
    root: FileSearchRootIdentity,
    query: FileSearchQuery,
    preservingAcceptedPresentation: Bool = false
  ) {
    guard selectedWorkspaceTabID == tabID,
      let model = models[tabID],
      model.rootIdentity == root
    else {
      return
    }
    let currentRequest = FileSearchRequestIdentity(
      rootIdentity: root,
      queryGeneration: model.queryGeneration
    )
    guard activeSearches[tabID] != currentRequest else {
      return
    }
    searchCurrentRoot(
      tabID: tabID,
      query: query,
      preservingAcceptedPresentation: preservingAcceptedPresentation
    )
  }

  func rebuildCurrentRoot(
    actionID: ActionID,
    target: FileSearchDiagnosticActionTarget,
    context: ActionContextSnapshot
  ) -> FileSearchDiagnosticActionResult {
    guard let root = currentRoot(for: target.rootPath) else {
      return .unavailable(
        ActionUnavailable(
          reason: "No selected file search root is available.",
          diagnosticCode: "missing_file_search_root"
        ))
    }
    recordDiagnosticActivity(
      eventType: "file_search.rebuild.started",
      severity: .info,
      status: .started,
      summary: "File search rebuild started",
      actionID: actionID,
      root: root,
      context: context
    )
    enqueueRebuild(
      root: root,
      reason: "user_invoked",
      userActionID: actionID,
      userActionContext: context
    )
    return .succeeded
  }

  func resetCurrentRoot(
    actionID: ActionID,
    target: FileSearchDiagnosticActionTarget,
    context: ActionContextSnapshot
  ) -> FileSearchDiagnosticActionResult {
    guard let root = currentRoot(for: target.rootPath) else {
      return .unavailable(
        ActionUnavailable(
          reason: "No selected file search root is available.",
          diagnosticCode: "missing_file_search_root"
        ))
    }
    recordDiagnosticActivity(
      eventType: "file_search.reset.started",
      severity: .info,
      status: .started,
      summary: "File search reset started",
      actionID: actionID,
      root: root,
      context: context
    )
    trace("file.search.reset_started", root: root, status: .succeeded)
    do {
      try storageGate.reset(root: root, clearRoot: clearRoot)
      cancelWork(for: root.workspaceTabID, invalidating: root)
      _ = models[root.workspaceTabID]?.clearIndex(root: root)
      trace("file.search.reset_completed", root: root, status: .succeeded)
      recordDiagnosticActivity(
        eventType: "file_search.reset.succeeded",
        severity: .success,
        status: .succeeded,
        summary: "File search reset completed",
        actionID: actionID,
        root: root,
        context: context
      )
      return .succeeded
    } catch {
      trace("file.search.reset_failed", root: root, status: .failed)
      recordDiagnosticActivity(
        eventType: "file_search.reset.failed",
        severity: .error,
        status: .failed,
        summary: "File search reset failed",
        message: error.localizedDescription,
        actionID: actionID,
        diagnosticCode: "file_search_reset_failed",
        root: root,
        context: context
      )
      return .failed(
        FileSearchDiagnosticActionHandlers.failure(
          actionID,
          "File search reset failed.",
          "file_search_reset_failed"
        ))
    }
  }

  func markActiveRootStaleAndRebuild(scope: LocalFileWatchScope, reason: String) {
    guard
      case .treeRoot(let treeScope) = scope,
      selectedWorkspaceTabID == treeScope.workspaceTabID,
      let model = models[treeScope.workspaceTabID],
      let current = model.rootIdentity,
      current.workspaceID == treeScope.workspaceID,
      current.workspaceTabID == treeScope.workspaceTabID,
      current.rootPath == treeScope.rootPath,
      current.sourcePaneContentID == treeScope.sourcePaneContentID
    else {
      return
    }

    let summary = summary(from: model)
    let oldRoot = current
    staleMarkerTasks[treeScope.workspaceTabID]?.cancel()
    staleMarkerTasks[treeScope.workspaceTabID] = Task { [markStoredStale] in
      try? await markStoredStale(oldRoot, reason)
    }
    guard let nextRoot = model.markActiveRootStale(summary: summary) else {
      return
    }
    if case .loading = snapshotReconciliationStates[treeScope.workspaceTabID] {
      snapshotReconciliationStates[treeScope.workspaceTabID] = nil
    }
    storageGate.invalidate(root: oldRoot)
    trace("file.search.index_stale_marked", root: nextRoot, status: .succeeded)
    enqueueRebuild(root: nextRoot, reason: reason)
  }

  func stop() {
    cancelAll()
    selectedWorkspaceTabID = nil
    selectedReconciliationTarget = nil
    snapshotReconciliationStates = [:]
    activeSearches = [:]
    for model in models.values {
      model.close()
    }
    models = [:]
  }

  private func model(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID
  ) -> FileSearchRuntimeModel {
    if let model = models[workspaceTabID] {
      return model
    }
    let model = FileSearchRuntimeModel(workspaceID: workspaceID, workspaceTabID: workspaceTabID)
    models[workspaceTabID] = model
    return model
  }

  private func select(_ workspaceTabID: WorkspaceTabID) {
    guard selectedWorkspaceTabID != workspaceTabID else {
      return
    }
    if let previousTabID = selectedWorkspaceTabID {
      cancelWork(for: previousTabID)
      models[previousTabID]?.deactivate()
    }
    selectedWorkspaceTabID = workspaceTabID
  }

  private func deactivateSelectedModel() {
    guard let selectedWorkspaceTabID else {
      return
    }
    cancelWork(for: selectedWorkspaceTabID)
    models[selectedWorkspaceTabID]?.deactivate()
  }

  private func enqueueRebuild(
    root: FileSearchRootIdentity,
    reason: String,
    userActionID: ActionID? = nil,
    userActionContext: ActionContextSnapshot? = nil
  ) {
    guard selectedWorkspaceTabID == root.workspaceTabID else {
      return
    }
    let rebuildToken = nextRebuildToken
    nextRebuildToken += 1
    scanTasks[root.workspaceTabID]?.cancel()
    activeRebuilds[root.workspaceTabID] = FileSearchActiveRebuild(root: root, token: rebuildToken)
    models[root.workspaceTabID]?.markQueued(root: root)
    trace("file.search.index_queued", root: root, status: .succeeded)
    let rebuildEpoch = storageGate.invalidateAndReturnEpoch(root: root)
    scanTasks[root.workspaceTabID] = Task.detached {
      [
        writeStatus, replaceRecords, statusWriteWillEnterGate, recordReplaceWillEnterGate,
        rebuildIndex,
        storageGate
      ] in
      defer {
        Task { @MainActor [weak self] in
          self?.finishRebuild(root: root, token: rebuildToken)
        }
      }
      do {
        guard
          try await self.writeStatusIfCurrent(
            root: root,
            epoch: rebuildEpoch,
            status: .queued,
            writer: writeStatus,
            willEnterGate: statusWriteWillEnterGate,
            storageGate: storageGate
          )
        else {
          await MainActor.run { [weak self] in
            self?.recordRebuildFailureActivityIfNeeded(
              actionID: userActionID,
              context: userActionContext,
              root: root,
              message: "File search rebuild was canceled before writing queued status.",
              diagnosticCode: "file_search_rebuild_canceled"
            )
          }
          return
        }
      } catch {
        guard !Task.isCancelled else {
          await MainActor.run { [weak self] in
            self?.trace("file.search.result_stale_discarded", root: root, status: .succeeded)
            self?.recordRebuildFailureActivityIfNeeded(
              actionID: userActionID,
              context: userActionContext,
              root: root,
              message: "File search rebuild was canceled.",
              diagnosticCode: "file_search_rebuild_canceled"
            )
          }
          return
        }
        await MainActor.run { [weak self] in
          guard self?.acceptsActiveRoot(root) == true else {
            self?.trace("file.search.result_stale_discarded", root: root, status: .succeeded)
            self?.recordRebuildFailureActivityIfNeeded(
              actionID: userActionID,
              context: userActionContext,
              root: root,
              message: "File search rebuild target became stale.",
              diagnosticCode: "file_search_rebuild_stale"
            )
            return
          }
          _ = self?.models[root.workspaceTabID]?.applyIndexResult(
            root: root,
            status: .failed(.failedIndexing, nil),
            records: []
          )
          self?.recordRebuildFailureActivityIfNeeded(
            actionID: userActionID,
            context: userActionContext,
            root: root,
            message: error.localizedDescription
          )
        }
        return
      }
      guard !Task.isCancelled else {
        await MainActor.run { [weak self] in
          self?.trace("file.search.result_stale_discarded", root: root, status: .succeeded)
          self?.recordRebuildFailureActivityIfNeeded(
            actionID: userActionID,
            context: userActionContext,
            root: root,
            message: "File search rebuild was canceled.",
            diagnosticCode: "file_search_rebuild_canceled"
          )
        }
        return
      }
      let canStart = await MainActor.run { [weak self] in
        guard self?.acceptsActiveRoot(root) == true else {
          self?.trace("file.search.result_stale_discarded", root: root, status: .succeeded)
          self?.recordRebuildFailureActivityIfNeeded(
            actionID: userActionID,
            context: userActionContext,
            root: root,
            message: "File search rebuild target became stale.",
            diagnosticCode: "file_search_rebuild_stale"
          )
          return false
        }
        self?.models[root.workspaceTabID]?.markIndexing(root: root)
        self?.trace("file.search.index_started", root: root, status: .succeeded)
        return true
      }
      guard canStart else {
        return
      }

      let result = await rebuildIndex(LocalFileSearchIndexRequest(rootIdentity: root))
      guard !Task.isCancelled, result.rootIdentity == root else {
        await MainActor.run { [weak self] in
          self?.trace("file.search.result_stale_discarded", root: root, status: .succeeded)
          self?.recordRebuildFailureActivityIfNeeded(
            actionID: userActionID,
            context: userActionContext,
            root: root,
            message: "File search rebuild was canceled or became stale.",
            diagnosticCode: "file_search_rebuild_canceled"
          )
        }
        return
      }
      let stillCurrent = await MainActor.run { [weak self] in
        self?.acceptsActiveRoot(root) == true
      }
      guard stillCurrent else {
        await MainActor.run { [weak self] in
          self?.trace("file.search.result_stale_discarded", root: root, status: .succeeded)
          self?.recordRebuildFailureActivityIfNeeded(
            actionID: userActionID,
            context: userActionContext,
            root: root,
            message: "File search rebuild target became stale.",
            diagnosticCode: "file_search_rebuild_stale"
          )
        }
        return
      }

      if isSuccessfulIndexStatus(result.status) {
        do {
          try await recordReplaceWillEnterGate(root, result.records)
          guard
            try storageGate.replaceRecordsIfCurrent(
              root: root,
              epoch: rebuildEpoch,
              records: result.records,
              replacer: replaceRecords
            )
          else {
            await MainActor.run { [weak self] in
              self?.recordRebuildFailureActivityIfNeeded(
                actionID: userActionID,
                context: userActionContext,
                root: root,
                message: "File search rebuild target became stale.",
                diagnosticCode: "file_search_rebuild_stale"
              )
            }
            return
          }
          guard !Task.isCancelled else {
            await MainActor.run { [weak self] in
              self?.trace("file.search.result_stale_discarded", root: root, status: .succeeded)
              self?.recordRebuildFailureActivityIfNeeded(
                actionID: userActionID,
                context: userActionContext,
                root: root,
                message: "File search rebuild was canceled.",
                diagnosticCode: "file_search_rebuild_canceled"
              )
            }
            return
          }
          let stillCurrentAfterReplace = await MainActor.run { [weak self] in
            self?.acceptsActiveRoot(root) == true
          }
          guard stillCurrentAfterReplace else {
            await MainActor.run { [weak self] in
              self?.trace("file.search.result_stale_discarded", root: root, status: .succeeded)
              self?.recordRebuildFailureActivityIfNeeded(
                actionID: userActionID,
                context: userActionContext,
                root: root,
                message: "File search rebuild target became stale.",
                diagnosticCode: "file_search_rebuild_stale"
              )
            }
            return
          }
          guard
            try await self.writeStatusIfCurrent(
              root: root,
              epoch: rebuildEpoch,
              status: result.status,
              writer: writeStatus,
              willEnterGate: statusWriteWillEnterGate,
              storageGate: storageGate
            )
          else {
            await MainActor.run { [weak self] in
              self?.recordRebuildFailureActivityIfNeeded(
                actionID: userActionID,
                context: userActionContext,
                root: root,
                message: "File search rebuild target became stale.",
                diagnosticCode: "file_search_rebuild_stale"
              )
            }
            return
          }
        } catch {
          guard !Task.isCancelled else {
            await MainActor.run { [weak self] in
              self?.trace("file.search.result_stale_discarded", root: root, status: .succeeded)
              self?.recordRebuildFailureActivityIfNeeded(
                actionID: userActionID,
                context: userActionContext,
                root: root,
                message: "File search rebuild was canceled.",
                diagnosticCode: "file_search_rebuild_canceled"
              )
            }
            return
          }
          await MainActor.run { [weak self] in
            _ = self?.models[root.workspaceTabID]?.applyIndexResult(
              root: root,
              status: .failed(.failedIndexing, result.summary),
              records: []
            )
            self?.trace("file.search.index_failed", root: root, status: .failed)
            self?.recordRebuildFailureActivityIfNeeded(
              actionID: userActionID,
              context: userActionContext,
              root: root,
              message: error.localizedDescription
            )
          }
          return
        }
      } else {
        guard
          (try? await self.writeStatusIfCurrent(
            root: root,
            epoch: rebuildEpoch,
            status: result.status,
            writer: writeStatus,
            willEnterGate: statusWriteWillEnterGate,
            storageGate: storageGate
          )) == true
        else {
          await MainActor.run { [weak self] in
            self?.recordRebuildFailureActivityIfNeeded(
              actionID: userActionID,
              context: userActionContext,
              root: root,
              message: "File search rebuild target became stale.",
              diagnosticCode: "file_search_rebuild_stale"
            )
          }
          return
        }
      }

      await MainActor.run { [weak self] in
        guard
          let model = self?.models[root.workspaceTabID],
          model.applyIndexResult(
            root: root,
            status: result.status,
            records: result.records
          ) == true
        else {
          self?.trace("file.search.result_stale_discarded", root: root, status: .succeeded)
          self?.recordRebuildFailureActivityIfNeeded(
            actionID: userActionID,
            context: userActionContext,
            root: root,
            message: "File search rebuild target became stale.",
            diagnosticCode: "file_search_rebuild_stale"
          )
          return
        }
        self?.trace(
          traceName(for: result.status),
          root: root,
          status: isSuccessfulIndexStatus(result.status) ? .succeeded : .failed
        )
        if isSuccessfulIndexStatus(result.status) {
          self?.recordRebuildSuccessActivityIfNeeded(
            actionID: userActionID,
            context: userActionContext,
            root: root
          )
        } else {
          self?.recordRebuildFailureActivityIfNeeded(
            actionID: userActionID,
            context: userActionContext,
            root: root,
            message: nil
          )
        }
        if isSuccessfulIndexStatus(result.status), !model.query.normalizedText.isEmpty {
          self?.searchCurrentRoot(tabID: root.workspaceTabID, query: model.query)
        }
      }
    }
  }

  private func hasActiveRebuild(for root: FileSearchRootIdentity) -> Bool {
    activeRebuilds[root.workspaceTabID]?.root == root
  }

  private func finishRebuild(root: FileSearchRootIdentity, token: Int) {
    guard activeRebuilds[root.workspaceTabID]?.token == token else {
      return
    }
    activeRebuilds[root.workspaceTabID] = nil
    scanTasks[root.workspaceTabID] = nil
  }

  private func currentRoot(for targetRootPath: String) -> FileSearchRootIdentity? {
    guard
      let selectedWorkspaceTabID,
      let model = models[selectedWorkspaceTabID],
      let root = model.rootIdentity,
      root.rootPath == targetRootPath
    else {
      return nil
    }
    return root
  }

  private func recordRebuildSuccessActivityIfNeeded(
    actionID: ActionID?,
    context: ActionContextSnapshot?,
    root: FileSearchRootIdentity
  ) {
    guard let actionID, let context else {
      return
    }
    recordDiagnosticActivity(
      eventType: "file_search.rebuild.succeeded",
      severity: .success,
      status: .succeeded,
      summary: "File search rebuild completed",
      actionID: actionID,
      root: root,
      context: context
    )
  }

  private func recordRebuildFailureActivityIfNeeded(
    actionID: ActionID?,
    context: ActionContextSnapshot?,
    root: FileSearchRootIdentity,
    message: String?,
    diagnosticCode: String = "file_search_rebuild_failed"
  ) {
    guard let actionID, let context else {
      guard
        actionID == nil,
        context == nil,
        diagnosticCode == "file_search_rebuild_failed",
        acceptsActiveRoot(root)
      else {
        return
      }
      recordDiagnosticActivity(
        eventType: "file_search.rebuild.failed",
        severity: .error,
        status: .failed,
        summary: "File search rebuild failed",
        message: message,
        actionID: nil,
        diagnosticCode: diagnosticCode,
        root: root,
        context: nil
      )
      return
    }
    recordDiagnosticActivity(
      eventType: "file_search.rebuild.failed",
      severity: .error,
      status: .failed,
      summary: "File search rebuild failed",
      message: message,
      actionID: actionID,
      diagnosticCode: diagnosticCode,
      root: root,
      context: context
    )
  }

  private func acceptsActiveRoot(_ root: FileSearchRootIdentity) -> Bool {
    selectedWorkspaceTabID == root.workspaceTabID
      && models[root.workspaceTabID]?.accepts(root) == true
  }

  private func isCurrentSnapshotLoad(_ load: FileSearchActiveSnapshotLoad) -> Bool {
    guard
      selectedWorkspaceTabID == load.target.workspaceTabID,
      selectedReconciliationTarget == load.target,
      case .loading(let activeLoad) = snapshotReconciliationStates[load.target.workspaceTabID]
    else {
      return false
    }
    return activeLoad.token == load.token
      && activeLoad.activatedRoot == load.activatedRoot
      && models[load.target.workspaceTabID]?.accepts(load.activatedRoot) == true
  }

  nonisolated private func writeStatusIfCurrent(
    root: FileSearchRootIdentity,
    epoch: Int,
    status: FileSearchIndexStatus,
    writer: FileSearchRuntimeStatusWriter,
    willEnterGate: FileSearchRuntimeStatusWriteGateObserver,
    storageGate: FileSearchRuntimeStorageGate
  ) async throws -> Bool {
    let canWrite = await MainActor.run {
      guard self.acceptsActiveRoot(root) else {
        self.trace("file.search.result_stale_discarded", root: root, status: .succeeded)
        return false
      }
      return true
    }
    guard canWrite else {
      return false
    }
    try await willEnterGate(root, status)
    guard
      try storageGate.writeStatusIfCurrent(root: root, epoch: epoch, status: status, writer: writer)
    else {
      await MainActor.run {
        self.trace("file.search.result_stale_discarded", root: root, status: .succeeded)
      }
      return false
    }
    return await MainActor.run {
      guard self.acceptsActiveRoot(root) else {
        self.trace("file.search.result_stale_discarded", root: root, status: .succeeded)
        return false
      }
      return true
    }
  }

  private func closeRemovedModels(liveTabIDs: Set<WorkspaceTabID>) {
    for tabID in models.keys where !liveTabIDs.contains(tabID) {
      cancelWork(for: tabID)
      models[tabID]?.close()
      models[tabID] = nil
    }
    if let selectedWorkspaceTabID, !liveTabIDs.contains(selectedWorkspaceTabID) {
      self.selectedWorkspaceTabID = nil
      selectedReconciliationTarget = nil
    }
  }

  private func cancelAll() {
    for tabID in Set(scanTasks.keys)
      .union(searchTasks.keys)
      .union(staleMarkerTasks.keys)
      .union(snapshotReconciliationStates.keys)
      .union(activeSearches.keys)
    {
      cancelWork(for: tabID)
    }
  }

  private func cancelWork(
    for tabID: WorkspaceTabID, invalidating root: FileSearchRootIdentity? = nil
  ) {
    if let root = root ?? models[tabID]?.rootIdentity {
      rootInvalidationWillEnterGate(root)
      storageGate.invalidate(root: root)
    }
    scanTasks[tabID]?.cancel()
    scanTasks[tabID] = nil
    activeRebuilds[tabID] = nil
    snapshotReconciliationStates[tabID] = nil
    activeSearches[tabID] = nil
    searchTasks[tabID]?.cancel()
    searchTasks[tabID] = nil
    staleMarkerTasks[tabID]?.cancel()
    staleMarkerTasks[tabID] = nil
  }

  private func shouldRebuild(status: FileSearchIndexStatus, records: [FileSearchRecord]) -> Bool {
    switch status {
    case .idle, .queued, .indexing, .failed, .unavailable:
      return true
    case .stale:
      return true
    case .ready, .limited:
      return false
    }
  }

  private func isSearchableStatus(_ status: FileSearchIndexStatus) -> Bool {
    switch status {
    case .ready, .limited, .stale:
      return true
    case .idle, .queued, .indexing, .failed, .unavailable:
      return false
    }
  }

  private func unavailableReason(from context: ActionContextSnapshot) -> FileSearchUnavailableReason
  {
    guard let pane = context.lastTerminalLikePane else {
      return .noSelectedRoot
    }
    guard let resolved = pane.resolvedTerminalContext else {
      return .noSelectedRoot
    }
    if resolved.paneKind == .sshTerminal || resolved.remoteCWD != nil {
      return .remoteUnavailable
    }
    return .noSelectedRoot
  }

  private func summary(from model: FileSearchRuntimeModel) -> FileSearchIndexSummary {
    switch model.status {
    case .indexing(let summary), .ready(let summary), .stale(let summary),
      .limited(let summary):
      return summary
    case .failed(_, let summary):
      return summary ?? FileSearchIndexSummary(indexedCount: model.records.count)
    case .idle, .queued, .unavailable:
      return FileSearchIndexSummary()
    }
  }

  private func trace(_ name: String, root: FileSearchRootIdentity?, status: RuntimeTraceStatus) {
    var attributes: [String: RuntimeTraceAttributeValue] = [:]
    if let root {
      attributes["workspace_id"] = .string(root.workspaceID.rawValue)
      attributes["workspace_tab_id"] = .string(root.workspaceTabID.rawValue)
      attributes["source_pane_content_id"] = .string(root.sourcePaneContentID.rawValue)
      attributes["root_generation"] = .number(Double(root.rootGeneration.rawValue))
      attributes["index_generation"] = .number(Double(root.indexGeneration.rawValue))
      attributes["content_revision"] = .number(Double(root.contentRevision.rawValue))
      attributes["root_path"] = .string(FileSearchDiagnostics.displayPath(root.rootPath))
    }
    let span = traceRecorder?.startSpan(name: name, category: .asyncService, attributes: attributes)
    span?.finish(status: status)
  }

  private func startReconciliationTrace(
    rootContext: FileTreeRootContext
  ) -> RuntimeTraceSpan? {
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

  private func recordDiagnosticActivity(
    eventType: String,
    severity: ActivityEventSeverity,
    status: ActivityEventStatus,
    summary: String,
    message: String? = nil,
    actionID: ActionID?,
    diagnosticCode: String? = nil,
    root: FileSearchRootIdentity,
    context: ActionContextSnapshot?
  ) {
    recordActivity?(
      ActivityEventDraft(
        category: .fileTree,
        eventType: eventType,
        severity: severity,
        status: status,
        summary: summary,
        message: message,
        actionID: actionID,
        diagnosticCode: diagnosticCode,
        recovery: diagnosticCode == nil ? nil : .retryable,
        attentionState: status == .failed ? .unread : .none,
        context: ActivityEventContext(
          workspaceID: context?.workspace?.id ?? root.workspaceID,
          workspaceTabID: context?.workspaceTab?.id ?? root.workspaceTabID,
          paneID: context?.lastTerminalLikePane?.id,
          scopeType: .panel,
          scopeID: PanelModeID.files.rawValue
        ),
        metadata: [
          "scope": .string("file_search"),
          "index_scope": .string("file_index"),
          "root_path": .string(FileSearchDiagnostics.displayPath(root.rootPath)),
        ]
      ))
  }
}

private func isSuccessfulIndexStatus(_ status: FileSearchIndexStatus) -> Bool {
  switch status {
  case .ready, .limited:
    return true
  default:
    return false
  }
}

private func isLimitedStatus(_ status: FileSearchIndexStatus) -> Bool {
  if case .limited = status {
    return true
  }
  return false
}

private func traceName(for status: FileSearchIndexStatus) -> String {
  switch status {
  case .limited:
    return "file.search.index_limited"
  case .ready:
    return "file.search.index_completed"
  case .failed:
    return "file.search.index_failed"
  default:
    return isSuccessfulIndexStatus(status)
      ? "file.search.index_completed" : "file.search.index_failed"
  }
}

extension FileSearchRootIdentity {
  fileprivate func matches(_ target: FileSearchReconciliationTarget) -> Bool {
    workspaceID == target.workspaceID
      && workspaceTabID == target.workspaceTabID
      && rootPath == target.rootPath
      && sourcePaneContentID == target.sourcePaneContentID
      && rootGeneration == target.rootGeneration
  }

  fileprivate func matches(rootContext: FileTreeRootContext) -> Bool {
    workspaceID == rootContext.workspaceID
      && workspaceTabID == rootContext.workspaceTabID
      && rootPath == rootContext.rootPath
      && sourcePaneContentID == rootContext.sourcePaneContentID
      && rootGeneration == rootContext.contextGeneration
  }
}
