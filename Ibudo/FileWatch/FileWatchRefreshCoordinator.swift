import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices

@MainActor
final class FileWatchRefreshCoordinator {
  struct PreviewCandidate: Equatable, Sendable {
    var workspaceID: WorkspaceID
    var workspaceTabID: WorkspaceTabID
    var paneID: PaneContentID
    var context: FilePreviewPaneContext
    var recoveryRootPath: String
    var isClosed: Bool
    /// The file loaded, so a later failure on this scope is a new one worth logging.
    var hasLoadedContent = false
    /// Avoid cancelling an in-flight initial load or repeating a load that just completed.
    var skipInitialRefresh = false
  }

  typealias StartWatching = @Sendable (LocalFileWatchScope) async -> any LocalFileWatchSubscription
  typealias TreeRefresh = @MainActor @Sendable (WorkspaceTabID, String) async -> Bool
  typealias PreviewRefresh = @MainActor @Sendable (PaneContentID) async -> Bool
  typealias TreeEventConsumed =
    @MainActor @Sendable (LocalFileWatchScope, LocalFileWatchEvent) -> Void
  typealias ActionContextProvider = @MainActor @Sendable () -> ActionContextSnapshot
  typealias TreePanelStateProvider = @MainActor @Sendable () -> FileTreePanelState?
  typealias PreviewCandidateProvider = @MainActor @Sendable (PaneContentID) -> PreviewCandidate?
  typealias WatchStarted = @Sendable (LocalFileWatchScope) async -> Void
  typealias Trace =
    @MainActor @Sendable (
      String, [String: RuntimeTraceAttributeValue], RuntimeTraceStatus
    ) async -> Void
  typealias ActivityRecorder = @MainActor @Sendable (ActivityEventDraft) async -> Void

  private struct ActiveWatch {
    var scope: LocalFileWatchScope
    var subscription: any LocalFileWatchSubscription
    var consumer: Task<Void, Never>
    /// The Files panel was open at the last reconcile. A closed→open change refreshes the root.
    var panelOpen = false
    /// A watch started for search alone: its first event only reports the state the scan just read.
    var skipsBaselineEvent = false
  }

  /// A failed or ended watch restarts after a growing delay; its first event resets the delay.
  private struct WatchRetry {
    var backoff: RetryBackoff
    var scope: LocalFileWatchScope?
    var task: Task<Void, Never>?
  }

  private struct FailureActivityKey: Hashable {
    var scope: LocalFileWatchScope
    var diagnosticCode: String
  }

  private let startWatching: StartWatching
  private let treeRefresh: TreeRefresh
  private let invalidateTreeListings: TreeEventConsumed
  private let previewRefresh: PreviewRefresh
  private let treeEventConsumed: TreeEventConsumed
  private let watchStarted: WatchStarted
  private let trace: Trace
  private let recordActivity: ActivityRecorder
  private var coalescer: FileWatchCoalescer!

  private var treeWatch: ActiveWatch?
  private var previewWatch: ActiveWatch?
  private var treeRetry: WatchRetry
  private var previewRetry: WatchRetry
  /// Set by `noteIndexRequested`, resolved to a scope at the next reconcile.
  private var pendingIndexRequestTabID: WorkspaceTabID?
  /// A root a search asked for stays watched while it remains the selected tab's root.
  private var indexRequestedScope: LocalFileWatchScope?
  /// Runs a full reconcile through the runtime, which serializes it with the other callers.
  var scheduleReconcile: @MainActor () -> Void = {}
  private var currentActionContextProvider: ActionContextProvider?
  private var currentTreePanelStateProvider: TreePanelStateProvider = { nil }
  private var currentPreviewCandidateProvider: PreviewCandidateProvider = { _ in nil }
  private var pendingDrainGenerations: [FileWatchRefreshKey: Int] = [:]
  private var pendingTreeEventRefreshCounts: [LocalFileWatchEvent: Int] = [:]
  private var consumedTreeEvents: Set<LocalFileWatchEvent> = []
  private var failureActivityKeys: Set<FailureActivityKey> = []
  static var defaultThrottleForTesting: Duration?

