import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import Observation

@MainActor
@Observable
final class FileSearchRuntimeStore {
  /// The config's noise names, read for each scan.
  @ObservationIgnored var noiseNames: @MainActor () -> [String] = {
    FileTreePolicy.defaultNoiseNames
  }
  /// Nil until the app binds it at launch.
  @ObservationIgnored var notices: ImagePasteNotificationService?
  private var models: [WorkspaceTabID: FileSearchRuntimeModel] = [:]
  @ObservationIgnored private let snapshotReconciler: FileSearchSnapshotReconciler
  @ObservationIgnored private let retained = FileSearchRetainedIndexes()
  @ObservationIgnored private let searchMirror: FileSearchRuntimeCachedSearcher
  @ObservationIgnored private let recordActivity: FileSearchRuntimeActivityRecorder?
  @ObservationIgnored private let traceRecorder: RuntimeTraceRecorder?
  @ObservationIgnored private var selectedWorkspaceTabID: WorkspaceTabID?
  @ObservationIgnored private var searchTasks: [WorkspaceTabID: Task<Void, Never>] = [:]
  @ObservationIgnored private let feedChanges: FileSearchRuntimeFeedFetcher?
  /// The server's change reports for each tab's published index, which keep its mirror current.
  @ObservationIgnored private var feeds: [WorkspaceTabID: FileSearchIndexFeed] = [:]
  @ObservationIgnored private var activeSearches: [WorkspaceTabID: FileSearchRequestIdentity] = [:]
  /// Tabs whose Files panel is showing, where the panel's query is on screen and worth keeping fresh.
  @ObservationIgnored private var filesPanelOpenTabs: Set<WorkspaceTabID> = []
  /// Tabs whose panel query missed deltas while the panel was hidden; it runs again on the next show.
  @ObservationIgnored private var staleQueryTabs: Set<WorkspaceTabID> = []
  /// Roots whose index was asked for. Reconcile only loads the retained snapshot; a scan, and the
  /// rebuilds that follow file changes, start only for these roots.
  @ObservationIgnored private var rootIndexes: [WantedRoot: FileSearchRootIndex] = [:]
  @ObservationIgnored private var indexHosts: [WorkspaceTabID: LocalIndexHost] = [:]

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
    rebuildIndex: @escaping FileSearchRuntimeIndexer,
    feedChanges: FileSearchRuntimeFeedFetcher? = nil,
    searchMirror: FileSearchRuntimeCachedSearcher? = nil,
    recordActivity: FileSearchRuntimeActivityRecorder? = nil,
    traceRecorder: RuntimeTraceRecorder? = nil,
    loadSnapshot: FileSearchRuntimeSnapshotLoader? = nil
  ) {
    let retained = retained
    self.snapshotReconciler = FileSearchSnapshotReconciler(
      loadSnapshot: { rootContext in
        if let snapshot = await loadSnapshot?(rootContext) { return snapshot }
        return retained.snapshot(for: rootContext)
      },
      rebuildIndex: rebuildIndex,
      traceRecorder: traceRecorder
    )
    self.searchMirror =
      searchMirror ?? { mirror, _, query, limit in try await mirror.query(query, limit: limit) }
    self.feedChanges = feedChanges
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

  /// What a palette search needs: the mirror to rank in, and the revision to tell a stale answer.
  func currentRootSearchSnapshot(
    for tabID: WorkspaceTabID
  ) -> (
    root: FileSearchRootIdentity, mirror: FileSearchMirror, revision: Int, recordCount: Int,
    status: FileSearchIndexStatus
  )? {
    guard let model = models[tabID], let root = model.rootIdentity else {
      return nil
    }
    return (root, model.mirror, model.mirrorRevision, model.recordCount, model.status)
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
    trackFilesPanel(context.activePanelMode == .files, tabID: workspaceTabID, model: model)
    guard let rootContext = fileTreePanelState?.rootContext, !rootContext.isRemote else {
      cancelWork(for: workspaceTabID)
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
      cancelWork(for: workspaceTabID)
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
      cancelWork(for: workspaceTabID)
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
      if isIndexWanted(root) {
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
    return isIndexWanted(root)
  }

  private func isIndexWanted(_ root: FileSearchRootIdentity) -> Bool {
    rootIndexes[WantedRoot(root)]?.isWanted == true
  }

  private func rootIndex(for root: FileSearchRootIdentity) -> FileSearchRootIndex {
    let key = WantedRoot(root)
    if let existing = rootIndexes[key] { return existing }
    let index = FileSearchRootIndex(host: indexHost(for: root.workspaceTabID))
    rootIndexes[key] = index
    return index
  }

  private func indexHost(for tabID: WorkspaceTabID) -> LocalIndexHost {
    let host = indexHosts[tabID] ?? LocalIndexHost(store: self, tabID: tabID)
    indexHosts[tabID] = host
    return host
  }

  /// Asks for the selected tab's index: a search needs it. The first request builds it; after that
  /// the server's delta feed keeps it current, and a new palette session rescans only an index that
  /// failed or that has no feed. A repeat scan on every search would loop for a root that stays
  /// unavailable: each scan changes the status, which refreshes the palette, which searches again.
  func requestIndex(tabID: WorkspaceTabID, paletteSessionID: Int? = nil) {
    guard selectedWorkspaceTabID == tabID, let model = models[tabID], model.isRootActive,
      let root = model.rootIdentity
    else {
      return
    }
    rootIndex(for: root).request(paletteSessionID: paletteSessionID)
  }

  private func enqueueRebuildKeepingStaleRecords(
    root: FileSearchRootIdentity, model: FileSearchRuntimeModel, reason: String
  ) {
    guard snapshotReconciler.activeRebuildTask(for: root.workspaceTabID) == nil else {
      return
    }
    let preservingRoot: FileSearchRootIdentity?
    if case .stale = model.status, model.recordCount > 0 {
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
    let status = model.status
    activeSearches[tabID] = requestIdentity
    trace("file.search.query_started", root: root, status: .succeeded)
    searchTasks[tabID] = Task { [searchMirror, weak self] in
      defer {
        Task { @MainActor [weak self] in
          if self?.activeSearches[tabID] == requestIdentity {
            self?.activeSearches[tabID] = nil
            self?.searchTasks[tabID] = nil
          }
        }
      }
      do {
        // A snapshot published mid-query makes the answer stale; ask again.
        var result: FileSearchMirrorResult
        var revisionAtStart: Int?
        repeat {
          guard let model = self?.models[tabID] else { return }
          let mirror = await model.settledMirror()
          revisionAtStart = model.mirrorRevision
          result = try await searchMirror(mirror, root, query, query.limit)
          guard !Task.isCancelled else {
            return
          }
        } while self?.models[tabID]?.mirrorRevision != revisionAtStart
        await MainActor.run {
          guard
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

  func retryFailedActiveRoot(rootContext: FileTreeRootContext) {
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
      _ = model.markQueryRecovered(root: root)
      searchCurrentRootIfInactive(
        tabID: tabID,
        root: root,
        query: model.query,
        preservingAcceptedPresentation: true
      )
      return
    }
    if case .failed = model.status {
      rootIndex(for: root).want()
      enqueueRebuild(root: root, reason: "file_tree_refresh_retry")
      return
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
    rootIndex(for: root).want()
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
    retained.remove(tabID: root.workspaceTabID)
    cancelWork(for: root.workspaceTabID)
    _ = models[root.workspaceTabID]?.clearIndex(root: root)
    trace("file.search.reset_completed", root: root, status: .succeeded)
    announceIndexCleared(root)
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
  }

  /// Every held index was scanned with the old noise names.
  func noiseNamesDidChange() {
    retained.removeAll()
    guard let tabID = selectedWorkspaceTabID, let model = models[tabID],
      let root = model.rootIdentity
    else { return }
    if isIndexWanted(root) {
      // The old index must not count as current, even when the new scan fails.
      feeds[tabID]?.cancel()
      feeds[tabID] = nil
      guard let nextRoot = model.nextIndexRoot() else { return }
      snapshotReconciler.clearLoadingState(for: tabID)
      enqueueRebuild(root: nextRoot, reason: "noise_changed")
    } else {
      // Reconcile can have loaded a snapshot nobody searched yet; it must not stay current.
      rootIndex(for: root).noteChange()
    }
  }

  /// A file under the tab's root changed. A root with an index hears of it from the feed; one with
  /// only a loaded snapshot must stop counting it as current.
  func noteActiveRootChange(scope: LocalFileWatchScope) {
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
    rootIndex(for: current).noteChange()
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
    retained.markStale(root: current)
    model.markActiveRootStale(
      root: nextRoot,
      summary: snapshotReconciler.summary(model.status, count: model.recordCount))
    snapshotReconciler.clearLoadingState(for: tabID)
    trace("file.search.index_stale_marked", root: nextRoot, status: .succeeded)
  }

  func stop() {
    rootIndexes = [:]
    indexHosts = [:]
    cancelAll()
    selectedWorkspaceTabID = nil
    filesPanelOpenTabs = []
    staleQueryTabs = []
    snapshotReconciler.stop()
    retained.removeAll()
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
      // An explicit rebuild can replace the watch scan at its already reserved generation.
      root = model.retarget(
        rootIdentity: snapshotReconciler.activeRebuildRoot(for: tabID) ?? requestedRoot)
    } else {
      root = requestedRoot
    }
    let rebuild = snapshotReconciler.prepareRebuild(
      root: root,
      noise: noiseNames(),
      actionID: userActionID,
      actionContext: userActionContext
    )
    if userActionID != nil { beginRebuildNotice(root: root, token: rebuild.token) }
    if preservingRoot == nil { model.markQueued(root: root) }
    trace("file.search.index_queued", root: root, status: .succeeded)
    let state = FileSearchRebuildStateContext(
      acceptsActiveRoot: { [self] root in acceptsActiveRoot(preservingRoot ?? root) },
      markIndexing: { [model] root in
        if preservingRoot == nil { model.markIndexing(root: root) }
      },
      applyIndexResult: { [self] root, status, records, feed in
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
        if model.applyIndexResult(root: root, status: status, records: records) {
          retained.retain(root: root, status: status, records: records)
          follow(root: root, status: status, feed: feed)
        }
        return FileSearchRebuildAppliedState(query: model.query)
      },
      trace: { [self] name, root, status in trace(name, root: root, status: status) },
      recordSuccess: { [self] operation in
        endRebuildNotice(operation, failureCode: nil)
        recordRebuildSuccessActivityIfNeeded(
          actionID: operation.actionID,
          context: operation.actionContext,
          root: operation.root
        )
      },
      recordFailure: { [self] operation, message, diagnosticCode in
        endRebuildNotice(operation, failureCode: diagnosticCode)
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
        _ = self?.snapshotReconciler.finishRebuild(root: root, token: token)
      }
    )
    snapshotReconciler.startRebuild(rebuild, state: state)
  }

  /// Starts following the server's change reports for a published index, or stops following when
  /// the result has none (a root the server scans once and does not watch).
  private func follow(
    root: FileSearchRootIdentity, status: FileSearchIndexStatus, feed: FileSearchIndexFeedToken?
  ) {
    let tabID = root.workspaceTabID
    feeds[tabID]?.cancel()
    feeds[tabID] = nil
    guard let feed, let feedChanges, snapshotReconciler.isSearchableStatus(status) else { return }
    let limited = status.completedSummary?.limitReasons ?? []
    feeds[tabID] = FileSearchIndexFeed(
      token: feed, limited: limited,
      fetch: { token in try await feedChanges(root, token) },
      apply: { [weak self] delta, limited in
        self?.applyFeedDelta(root: root, delta: delta, limited: limited)
      },
      reset: { [weak self] in self?.feedDidReset(root: root) })
  }

  private func applyFeedDelta(
    root: FileSearchRootIdentity, delta: FileSearchDelta, limited: Set<FileSearchLimitReason>
  ) {
    let tabID = root.workspaceTabID
    guard selectedWorkspaceTabID == tabID, let model = models[tabID],
      model.applyDelta(delta, limited: limited, scope: root), let current = model.rootIdentity
    else { return }
    // The retained snapshot predates the delta; a tab switched back to rebuilds from the server.
    retained.markStale(root: current)
    trace("file.search.index_delta_applied", root: current, status: .succeeded)
    // The palette ranks in the mirror itself and refreshes when its revision moves. Only the Files
    // panel's own query needs a re-run, and only while the panel shows it.
    guard !model.query.normalizedText.isEmpty else { return }
    if filesPanelOpenTabs.contains(tabID) {
      searchCurrentRoot(tabID: tabID, query: model.query, preservingAcceptedPresentation: true)
    } else {
      staleQueryTabs.insert(tabID)
    }
  }

  private func trackFilesPanel(_ isOpen: Bool, tabID: WorkspaceTabID, model: FileSearchRuntimeModel) {
    guard isOpen else {
      filesPanelOpenTabs.remove(tabID)
      return
    }
    filesPanelOpenTabs.insert(tabID)
    if staleQueryTabs.remove(tabID) != nil, !model.query.normalizedText.isEmpty {
      searchCurrentRoot(tabID: tabID, query: model.query, preservingAcceptedPresentation: true)
    }
  }

  /// The server cannot continue the feed: it restarted or dropped the index, or the change was too
  /// big. The published index keeps serving while a new snapshot is read.
  private func feedDidReset(root: FileSearchRootIdentity) {
    let tabID = root.workspaceTabID
    feeds[tabID] = nil
    guard selectedWorkspaceTabID == tabID, models[tabID]?.rootIdentity != nil else { return }
    _ = indexHost(for: tabID).rebuildStale(reason: "feed_reset")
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
    for key in rootIndexes.keys where !liveTabIDs.contains(key.workspaceTabID) {
      rootIndexes[key] = nil
    }
    indexHosts = indexHosts.filter { liveTabIDs.contains($0.key) }
    retained.prune(liveTabIDs: liveTabIDs)
    if let selectedWorkspaceTabID, !liveTabIDs.contains(selectedWorkspaceTabID) {
      self.selectedWorkspaceTabID = nil
      snapshotReconciler.clearSelectedTarget()
    }
  }

  private func cancelAll() {
    for tabID in Set(searchTasks.keys)
      .union(feeds.keys)
      .union(rootIndexes.keys.map(\.workspaceTabID))
      .union(activeSearches.keys)
      .union(snapshotReconciler.activeTabIDs)
    {
      cancelWork(for: tabID)
    }
  }

  private func cancelWork(for tabID: WorkspaceTabID) {
    snapshotReconciler.cancel(tabID: tabID)
    activeSearches[tabID] = nil
    searchTasks[tabID]?.cancel()
    searchTasks[tabID] = nil
    feeds[tabID]?.cancel()
    feeds[tabID] = nil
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

extension FileSearchRuntimeStore {
  /// The local side of a root index: paths come from the disk scan, changes from the file watcher.
  @MainActor
  fileprivate final class LocalIndexHost: FileSearchIndexHost {
    private weak var store: FileSearchRuntimeStore?
    private let tabID: WorkspaceTabID

    init(store: FileSearchRuntimeStore, tabID: WorkspaceTabID) {
      self.store = store
      self.tabID = tabID
    }

    var indexStatus: FileSearchIndexStatus { store?.models[tabID]?.status ?? .idle }

    var reportsChanges: Bool { store?.feeds[tabID]?.isLive == true }

    var inFlightRebuild: Task<Void, Never>? { store?.snapshotReconciler.activeRebuildTask(for: tabID) }

    func markIndexStale() {
      guard let store, let model = store.models[tabID], let current = model.rootIdentity else { return }
      store.markUnwantedRootStale(model: model, current: current, reason: "watch")
    }

    func startRebuild() -> Task<Void, Never>? {
      guard let store, store.selectedWorkspaceTabID == tabID, let model = store.models[tabID],
        model.isRootActive, let root = model.rootIdentity
      else { return nil }
      // Reconcile starts the scan itself once the snapshot is published.
      guard !store.snapshotReconciler.isLoading(tabID: tabID),
        store.snapshotReconciler.shouldRebuild(status: model.status)
      else { return inFlightRebuild }
      store.enqueueRebuildKeepingStaleRecords(root: root, model: model, reason: "requested")
      return inFlightRebuild
    }

    func rebuildStale() -> Task<Void, Never>? { rebuildStale(reason: "watch") }

    func rebuildStale(reason: String) -> Task<Void, Never>? {
      guard let store, store.selectedWorkspaceTabID == tabID,
        let model = store.models[tabID], let current = model.rootIdentity,
        let nextRoot = model.nextIndexRoot()
      else { return nil }
      store.retained.markStale(root: current)
      let preservePublishedIndex =
        store.snapshotReconciler.isSearchableStatus(model.status) || model.recordCount > 0
      if !preservePublishedIndex {
        let summary = store.snapshotReconciler.summary(model.status, count: model.recordCount)
        model.markActiveRootStale(root: nextRoot, summary: summary)
      }
      store.snapshotReconciler.clearLoadingState(for: tabID)
      store.trace("file.search.index_stale_marked", root: nextRoot, status: .succeeded)
      store.enqueueRebuild(
        root: nextRoot, reason: reason, preservingRoot: preservePublishedIndex ? current : nil)
      return inFlightRebuild
    }
  }
}

extension FileSearchIndexStatus {
  /// The scan did not produce an index to search.
  var isSearchFailure: Bool {
    switch self {
    case .failed, .unavailable: true
    default: false
    }
  }

  var completedSummary: FileSearchIndexSummary? {
    switch self {
    case .ready(let summary), .limited(let summary), .stale(let summary): summary
    default: nil
    }
  }
}
