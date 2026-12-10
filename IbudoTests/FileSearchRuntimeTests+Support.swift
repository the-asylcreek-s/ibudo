import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import XCTest

private actor FileSearchRuntimeSuspensionGate {
  private var suspendedRootPaths: Set<String> = []
  private var startedRootPaths: Set<String> = []
  private var startWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
  private var releaseWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

  func suspend(rootPath: String) {
    suspendedRootPaths.insert(rootPath)
    startedRootPaths.remove(rootPath)
  }

  func enter(rootPath: String) async {
    guard suspendedRootPaths.contains(rootPath) else {
      return
    }
    startedRootPaths.insert(rootPath)
    startWaiters.removeValue(forKey: rootPath)?.forEach { $0.resume() }
    await withCheckedContinuation { continuation in
      releaseWaiters[rootPath, default: []].append(continuation)
    }
  }

  func waitForStart(rootPath: String) async {
    guard !startedRootPaths.contains(rootPath) else {
      return
    }
    await withCheckedContinuation { continuation in
      startWaiters[rootPath, default: []].append(continuation)
    }
  }

  func release(rootPath: String) {
    suspendedRootPaths.remove(rootPath)
    startedRootPaths.remove(rootPath)
    releaseWaiters.removeValue(forKey: rootPath)?.forEach { $0.resume() }
  }
}

private final class FileSearchAsyncTestGate: @unchecked Sendable {
  private let started = FileSearchAsyncTestSignal()
  private let released = FileSearchAsyncTestSignal()
  private let completed = FileSearchAsyncTestSignal()

  func enter() async throws {
    started.signal()
    defer { completed.signal() }
    try await released.wait()
  }

  func waitUntilStarted() async throws {
    try await started.wait()
  }

  func release() {
    released.signal()
  }

  func waitUntilCompleted() async throws {
    try await completed.wait()
  }
}

private final class FileSearchAsyncTestSignal: @unchecked Sendable {
  private let lock = NSLock()
  private var pendingSignals = 0
  private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]

  func signal() {
    let waiter = lock.withLock { () -> CheckedContinuation<Void, Error>? in
      guard let entry = waiters.first else {
        pendingSignals += 1
        return nil
      }
      waiters[entry.key] = nil
      return entry.value
    }
    waiter?.resume()
  }

  func wait() async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask {
        try await self.waitForSignal()
      }
      group.addTask {
        try await Task.sleep(for: .seconds(10))
        throw FileSearchAsyncTestSignalError.timedOut
      }
      defer { group.cancelAll() }
      try await group.next()
    }
  }

  private func waitForSignal() async throws {
    let waiterID = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let resumesImmediately = lock.withLock {
          if Task.isCancelled {
            return true
          }
          if pendingSignals > 0 {
            pendingSignals -= 1
            return true
          }
          waiters[waiterID] = continuation
          return false
        }
        if resumesImmediately {
          if Task.isCancelled {
            continuation.resume(throwing: CancellationError())
          } else {
            continuation.resume()
          }
        }
      }
    } onCancel: {
      let waiter = self.lock.withLock { self.waiters.removeValue(forKey: waiterID) }
      waiter?.resume(throwing: CancellationError())
    }
  }
}

private enum FileSearchAsyncTestSignalError: Error {
  case timedOut
}

extension FileSearchRuntimeStore {
  /// Reconciles, then asks for the index the way the first search does: the app builds an index
  /// only for roots something searched.
  func reconcileAndRequestIndex(
    context: ActionContextSnapshot,
    fileTreePanelState: FileTreePanelState?,
    liveTabIDs: Set<WorkspaceTabID>,
    revalidateActiveQueryAfterSnapshot: Bool = false
  ) async {
    await reconcileSelectedTab(
      context: context,
      fileTreePanelState: fileTreePanelState,
      liveTabIDs: liveTabIDs,
      revalidateActiveQueryAfterSnapshot: revalidateActiveQueryAfterSnapshot
    )
    if let tabID = context.workspaceTab?.id {
      requestIndex(tabID: tabID)
    }
  }
}

