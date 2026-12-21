import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class FileWatchRefreshCoordinatorTests: XCTestCase {
  func testVisibleFilesPanelStartsRootWatcherAndHiddenPanelDoesNot() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(rootPath: "/workspace")

    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: nil),
      fileTreePanelState: panel,
      previewCandidates: { [] }
    )
    await harness.yieldCoordinatorWork()
    let hiddenStartedScopes = await harness.watcher.startedScopes()
    XCTAssertEqual(hiddenStartedScopes, [])

    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelState: panel,
      previewCandidates: { [] }
    )

    let visibleStartedScopes = await harness.watcher.startedScopes()
    XCTAssertEqual(
      visibleStartedScopes,
      [
        try .treeRoot(
          workspaceID: "workspace-1",
          workspaceTabID: "tab-1",
          rootPath: "/workspace",
          sourcePaneContentID: "pane-terminal")
      ])
  }

  func testVisibleFilesPanelRefreshesRootBeforeStartingWatcher() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(rootPath: "/workspace")

    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelState: panel,
      previewCandidates: { [] }
    )

    let events = await harness.events.values()
    XCTAssertEqual(
      events,
      [
        "tree:/workspace",
        "watch:treeRoot:/workspace",
      ])
  }

  func testRootRetargetStopsOldWatcherAndStartsNewWatcher() async throws {
    let harness = FileWatchCoordinatorHarness()

    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelState: try fileTreePanel(rootPath: "/workspace/one"),
      previewCandidates: { [] }
    )
    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelState: try fileTreePanel(rootPath: "/workspace/two"),
      previewCandidates: { [] }
    )

    let stoppedScopes = await harness.watcher.stoppedScopes()
    XCTAssertEqual(
      stoppedScopes,
      [
        try .treeRoot(
          workspaceID: "workspace-1",
          workspaceTabID: "tab-1",
          rootPath: "/workspace/one",
          sourcePaneContentID: "pane-terminal")
      ])
    let startedRootPaths = await harness.watcher.startedScopes().map(\.watchRootPath)
    XCTAssertEqual(
      startedRootPaths,
      [
        "/workspace/one", "/workspace/two",
      ])
  }

  func testChangedFileEventRefreshesOnlyAffectedLoadedParentDirectory() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(
      rootPath: "/workspace",
      loadedDirectories: ["/workspace", "/workspace/Sources", "/workspace/Tests"]
    )
    await harness.watchFilesPanel(panel)
    await harness.events.removeAll()

    let changedScopes = await harness.watcher.startedScopes()
    let changedScope = try XCTUnwrap(changedScopes.last)
    try await harness.watcher.emit(
      .changed,
      changedPaths: ["/workspace/Sources/App.swift"],
      scope: changedScope
    )
    await harness.events.waitForCount(1)

    let events = await harness.events.values()
    XCTAssertEqual(events, ["tree:/workspace/Sources"])
  }

  func testTreeEventRoutingUsesCurrentPanelStateAfterChildDirectoryLoads() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = MutableFileWatchTestState(
      try fileTreePanel(rootPath: "/workspace", loadedDirectories: ["/workspace"])
    )

    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelStateProvider: { panel.value },
      previewCandidates: { [] }
    )
    await harness.events.removeAll()
    let scopes = await harness.watcher.startedScopes()
    let scope = try XCTUnwrap(scopes.last)

    panel.value = try fileTreePanel(
      rootPath: "/workspace",
      loadedDirectories: ["/workspace", "/workspace/Sources"],
      expandedEntryIDs: ["Sources"]
    )

    try await harness.watcher.emit(
      .changed,
      changedPaths: ["/workspace/Sources/New.swift"],
      scope: scope
    )
    await harness.events.waitForCount(1)

    let events = await harness.events.values()
    XCTAssertEqual(events, ["tree:/workspace/Sources"])
  }

  func testBroadRescanRefreshesRootPlusExpandedLoadedDirectoriesOnly() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(
      rootPath: "/workspace",
      loadedDirectories: ["/workspace", "/workspace/Sources", "/workspace/Tests"],
      expandedEntryIDs: ["Sources", "Unloaded"]
    )
    await harness.watchFilesPanel(panel)
    await harness.events.removeAll()

    let rescanScopes = await harness.watcher.startedScopes()
    let rescanScope = try XCTUnwrap(rescanScopes.last)
    try await harness.watcher.emit(
      .rescan,
      changedPaths: ["/workspace"],
      scope: rescanScope
    )
    await harness.events.waitForCount(2)

    let events = await harness.events.values()
    XCTAssertEqual(
      Set(events),
      Set([
        "tree:/workspace",
        "tree:/workspace/Sources",
      ]))
  }

  func testBroadRescanConsumesTreeEventOnceForFileSearchIntake() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(
      rootPath: "/workspace",
      loadedDirectories: ["/workspace", "/workspace/Sources", "/workspace/Tests"],
      expandedEntryIDs: ["Sources"]
    )
    await harness.watchFilesPanel(panel)
    await harness.events.removeAll()
    let scopes = await harness.watcher.startedScopes()
    let scope = try XCTUnwrap(scopes.last)

    try await harness.watcher.emit(
      .rescan,
      changedPaths: ["/workspace"],
      scope: scope
    )
    await harness.events.waitForCount(2)
    await harness.yieldCoordinatorWork()

    let events = await harness.events.values()
    XCTAssertEqual(
      Set(events),
      Set([
        "tree:/workspace",
        "tree:/workspace/Sources",
      ]))
    XCTAssertEqual(harness.treeConsumptions.kinds(), [.rescan])
    XCTAssertEqual(harness.treeConsumptions.rootPaths(), ["/workspace"])
  }

  func testChangesBelowCollapsedDirectoriesInvalidateSearchWithoutReloadingTree() async throws {
    let harness = FileWatchCoordinatorHarness()
    await harness.watchFilesPanel(
      try fileTreePanel(rootPath: "/workspace", loadedDirectories: ["/workspace", "/workspace/Lib"]))
    await harness.events.removeAll()
    let scopes = await harness.watcher.startedScopes()
    let scope = try XCTUnwrap(scopes.last)

    try await harness.watcher.emit(.directoryChanges, changedPaths: ["/workspace/Lib"], scope: scope)
    try await harness.flushWatcherEvents(scope: scope, eventCount: 1)
    await harness.coordinator.drain()

    let events = await harness.events.values()
    XCTAssertEqual(events, [])
    XCTAssertEqual(harness.treeConsumptions.kinds(), [.directoryChanges])
  }

  func testCoalescedEventStormReleasesSupersededEventsBeforeAndAfterRefresh() async throws {
    let scheduler = ManualFileWatchScheduler()
    let harness = FileWatchCoordinatorHarness(scheduler: scheduler)
    await harness.watchFilesPanel(try fileTreePanel(rootPath: "/workspace"))
    await harness.events.removeAll()
    let scopes = await harness.watcher.startedScopes()
    let scope = try XCTUnwrap(scopes.last)

    for index in 0..<1_000 {
      try await harness.watcher.emit(
        .changed, changedPaths: ["/workspace/file-\(index)"], scope: scope)
    }
    try await harness.flushWatcherEvents(scope: scope, eventCount: 1_000)

    XCTAssertEqual(harness.coordinator.retainedTreeEventCountForTests, 1)
    await scheduler.advance()
    await harness.coordinator.drain()

    let refreshes = await harness.events.values()
    XCTAssertEqual(refreshes, ["tree:/workspace"])
    XCTAssertEqual(harness.treeConsumptions.kinds(), [.changed])
    XCTAssertEqual(harness.coordinator.retainedTreeEventCountForTests, 0)
    harness.coordinator.stop()
  }

  func testPartiallySupersededRescanRetainsOtherDirectoryRefreshAndConsumesOnce() async throws {
    let scheduler = ManualFileWatchScheduler()
    let harness = FileWatchCoordinatorHarness(scheduler: scheduler)
    await harness.watchFilesPanel(
      try fileTreePanel(
        rootPath: "/workspace",
        loadedDirectories: ["/workspace", "/workspace/Sources"],
        expandedEntryIDs: ["Sources"]
      ))
    await harness.events.removeAll()
    let scopes = await harness.watcher.startedScopes()
    let scope = try XCTUnwrap(scopes.last)

    try await harness.watcher.emit(.rescan, changedPaths: ["/workspace"], scope: scope)
    try await harness.watcher.emit(.changed, changedPaths: ["/workspace/file"], scope: scope)
    try await harness.flushWatcherEvents(scope: scope, eventCount: 2)
    await scheduler.advance()
    await harness.coordinator.drain()

    let refreshes = await harness.events.values()
    XCTAssertEqual(Set(refreshes), ["tree:/workspace", "tree:/workspace/Sources"])
    XCTAssertEqual(harness.treeConsumptions.kinds().count, 2)
    XCTAssertEqual(Set(harness.treeConsumptions.kinds()), [.rescan, .changed])
    XCTAssertEqual(harness.coordinator.retainedTreeEventCountForTests, 0)
    harness.coordinator.stop()
  }

  func testCoalescedEventsReleaseRetentionWhenContextBecomesStaleOrWatchStops() async throws {
    for stopWatch in [false, true] {
      let scheduler = ManualFileWatchScheduler()
      let harness = FileWatchCoordinatorHarness(scheduler: scheduler)
      let context = MutableFileWatchTestState(actionContext(activePanelMode: .files))
      let panel = try fileTreePanel(rootPath: "/workspace")
      await harness.coordinator.reconcile(
        contextProvider: { context.value }, fileTreePanelStateProvider: { panel },
        previewCandidates: { [] })
      await harness.events.removeAll()
      let scopes = await harness.watcher.startedScopes()
      let scope = try XCTUnwrap(scopes.last)
      try await harness.watcher.emit(.changed, changedPaths: ["/workspace/a"], scope: scope)
      try await harness.watcher.emit(.changed, changedPaths: ["/workspace/b"], scope: scope)
      try await harness.flushWatcherEvents(scope: scope, eventCount: 2)

      if stopWatch {
        harness.coordinator.stop()
      } else {
        context.value = actionContext(activePanelMode: nil)
      }
      await scheduler.advance()
      await harness.coordinator.drain()

      let refreshes = await harness.events.values()
      XCTAssertTrue(refreshes.isEmpty)
      XCTAssertTrue(harness.treeConsumptions.kinds().isEmpty)
      XCTAssertEqual(harness.coordinator.retainedTreeEventCountForTests, 0)
      harness.coordinator.stop()
    }
  }

}