  init(
    startWatching: @escaping StartWatching,
    throttle: Duration? = nil,
    scheduler: any FileWatchCoalescerScheduler = TaskFileWatchScheduler(),
    retryBackoff: RetryBackoff = RetryBackoff(maximum: .seconds(30)),
    treeRefresh: @escaping TreeRefresh,
    previewRefresh: @escaping PreviewRefresh,
    invalidateTreeListings: @escaping TreeEventConsumed = { _, _ in },
    treeEventConsumed: @escaping TreeEventConsumed = { _, _ in },
    watchStarted: @escaping WatchStarted = { _ in },
    trace: @escaping Trace = { _, _, _ in },
    recordActivity: @escaping ActivityRecorder = { _ in }
  ) {
    self.startWatching = startWatching
    self.treeRefresh = treeRefresh
    self.invalidateTreeListings = invalidateTreeListings
    self.previewRefresh = previewRefresh
    self.treeEventConsumed = treeEventConsumed
    self.watchStarted = watchStarted
    self.trace = trace
    self.recordActivity = recordActivity
    treeRetry = WatchRetry(backoff: retryBackoff)
    previewRetry = WatchRetry(backoff: retryBackoff)
    let resolvedThrottle = throttle ?? Self.defaultThrottleForTesting ?? .milliseconds(275)
    self.coalescer = FileWatchCoalescer(throttle: resolvedThrottle, scheduler: scheduler) {
      [weak self]
      key, event in
      await self?.refresh(key, event: event)
    }
  }

  func reconcile(
    context: ActionContextSnapshot,
    fileTreePanelState: FileTreePanelState?,
    previewCandidate: @escaping PreviewCandidateProvider
  ) async {
    await reconcile(
      context: context,
      fileTreePanelStateProvider: { fileTreePanelState },
      previewCandidate: previewCandidate
    )
  }

  func reconcile(
    context: ActionContextSnapshot,
    fileTreePanelStateProvider: @escaping TreePanelStateProvider,
    previewCandidate: @escaping PreviewCandidateProvider
  ) async {
    await reconcile(
      contextProvider: { context },
      fileTreePanelStateProvider: fileTreePanelStateProvider,
      previewCandidate: previewCandidate
    )
  }

  func reconcile(
    contextProvider: @escaping ActionContextProvider,
    fileTreePanelStateProvider: @escaping TreePanelStateProvider,
    previewCandidate: @escaping PreviewCandidateProvider
  ) async {
    let context = contextProvider()
    currentActionContextProvider = contextProvider
    currentTreePanelStateProvider = fileTreePanelStateProvider
    currentPreviewCandidateProvider = previewCandidate
    await reconcileTreeWatch(context: context, fileTreePanelState: fileTreePanelStateProvider())
    await reconcilePreviewWatch(
      contextProvider: contextProvider,
      previewCandidate: previewCandidate
    )
  }

  /// A search asked for this tab's index, so its root stays watched even with the Files panel closed.
  func noteIndexRequested(tabID: WorkspaceTabID) {
    guard pendingIndexRequestTabID != tabID, indexRequestedScope?.workspaceTabID != tabID else {
      return
    }
    pendingIndexRequestTabID = tabID
    scheduleReconcile()
  }

  /// Whether a watch is reporting changes under the tab's root now. A failed one is not.
  func isTreeWatchLive(tabID: WorkspaceTabID) -> Bool {
    treeWatch?.scope.workspaceTabID == tabID
  }

  func stop() {
    stopTreeWatch()
    stopPreviewWatch()
    resetRetryState(.tree)
    resetRetryState(.preview)
    pendingIndexRequestTabID = nil
    indexRequestedScope = nil
    currentActionContextProvider = nil
    currentTreePanelStateProvider = { nil }
    currentPreviewCandidateProvider = { _ in nil }
  }

  func reconcilePreview(
    context: ActionContextSnapshot,
    previewCandidate: @escaping PreviewCandidateProvider
  ) async {
    await reconcilePreview(contextProvider: { context }, previewCandidate: previewCandidate)
  }