final class FileSearchRuntimeHarness: @unchecked Sendable {
  var storedSnapshots: [String: FileSearchStoredSnapshot] = [:]
  var storedSnapshotsByIdentity: [FileSearchRootIdentity: FileSearchStoredSnapshot] = [:]
  var rebuildResults: [String: LocalFileSearchIndexResult] = [:]
  var searchResults: [String: FileSearchStoredResult] = [:]
  var throwingSnapshotRoots: Set<String> = []
  var throwingSearchRoots: Set<String> = []
  var throwingClearRoots: Set<String> = []
  var delayReplaceBeforeWrite = false
  var suspendReplaceAfterCancellationCheck = false
  var suspendReplaceAfterWrite = false
  var suspendReplaceBeforeGate = false
  private let scanDelayNanoseconds: UInt64
  private let searchDelayNanoseconds: UInt64
  private let statusWriteDelayNanoseconds: UInt64
  private let replaceDelayNanoseconds: UInt64
  private let staleMarkDelayNanoseconds: UInt64
  private let lock = NSLock()
  private let snapshotLoadGate = FileSearchRuntimeSuspensionGate()
  private let searchGate = FileSearchRuntimeSuspensionGate()
  private let rebuildGate = FileSearchRuntimeSuspensionGate()
  private let suspendedStatusWriteGate = FileSearchAsyncTestGate()
  private let replacePostCancellationCheckSignal = FileSearchAsyncTestSignal()
  private let replacePostWriteSignal = FileSearchAsyncTestSignal()
  private let replaceCompletionSignal = FileSearchAsyncTestSignal()
  private let rootInvalidationStartSignal = FileSearchAsyncTestSignal()
  private let resetStartSignal = FileSearchAsyncTestSignal()
  private let staleResultDiscardSignal = FileSearchAsyncTestSignal()
  private let replaceCondition = NSCondition()
  private var suspendedStatusWrite: (rootPath: String, status: FileSearchIndexStatus)?
  private var statusWriteStarts: [String] = []
  private var snapshotLoadStarts: [String] = []
  private var replaceStarts: [String] = []
  private var replacePreGateStarts: [String] = []
  private var releaseSuspendedReplace = false
  private var scanStarts: [String] = []
  private var searchStarts: [String] = []
  private var searchRoots: [FileSearchRootIdentity] = []
  private var scans: [String] = []
  private var replacedRoots: [String] = []
  private var replacedRecords: [FileSearchRootIdentity: [FileSearchRecord]] = [:]
  private var statusWrites: [(String, FileSearchIndexStatus)] = []
  private var staleRoots: [String] = []
  private var clearedRoots: [String] = []
  private var activityDrafts: [ActivityEventDraft] = []
  private var traceLines: [String] = []
  private var activity = 0

  init(
    scanDelayNanoseconds: UInt64 = 0,
    searchDelayNanoseconds: UInt64 = 0,
    statusWriteDelayNanoseconds: UInt64 = 0,
    replaceDelayNanoseconds: UInt64 = 0,
    staleMarkDelayNanoseconds: UInt64 = 0
  ) {
    self.scanDelayNanoseconds = scanDelayNanoseconds
    self.searchDelayNanoseconds = searchDelayNanoseconds
    self.statusWriteDelayNanoseconds = statusWriteDelayNanoseconds
    self.replaceDelayNanoseconds = replaceDelayNanoseconds
    self.staleMarkDelayNanoseconds = staleMarkDelayNanoseconds
  }