func actionContext(
  activePanelMode: PanelModeID? = nil,
  workspaceID: WorkspaceID = "workspace-1",
  workspaceTabID: WorkspaceTabID = "tab-1",
  keyboardOwnerPane: PaneActionContext? = nil,
  selectedPane: PaneActionContext? = nil,
  deliveryTargetPane: PaneActionContext? = nil
) -> ActionContextSnapshot {
  ActionContextSnapshot(
    workspace: WorkspaceActionContext(id: workspaceID, index: 0, name: "Workspace"),
    workspaceTab: WorkspaceTabContext(id: workspaceTabID, index: 0, title: "Tab"),
    keyboardOwnerPane: keyboardOwnerPane,
    selectedPane: selectedPane,
    deliveryTargetPane: deliveryTargetPane,
    activePanelMode: activePanelMode
  )
}

func pane(_ id: PaneContentID, kind: PaneKind) -> PaneActionContext {
  PaneActionContext(id: id, index: 0, kind: kind, title: id.rawValue)
}

func fileTreePanel(
  rootPath: String,
  loadedDirectories: [String]? = nil,
  expandedEntryIDs: Set<FileTreeEntryID> = [],
  isRemote: Bool = false
) throws -> FileTreePanelState {
  let rootContext = try FileTreeRootContext(
    workspaceID: "workspace-1",
    workspaceTabID: "tab-1",
    rootPath: rootPath,
    sourcePaneContentID: "pane-terminal",
    isRemote: isRemote
  )
  let identity = try FileTreeRequestIdentity(
    workspaceID: "workspace-1",
    workspaceTabID: "tab-1",
    panelMode: .files,
    rootPath: rootPath,
    directoryPath: rootPath,
    sourcePaneContentID: "pane-terminal",
    contextGeneration: rootContext.contextGeneration,
    requestID: FileTreeRequestID("request-1")
  )
  let listing = FileTreeDirectoryListing(entries: [], isLimited: false, totalEntryCount: 0)
  let directories = loadedDirectories ?? [rootPath]
  let states = Dictionary(
    uniqueKeysWithValues: directories.map {
      ($0, FileTreeDirectoryState.loaded(listing, identity))
    })
  return FileTreePanelState(
    rootContext: rootContext,
    directoryState: .loaded(listing, identity),
    directoryStates: states,
    expandedEntryIDs: expandedEntryIDs
  )
}

