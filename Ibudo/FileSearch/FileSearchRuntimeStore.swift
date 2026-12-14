import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import Observation

@MainActor
@Observable
final class FileSearchRuntimeStore {
  private var models: [WorkspaceTabID: FileSearchRuntimeModel] = [:]
  @ObservationIgnored private let snapshotReconciler: FileSearchSnapshotReconciler
  @ObservationIgnored private let markStoredStale: FileSearchRuntimeStaleMarker
  @ObservationIgnored private let searchRecords: FileSearchRuntimeCachedSearcher
  @ObservationIgnored private let recordActivity: FileSearchRuntimeActivityRecorder?
  @ObservationIgnored private let traceRecorder: RuntimeTraceRecorder?
  @ObservationIgnored private var selectedWorkspaceTabID: WorkspaceTabID?
  @ObservationIgnored private var searchTasks: [WorkspaceTabID: Task<Void, Never>] = [:]
  @ObservationIgnored private var staleMarkerTasks: [WorkspaceTabID: Task<Void, Never>] = [:]
  @ObservationIgnored private var watchRebuildTasks: [WorkspaceTabID: Task<Void, Never>] = [:]
  @ObservationIgnored private var nextWatchRebuildAt: [WorkspaceTabID: ContinuousClock.Instant] = [:]
  static var defaultWatchRebuildMinimumCooldownForTesting: Duration?
  @ObservationIgnored var watchRebuildMinimumCooldown: Duration =
    FileSearchRuntimeStore.defaultWatchRebuildMinimumCooldownForTesting ?? .seconds(1)
  @ObservationIgnored private var isLocalWorkspaceDisplayed = true
  @ObservationIgnored private var deferredWatchChange: (scope: LocalFileWatchScope, reason: String)?
  @ObservationIgnored private var activeSearches: [WorkspaceTabID: FileSearchRequestIdentity] = [:]
  /// Roots whose index was asked for. Reconcile only loads the stored snapshot; a scan, and the
  /// rebuilds that follow file changes, start only for these roots.
  @ObservationIgnored private var wantedRoots: Set<WantedRoot> = []

  private struct WantedRoot: Hashable {
    let workspaceTabID: WorkspaceTabID
    let rootPath: String
    let sourcePaneContentID: PaneContentID

    init(_ root: FileSearchRootIdentity) {
      workspaceTabID = root.workspaceTabID
      rootPath = root.rootPath
      sourcePaneContentID = root.sourcePaneContentID
    }
  }