  @MainActor
  func store(
    searchRecords: FileSearchRuntimeCachedSearcher? = nil
  ) -> FileSearchRuntimeStore {
    let store = FileSearchRuntimeStore(
      loadSnapshot: { [self] rootContext, _ in
        noteActivity()
        defer { noteActivity() }
        lock.withLock {
          snapshotLoadStarts.append(rootContext.rootPath)
        }
        await snapshotLoadGate.enter(rootPath: rootContext.rootPath)
        if throwingSnapshotRoots.contains(rootContext.rootPath) {
          throw FileSearchRuntimeHarnessError.snapshotFailed
        }
        let matching = lock.withLock {
          storedSnapshotsByIdentity.values
            .filter { snapshot in
              snapshot.root.workspaceID == rootContext.workspaceID
                && snapshot.root.workspaceTabID == rootContext.workspaceTabID
                && snapshot.root.rootPath == rootContext.rootPath
                && snapshot.root.sourcePaneContentID == rootContext.sourcePaneContentID
                && snapshot.root.rootGeneration == rootContext.contextGeneration
            }
            .sorted { lhs, rhs in
              if lhs.root.indexGeneration != rhs.root.indexGeneration {
                return lhs.root.indexGeneration > rhs.root.indexGeneration
              }
              return lhs.root.contentRevision > rhs.root.contentRevision
            }
            .first
        }
        if let matching {
          return matching
        }
        let root = try rootIdentity(from: rootContext)
        return storedSnapshots[root.rootPath]
          ?? FileSearchStoredSnapshot(root: root, status: .idle, records: [])
      },
      writeStatus: { [self] root, status in
        noteActivity()
        defer { noteActivity() }
        lock.withLock {
          statusWrites.append((root.rootPath, status))
          storedSnapshotsByIdentity[root] = FileSearchStoredSnapshot(
            root: root,
            status: status,
            records: replacedRecords[root] ?? storedSnapshotsByIdentity[root]?.records ?? []
          )
        }
      },
      replaceRecords: { [self] root, records in
        noteActivity()
        defer { noteActivity() }
        lock.withLock {
          replaceStarts.append(root.rootPath)
        }
        if delayReplaceBeforeWrite, replaceDelayNanoseconds > 0 {
          Thread.sleep(forTimeInterval: TimeInterval(replaceDelayNanoseconds) / 1_000_000_000)
        }
        try Task.checkCancellation()
        if suspendReplaceAfterCancellationCheck {
          replacePostCancellationCheckSignal.signal()
          replaceCondition.lock()
          while !releaseSuspendedReplace {
            replaceCondition.wait()
          }
          replaceCondition.unlock()
        }
        lock.withLock {
          replacedRoots.append(root.rootPath)
          replacedRecords[root] = records
          storedSnapshotsByIdentity[root] = FileSearchStoredSnapshot(
            root: root,
            status: storedSnapshotsByIdentity[root]?.status
              ?? .ready(FileSearchIndexSummary(indexedCount: records.count)),
            records: records
          )
        }
        if suspendReplaceAfterWrite {
          replacePostWriteSignal.signal()
          replaceCondition.lock()
          while !releaseSuspendedReplace {
            replaceCondition.wait()
          }
          replaceCondition.unlock()
        }
        if !delayReplaceBeforeWrite, replaceDelayNanoseconds > 0 {
          Thread.sleep(forTimeInterval: TimeInterval(replaceDelayNanoseconds) / 1_000_000_000)
        }
        replaceCompletionSignal.signal()
      },
      statusWriteWillEnterGate: { [self] root, status in
        noteActivity()
        defer { noteActivity() }
        lock.withLock {
          statusWriteStarts.append(root.rootPath)
        }
        let shouldSuspend = lock.withLock {
          suspendedStatusWrite?.rootPath == root.rootPath
            && suspendedStatusWrite?.status == status
        }
        if shouldSuspend {
          try await suspendedStatusWriteGate.enter()
        }
        if statusWriteDelayNanoseconds > 0 {
          try await Task.sleep(nanoseconds: statusWriteDelayNanoseconds)
        }
      },
      recordReplaceWillEnterGate: { [self] root, _ in
        noteActivity()
        defer { noteActivity() }
        lock.withLock {
          replacePreGateStarts.append(root.rootPath)
        }
        if suspendReplaceBeforeGate {
          await pollUntil { lock.withLock { releaseSuspendedReplace } }
        }
      },
      rootInvalidationWillEnterGate: { [self] _ in
        rootInvalidationStartSignal.signal()
      },
      clearRoot: { [self] root in
        noteActivity()
        defer { noteActivity() }
        if throwingClearRoots.contains(root.rootPath) {
          throw FileSearchRuntimeHarnessError.clearFailed
        }
        lock.withLock {
          clearedRoots.append(root.rootPath)
          storedSnapshotsByIdentity = storedSnapshotsByIdentity.filter {
            !$0.key.matchesScope(of: root)
          }
          storedSnapshots[root.rootPath] = nil
        }
      },
      markStoredStale: { [self] root, _ in
        noteActivity()
        defer { noteActivity() }
        if staleMarkDelayNanoseconds > 0 {
          do {
            try await Task.sleep(nanoseconds: staleMarkDelayNanoseconds)
          } catch {
            return
          }
        }
        lock.withLock {
          staleRoots.append(root.rootPath)
        }
      },
      rebuildIndex: { [self] request in
        noteActivity()
        defer { noteActivity() }
        let rootPath = request.rootPath
        lock.withLock {
          scanStarts.append(rootPath)
        }
        await rebuildGate.enter(rootPath: rootPath)
        if scanDelayNanoseconds > 0 {
          try? await Task.sleep(nanoseconds: scanDelayNanoseconds)
        }
        lock.withLock {
          scans.append(rootPath)
        }
        if let result = rebuildResults[rootPath] {
          return result
        }
        let record = try! FileSearchRecord(
          rootPath: rootPath,
          absolutePath: rootPath + "/rebuilt.swift",
          kind: .file,
          generation: request.rootIdentity!.indexGeneration
        )
        return LocalFileSearchIndexResult(
          rootIdentity: request.rootIdentity,
          records: [record],
          status: .ready(FileSearchIndexSummary(indexedCount: 1)),
          summary: FileSearchIndexSummary(indexedCount: 1),
          diagnostics: FileSearchDiagnostics(
            rootIdentity: request.rootIdentity!,
            status: .ready(FileSearchIndexSummary(indexedCount: 1)),
            summary: FileSearchIndexSummary(indexedCount: 1),
            resultState: .ready,
            executedOnMainThread: false
          )
        )
      },
      searchRecords: searchRecords ?? { [self] records, root, query, limit in
        noteActivity()
        defer { noteActivity() }
        lock.withLock {
          searchStarts.append(root.rootPath)
          searchRoots.append(root)
        }
        await searchGate.enter(rootPath: root.rootPath)
        if searchDelayNanoseconds > 0 {
          try? await Task.sleep(nanoseconds: searchDelayNanoseconds)
        }
        if throwingSearchRoots.contains(root.rootPath) {
          throw FileSearchRuntimeHarnessError.queryFailed
        }
        if let result = searchResults[root.rootPath] {
          return FileSearchQueryResult(
            root: root,
            query: result.query,
            results: result.results
          )
        }
        return try await FileSearchQueryService().query(
          records: records, root: root, query: query, limit: limit)
      },
      recordActivity: { [self] draft in
        lock.withLock {
          activityDrafts.append(draft)
        }
      },
      traceRecorder: RuntimeTraceRecorder(lineSink: { [self] line in
        lock.withLock {
          traceLines.append(line)
        }
        if line.contains("\"name\":\"file.search.reset_started\"") {
          resetStartSignal.signal()
        }
        if line.contains("\"name\":\"file.search.result_stale_discarded\"") {
          staleResultDiscardSignal.signal()
        }
      })
    )
    store.watchRebuildMinimumCooldown = .milliseconds(10)
    return store
  }