func previewCandidate(
  path: String,
  paneID: PaneContentID,
  rootPath: String = "/workspace",
  hasLoadedContent: Bool = false
) throws -> FileWatchRefreshCoordinator.PreviewCandidate {
  FileWatchRefreshCoordinator.PreviewCandidate(
    workspaceID: "workspace-1",
    workspaceTabID: "tab-1",
    paneID: paneID,
    context: FilePreviewPaneContext(
      location: try LocalFileLocation(path: path, rootPath: rootPath)),
    recoveryRootPath: rootPath,
    isClosed: false,
    hasLoadedContent: hasLoadedContent
  )
}

func remotePreviewCandidate(
  path: String,
  paneID: PaneContentID,
  rootPath: String = "/srv/app"
) throws -> FileWatchRefreshCoordinator.PreviewCandidate {
  let location = try RemoteFileLocation(
    sourcePaneContentID: "pane-ssh", launchIdentity: .testProfile(address: "example.invalid"),
    rootPath: rootPath, path: path)
  return FileWatchRefreshCoordinator.PreviewCandidate(
    workspaceID: "workspace-1",
    workspaceTabID: "tab-1",
    paneID: paneID,
    context: FilePreviewPaneContext(location: .remote(location)),
    recoveryRootPath: FilePreviewLocation.remote(location).previewWatchRootPath,
    isClosed: false
  )
}