  func reconcilePreview(
    contextProvider: @escaping ActionContextProvider,
    previewCandidate: @escaping PreviewCandidateProvider
  ) async {
    currentActionContextProvider = contextProvider
    currentPreviewCandidateProvider = previewCandidate
    await reconcilePreviewWatch(
      contextProvider: contextProvider,
      previewCandidate: previewCandidate
    )
  }

  @discardableResult
  func refreshTreeImmediately(tabID: WorkspaceTabID, path: String) async -> Bool {
    await treeRefresh(tabID, path)
  }

  @discardableResult
  func refreshPreviewImmediately(paneID: PaneContentID) async -> Bool {
    await previewRefresh(paneID)
  }

  func drain() async {
    for _ in 0..<5 {
      await Task.yield()
    }

    while pendingDrainGenerations.isEmpty == false {
      let keys = Array(pendingDrainGenerations.keys)
      for key in keys {
        let generation = pendingDrainGenerations[key]
        await coalescer.drain(key)
        if pendingDrainGenerations[key] == generation {
          pendingDrainGenerations.removeValue(forKey: key)
        }
      }
    }
  }

  #if DEBUG
    var retainedTreeEventCountForTests: Int {
      pendingTreeEventRefreshCounts.count + consumedTreeEvents.count
    }

    var pendingDrainKeyCountForTests: Int {
      pendingDrainGenerations.count
    }

    func waitForWatchStreamCompletion(for scope: LocalFileWatchScope) async {
      let consumer: Task<Void, Never>? =
        switch scope {
        case .treeRoot:
          treeWatch?.scope == scope ? treeWatch?.consumer : nil
        case .previewPane:
          previewWatch?.scope == scope ? previewWatch?.consumer : nil
        }
      await consumer?.value
    }
  #endif

  private func markPendingDrain(_ key: FileWatchRefreshKey) {
    pendingDrainGenerations[key, default: 0] += 1
  }

  private func clearPendingDrain(_ key: FileWatchRefreshKey, generation: Int?) {
    guard let generation, pendingDrainGenerations[key] == generation else {
      return
    }
    pendingDrainGenerations.removeValue(forKey: key)
  }

  private func clearPendingDrainKeys(for scope: LocalFileWatchScope) {
    pendingDrainGenerations = pendingDrainGenerations.filter { key, _ in
      switch (key, scope) {
      case (.treeDirectory(let key), .treeRoot(let scope)):
        return
          !(key.workspaceID == scope.workspaceID
          && key.workspaceTabID == scope.workspaceTabID
          && key.rootPath == scope.rootPath
          && key.sourcePaneContentID == scope.sourcePaneContentID)
      case (.previewPane(let key), .previewPane(let scope)):
        return
          !(key.workspaceID == scope.workspaceID
          && key.workspaceTabID == scope.workspaceTabID
          && key.paneID == scope.paneID
          && key.location == scope.context.location.local)
      default:
        return true
      }
    }
    clearTreeEventConsumptions(for: scope)
  }

  private func drainGeneration(for key: FileWatchRefreshKey) -> Int? {
    pendingDrainGenerations[key]
  }

  private func reconcileTreeWatch(
    context: ActionContextSnapshot,
    fileTreePanelState: FileTreePanelState?
  ) async {
    let panelOpen = context.activePanelMode == .files
    guard
      let rootContext = fileTreePanelState?.rootContext, !rootContext.isRemote,
      let scope = try? LocalFileWatchScope.treeRoot(
        workspaceID: rootContext.workspaceID,
        workspaceTabID: rootContext.workspaceTabID,
        rootPath: rootContext.rootPath,
        sourcePaneContentID: rootContext.sourcePaneContentID
      )
    else {
      pendingIndexRequestTabID = nil
      indexRequestedScope = nil
      stopTreeWatch()
      resetRetryState(.tree)
      return
    }

    if pendingIndexRequestTabID == scope.workspaceTabID {
      indexRequestedScope = scope
    }
    pendingIndexRequestTabID = nil
    if indexRequestedScope != scope {
      indexRequestedScope = nil
    }
    guard panelOpen || indexRequestedScope == scope else {
      stopTreeWatch()
      resetRetryState(.tree)
      return
    }
    if treeRetry.scope != nil, treeRetry.scope != scope {
      resetRetryState(.tree)
    }

    if let watch = treeWatch, watch.scope == scope {
      guard watch.panelOpen != panelOpen else { return }
      treeWatch?.panelOpen = panelOpen
      if panelOpen {
        treeWatch?.skipsBaselineEvent = false
        if await treeRefresh(rootContext.workspaceTabID, rootContext.rootPath) {
          clearFailureActivityKeys(for: scope)
        }
      }
      return
    }

    stopTreeWatch()
    if panelOpen, await treeRefresh(rootContext.workspaceTabID, rootContext.rootPath) {
      clearFailureActivityKeys(for: scope)
    }
    // After a failure the baseline closes the gap; otherwise the search scan has just read the root.
    let isRetry = treeRetry.scope == scope
    var watch = await start(scope)
    watch.panelOpen = panelOpen
    watch.skipsBaselineEvent = !panelOpen && !isRetry
    treeWatch = watch
  }

