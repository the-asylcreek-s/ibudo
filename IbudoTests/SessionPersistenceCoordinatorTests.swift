import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@MainActor
final class SessionPersistenceCoordinatorTests: XCTestCase {
  func testScopedRestoreApplicationSuppressesViewStateDirtyingThenReopensIt() throws {
    let harness = try Self.harness()

    harness.coordinator.withApplyingRestore(when: true) {
      harness.coordinator.markViewStateDirty()
      harness.coordinator.markViewStateDirty()
    }
    harness.scheduler.runScheduled()
    XCTAssertFalse(FileManager.default.fileExists(atPath: harness.viewStateFileURL.path))

    harness.coordinator.recordDispatch(
      request: ActionRequest(id: "workspace_tab.select"),
      result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select"))
    )
    harness.scheduler.runScheduled()

    let state = try harness.savedViewState()
    XCTAssertEqual(state.workspaces["base"]?.selectedTabID, "tab-1")
  }

  func testScopedRestoreApplicationPreservesOuterApplyGuard() throws {
    let harness = try Self.harness()

    harness.coordinator.beginApplyingRestore()
    harness.coordinator.withApplyingRestore(when: true) {
      harness.coordinator.markViewStateDirty()
    }
    harness.coordinator.markViewStateDirty()
    harness.scheduler.runScheduled()

    XCTAssertFalse(FileManager.default.fileExists(atPath: harness.viewStateFileURL.path))
  }

  func testQuitSavesAPendingViewChangeWithoutWaitingForTheTimer() async throws {
    let harness = try Self.harness()
    harness.coordinator.recordDispatch(
      request: ActionRequest(id: "workspace_tab.select"),
      result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select"))
    )
    XCTAssertFalse(FileManager.default.fileExists(atPath: harness.viewStateFileURL.path))

    await harness.coordinator.finishSavingForAppTermination()

    XCTAssertEqual(try harness.savedViewState().workspaces["base"]?.selectedTabID, "tab-1")
  }

  func testWindowMetadataProviderPersistsWindowViewState() throws {
    let harness = try Self.harness(
      windowMetadataProvider: {
        SessionPersistenceWindowSnapshotContext(
          windowID: "main-window",
          metadata: SessionWindowMetadata(
            frame: SessionWindowFramePayloadV1(x: 10, y: 20, width: 900, height: 600),
            isMiniaturized: true,
            isFullscreen: true
          )
        )
      }
    )

    harness.coordinator.markViewStateDirty()
    harness.scheduler.runScheduled()

    let window = try XCTUnwrap(try harness.savedViewState().windows["main-window"])
    XCTAssertEqual(
      window.frame, SessionWindowFramePayloadV1(x: 10, y: 20, width: 900, height: 600))
    XCTAssertTrue(window.isMiniaturized)
    XCTAssertTrue(window.isFullscreen)
  }

  func testWindowMetadataCacheReturnsObservedMetadataBeforeFallback() {
    let cache = SessionWindowMetadataCache()
    let fallback = SessionWindowMetadata(
      frame: SessionWindowFramePayloadV1(x: 1, y: 2, width: 300, height: 200),
      isMiniaturized: false,
      isFullscreen: false
    )
    let observed = SessionWindowMetadata(
      frame: SessionWindowFramePayloadV1(x: 10, y: 20, width: 900, height: 600),
      isMiniaturized: true,
      isFullscreen: true
    )

    XCTAssertEqual(cache.snapshot(fallback: { fallback }), fallback)

    cache.recordObservedMetadata(observed)

    XCTAssertEqual(cache.snapshot(fallback: { fallback }), observed)
  }