  init(
    indexStore: FileSearchIndexStore,
    indexService: LocalFileSearchIndexService = LocalFileSearchIndexService(),
    rebuildIndex: FileSearchRuntimeIndexer? = nil,
    searchRecords overrideSearchRecords: FileSearchRuntimeCachedSearcher? = nil,
    recordActivity: FileSearchRuntimeActivityRecorder? = nil,
    traceRecorder: RuntimeTraceRecorder?
  ) {
    let loadSnapshot: FileSearchRuntimeSnapshotLoader = { rootContext, limit in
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
    let writeStatus: FileSearchRuntimeStatusWriter = { root, status in
      try indexStore.upsertRootStatus(
        root: root,
        status: status,
        generation: root.indexGeneration,
        contentRevision: root.contentRevision
      )
    }
    let replaceRecords: FileSearchRuntimeRecordReplacer = { root, records in
      try Task.checkCancellation()
      try indexStore.replaceRecords(root: root, generation: root.indexGeneration, records: records)
    }
    self.snapshotReconciler = FileSearchSnapshotReconciler(
      loadSnapshot: loadSnapshot,
      writeStatus: writeStatus,
      replaceRecords: replaceRecords,
      statusWriteWillEnterGate: { _, _ in },
      recordReplaceWillEnterGate: { _, _ in },
      rootInvalidationWillEnterGate: { _ in },
      clearRoot: { root in try indexStore.clearRootScope(root: root) },
      rebuildIndex: rebuildIndex ?? { request in await indexService.rebuild(request) },
      traceRecorder: traceRecorder
    )
    self.markStoredStale = { root, reason in try indexStore.markStale(root: root, reason: reason) }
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
    self.snapshotReconciler = FileSearchSnapshotReconciler(
      loadSnapshot: loadSnapshot,
      writeStatus: writeStatus,
      replaceRecords: replaceRecords,
      statusWriteWillEnterGate: statusWriteWillEnterGate,
      recordReplaceWillEnterGate: recordReplaceWillEnterGate,
      rootInvalidationWillEnterGate: rootInvalidationWillEnterGate,
      clearRoot: clearRoot,
      rebuildIndex: rebuildIndex,
      traceRecorder: traceRecorder
    )
    self.markStoredStale = markStoredStale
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
    var identities = snapshotReconciler.activeWorkIdentities(for: tabID)
    if let search = activeSearches[tabID] {
      identities.insert(FileSearchPresentationWorkIdentity(search.rootIdentity))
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
  ) async -> (root: FileSearchRootIdentity, records: [FileSearchRecord])? {
    guard let model = models[tabID], let root = model.rootIdentity else {
      return nil
    }
    return (root, await model.rootSearchCandidateRecords(matching: rawQuery, limit: limit))
  }

  func currentRootSearchSnapshot(
    for tabID: WorkspaceTabID
  ) -> (root: FileSearchRootIdentity, records: [FileSearchRecord], status: FileSearchIndexStatus)? {
    guard let model = models[tabID], let root = model.rootIdentity else {
      return nil
    }
    return (root, model.rootSearchCandidateRecordSnapshot(), model.status)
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
      snapshotReconciler.clearSelectedTarget()
      cancelAll()
      return
    }
    guard liveTabIDs.contains(workspaceTabID) else {
      deactivateSelectedModel()
      selectedWorkspaceTabID = nil
      snapshotReconciler.clearSelectedTarget()
      cancelWork(for: workspaceTabID)
      return
    }
    select(workspaceTabID)
    let model = model(workspaceID: workspaceID, workspaceTabID: workspaceTabID)
    guard let rootContext = fileTreePanelState?.rootContext, !rootContext.isRemote else {
      let previousRoot = model.rootIdentity
      cancelWork(for: workspaceTabID, invalidating: previousRoot)
      snapshotReconciler.clearSelectedTarget()
      model.markUnavailable(
        unavailableReason(from: context, panelState: fileTreePanelState),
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
    let preparation = snapshotReconciler.prepare(
      rootContext: rootContext,
      revalidateActiveQueryAfterSnapshot: revalidateActiveQueryAfterSnapshot,
      canReusePublishedSnapshot: model.isRootActive
        && model.rootIdentity?.matches(rootContext: rootContext) == true
    )
    guard case .load(let pendingLoad) = preparation else {
      return
    }
    let activatedRoot: FileSearchRootIdentity
    do {
      activatedRoot = try model.retarget(rootContext: rootContext)
    } catch {
      snapshotReconciler.failActivation(pendingLoad, error: error)
      cancelWork(for: workspaceTabID, invalidating: previousRoot)
      model.markUnavailable(
        .invalidPath, workspaceID: workspaceID, workspaceTabID: workspaceTabID)
      trace("file.search.root_unavailable", root: nil, status: .failed)
      return
    }
    let returnedFromInactiveRoot = model.restoredInactiveRoot
    let snapshotLoad = snapshotReconciler.activate(pendingLoad, root: activatedRoot)
    let loadResult = await snapshotReconciler.load(
      snapshotLoad,
      selectedWorkspaceTabID: selectedWorkspaceTabID,
      acceptsActivatedRoot: { model.accepts(activatedRoot) }
    )
    switch loadResult {
    case .failed(let root):
      model.publishStored(
        root: root, status: .unavailable(.storageUnavailable), records: [])
      trace("file.search.index_failed", root: root, status: .failed)
      return
    case .stale(let root):
      trace("file.search.result_stale_discarded", root: root, status: .succeeded)
      return
    case .loaded(let load, let snapshot):
      let root = model.retarget(rootIdentity: snapshot.root)
      trace("file.search.root_resolved", root: root, status: .succeeded)
      model.publishStored(root: root, status: snapshot.status, records: snapshot.records)
      let shouldRevalidateActiveQuery = snapshotReconciler.didPublish(
        load,
        recordCount: snapshot.records.count,
        targetActivated: targetActivated
      )
      trace("file.search.index_loaded", root: root, status: .succeeded)
      if shouldRevalidateActiveQuery,
        snapshotReconciler.isSearchableStatus(snapshot.status),
        root.matches(rootContext: rootContext),
        !model.query.normalizedText.isEmpty
      {
        searchCurrentRootIfInactive(tabID: workspaceTabID, root: root, query: model.query)
      }
      if wantedRoots.contains(WantedRoot(root)) {
        if returnedFromInactiveRoot || snapshotReconciler.shouldRebuild(status: snapshot.status) {
          enqueueRebuildKeepingStaleRecords(root: root, model: model, reason: "reconcile")
        }
      } else if returnedFromInactiveRoot {
        // Changes while the root was inactive went unwatched; a loaded index must not stay current.
        markUnwantedRootStale(model: model, current: root, reason: "reconcile")
      }
    }
  }

  /// Whether a search has asked for the tab's current root. An unwanted root stays `.idle`, so
  /// that status alone does not mean an index is coming.
  func isIndexWanted(tabID: WorkspaceTabID) -> Bool {
    guard let root = models[tabID]?.rootIdentity else { return false }
    return wantedRoots.contains(WantedRoot(root))
  }

  /// Asks for the selected tab's index: a search needs it. Only the first request for a root
  /// scans; later ones are left to reconcile and the file watcher. A repeat scan on every search
  /// would loop for a root that stays unavailable: each scan changes the status, which refreshes
  /// the palette, which searches again.
  func requestIndex(tabID: WorkspaceTabID) {
    guard selectedWorkspaceTabID == tabID, let model = models[tabID], model.isRootActive,
      let root = model.rootIdentity
    else {
      return
    }
    // Reconcile starts the scan itself once the snapshot is published.
    guard wantedRoots.insert(WantedRoot(root)).inserted,
      !snapshotReconciler.isLoading(tabID: tabID),
      snapshotReconciler.shouldRebuild(status: model.status)
    else {
      return
    }
    enqueueRebuildKeepingStaleRecords(root: root, model: model, reason: "requested")
  }

  private func enqueueRebuildKeepingStaleRecords(
    root: FileSearchRootIdentity, model: FileSearchRuntimeModel, reason: String
  ) {
    guard snapshotReconciler.activeRebuildTask(for: root.workspaceTabID) == nil else {
      return
    }
    let preservingRoot: FileSearchRootIdentity?
    if case .stale = model.status, !model.records.isEmpty {
      preservingRoot = root
    } else {
      preservingRoot = nil
    }
    enqueueRebuild(root: root, reason: reason, preservingRoot: preservingRoot)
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
      wantedRoots.insert(WantedRoot(root))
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
    wantedRoots.insert(WantedRoot(root))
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
      try snapshotReconciler.resetStorage(for: root)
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

  func setLocalWorkspaceDisplayed(_ displayed: Bool) {
    isLocalWorkspaceDisplayed = displayed
    if displayed, let change = deferredWatchChange {
      deferredWatchChange = nil
      markActiveRootStaleAndRebuild(scope: change.scope, reason: change.reason)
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
    guard isLocalWorkspaceDisplayed else {
      deferredWatchChange = (scope, reason)
      return
    }
    let tabID = treeScope.workspaceTabID
    guard wantedRoots.contains(WantedRoot(current)) else {
      markUnwantedRootStale(model: model, current: current, reason: reason)
      return
    }
    guard watchRebuildTasks[tabID] == nil else { return }
    let rebuild = snapshotReconciler.activeRebuildTask(for: tabID)
    if rebuild != nil || nextWatchRebuildAt[tabID, default: .now] > .now {
      watchRebuildTasks[tabID] = Task { [weak self] in
        await rebuild?.value
        if let deadline = self?.nextWatchRebuildAt[tabID] {
          try? await ContinuousClock().sleep(until: deadline)
        }
        guard !Task.isCancelled, let self else { return }
        watchRebuildTasks[tabID] = nil
        markActiveRootStaleAndRebuild(scope: scope, reason: reason)
      }
      return
    }
    guard let nextRoot = model.nextIndexRoot() else { return }
    staleMarkerTasks[tabID]?.cancel()
    staleMarkerTasks[tabID] = Task { [markStoredStale] in
      try? await markStoredStale(current, reason)
    }
    let preservePublishedIndex =
      snapshotReconciler.isSearchableStatus(model.status) || !model.records.isEmpty
    if !preservePublishedIndex {
      let summary = snapshotReconciler.summary(model.status, count: model.records.count)
      model.markActiveRootStale(root: nextRoot, summary: summary)
    }
    snapshotReconciler.clearLoadingState(for: tabID)
    snapshotReconciler.invalidateStorage(for: current)
    trace("file.search.index_stale_marked", root: nextRoot, status: .succeeded)
    enqueueRebuild(
      root: nextRoot, reason: reason, preservingRoot: preservePublishedIndex ? current : nil)
  }

  /// Nothing asked for this root's index, so there is nothing to rebuild. A loaded snapshot must
  /// not stay current, though: mark it stale so the first search rebuilds it.
  private func markUnwantedRootStale(
    model: FileSearchRuntimeModel, current: FileSearchRootIdentity, reason: String
  ) {
    switch model.status {
    case .ready, .limited:
      break
    default:
      return
    }
    guard let nextRoot = model.nextIndexRoot() else { return }
    let tabID = current.workspaceTabID
    staleMarkerTasks[tabID]?.cancel()
    staleMarkerTasks[tabID] = Task { [markStoredStale] in
      try? await markStoredStale(current, reason)
    }
    model.markActiveRootStale(
      root: nextRoot,
      summary: snapshotReconciler.summary(model.status, count: model.records.count))
    snapshotReconciler.clearLoadingState(for: tabID)
    snapshotReconciler.invalidateStorage(for: current)
    trace("file.search.index_stale_marked", root: nextRoot, status: .succeeded)
  }

  func stop() {
    wantedRoots = []
    cancelAll()
    deferredWatchChange = nil
    selectedWorkspaceTabID = nil
    snapshotReconciler.stop()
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
    root requestedRoot: FileSearchRootIdentity,
    reason: String,
    preservingRoot: FileSearchRootIdentity? = nil,
    userActionID: ActionID? = nil,
    userActionContext: ActionContextSnapshot? = nil
  ) {
    let tabID = requestedRoot.workspaceTabID
    guard selectedWorkspaceTabID == tabID, let model = models[tabID] else {
      return
    }
    let root: FileSearchRootIdentity
    if preservingRoot == nil || preservingRoot == requestedRoot {
      watchRebuildTasks[tabID]?.cancel()
      watchRebuildTasks[tabID] = nil
      // An explicit rebuild can replace the watch scan at its already reserved generation.
      root = model.retarget(
        rootIdentity: snapshotReconciler.activeRebuildRoot(for: tabID) ?? requestedRoot)
    } else {
      root = requestedRoot
    }
    let startedAt = ContinuousClock.now
    let rebuild = snapshotReconciler.prepareRebuild(
      root: root,
      actionID: userActionID,
      actionContext: userActionContext
    )
    if preservingRoot == nil { model.markQueued(root: root) }
    trace("file.search.index_queued", root: root, status: .succeeded)
    let activeRebuild = snapshotReconciler.activateStorage(for: rebuild)
    let state = FileSearchRebuildStateContext(
      acceptsActiveRoot: { [self] root in acceptsActiveRoot(preservingRoot ?? root) },
      markIndexing: { [model] root in
        if preservingRoot == nil { model.markIndexing(root: root) }
      },
      applyIndexResult: { [self] root, status, records in
        guard acceptsActiveRoot(preservingRoot ?? root) else {
          return nil
        }
        if preservingRoot != nil, case .failed = status {
          return FileSearchRebuildAppliedState(query: model.query)
        }
        if let preservingRoot, preservingRoot != root {
          guard snapshotReconciler.isSearchableStatus(status) else {
            return FileSearchRebuildAppliedState(query: model.query)
          }
          _ = model.retarget(rootIdentity: root)
        }
        _ = model.applyIndexResult(root: root, status: status, records: records)
        return FileSearchRebuildAppliedState(query: model.query)
      },
      trace: { [self] name, root, status in trace(name, root: root, status: status) },
      recordSuccess: { [self] operation in
        recordRebuildSuccessActivityIfNeeded(
          actionID: operation.actionID,
          context: operation.actionContext,
          root: operation.root
        )
      },
      recordFailure: { [self] operation, message, diagnosticCode in
        recordRebuildFailureActivityIfNeeded(
          actionID: operation.actionID,
          context: operation.actionContext,
          root: preservingRoot ?? operation.root,
          message: message,
          diagnosticCode: diagnosticCode
        )
      },
      searchCurrentRoot: { [self] tabID, query in
        searchCurrentRoot(
          tabID: tabID, query: query, preservingAcceptedPresentation: preservingRoot != nil)
      },
      finishRebuild: { [weak self] root, token in
        guard let self, snapshotReconciler.finishRebuild(root: root, token: token) else {
          return
        }
        let completedAt = ContinuousClock.now
        nextWatchRebuildAt[tabID] = completedAt + max(watchRebuildMinimumCooldown, (completedAt - startedAt) * 10)
      }
    )
    snapshotReconciler.startRebuild(activeRebuild, state: state)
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

  private func closeRemovedModels(liveTabIDs: Set<WorkspaceTabID>) {
    for tabID in models.keys where !liveTabIDs.contains(tabID) {
      cancelWork(for: tabID)
      models[tabID]?.close()
      models[tabID] = nil
    }
    wantedRoots = wantedRoots.filter { liveTabIDs.contains($0.workspaceTabID) }
    if let selectedWorkspaceTabID, !liveTabIDs.contains(selectedWorkspaceTabID) {
      self.selectedWorkspaceTabID = nil
      snapshotReconciler.clearSelectedTarget()
    }
  }

  private func cancelAll() {
    for tabID in Set(searchTasks.keys)
      .union(staleMarkerTasks.keys)
      .union(watchRebuildTasks.keys)
      .union(nextWatchRebuildAt.keys)
      .union(activeSearches.keys)
      .union(snapshotReconciler.activeTabIDs)
    {
      cancelWork(for: tabID)
    }
  }

  private func cancelWork(
    for tabID: WorkspaceTabID, invalidating root: FileSearchRootIdentity? = nil
  ) {
    snapshotReconciler.cancel(tabID: tabID, invalidating: root ?? models[tabID]?.rootIdentity)
    activeSearches[tabID] = nil
    searchTasks[tabID]?.cancel()
    searchTasks[tabID] = nil
    staleMarkerTasks[tabID]?.cancel()
    staleMarkerTasks[tabID] = nil
    watchRebuildTasks[tabID]?.cancel()
    watchRebuildTasks[tabID] = nil
    nextWatchRebuildAt[tabID] = nil
  }

  /// Like the Files panel, only the focused pane decides; the last terminal is not borrowed.
  private func unavailableReason(
    from context: ActionContextSnapshot, panelState: FileTreePanelState?
  ) -> FileSearchUnavailableReason {
    if context.selectedPane?.kind == .sshTerminal || panelState?.rootContext?.isRemote == true {
      return .remoteUnavailable
    }
    if panelState?.directoryState == .unavailable(.remoteUnavailable) {
      return .remoteUnavailable
    }
    return .noSelectedRoot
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
          paneID: context?.lastTerminalLikePane?.id ?? root.sourcePaneContentID,
          cwd: FileSearchDiagnostics.displayPath(root.rootPath),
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