extension LocalFileWatchScope {
  var previewPaneID: PaneContentID? {
    guard case .previewPane(let scope) = self else { return nil }
    return scope.paneID
  }
}

@MainActor
final class MutableFileWatchTestState<Value>: @unchecked Sendable {
  var value: Value

  init(_ value: Value) {
    self.value = value
  }
}

@MainActor
final class FileWatchCoordinatorHarness {
  let watcher = RecordingFileWatchStarter()
  /// What a remote tree root starts; the local `watcher` never sees those.
  let remoteWatcher = RecordingFileWatchStarter()
  let events = RecordedRefreshEvents()
  let traceRecords = RecordedTraceEvents()
  let activityEvents = RecordedActivityEvents()
  let treeConsumptions = RecordedTreeConsumptions()
  let treeRefreshResult: MutableFileWatchTestState<Bool>
  let coordinator: FileWatchRefreshCoordinator

  init(
    scheduler: any FileWatchCoalescerScheduler = TaskFileWatchScheduler(),
    retryBackoff: RetryBackoff = RetryBackoff(),
    treeRefreshResult: Bool = true,
    previewRefreshResult: Bool = true,
    watchesRemoteTrees: Bool = false
  ) {
    let treeRefreshResult = MutableFileWatchTestState(treeRefreshResult)
    self.treeRefreshResult = treeRefreshResult
    var remoteStarter: FileWatchRefreshCoordinator.StartWatching?
    if watchesRemoteTrees {
      remoteStarter = { [remoteWatcher] scope in await remoteWatcher.start(scope) }
    }
    coordinator = FileWatchRefreshCoordinator(
      startWatching: { [watcher] scope in
        await watcher.start(scope)
      },
      startRemoteWatching: remoteStarter,
      throttle: .milliseconds(1),
      scheduler: scheduler,
      retryBackoff: retryBackoff,
      treeRefresh: { [events] _, path in
        _ = await events.recordTree(path)
        return treeRefreshResult.value
      },
      previewRefresh: { [events] paneID in
        _ = await events.recordPreview(paneID)
        return previewRefreshResult
      },
      treeEventConsumed: { [treeConsumptions] scope, event in
        treeConsumptions.record(scope: scope, event: event)
      },
      watchStarted: { [events] scope in
        await events.recordWatch(scope)
      },
      trace: { [traceRecords] name, attributes, status in
        await traceRecords.record(name: name, attributes: attributes, status: status)
      },
      recordActivity: { [activityEvents] draft in
        await activityEvents.record(draft)
      }
    )
  }