  private func reconcilePreviewWatch(
    contextProvider: ActionContextProvider,
    previewCandidate: PreviewCandidateProvider
  ) async {
    guard
      let watchTarget = previewWatchTarget(
        context: contextProvider(),
        previewCandidate: previewCandidate
      )
    else {
      stopPreviewWatch()
      resetRetryState(.preview)
      return
    }

    if previewRetry.scope != nil, previewRetry.scope != watchTarget.scope {
      resetRetryState(.preview)
    }
    if previewWatch?.scope == watchTarget.scope {
      return
    }

    stopPreviewWatch()
    if watchTarget.candidate.skipInitialRefresh == false {
      _ = await previewRefresh(watchTarget.candidate.paneID)
    }
    guard
      let revalidatedTarget = previewWatchTarget(
        context: contextProvider(),
        previewCandidate: previewCandidate
      ),
      revalidatedTarget.scope == watchTarget.scope
    else {
      return
    }
    if revalidatedTarget.candidate.hasLoadedContent {
      clearFailureActivityKeys(for: revalidatedTarget.scope)
    }
    previewWatch = await start(revalidatedTarget.scope)
  }

  private func previewWatchTarget(
    context: ActionContextSnapshot,
    previewCandidate: PreviewCandidateProvider
  ) -> (candidate: PreviewCandidate, scope: LocalFileWatchScope)? {
    guard
      let candidate = selectedPreviewCandidate(
        context: context, previewCandidate: previewCandidate),
      candidate.isClosed == false,
      let scope = try? LocalFileWatchScope.previewPane(
        workspaceID: candidate.workspaceID,
        workspaceTabID: candidate.workspaceTabID,
        paneID: candidate.paneID,
        context: candidate.context,
        recoveryRootPath: candidate.recoveryRootPath
      )
    else {
      return nil
    }

    return (candidate, scope)
  }

  private func selectedPreviewCandidate(
    context: ActionContextSnapshot,
    previewCandidate: PreviewCandidateProvider
  ) -> PreviewCandidate? {
    if let pane = context.keyboardOwnerPane, pane.kind == .filePreview {
      return previewCandidate(pane.id)
    }

    if let pane = context.commandDeliveryTargetPane, pane.kind == .filePreview {
      return previewCandidate(pane.id)
    }

    return nil
  }

  private func currentTreePanelState(matching scope: LocalFileWatchScope) -> FileTreePanelState? {
    guard let current = currentTreeRoot(matching: scope), current.panelOpen else {
      return nil
    }
    return current.panelState
  }

  /// The current panel state when the watch still belongs to the selected tab's root, whether or
  /// not the Files panel is open.
  private func currentTreeRoot(
    matching scope: LocalFileWatchScope
  ) -> (panelState: FileTreePanelState, panelOpen: Bool)? {
    guard
      treeWatch?.scope == scope,
      case .treeRoot(let treeScope) = scope,
      let context = currentActionContextProvider?(),
      context.workspace?.id == treeScope.workspaceID,
      context.workspaceTab?.id == treeScope.workspaceTabID,
      let panelState = currentTreePanelStateProvider(),
      let rootContext = panelState.rootContext, !rootContext.isRemote,
      rootContext.workspaceID == treeScope.workspaceID,
      rootContext.workspaceTabID == treeScope.workspaceTabID,
      rootContext.rootPath == treeScope.rootPath,
      rootContext.sourcePaneContentID == treeScope.sourcePaneContentID
    else {
      return nil
    }

    return (panelState, context.activePanelMode == .files)
  }

