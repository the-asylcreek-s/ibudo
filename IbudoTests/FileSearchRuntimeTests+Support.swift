import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@testable import IbudoServices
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
  var storedSnapshots: [String: FileSearchRetainedSnapshot] = [:]
  var storedSnapshotsByIdentity: [FileSearchRootIdentity: FileSearchRetainedSnapshot] = [:]
  var rebuildResults: [String: LocalFileSearchIndexResult] = [:]
  var searchResults: [String: FileSearchMirrorResult] = [:]
  var throwingSearchRoots: Set<String> = []
  /// Set both to give the rebuilt index a change feed: the token the snapshot continues from, and
  /// what each poll of the feed answers.
  var rebuildFeed: FileSearchIndexFeedToken?
  var feedChanges: FileSearchRuntimeFeedFetcher?
  var rebuildStatus = FileSearchIndexStatus.ready(FileSearchIndexSummary(indexedCount: 1))
  /// Names the rebuilt record after the noise list its scan was given.
  var rebuiltBasename: @Sendable ([String]) -> String = { _ in "rebuilt.swift" }
  private let scanDelayNanoseconds: UInt64
  private let searchDelayNanoseconds: UInt64
  private let lock = NSLock()
  private let snapshotLoadGate = FileSearchRuntimeSuspensionGate()
  private let searchGate = FileSearchRuntimeSuspensionGate()
  private let rebuildGate = FileSearchRuntimeSuspensionGate()
  private let resetStartSignal = FileSearchAsyncTestSignal()
  private let staleResultDiscardSignal = FileSearchAsyncTestSignal()
  private var snapshotLoadStarts: [String] = []
  private var scanStarts: [String] = []
  private var searchStarts: [String] = []
  private var searchRoots: [FileSearchRootIdentity] = []
  private var scans: [String] = []
  private var activityDrafts: [ActivityEventDraft] = []
  private var traceLines: [String] = []
  private var activity = 0

  init(
    scanDelayNanoseconds: UInt64 = 0,
    searchDelayNanoseconds: UInt64 = 0
  ) {
    self.scanDelayNanoseconds = scanDelayNanoseconds
    self.searchDelayNanoseconds = searchDelayNanoseconds
  }

  @MainActor
  func store(
    searchMirror: FileSearchRuntimeCachedSearcher? = nil
  ) -> FileSearchRuntimeStore {
    let feedChanges = feedChanges
    let store = FileSearchRuntimeStore(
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
          absolutePath: rootPath + "/" + rebuiltBasename(request.noise),
          kind: .file,
          generation: request.rootIdentity!.indexGeneration
        )
        return LocalFileSearchIndexResult(
          rootIdentity: request.rootIdentity,
          records: [record],
          status: rebuildStatus,
          summary: FileSearchIndexSummary(indexedCount: 1),
          diagnostics: FileSearchDiagnostics(
            rootIdentity: request.rootIdentity!,
            status: rebuildStatus,
            summary: FileSearchIndexSummary(indexedCount: 1),
            resultState: .ready,
            executedOnMainThread: false
          ),
          feed: rebuildFeed
        )
      },
      feedChanges: feedChanges,
      searchMirror: searchMirror ?? { [self] mirror, root, query, limit in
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
          return FileSearchMirrorResult(
            revision: result.revision, query: result.query, results: result.results)
        }
        return try await mirror.query(query, limit: limit)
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
      }),
      loadSnapshot: { [self] rootContext in
        noteActivity()
        defer { noteActivity() }
        lock.withLock {
          snapshotLoadStarts.append(rootContext.rootPath)
        }
        await snapshotLoadGate.enter(rootPath: rootContext.rootPath)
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
        return lock.withLock { storedSnapshots[rootContext.rootPath] }
      }
    )
    return store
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

  func waitForScanStartCount(_ count: Int) async {
    await pollUntil { await scanStartRootPaths().count >= count }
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
    let configuredDelay = scanDelayNanoseconds + searchDelayNanoseconds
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

  func scanStartRootPaths() async -> [String] {
    lock.withLock { scanStarts }
  }

  func searchStartRootPaths() async -> [String] {
    lock.withLock { searchStarts }
  }

  func searchRootIdentities() async -> [FileSearchRootIdentity] {
    lock.withLock { searchRoots }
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
  case queryFailed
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
  remote: Bool = false,
  activePanelMode: PanelModeID? = .files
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
    activePanelMode: activePanelMode
  )
}

func storedSnapshot(
  root context: FileTreeRootContext,
  status: FileSearchIndexStatus,
  records: [FileSearchRecord] = []
) throws -> FileSearchRetainedSnapshot {
  FileSearchRetainedSnapshot(
    root: try rootIdentity(from: context),
    status: status,
    records: records
  )
}

func storedResult(
  root context: FileTreeRootContext,
  query: FileSearchQuery,
  records: [FileSearchRecord]
) throws -> FileSearchMirrorResult {
  FileSearchMirrorResult(
    revision: 0,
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

extension FileSearchRuntimeStore {
  /// The paths the tab's mirror holds once every published snapshot has reached it.
  func recordsForTesting(_ tabID: WorkspaceTabID) async -> [FileSearchRecord] {
    guard let model = model(for: tabID) else { return [] }
    return await model.settledMirror().recordsForTesting()
  }
}