  func watchFilesPanel(_ panel: FileTreePanelState) async {
    await coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelState: panel,
      previewCandidates: { [] }
    )
  }

  func flushWatcherEvents(scope: LocalFileWatchScope, eventCount: Int) async throws {
    try await watcher.emit(.changed, changedPaths: [], scope: scope)
    await traceRecords.waitForCount(eventCount + 1, named: "file.watch.event_received")
  }

  func treeRefresh(_ tabID: WorkspaceTabID, _ path: String) async -> Bool {
    await events.recordTree(path)
  }

  func yieldCoordinatorWork() async {
    for _ in 0..<10 {
      await Task.yield()
    }
  }

  func waitForPendingDrainKeyCount(_ count: Int) async -> Bool {
    for _ in 0..<50 {
      if coordinator.pendingDrainKeyCountForTests >= count {
        return true
      }
      await Task.yield()
    }
    return coordinator.pendingDrainKeyCountForTests >= count
  }
}

@MainActor
final class RecordedTreeConsumptions {
  private var consumed: [(LocalFileWatchScope, LocalFileWatchEvent)] = []

  func record(scope: LocalFileWatchScope, event: LocalFileWatchEvent) {
    consumed.append((scope, event))
  }

  func kinds() -> [LocalFileWatchEventKind] {
    consumed.map(\.1.kind)
  }

  func rootPaths() -> [String] {
    consumed.map(\.0.watchRootPath)
  }
}

actor RecordingFileWatchStarter {
  private var started: [LocalFileWatchScope] = []
  private var stopped: [LocalFileWatchScope] = []
  private var terminated: [LocalFileWatchScope] = []
  private var continuations: [LocalFileWatchScope: AsyncStream<LocalFileWatchItem>.Continuation] =
    [:]
  private var stoppedWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
  private var terminatedWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

  func start(_ scope: LocalFileWatchScope) -> any LocalFileWatchSubscription {
    let stream = AsyncStream<LocalFileWatchItem> { continuation in
      continuations[scope] = continuation
      continuation.onTermination = { [weak self] _ in
        Task {
          await self?.recordTermination(scope)
        }
      }
    }
    started.append(scope)
    return RecordingLocalFileWatchSubscription(scope: scope, stream: stream) { [weak self] scope in
      Task {
        await self?.stop(scope)
      }
    }
  }

  func emit(
    _ kind: LocalFileWatchEventKind,
    changedPaths: [String],
    scope: LocalFileWatchScope
  ) async throws {
    let event = try LocalFileWatchEvent(
      scope: scope,
      kind: kind,
      changedPaths: changedPaths,
      generation: .initial
    )
    continuations[scope]?.yield(.event(event))
  }

  func emitFailure(
    scope: LocalFileWatchScope,
    reason: LocalFileWatchFailureReason = .streamFailed,
    diagnosticCode: String = "file_watch.test_failure",
    message: String = "Test failure."
  ) {
    continuations[scope]?.yield(
      .failure(
        LocalFileWatchFailure(
          scope: scope,
          reason: reason,
          diagnosticCode: diagnosticCode,
          message: message
        )))
  }

  func finish(_ scope: LocalFileWatchScope) {
    continuations[scope]?.finish()
    continuations[scope] = nil
  }

  func startedScopes() -> [LocalFileWatchScope] {
    started
  }

  func stoppedScopes() -> [LocalFileWatchScope] {
    stopped
  }

  func terminatedScopes() -> [LocalFileWatchScope] {
    terminated
  }

  func waitForStoppedCount(_ count: Int) async {
    if stopped.count >= count {
      return
    }
    await withCheckedContinuation { continuation in
      stoppedWaiters.append((count, continuation))
    }
  }

  func waitForTerminatedCount(_ count: Int) async {
    if terminated.count >= count {
      return
    }
    await withCheckedContinuation { continuation in
      terminatedWaiters.append((count, continuation))
    }
  }

  private func stop(_ scope: LocalFileWatchScope) {
    stopped.append(scope)
    continuations[scope]?.finish()
    continuations[scope] = nil
    let ready = stoppedWaiters.filter { stopped.count >= $0.0 }
    stoppedWaiters.removeAll { stopped.count >= $0.0 }
    ready.forEach { $0.1.resume() }
  }

  private func recordTermination(_ scope: LocalFileWatchScope) {
    terminated.append(scope)
    let ready = terminatedWaiters.filter { terminated.count >= $0.0 }
    terminatedWaiters.removeAll { terminated.count >= $0.0 }
    ready.forEach { $0.1.resume() }
  }
}