  func suspendStatusWrite(rootPath: String, status: FileSearchIndexStatus) {
    lock.withLock {
      suspendedStatusWrite = (rootPath, status)
    }
  }

  func waitForSuspendedStatusWriteStart() async throws {
    try await suspendedStatusWriteGate.waitUntilStarted()
  }

  func releaseSuspendedStatusWrite() {
    suspendedStatusWriteGate.release()
  }

  func waitForSuspendedStatusWriteCompletion() async throws {
    try await suspendedStatusWriteGate.waitUntilCompleted()
  }

  func waitForReplacePostCancellationCheckStart() async throws {
    try await replacePostCancellationCheckSignal.wait()
  }

  func waitForReplacePostWriteStart() async throws {
    try await replacePostWriteSignal.wait()
  }

  func waitForReplaceCompletion() async throws {
    try await replaceCompletionSignal.wait()
  }

  func waitForRootInvalidationStart() async throws {
    try await rootInvalidationStartSignal.wait()
  }

  func waitForResetStart() async throws {
    try await resetStartSignal.wait()
  }

  func waitForStaleResultDiscard() async throws {
    try await staleResultDiscardSignal.wait()
  }

  func suspendSnapshotLoad(rootPath: String) async {
    await snapshotLoadGate.suspend(rootPath: rootPath)
  }