  static func harness(
    transport: SessionPersistenceTransport? = nil,
    windowMetadataProvider: @escaping @MainActor () -> SessionPersistenceWindowSnapshotContext = {
      SessionPersistenceWindowSnapshotContext()
    }
  ) throws -> Harness {
    let database = try StorageTestFixture.migratedDatabase()
    let scheduler = TestSessionPersistenceScheduler()
    let traceLines = TraceLineSink()
    let transport = transport ?? SessionPersistenceTransport(replies: [])
    let viewStateRoot = URL.temporaryDirectory.appendingPathComponent(
      "session-persistence-coordinator-\(UUID().uuidString)", isDirectory: true)
    let viewState = SessionViewStateStore(root: viewStateRoot, serverID: transport.identity.serverID)
    let writer = ServerSessionPersistence(
      service: ServerSessionService(
        client: ServerServiceClient(transport: transport), identity: transport.identity),
      revision: "initial", owner: .local(clientDatabase: database), viewState: viewState)
    let activityEventStore = InMemoryActivityEventSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue),
      activityEventStore: activityEventStore,
      copyToPasteboard: { _ in },
      serverSessionPersistence: writer,
      windowMetadataProvider: windowMetadataProvider,
      sessionPersistenceScheduler: scheduler,
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let coordinator = try XCTUnwrap(runtime.sessionPersistenceCoordinator)
    return Harness(
      runtime: runtime,
      activityEventStore: activityEventStore,
      coordinator: coordinator,
      scheduler: scheduler,
      traceLines: traceLines,
      viewStateRoot: viewStateRoot,
      serverID: transport.identity.serverID
    )
  }
}

@MainActor
struct Harness {
  let runtime: IbudoRuntime
  let activityEventStore: InMemoryActivityEventSink
  let coordinator: SessionPersistenceCoordinator
  let scheduler: TestSessionPersistenceScheduler
  let traceLines: TraceLineSink
  let viewStateRoot: URL
  let serverID: String

  var viewStateFileURL: URL {
    let key = serverID.utf8.map { String(format: "%02x", $0) }.joined()
    return viewStateRoot.appendingPathComponent("session-view-state/\(key).json")
  }

  func savedViewState() throws -> SessionViewState {
    try JSONDecoder().decode(SessionViewState.self, from: Data(contentsOf: viewStateFileURL))
  }
}

@MainActor
final class TestSessionPersistenceScheduler: SessionPersistenceScheduling {
  private var scheduled: [@MainActor () -> Void] = []
  private(set) var scheduleInvocationCount = 0

  func schedule(after delay: TimeInterval, _ operation: @escaping @MainActor () -> Void)
    -> SessionPersistenceScheduledWork
  {
    scheduleInvocationCount += 1
    let index = scheduled.count
    scheduled.append(operation)
    return TestSessionPersistenceScheduledWork { [weak self] in
      self?.scheduled[index] = {}
    }
  }

  func runScheduled() {
    let operations = scheduled
    scheduled.removeAll()
    operations.forEach { $0() }
  }
}

@MainActor
private final class TestSessionPersistenceScheduledWork: SessionPersistenceScheduledWork {
  private let cancelOperation: () -> Void

  init(cancel: @escaping () -> Void) {
    cancelOperation = cancel
  }

  func cancel() {
    cancelOperation()
  }
}

final class TraceLineSink: @unchecked Sendable {
  private let lock = NSLock()
  private var storedLines: [String] = []

  var lines: [String] {
    lock.lock()
    defer { lock.unlock() }
    return storedLines
  }

  func enqueue(_ line: String) {
    lock.lock()
    storedLines.append(line)
    lock.unlock()
  }

  func clear() {
    lock.lock()
    storedLines.removeAll()
    lock.unlock()
  }

  func contains(_ pattern: String) -> Bool {
    lines.contains { $0.contains(pattern) }
  }

  func matching(_ pattern: String) -> [String] {
    lines.filter { $0.contains(pattern) }
  }

  func firstMatching(_ pattern: String) -> String? {
    lines.first { $0.contains(pattern) }
  }

  func records(named name: String) -> [String] {
    matching(#""name":"\#(name)""#)
  }
}