private final class RecordingLocalFileWatchSubscription: LocalFileWatchSubscription,
  @unchecked Sendable
{
  let scope: LocalFileWatchScope
  let items: AsyncStream<LocalFileWatchItem>
  private let stopHandler: @Sendable (LocalFileWatchScope) -> Void

  init(
    scope: LocalFileWatchScope,
    stream: AsyncStream<LocalFileWatchItem>,
    stopHandler: @escaping @Sendable (LocalFileWatchScope) -> Void
  ) {
    self.scope = scope
    self.items = stream
    self.stopHandler = stopHandler
  }

  func stop() {
    stopHandler(scope)
  }
}

actor RecordedRefreshEvents {
  private var events: [String] = []
  private var holdTree = false
  private var treeContinuations: [CheckedContinuation<Void, Never>] = []
  private var countWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

  func recordTree(_ path: String) async -> Bool {
    events.append("tree:\(path)")
    resumeCountWaiters()
    if holdTree {
      await withCheckedContinuation { continuation in
        treeContinuations.append(continuation)
      }
    }
    return true
  }

  func recordPreview(_ paneID: PaneContentID) async -> Bool {
    events.append("preview:\(paneID.rawValue)")
    resumeCountWaiters()
    return true
  }

  func recordWatch(_ scope: LocalFileWatchScope) async {
    switch scope {
    case .treeRoot:
      events.append("watch:treeRoot:\(scope.watchRootPath)")
    case .previewPane:
      events.append("watch:previewPane:\(scope.watchRootPath)")
    }
    resumeCountWaiters()
  }

  func holdTreeRefreshes() {
    holdTree = true
  }

  func releaseTreeRefreshes() {
    holdTree = false
    let continuations = treeContinuations
    treeContinuations.removeAll()
    continuations.forEach { $0.resume() }
  }

  func values() -> [String] {
    events
  }

  func removeAll() {
    events.removeAll()
  }

  func waitForCount(_ count: Int) async {
    if events.count >= count {
      return
    }
    await withCheckedContinuation { continuation in
      countWaiters.append((count, continuation))
    }
  }

  private func resumeCountWaiters() {
    let ready = countWaiters.filter { events.count >= $0.0 }
    countWaiters.removeAll { events.count >= $0.0 }
    ready.forEach { $0.1.resume() }
  }
}

struct RecordedTraceEvent: Sendable {
  var name: String
  var attributes: [String: RuntimeTraceAttributeValue]
  var status: RuntimeTraceStatus
}

actor RecordedTraceEvents {
  private var records: [RecordedTraceEvent] = []
  private var countWaiters: [(Int, String, CheckedContinuation<Void, Never>)] = []

  func waitForCount(_ count: Int, named name: String) async {
    guard records.filter({ $0.name == name }).count < count else { return }
    await withCheckedContinuation { continuation in
      countWaiters.append((count, name, continuation))
    }
  }

  func record(
    name: String,
    attributes: [String: RuntimeTraceAttributeValue],
    status: RuntimeTraceStatus
  ) {
    records.append(RecordedTraceEvent(name: name, attributes: attributes, status: status))
    let count = records.filter { $0.name == name }.count
    let ready = countWaiters.filter { $0.1 == name && count >= $0.0 }
    countWaiters.removeAll { $0.1 == name && count >= $0.0 }
    ready.forEach { $0.2.resume() }
  }

  func names() -> [String] {
    records.map(\.name)
  }

  func record(named name: String) -> RecordedTraceEvent? {
    records.first { $0.name == name }
  }
}

actor RecordedActivityEvents {
  private var events: [ActivityEventDraft] = []

  func record(_ draft: ActivityEventDraft) {
    events.append(draft)
  }

  func values() -> [ActivityEventDraft] {
    events
  }

  func removeAll() {
    events.removeAll()
  }
}