  private func currentPreviewScopeMatches(_ scope: LocalFileWatchScope) -> Bool {
    guard
      previewWatch?.scope == scope,
      let context = currentActionContextProvider?(),
      let watchTarget = previewWatchTarget(
        context: context,
        previewCandidate: currentPreviewCandidateProvider
      )
    else {
      return false
    }

    return watchTarget.scope == scope
  }

  private func start(_ scope: LocalFileWatchScope) async -> ActiveWatch {
    // Failure keys survive restarts: every tab visit restarts the watch, and a missing file would
    // otherwise log the same failure on each visit. A refresh that loads the target clears them.
    let subscription = await startWatching(scope)
    await recordTrace("file.watch.subscription_started", scope: scope)
    await watchStarted(scope)
    let consumer = Task.detached { [weak self, subscription, scope] in
      for await item in subscription.items {
        if Task.isCancelled {
          return
        }
        await self?.receive(item, scope: scope)
      }
      await self?.watchStreamDidFinish(scope)
    }
    return ActiveWatch(scope: scope, subscription: subscription, consumer: consumer)
  }

  private func stopTreeWatch() {
    if let scope = treeWatch?.scope {
      clearPendingDrainKeys(for: scope)
      Task { @MainActor in
        await recordTrace("file.watch.subscription_stopped", scope: scope)
      }
    }
    treeWatch?.subscription.stop()
    treeWatch?.consumer.cancel()
    treeWatch = nil
  }

  private func stopPreviewWatch() {
    if let scope = previewWatch?.scope {
      clearPendingDrainKeys(for: scope)
      Task { @MainActor in
        await recordTrace("file.watch.subscription_stopped", scope: scope)
      }
    }
    previewWatch?.subscription.stop()
    previewWatch?.consumer.cancel()
    previewWatch = nil
  }

  private func watchStreamDidFinish(_ scope: LocalFileWatchScope) {
    if clearActiveWatch(matching: scope) {
      scheduleRetry(scope)
    }
  }

  @discardableResult
  private func stopActiveWatch(matching scope: LocalFileWatchScope) -> Bool {
    switch scope {
    case .treeRoot:
      guard treeWatch?.scope == scope else {
        return false
      }
      stopTreeWatch()
    case .previewPane:
      guard previewWatch?.scope == scope else {
        return false
      }
      stopPreviewWatch()
    }
    return true
  }

  private func clearActiveWatch(matching scope: LocalFileWatchScope) -> Bool {
    switch scope {
    case .treeRoot:
      guard treeWatch?.scope == scope else {
        return false
      }
      clearPendingDrainKeys(for: scope)
      treeWatch = nil
    case .previewPane:
      guard previewWatch?.scope == scope else {
        return false
      }
      clearPendingDrainKeys(for: scope)
      previewWatch = nil
    }
    return true
  }

  private enum WatchKind {
    case tree
    case preview
  }

  private func retryState(for kind: WatchKind) -> WatchRetry {
    kind == .tree ? treeRetry : previewRetry
  }

  private func setRetryState(_ retry: WatchRetry, for kind: WatchKind) {
    if kind == .tree { treeRetry = retry } else { previewRetry = retry }
  }

  private func watchKind(of scope: LocalFileWatchScope) -> WatchKind {
    switch scope {
    case .treeRoot: .tree
    case .previewPane: .preview
    }
  }