  func waitForSnapshotLoadStart(rootPath: String) async {
    await snapshotLoadGate.waitForStart(rootPath: rootPath)
  }

  func waitForSnapshotLoadStartCount(_ count: Int, rootPath: String) async {
    await pollUntil { await snapshotLoadStartCount(rootPath: rootPath) >= count }
  }

  func releaseSnapshotLoad(rootPath: String) async {
    await snapshotLoadGate.release(rootPath: rootPath)
  }

  func snapshotLoadStartCount(rootPath: String) async -> Int {
    lock.withLock { snapshotLoadStarts.count(where: { $0 == rootPath }) }
  }

  func suspendSearch(rootPath: String) async {
    await searchGate.suspend(rootPath: rootPath)
  }

  func releaseSearch(rootPath: String) async {
    await searchGate.release(rootPath: rootPath)
  }

  func suspendRebuild(rootPath: String) async {
    await rebuildGate.suspend(rootPath: rootPath)
  }

  func releaseRebuild(rootPath: String) async {
    await rebuildGate.release(rootPath: rootPath)
  }

  func waitForStatusWriteStartCount(_ count: Int) async {
    await pollUntil { await statusWriteStartRootPaths().count >= count }
  }

  func waitForScanStartCount(_ count: Int) async {
    await pollUntil { await scanStartRootPaths().count >= count }
  }

  func waitForReplaceStartCount(_ count: Int) async {
    await pollUntil { await replaceStartRootPaths().count >= count }
  }

  func waitForReplacePreGateStartCount(_ count: Int) async {
    await pollUntil { await replacePreGateRootPaths().count >= count }
  }

  func releaseReplaceAfterCancellationCheck() {
    replaceCondition.lock()
    releaseSuspendedReplace = true
    replaceCondition.broadcast()
    replaceCondition.unlock()
  }

  func releaseReplaceAfterWrite() {
    releaseReplaceAfterCancellationCheck()
  }

  func waitForSearchStartCount(_ count: Int) async {
    await pollUntil { await searchStartRootPaths().count >= count }
  }

  func waitForTraceName(_ name: String) async {
    await pollUntil { await traceNames().contains(name) }
  }

  func waitForScanCount(_ count: Int) async {
    await pollUntil { await scanRootPaths().count >= count }
  }

  /// Waits until the store has no search, snapshot load or rebuild in flight for `tabs` and
  /// `condition` holds, then until the harness has seen no activity for a quiet window. The quiet
  /// window keeps the "did not happen" assertions after it meaningful.
  @MainActor
  func settle(
    _ store: FileSearchRuntimeStore,
    tabs: [WorkspaceTabID] = ["tab-1"],
    until condition: @MainActor () async -> Bool = { true }
  ) async {
    let deadline = ContinuousClock.now + Self.waitTimeout
    while ContinuousClock.now < deadline {
      let idle = tabs.allSatisfy { !store.hasActivePresentationWork(for: $0) }
      if idle, await condition() {
        break
      }
      try? await Task.sleep(nanoseconds: Self.pollNanoseconds)
    }
    await settleQuiet()
  }