  private func scheduleRetry(_ scope: LocalFileWatchScope) {
    let kind = watchKind(of: scope)
    var retry = retryState(for: kind)
    guard retry.task == nil else { return }
    retry.scope = scope
    let delay = retry.backoff.nextDelay()
    retry.task = Task { @MainActor [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled, let self else { return }
      var retry = retryState(for: kind)
      retry.task = nil
      setRetryState(retry, for: kind)
      scheduleReconcile()
    }
    setRetryState(retry, for: kind)
  }

  private func resetRetryState(_ kind: WatchKind) {
    var retry = retryState(for: kind)
    retry.task?.cancel()
    retry.task = nil
    retry.scope = nil
    retry.backoff.reset()
    setRetryState(retry, for: kind)
  }

  private func receive(_ item: LocalFileWatchItem, scope: LocalFileWatchScope) async {
    switch item {
    case .event(let event):
      guard event.scope == scope else {
        await recordTrace("file.watch.refresh_stale_discarded", scope: scope)
        return
      }
      var retry = retryState(for: watchKind(of: scope))
      retry.backoff.reset()
      setRetryState(retry, for: watchKind(of: scope))
      await receive(event, scope: scope)
    case .failure(let failure):
      guard failure.scope == scope else {
        return
      }
      await recordWatcherFailure(failure)
      if stopActiveWatch(matching: scope) {
        scheduleRetry(scope)
      }
    }
  }

  private func receive(_ event: LocalFileWatchEvent, scope: LocalFileWatchScope) async {
    await recordTrace("file.watch.event_received", scope: scope, event: event)

    switch scope {
    case .treeRoot:
      guard let current = currentTreeRoot(matching: scope) else {
        await recordTrace("file.watch.refresh_stale_discarded", scope: scope, event: event)
        return
      }
      guard current.panelOpen else {
        receiveClosedPanelTreeEvent(event, scope: scope)
        return
      }
      let currentTreePanelState = current.panelState
      let decision = FileWatchRoutingPolicy.routeTreeEvent(event, panelState: currentTreePanelState)
      if !event.invalidatedDirectories.isEmpty {
        invalidateTreeListings(scope, event)
      }
      if decision.refreshKeys.isEmpty, event.kind == .directoryChanges {
        treeEventConsumed(scope, event)
        return
      }
      if !decision.refreshKeys.isEmpty {
        pendingTreeEventRefreshCounts[event, default: 0] += decision.refreshKeys.count
      }
      for key in decision.refreshKeys {
        await submit(.treeDirectory(key), event: event)
      }
    case .previewPane:
      guard currentPreviewScopeMatches(scope) else {
        await recordTrace("file.watch.refresh_stale_discarded", scope: scope, event: event)
        return
      }
      let decision = FileWatchRoutingPolicy.routePreviewEvent(event)
      for key in decision.refreshKeys {
        await submit(.previewPane(key), event: event)
      }
    }
  }

  /// With the panel closed only the search index cares: listings are invalidated and the index is
  /// marked stale; nothing is refreshed.
  private func receiveClosedPanelTreeEvent(_ event: LocalFileWatchEvent, scope: LocalFileWatchScope) {
    if treeWatch?.skipsBaselineEvent == true {
      treeWatch?.skipsBaselineEvent = false
      return
    }
    if !event.invalidatedDirectories.isEmpty {
      invalidateTreeListings(scope, event)
    }
    treeEventConsumed(scope, event)
  }

  private func submit(_ key: FileWatchRefreshKey, event: LocalFileWatchEvent) async {
    markPendingDrain(key)
    let coalescedCount = pendingDrainGenerations[key]
    await recordTrace(
      "file.watch.refresh_enqueued",
      scope: event.scope,
      event: event,
      refreshKey: key
    )
    if let coalescedCount, coalescedCount > 1 {
      await recordTrace(
        "file.watch.refresh_coalesced",
        scope: event.scope,
        event: event,
        refreshKey: key,
        coalescedCount: coalescedCount
      )
    }
    if let supersededEvent = await coalescer.submit(key: key, event: event),
      case .treeDirectory = key
    {
      finishTreeEventRefresh(supersededEvent)
    }
  }

  private func refresh(_ key: FileWatchRefreshKey, event: LocalFileWatchEvent) async {
    let generation = drainGeneration(for: key)
    defer {
      clearPendingDrain(key, generation: generation)
    }

    switch key {
    case .treeDirectory(let key):
      defer {
        finishTreeEventRefresh(event)
      }
      guard
        case .treeRoot(let scope) = event.scope,
        currentTreePanelState(matching: event.scope) != nil,
        scope.workspaceID == key.workspaceID,
        scope.workspaceTabID == key.workspaceTabID,
        scope.rootPath == key.rootPath,
        scope.sourcePaneContentID == key.sourcePaneContentID
      else {
        await recordTrace(
          "file.watch.refresh_stale_discarded",
          scope: event.scope,
          event: event,
          refreshKey: .treeDirectory(key)
        )
        return
      }
      let startedAt = Date()
      await recordTrace(
        "file.watch.refresh_started",
        scope: event.scope,
        event: event,
        refreshKey: .treeDirectory(key)
      )
      let succeeded = await treeRefresh(key.workspaceTabID, key.directoryPath)
      guard currentTreePanelState(matching: event.scope) != nil else {
        await recordTrace(
          "file.watch.refresh_stale_discarded",
          scope: event.scope,
          event: event,
          refreshKey: .treeDirectory(key)
        )
        return
      }
      await recordRefreshFinished(
        succeeded: succeeded,
        scope: event.scope,
        event: event,
        refreshKey: .treeDirectory(key),
        startedAt: startedAt
      )
      consumeTreeEventOnce(scope: event.scope, event: event)
    case .previewPane(let key):
      guard
        case .previewPane(let scope) = event.scope,
        currentPreviewScopeMatches(event.scope),
        scope.workspaceID == key.workspaceID,
        scope.workspaceTabID == key.workspaceTabID,
        scope.paneID == key.paneID,
        scope.context.location.local == key.location
      else {
        await recordTrace(
          "file.watch.refresh_stale_discarded",
          scope: event.scope,
          event: event,
          refreshKey: .previewPane(key)
        )
        return
      }
      let startedAt = Date()
      await recordTrace(
        "file.watch.refresh_started",
        scope: event.scope,
        event: event,
        refreshKey: .previewPane(key)
      )
      let succeeded = await previewRefresh(key.paneID)
      guard currentPreviewScopeMatches(event.scope) else {
        await recordTrace(
          "file.watch.refresh_stale_discarded",
          scope: event.scope,
          event: event,
          refreshKey: .previewPane(key)
        )
        return
      }
      await recordRefreshFinished(
        succeeded: succeeded,
        scope: event.scope,
        event: event,
        refreshKey: .previewPane(key),
        startedAt: startedAt
      )
    }
  }

  private func recordRefreshFinished(
    succeeded: Bool,
    scope: LocalFileWatchScope,
    event: LocalFileWatchEvent,
    refreshKey: FileWatchRefreshKey,
    startedAt: Date
  ) async {
    let durationMS = max(0, Int(Date().timeIntervalSince(startedAt) * 1_000))
    if succeeded {
      clearFailureActivityKeys(for: scope)
      await recordTrace(
        "file.watch.refresh_completed",
        scope: scope,
        event: event,
        refreshKey: refreshKey,
        durationMS: durationMS
      )
      if case .previewPane = refreshKey {
        await recordTrace(
          "file.preview.refresh_completed",
          scope: scope,
          event: event,
          refreshKey: refreshKey,
          durationMS: durationMS
        )
      }
      return
    }

    let diagnosticCode = "file_watch.refresh_failed"
    await recordTrace(
      "file.watch.refresh_failed",
      scope: scope,
      event: event,
      refreshKey: refreshKey,
      durationMS: durationMS,
      diagnosticCode: diagnosticCode,
      status: .failed
    )

    let key = FailureActivityKey(scope: scope, diagnosticCode: diagnosticCode)
    guard failureActivityKeys.contains(key) == false else {
      return
    }
    failureActivityKeys.insert(key)
    await recordActivity(refreshFailureDraft(scope: scope, diagnosticCode: diagnosticCode))
  }

  private func recordWatcherFailure(_ failure: LocalFileWatchFailure) async {
    await recordTrace(
      "file.watch.subscription_failed",
      scope: failure.scope,
      diagnosticCode: failure.diagnosticCode,
      status: .failed
    )

    let key = FailureActivityKey(scope: failure.scope, diagnosticCode: failure.diagnosticCode)
    guard failureActivityKeys.contains(key) == false else {
      return
    }
    failureActivityKeys.insert(key)
    await recordActivity(watcherFailureDraft(failure))
  }

  private func clearFailureActivityKeys(for scope: LocalFileWatchScope) {
    failureActivityKeys = failureActivityKeys.filter { $0.scope != scope }
  }

  private func watcherFailureDraft(_ failure: LocalFileWatchFailure) -> ActivityEventDraft {
    ActivityEventDraft(
      category: .fileTree,
      eventType: failure.scope.watcherFailureEventType,
      severity: .error,
      status: .failed,
      summary: failure.scope.watcherFailureSummary,
      message: FileWatchDiagnostics.displayMessage(failure.message),
      diagnosticCode: failure.diagnosticCode,
      recovery: .retryable,
      attentionState: .unread,
      context: FileWatchDiagnostics.activityContext(for: failure.scope),
      metadata: FileWatchDiagnostics.activityMetadata(for: failure)
    )
  }

  private func refreshFailureDraft(
    scope: LocalFileWatchScope,
    diagnosticCode: String
  ) -> ActivityEventDraft {
    ActivityEventDraft(
      category: .fileTree,
      eventType: scope.refreshFailureEventType,
      severity: .error,
      status: .failed,
      summary: scope.refreshFailureSummary,
      message: scope.refreshFailureSummary,
      diagnosticCode: diagnosticCode,
      recovery: .retryable,
      attentionState: .unread,
      context: FileWatchDiagnostics.activityContext(for: scope)
    )
  }

  private func recordTrace(
    _ name: String,
    scope: LocalFileWatchScope,
    event: LocalFileWatchEvent? = nil,
    refreshKey: FileWatchRefreshKey? = nil,
    coalescedCount: Int? = nil,
    durationMS: Int? = nil,
    diagnosticCode: String? = nil,
    status: RuntimeTraceStatus = .succeeded
  ) async {
    await trace(
      name,
      FileWatchDiagnostics.traceMetadata(
        scope: scope,
        event: event,
        refreshKey: refreshKey,
        coalescedCount: coalescedCount,
        durationMS: durationMS,
        diagnosticCode: diagnosticCode
      ),
      status
    )
  }

  private func consumeTreeEventOnce(scope: LocalFileWatchScope, event: LocalFileWatchEvent) {
    guard !consumedTreeEvents.contains(event) else {
      return
    }
    consumedTreeEvents.insert(event)
    treeEventConsumed(scope, event)
  }

  private func finishTreeEventRefresh(_ event: LocalFileWatchEvent) {
    guard let count = pendingTreeEventRefreshCounts[event] else {
      consumedTreeEvents.remove(event)
      return
    }
    if count <= 1 {
      pendingTreeEventRefreshCounts[event] = nil
      consumedTreeEvents.remove(event)
      return
    }
    pendingTreeEventRefreshCounts[event] = count - 1
  }

  private func clearTreeEventConsumptions(for scope: LocalFileWatchScope) {
    pendingTreeEventRefreshCounts = pendingTreeEventRefreshCounts.filter { event, _ in
      event.scope != scope
    }
    consumedTreeEvents = consumedTreeEvents.filter { event in
      event.scope != scope
    }
  }
}

extension LocalFileWatchScope {
  fileprivate var watcherFailureEventType: String {
    switch self {
    case .treeRoot:
      return "file_tree.watcher.failed"
    case .previewPane:
      return "file_preview.watcher.failed"
    }
  }

  fileprivate var refreshFailureEventType: String {
    switch self {
    case .treeRoot:
      return "file_tree.watcher.refresh_failed"
    case .previewPane:
      return "file_preview.watcher.refresh_failed"
    }
  }

  fileprivate var watcherFailureSummary: String {
    switch self {
    case .treeRoot:
      return "Files watcher failed."
    case .previewPane:
      return "File preview watcher failed."
    }
  }

  fileprivate var refreshFailureSummary: String {
    switch self {
    case .treeRoot:
      return "Files watcher refresh failed."
    case .previewPane:
      return "File preview watcher refresh failed."
    }
  }
}