  /// Waits until the harness has seen no activity for a quiet window. For tests that leave work
  /// suspended on purpose, where the store never goes idle.
  func settleQuiet() async {
    let configuredDelay =
      scanDelayNanoseconds + searchDelayNanoseconds + statusWriteDelayNanoseconds
      + replaceDelayNanoseconds + staleMarkDelayNanoseconds
    let quietNanoseconds = configuredDelay > 0 ? configuredDelay + 20_000_000 : 12_000_000
    let deadline = ContinuousClock.now + Self.waitTimeout
    var seenActivity = currentActivity()
    var quietSince = ContinuousClock.now
    while ContinuousClock.now < deadline {
      try? await Task.sleep(nanoseconds: Self.pollNanoseconds)
      let activity = currentActivity()
      if activity != seenActivity {
        seenActivity = activity
        quietSince = ContinuousClock.now
      } else if ContinuousClock.now - quietSince >= .nanoseconds(quietNanoseconds) {
        return
      }
    }
  }

  private static let waitTimeout = Duration.seconds(5)
  private static let pollNanoseconds: UInt64 = 2_000_000

  private func pollUntil(_ condition: () async -> Bool) async {
    let deadline = ContinuousClock.now + Self.waitTimeout
    while ContinuousClock.now < deadline {
      if await condition() {
        return
      }
      try? await Task.sleep(nanoseconds: Self.pollNanoseconds)
    }
  }

  private func noteActivity() {
    lock.withLock { activity += 1 }
  }

  private func currentActivity() -> Int {
    lock.withLock { activity }
  }

  func scanRootPaths() async -> [String] {
    lock.withLock { scans }
  }

  func snapshotLoadRootPaths() async -> [String] {
    lock.withLock { snapshotLoadStarts }
  }

  private func statusWriteStartRootPaths() async -> [String] {
    lock.withLock { statusWriteStarts }
  }

  func scanStartRootPaths() async -> [String] {
    lock.withLock { scanStarts }
  }

  private func replaceStartRootPaths() async -> [String] {
    lock.withLock { replaceStarts }
  }

  private func replacePreGateRootPaths() async -> [String] {
    lock.withLock { replacePreGateStarts }
  }

  func searchStartRootPaths() async -> [String] {
    lock.withLock { searchStarts }
  }

  func searchRootIdentities() async -> [FileSearchRootIdentity] {
    lock.withLock { searchRoots }
  }

  func staleRootPaths() async -> [String] {
    lock.withLock { staleRoots }
  }

  func clearedRootPaths() async -> [String] {
    lock.withLock { clearedRoots }
  }

  func activityEventTypes() async -> [String] {
    lock.withLock { activityDrafts.map(\.eventType) }
  }

  func activityMetadata() async -> [[String: ActivityMetadataValue]] {
    lock.withLock { activityDrafts.map(\.metadata) }
  }

  func activityDraftsSnapshot() async -> [ActivityEventDraft] {
    lock.withLock { activityDrafts }
  }

  func snapshot(for root: FileSearchRootIdentity) async -> FileSearchStoredSnapshot? {
    lock.withLock { storedSnapshotsByIdentity[root] }
  }

  func recordCount(forRootPath rootPath: String) async -> Int {
    lock.withLock {
      storedSnapshotsByIdentity.values
        .filter { $0.root.rootPath == rootPath }
        .reduce(0) { $0 + $1.records.count }
    }
  }

  func replacedRootPaths() async -> [String] {
    lock.withLock { replacedRoots }
  }

  func writtenStatuses(for rootPath: String) async -> [FileSearchIndexStatus] {
    lock.withLock { statusWrites.filter { $0.0 == rootPath }.map(\.1) }
  }

  func traceNames() async -> [String] {
    lock.withLock {
      traceLines.compactMap { line in
        guard
          let data = line.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
          return nil
        }
        return object["name"] as? String
      }
    }
  }

  func traceRecords(named name: String) async -> [[String: Any]] {
    lock.withLock {
      traceLines.compactMap { line in
        guard
          let data = line.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          object["name"] as? String == name
        else {
          return nil
        }
        return object
      }
    }
  }
}

private enum FileSearchRuntimeHarnessError: Error {
  case snapshotFailed
  case queryFailed
  case clearFailed
}

extension FileSearchRootIdentity {
  fileprivate func matchesScope(of root: FileSearchRootIdentity) -> Bool {
    workspaceID == root.workspaceID
      && workspaceTabID == root.workspaceTabID
      && rootPath == root.rootPath
      && sourcePaneContentID == root.sourcePaneContentID
      && rootGeneration == root.rootGeneration
  }
}

func fileTreeRootContext(
  rootPath: String,
  workspaceTabID: WorkspaceTabID = "tab-1",
  sourcePaneContentID: PaneContentID = "pane-1",
  generation: FileTreeContextGeneration = .initial
) throws -> FileTreeRootContext {
  try FileTreeRootContext(
    workspaceID: "workspace-1",
    workspaceTabID: workspaceTabID,
    rootPath: rootPath,
    sourcePaneContentID: sourcePaneContentID,
    contextGeneration: generation
  )
}

func actionContext(
  workspaceTabID: WorkspaceTabID = "tab-1",
  paneContentID: PaneContentID = "pane-1",
  localCWD: String = "/workspace",
  remote: Bool = false
) -> ActionContextSnapshot {
  let terminalContext = ResolvedTerminalContextSnapshot(
    workspaceID: "workspace-1",
    workspaceTabID: workspaceTabID,
    paneContentID: paneContentID,
    paneKind: remote ? .sshTerminal : .terminal,
    resolvedAt: Date(),
    localCWD: remote ? nil : localCWD,
    remoteCWD: remote ? RemoteLocation(authority: "prod", path: "/srv/app", trust: .reported) : nil
  )
  let pane = TerminalLikeActionContext(
    id: paneContentID,
    sourcePaneTitle: "Terminal",
    sourcePaneIndex: 0,
    localCWD: remote ? nil : localCWD,
    remoteCWD: remote ? "/srv/app" : nil,
    resolvedTerminalContext: terminalContext
  )
  return ActionContextSnapshot(
    workspace: WorkspaceActionContext(id: "workspace-1", index: 0, name: "Workspace"),
    workspaceTab: WorkspaceTabContext(id: workspaceTabID, index: 0, title: "Main"),
    selectedPane: PaneActionContext(
      id: paneContentID, index: 0, kind: remote ? .sshTerminal : .terminal, title: "Terminal",
      resolvedTerminalContext: terminalContext),
    lastTerminalLikePane: pane,
    activePanelMode: .files
  )
}

func storedSnapshot(
  root context: FileTreeRootContext,
  status: FileSearchIndexStatus,
  records: [FileSearchRecord] = []
) throws -> FileSearchStoredSnapshot {
  FileSearchStoredSnapshot(
    root: try rootIdentity(from: context),
    status: status,
    records: records
  )
}

func storedResult(
  root context: FileTreeRootContext,
  query: FileSearchQuery,
  records: [FileSearchRecord]
) throws -> FileSearchStoredResult {
  let root = try rootIdentity(from: context)
  return FileSearchStoredResult(
    root: root,
    status: .ready(FileSearchIndexSummary(indexedCount: records.count)),
    query: query,
    results: records.map { FileSearchResult(record: $0, score: 100) }
  )
}

func indexResult(
  root context: FileTreeRootContext,
  status: FileSearchIndexStatus,
  records: [FileSearchRecord]
) throws -> LocalFileSearchIndexResult {
  let root = try rootIdentity(from: context)
  let summary = FileSearchIndexSummary(indexedCount: records.count)
  return LocalFileSearchIndexResult(
    rootIdentity: root,
    records: records,
    status: status,
    summary: summary,
    diagnostics: FileSearchDiagnostics(
      rootIdentity: root,
      status: status,
      summary: summary,
      resultState: .ready,
      executedOnMainThread: false
    )
  )
}

func rootIdentity(from context: FileTreeRootContext) throws -> FileSearchRootIdentity {
  try FileSearchRootIdentity(
    workspaceID: context.workspaceID,
    workspaceTabID: context.workspaceTabID,
    rootPath: context.rootPath,
    sourcePaneContentID: context.sourcePaneContentID,
    rootGeneration: context.contextGeneration
  )
}

func searchRecord(rootPath: String, path: String) throws -> FileSearchRecord {
  try FileSearchRecord(rootPath: rootPath, absolutePath: path, kind: .file)
}
