import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest
import os

@testable import IbudoAppShell
@testable import IbudoServices

/// Feeds `ServerSessionEvent`s to the observer through one source per `makeSource` call.
@MainActor
final class StreamSources {
  typealias Continuation = AsyncThrowingStream<ServerSessionEvent, Error>.Continuation
  private(set) var continuations: [Continuation] = []
  private(set) var commands: [ServerSessionCommands] = []
  private let stopCount = OSAllocatedUnfairLock(initialState: 0)
  var count: Int { continuations.count }
  var stops: Int { stopCount.withLock { $0 } }

  func make() -> SessionEventSource {
    let (events, continuation) = AsyncThrowingStream<ServerSessionEvent, Error>.makeStream()
    continuations.append(continuation)
    let commands = ServerSessionCommands()
    self.commands.append(commands)
    return SessionEventSource(
      events: events,
      stop: { [stopCount] in
        stopCount.withLock { $0 += 1 }
        continuation.finish()
      }, commands: commands)
  }
}

/// The peer's side of a stream: a store standing in for the peer, and the events it sends.
enum StreamFixtures {
  static let lineage = ServerSessionService.Lineage(databaseGeneration: "fixture-db", resetCounter: 0)

  @MainActor
  static func peerStore(from rows: SessionRowSnapshot) throws -> WorkspaceStore {
    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo")
      .plan(from: rows, restoreOnStartup: .lastSession)
    return WorkspaceStore(
      restoredWorkspaces: try XCTUnwrap(AppShellRestorer.restoredWorkspaceRecords(from: plan)),
      selectedWorkspaceID: "base")
  }

  @MainActor
  static func rows(of peer: WorkspaceStore, now: Date) throws -> SessionRowSnapshot {
    try SessionSnapshotProjection().snapshot(
      from: peer, selectedWindowID: SessionRestoreFixture.windowID, now: now)
  }

  @MainActor
  @discardableResult
  static func split(_ peer: WorkspaceStore, tab: WorkspaceTabID = "tab-a") throws -> PaneContentID {
    guard case .created(let pane) = peer.selectedTabStore.createLocalTerminalPane(in: tab) else {
      XCTFail("Could not add a peer pane")
      throw CancellationError()
    }
    return pane
  }

  @MainActor
  @discardableResult
  static func preview(
    _ peer: WorkspaceStore, path: String = "/repo/a.txt", tab: WorkspaceTabID = "tab-a"
  ) throws -> PaneContentID {
    guard
      case .created(let pane) = peer.selectedTabStore.createOrFocusLocalFilePreviewPane(
        location: try LocalFileLocation(path: path), in: tab)
    else {
      XCTFail("Could not add a peer preview")
      throw CancellationError()
    }
    return pane
  }

  static func snapshot(
    identity: ServerIdentity, rows: SessionRowSnapshot, sequence: UInt64, revision: String,
    cause: String = "subscribe", lineage: ServerSessionService.Lineage = lineage,
    resetTerminals: [String] = []
  ) -> ServerSessionEvent {
    .snapshot(
      ServerSessionEvent.Snapshot(
        identity: identity, cause: cause, sequence: sequence, sessionRevision: revision,
        lineage: lineage, rows: ServerSessionSnapshot(rows: rows),
        resetTerminals: resetTerminals, terminalMetadata: [:]))
  }

  /// The rows that differ between two snapshots, as one server batch.
  static func batch(
    _ sequence: UInt64, _ revision: String, from old: SessionRowSnapshot, to new: SessionRowSnapshot,
    reveal: ServerSessionEvent.Reveal? = nil
  ) -> ServerSessionEvent.Batch {
    let stamp = Date.distantPast
    func changed<Row: Equatable>(_ new: [Row], _ old: [Row], _ stamped: (Row) -> Row) -> [Row] {
      new.filter { row in !old.contains { stamped($0) == stamped(row) } }
    }
    func gone<Row>(_ old: [Row], _ new: [Row], _ id: (Row) -> String) -> [String] {
      let kept = Set(new.map(id))
      return old.map(id).filter { !kept.contains($0) }
    }
    let upserts = ServerSessionSnapshot(
      rows: SessionRowSnapshot(
        windows: [],
        workspaces: changed(new.workspaces, old.workspaces) { $0.withUpdatedAt(stamp) },
        workspaceTabs: changed(new.workspaceTabs, old.workspaceTabs) { $0.withUpdatedAt(stamp) },
        paneTabs: changed(new.paneTabs, old.paneTabs) { $0.withUpdatedAt(stamp) },
        layoutSnapshots: changed(new.layoutSnapshots, old.layoutSnapshots) {
          $0.withUpdatedAt(stamp)
        }, updatedAt: new.updatedAt))
    typealias Delete = ServerSessionEvent.Delete
    let deletes =
      gone(old.workspaces, new.workspaces, { $0.id }).map { Delete(table: .workspaces, id: $0) }
      + gone(old.workspaceTabs, new.workspaceTabs, { $0.id }).map {
        Delete(table: .workspaceTabs, id: $0)
      } + gone(old.paneTabs, new.paneTabs, { $0.id }).map { Delete(table: .paneTabs, id: $0) }
      + gone(old.layoutSnapshots, new.layoutSnapshots, { $0.workspaceTabID }).map {
        Delete(table: .layouts, id: $0)
      }
    return ServerSessionEvent.Batch(
      sequence: sequence, sessionRevision: revision, upserts: upserts, deletes: deletes,
      reveal: reveal)
  }
}

@MainActor
final class StreamHarness {
  enum Mode {
    case owner
    case viewer
  }

  let rows: SessionRowSnapshot
  let transport: SessionPersistenceTransport
  let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
  let viewer: IbudoRuntime
  let store: WorkspaceStore
  let writer: ServerSessionPersistence
  let coordinator: SessionPersistenceCoordinator
  let projection: WorkspaceTabActionContextProjection
  let sources: StreamSources
  private let root: URL
  private(set) var reloads: [Error] = []
  let lineage = StreamFixtures.lineage

  init(
    mode: Mode = .owner, advertisesStream: Bool = true, sshService: ServerSSHService? = nil
  ) async throws {
    let rows = try liveLayoutRows()
    self.rows = rows
    let transport = SessionPersistenceTransport(
      replies: [.layout("initial", ServerSessionSnapshot(rows: rows), resetCounter: 0)])
    self.transport = transport
    root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let service = ServerSessionService(
      client: ServerServiceClient(transport: transport), identity: transport.identity,
      supportsLiveLayout: true, supportsSessionStream: advertisesStream)
    let viewState = SessionViewStateStore(root: root, serverID: transport.identity.serverID)
    let loaded = try await service.read()
    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
      from: viewState.load(loaded.value.snapshot.storageRows), restoreOnStartup: .lastSession)
    let writer = ServerSessionPersistence(
      service: service, revision: loaded.value.sessionRevision,
      owner: .local(clientDatabase: nil), viewState: viewState)
    self.writer = writer
    let adapter = self.adapter
    weak var liveProjection: WorkspaceTabActionContextProjection?
    let viewer = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/nonexistent/ibudo-stream.sock"),
      filesServices: .localFixture, configuration: nil,
      database: try StorageTestFixture.migratedDatabase(), sshService: sshService,
      restorePlan: plan, serverSessionPersistence: writer,
      windowMetadataProvider: {
        SessionPersistenceWindowSnapshotContext(windowID: SessionRestoreFixture.windowID)
      },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceProjectionInvalidationObserver: { liveProjection?.refresh() })
    self.viewer = viewer
    store = viewer.workspaceStore
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { viewer.workspaceStore.selectedTabStore },
      bonsplitSurfaceRegistry: viewer.bonsplitWorkspaceTabSurfaceRegistry,
      onSessionLayoutChanged: {
        viewer.recordObservedSessionLayoutMutation(reason: "pane.layout.geometry")
      })
    liveProjection = projection
    self.projection = projection
    coordinator = try XCTUnwrap(viewer.sessionPersistenceCoordinator)
    let sources = StreamSources()
    self.sources = sources

    switch mode {
    case .owner:
      viewer.observeLocalSessionLayout(
        loaded, projection: projection, defaultTerminalCWD: "/repo",
        streamSource: { sources.make() })
    case .viewer:
      let store = viewer.workspaceStore
      let applier = SessionBatchApplier(
        workspaceStore: store,
        planner: SessionRestorePlanner(
          defaultTerminalCWD: "/repo", usesReportedCWDForRelaunch: false))
      writer.streamBinding = SessionStreamBinding(
        makeSource: { sources.make() }, applier: applier,
        apply: { batch in
          AppShellRestorer.applyBatch(
            batch, applier: applier, in: store, projection: projection,
            terminalRegistry: viewer.terminalRuntimeRegistry, isGraphActive: true)
        })
      coordinator.observeLayout(
        loaded: loaded,
        install: { rows in
          _ = try AppShellRestorer.installAuthoritativeLayout(
            rows, in: store, projection: projection,
            terminalRegistry: viewer.terminalRuntimeRegistry, defaultTerminalCWD: "/repo",
            isGraphActive: true)
        },
        reload: { [weak self] in self?.reloads.append($0) })
    }
  }

  var mirrorSequence: UInt64? { writer.streamBinding?.applier.mirror.sequence }

  func waitForSequence(_ sequence: UInt64) async throws {
    try await eventually { self.mirrorSequence == sequence }
  }

  /// Waits for the observer to open its first stream, then delivers the snapshot the app holds.
  func start() async throws {
    try await eventually { self.sources.count == 1 }
    send(snapshot: rows, sequence: 1, revision: "initial")
    try await waitForSequence(1)
  }

  func send(_ event: ServerSessionEvent, source: Int? = nil) {
    sources.continuations[source ?? sources.count - 1].yield(event)
  }

  func send(
    snapshot: SessionRowSnapshot, sequence: UInt64, revision: String, cause: String = "subscribe",
    lineage: ServerSessionService.Lineage? = nil, resetTerminals: [String] = [],
    source: Int? = nil
  ) {
    send(
      StreamFixtures.snapshot(
        identity: transport.identity, rows: snapshot, sequence: sequence, revision: revision,
        cause: cause, lineage: lineage ?? self.lineage, resetTerminals: resetTerminals),
      source: source)
  }

  func send(_ batch: ServerSessionEvent.Batch, source: Int? = nil) {
    send(.batch(batch), source: source)
  }

  /// A store restored from the rows the app holds, standing in for the peer that makes a change.
  func peerStore() throws -> WorkspaceStore { try StreamFixtures.peerStore(from: rows) }

  func rows(of peer: WorkspaceStore) throws -> SessionRowSnapshot {
    try StreamFixtures.rows(of: peer, now: rows.updatedAt)
  }

  @discardableResult
  func split(_ peer: WorkspaceStore, tab: WorkspaceTabID = "tab-a") throws -> PaneContentID {
    try StreamFixtures.split(peer, tab: tab)
  }

  /// The rows that differ between two snapshots, as one server batch.
  func batch(
    _ sequence: UInt64, _ revision: String, from old: SessionRowSnapshot, to new: SessionRowSnapshot,
    reveal: ServerSessionEvent.Reveal? = nil
  ) -> ServerSessionEvent.Batch {
    StreamFixtures.batch(sequence, revision, from: old, to: new, reveal: reveal)
  }

  /// One local edit saved through `replace`, answered with `revision`.
  func ownWrite(_ name: String, revision: String) async throws {
    await transport.enqueueReply(.mutation(revision))
    _ = store.renameWorkspace("feature", name: name)
    let saved = await coordinator.writeNowAndWait(reason: "test_\(revision)")
    XCTAssertTrue(saved)
  }

  func tab(_ id: WorkspaceTabID) -> WorkspaceTabRecord? {
    store.workspaces.flatMap(\.tabStore.tabs).first { $0.id == id }
  }

  func replaces() async -> [SessionPersistenceTransport.Submission] {
    await transport.submissions.filter { $0.method == "replace" }
  }

  func stop() async throws {
    writer.stopObservingLayout()
    try await writer.finishSaving()
    try? FileManager.default.removeItem(at: root)
  }
}

@MainActor
final class SessionStreamObserverTests: XCTestCase {
  func testFirstSnapshotWithTheHeldRevisionOnlySeeds() async throws {
    let harness = try await StreamHarness()
    let tabs = harness.store.selectedTabStore.tabs
    let prepared = harness.adapter.prepareRequests.count
    try await harness.start()

    XCTAssertEqual(harness.writer.layoutInstallCount, 0)
    XCTAssertEqual(harness.writer.revision, "initial")
    XCTAssertEqual(harness.store.selectedTabStore.tabs, tabs)
    XCTAssertEqual(harness.adapter.prepareRequests.count, prepared)
    try await harness.stop()
  }

  func testBehindSnapshotReinstallsOnceAndTheNextBatchAppliesIncrementally() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let peer = try harness.peerStore()
    _ = peer.renameWorkspace("feature", name: "Peer name")
    let renamed = try harness.rows(of: peer)

    harness.send(snapshot: renamed, sequence: 5, revision: "newer", cause: "behind")
    try await harness.waitForSequence(5)
    XCTAssertEqual(harness.writer.layoutInstallCount, 1)
    XCTAssertEqual(harness.writer.revision, "newer")
    XCTAssertEqual(harness.store.workspaces.last?.name, "Peer name")

    let prepared = harness.adapter.prepareRequests.count
    let pane = try harness.split(peer)
    harness.send(harness.batch(6, "newest", from: renamed, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(6)
    XCTAssertEqual(harness.writer.layoutInstallCount, 1)
    XCTAssertEqual(harness.writer.revision, "newest")
    XCTAssertEqual(harness.adapter.prepareRequests.count, prepared + 1)
    XCTAssertEqual(harness.tab("tab-a")?.paneContents.map(\.id).contains(pane), true)
    try await harness.stop()
  }

  func testSnapshotTakenBeforeAnOwnWriteOnlySeedsAndItsBatchIsAnEcho() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let prepared = harness.adapter.prepareRequests.count

    try await harness.ownWrite("Mine", revision: "saved")
    let tabs = harness.store.selectedTabStore.tabs
    // A new subscription whose snapshot the server took before the write landed.
    harness.send(snapshot: harness.rows, sequence: 7, revision: "initial")
    try await harness.waitForSequence(7)
    XCTAssertEqual(harness.writer.layoutInstallCount, 0)
    XCTAssertEqual(harness.writer.revision, "saved")
    XCTAssertEqual(harness.store.workspaces.last?.name, "Mine")

    _ = peer.renameWorkspace("feature", name: "Mine")
    try harness.split(peer)
    harness.send(harness.batch(8, "saved", from: base, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(8)
    XCTAssertEqual(harness.store.selectedTabStore.tabs, tabs)
    XCTAssertEqual(harness.adapter.prepareRequests.count, prepared)
    XCTAssertEqual(harness.writer.layoutInstallCount, 0)
    try await harness.stop()
  }

  func testSnapshotFromBeforeAConflictRecoveryInstallsInsteadOfSeeding() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    try await harness.ownWrite("Mine", revision: "saved")
    let recovered = try renamedLayout(harness.rows, "Peer name")
    await harness.transport.enqueueReply(.conflict)
    await harness.transport.enqueueReply(.layout("peer", recovered, resetCounter: 0))
    _ = harness.store.renameWorkspace("feature", name: "Local name")
    _ = await harness.coordinator.writeNowAndWait(reason: "test_conflict")
    XCTAssertEqual(harness.writer.revision, "peer")
    XCTAssertEqual(harness.writer.layoutInstallCount, 1)

    // The store holds rows from a read now, not this app's own writes on top of "initial".
    harness.send(snapshot: harness.rows, sequence: 7, revision: "initial")
    try await harness.waitForSequence(7)
    XCTAssertEqual(harness.writer.layoutInstallCount, 2)
    XCTAssertEqual(harness.writer.revision, "initial")

    // The batches that follow bring the store forward again, row by row.
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    _ = peer.renameWorkspace("feature", name: "Mine")
    let saved = try harness.rows(of: peer)
    harness.send(harness.batch(8, "saved", from: base, to: saved))
    _ = peer.renameWorkspace("feature", name: "Peer name")
    harness.send(harness.batch(9, "peer", from: saved, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(9)
    XCTAssertEqual(harness.writer.layoutInstallCount, 2)
    XCTAssertEqual(harness.writer.revision, "peer")
    XCTAssertEqual(harness.store.workspaces.last?.name, "Peer name")
    try await harness.stop()
  }

  func testOwnWriteEchoIsAbsorbedWithoutTouchingTheStore() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let tabs = harness.store.selectedTabStore.tabs
    let prepared = harness.adapter.prepareRequests.count
    let destroyed = harness.adapter.destroyedPaneContentIDs.count

    try await harness.ownWrite("Mine", revision: "saved")
    // The pane is content the app did not write, so only the echo rule keeps it out of the store.
    _ = peer.renameWorkspace("feature", name: "Mine")
    try harness.split(peer)
    harness.send(harness.batch(2, "saved", from: base, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(2)

    XCTAssertEqual(harness.store.selectedTabStore.tabs, tabs)
    XCTAssertEqual(harness.adapter.prepareRequests.count, prepared)
    XCTAssertEqual(harness.adapter.destroyedPaneContentIDs.count, destroyed)
    XCTAssertEqual(harness.writer.revision, "saved")
    XCTAssertEqual(harness.writer.layoutInstallCount, 0)
    let replaces = await harness.replaces()
    XCTAssertEqual(replaces.count, 1)
    try await harness.stop()
  }

  func testEchoesStayEchoesWhenTwoWritesCompleteBeforeTheFirstBatchArrives() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let tabs = harness.store.selectedTabStore.tabs
    let prepared = harness.adapter.prepareRequests.count

    try await harness.ownWrite("One", revision: "w1")
    try await harness.ownWrite("Two", revision: "w2")
    _ = peer.renameWorkspace("feature", name: "One")
    try harness.split(peer)
    let first = try harness.rows(of: peer)
    _ = peer.renameWorkspace("feature", name: "Two")
    try harness.split(peer, tab: "tab-b")
    harness.send(harness.batch(2, "w1", from: base, to: first))
    harness.send(harness.batch(3, "w2", from: first, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(3)

    XCTAssertEqual(harness.store.selectedTabStore.tabs, tabs)
    XCTAssertEqual(harness.adapter.prepareRequests.count, prepared)
    XCTAssertEqual(harness.writer.revision, "w2")
    try await harness.stop()
  }

  func testBatchArrivingWhileItsReplyIsPausedIsAnEcho() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let tabs = harness.store.selectedTabStore.tabs
    let prepared = harness.adapter.prepareRequests.count

    await harness.transport.pauseNextSubmit(for: "replace")
    await harness.transport.enqueueReply(.mutation("saved"))
    _ = harness.store.renameWorkspace("feature", name: "Mine")
    let write = Task { await harness.coordinator.writeNowAndWait(reason: "test_paused") }
    await harness.transport.waitForFirstSubmit()
    _ = peer.renameWorkspace("feature", name: "Mine")
    try harness.split(peer)
    harness.send(harness.batch(2, "saved", from: base, to: try harness.rows(of: peer)))
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(harness.mirrorSequence, 1, "The batch waits for the write in flight")

    await harness.transport.resumeFirstSubmit()
    let saved = await write.value
    XCTAssertTrue(saved)
    try await harness.waitForSequence(2)

    XCTAssertEqual(harness.store.selectedTabStore.tabs, tabs)
    XCTAssertEqual(harness.adapter.prepareRequests.count, prepared)
    XCTAssertEqual(harness.writer.layoutInstallCount, 0)
    try await harness.stop()
  }

  func testRemoteSplitInstallsOnePaneAndTheNextWriteIsAccepted() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let prepared = harness.adapter.prepareRequests.count
    let otherTab = harness.tab("tab-b")

    let pane = try harness.split(peer)
    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(2)

    XCTAssertEqual(harness.tab("tab-a")?.paneContents.map(\.id).contains(pane), true)
    XCTAssertEqual(harness.tab("tab-b"), otherTab)
    XCTAssertEqual(harness.adapter.prepareRequests.count, prepared + 1)
    XCTAssertEqual(harness.adapter.prepareRequests.last?.paneContentID, pane)
    XCTAssertEqual(harness.writer.revision, "peer1")
    XCTAssertEqual(harness.writer.layoutInstallCount, 0)

    try await harness.ownWrite("Mine", revision: "saved")
    let replaces = await harness.replaces()
    XCTAssertEqual(replaces.map(\.revision), ["peer1"])
    XCTAssertEqual(replaces.first?.removedTerminalIDs, [])
    XCTAssertFalse(harness.writer.failed)
    try await harness.stop()
  }

  func testRemoteCloseDetachesOnceAndTheNextWriteIsAccepted() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let closed: PaneContentID = "pane-b"
    let destroyed = harness.adapter.destroyedPaneContentIDs.filter { $0 == closed }.count

    _ = peer.selectedTabStore.closePaneContent(closed, in: "tab-a")
    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(2)

    XCTAssertEqual(harness.tab("tab-a")?.paneContents.map(\.id), ["pane-a"])
    XCTAssertEqual(
      harness.adapter.destroyedPaneContentIDs.filter { $0 == closed }.count, destroyed + 1)
    XCTAssertEqual(harness.writer.revision, "peer1")

    try await harness.ownWrite("Mine", revision: "saved")
    let replaces = await harness.replaces()
    XCTAssertEqual(replaces.first?.removedTerminalIDs, [])
    XCTAssertFalse(harness.writer.failed)
    try await harness.stop()
  }

  func testClosingTheFocusedPaneMovesFocusAndOtherBatchesDoNot() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    harness.viewer.focusSelectedLocalWorkspacePane()
    XCTAssertEqual(harness.viewer.paneKeyboardOwner(in: "tab-a"), "pane-a")
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)

    try harness.split(peer, tab: "tab-b")
    let split = try harness.rows(of: peer)
    let focusEvents = harness.adapter.focusedPaneContentIDs.count
    harness.send(harness.batch(2, "peer1", from: base, to: split))
    try await harness.waitForSequence(2)
    XCTAssertEqual(harness.viewer.paneKeyboardOwner(in: "tab-a"), "pane-a")
    XCTAssertEqual(harness.adapter.focusedPaneContentIDs.count, focusEvents)

    _ = peer.selectedTabStore.closePaneContent("pane-a", in: "tab-a")
    harness.send(harness.batch(3, "peer2", from: split, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(3)
    XCTAssertEqual(harness.tab("tab-a")?.paneContents.map(\.id), ["pane-b"])
    XCTAssertEqual(harness.viewer.paneKeyboardOwner(in: "tab-a"), "pane-b")
    try await harness.stop()
  }

  func testServerReplacementOfTheFocusedExitedPanePreparesOnceAndTakesFocus() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    harness.viewer.focusSelectedLocalWorkspacePane()
    XCTAssertEqual(harness.viewer.paneKeyboardOwner(in: "tab-a"), "pane-a")
    let peer = try harness.peerStore()
    // The server replaces a pane only when it is its tab's last one.
    let twoPanes = try SessionViewStateRows.stripped(try harness.rows(of: peer))
    _ = peer.selectedTabStore.closePaneContent("pane-b", in: "tab-a")
    // The server's rows carry no per-Mac selection.
    let base = try SessionViewStateRows.stripped(try harness.rows(of: peer))
    harness.send(harness.batch(2, "peer1", from: twoPanes, to: base))
    try await harness.waitForSequence(2)
    XCTAssertEqual(harness.viewer.paneKeyboardOwner(in: "tab-a"), "pane-a")
    let prepared = harness.adapter.prepareRequests.count

    let replacement: PaneContentID = "pane-fresh"
    let old = try XCTUnwrap(peer.selectedTabStore.selectedTab?.paneContents.first { $0.id == "pane-a" })
    let fresh = PaneContentRecord(
      id: replacement, displayIndex: old.displayIndex, kind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: "/repo"), fallbackTitle: old.fallbackTitle)
    guard case .replaced = peer.selectedTabStore.replacePaneContent("pane-a", with: fresh, in: "tab-a")
    else { return XCTFail("The peer could not replace the pane") }
    let replaced = try SessionViewStateRows.stripped(try harness.rows(of: peer))
    harness.send(harness.batch(3, "peer2", from: base, to: replaced))
    try await harness.waitForSequence(3)

    let tab = try XCTUnwrap(harness.tab("tab-a"))
    XCTAssertEqual(tab.paneContents.map(\.id), [replacement])
    XCTAssertEqual(
      harness.adapter.prepareRequests.dropFirst(prepared).map(\.paneContentID), [replacement])
    XCTAssertEqual(tab.focusState.selectedPaneContentID, replacement)
    XCTAssertEqual(harness.viewer.paneKeyboardOwner(in: "tab-a"), replacement)

    try await harness.ownWrite("Mine", revision: "saved")
    let replaces = await harness.replaces()
    XCTAssertEqual(replaces.first?.removedTerminalIDs, [])
    XCTAssertFalse(harness.writer.failed)
    try await harness.stop()
  }

  func testLinkFocusGuardSurvivesAnArrivingPaneAndFailsOnceTheKeyboardMoved() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    harness.viewer.focusSelectedLocalWorkspacePane()
    XCTAssertEqual(harness.viewer.paneKeyboardOwner(in: "tab-a"), "pane-a")
    let mayFocus = harness.viewer.terminalLinkFocusGuard(in: "tab-a")

    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    try harness.split(peer)
    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(2)
    XCTAssertTrue(mayFocus())

    let context = try XCTUnwrap(harness.viewer.actionContext(tabID: "tab-a"))
    _ = harness.viewer.focusPaneKeyboardOwner(
      "pane-b", tabID: "tab-a", context: context, reason: .paneFocusAction,
      scheduleFileWatchReconcile: false)
    XCTAssertEqual(harness.viewer.paneKeyboardOwner(in: "tab-a"), "pane-b")
    XCTAssertFalse(mayFocus())
    try await harness.stop()
  }

  func testProcessExitReportMarksTheProcessAndChangesNothingInTheStore() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let tabs = harness.store.selectedTabStore.tabs
    let prepared = harness.adapter.prepareRequests.count
    let destroyed = harness.adapter.destroyedPaneContentIDs.count

    harness.adapter.emitProcessExit("pane-a", status: .exited(code: 3))
    let saved = await harness.coordinator.writeNowAndWait(reason: "after_exit")

    XCTAssertEqual(
      harness.viewer.terminalRuntimeRegistry.debugSnapshot(for: "pane-a")?.lastProcessExitStatus,
      .exited(code: 3))
    XCTAssertEqual(harness.store.selectedTabStore.tabs, tabs)
    XCTAssertEqual(harness.adapter.prepareRequests.count, prepared)
    XCTAssertEqual(harness.adapter.destroyedPaneContentIDs.count, destroyed)
    XCTAssertTrue(saved)
    let replaces = await harness.replaces()
    XCTAssertTrue(replaces.isEmpty, "The exit wrote no layout: \(replaces.count) replace(s)")
    try await harness.stop()
  }

  func testBatchWithTheSharedContentAlreadyObservedInstallsNothing() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let tabs = harness.store.selectedTabStore.tabs
    let prepared = harness.adapter.prepareRequests.count
    // Only the window row differs, which is view state and not shared layout.
    let original = try XCTUnwrap(harness.rows.windows.first)
    var payload = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(original.payload.utf8)) as? [String: Any])
    payload["isMiniaturized"] = true
    let window = SessionWindowRow(
      id: original.id, selectedWorkspaceID: original.selectedWorkspaceID,
      payload: String(
        decoding: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
        as: UTF8.self),
      updatedAt: original.updatedAt)
    XCTAssertNotEqual(window.payload, original.payload)
    let upserts = ServerSessionSnapshot(
      rows: SessionRowSnapshot(
        windows: [window], workspaceTabs: [], paneTabs: [], layoutSnapshots: [],
        updatedAt: harness.rows.updatedAt))

    harness.send(
      ServerSessionEvent.Batch(
        sequence: 2, sessionRevision: "view-only", upserts: upserts, deletes: []))
    try await harness.waitForSequence(2)

    XCTAssertEqual(harness.writer.revision, "view-only")
    XCTAssertEqual(harness.writer.layoutInstallCount, 0)
    XCTAssertEqual(harness.store.selectedTabStore.tabs, tabs)
    XCTAssertEqual(harness.adapter.prepareRequests.count, prepared)
    try await harness.stop()
  }

  func testMetadataSentBeforeTheRowsReachesTheNewPane() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let pane = try harness.split(peer)

    harness.send(.metadata([pane.rawValue: .init(cwd: "/elsewhere", title: nil)]))
    try await eventually { harness.writer.terminalMetadata[pane.rawValue] != nil }
    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(2)

    let location = harness.store.selectedTabStore.terminalPaneLocation(for: pane)
    XCTAssertEqual(location?.reportedCWD, "/elsewhere")
    try await harness.stop()
  }

  func testSnapshotRequiredRestartsTheStreamAndLeavesTheStoreAlone() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let tabs = harness.store.selectedTabStore.tabs

    try harness.split(peer)
    // Sequence 2 never arrived.
    harness.send(harness.batch(3, "peer2", from: base, to: try harness.rows(of: peer)))
    try await eventually { harness.sources.count == 2 }

    XCTAssertEqual(harness.sources.stops, 1)
    XCTAssertEqual(harness.mirrorSequence, 1)
    XCTAssertEqual(harness.store.selectedTabStore.tabs, tabs)

    harness.send(
      snapshot: try harness.rows(of: peer), sequence: 3, revision: "peer2", cause: "subscribe",
      source: 1)
    try await harness.waitForSequence(3)
    XCTAssertEqual(harness.writer.layoutInstallCount, 1)
    XCTAssertEqual(harness.writer.revision, "peer2")
    XCTAssertEqual(harness.tab("tab-a")?.paneContents.count, 3)
    try await harness.stop()
  }

  func testConflictRecoveryRestartsTheStreamAndDropsTheHeldBatch() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let recovered = try renamedLayout(harness.rows, "Peer name")
    await harness.transport.enqueueReply(.conflict)
    await harness.transport.enqueueReply(.layout("peer", recovered, resetCounter: 0))
    _ = harness.store.renameWorkspace("feature", name: "Local name")
    _ = await harness.coordinator.writeNowAndWait(reason: "test_conflict")
    XCTAssertEqual(harness.writer.revision, "peer")
    XCTAssertEqual(harness.store.workspaces.last?.name, "Peer name")
    XCTAssertEqual(harness.writer.layoutInstallCount, 1)

    // A batch the server sent before the conflict was resolved is older than the store.
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let tabs = harness.store.selectedTabStore.tabs
    try harness.split(peer)
    harness.send(harness.batch(2, "held", from: base, to: try harness.rows(of: peer)))
    try await eventually { harness.sources.count == 2 }
    XCTAssertEqual(harness.store.selectedTabStore.tabs, tabs)
    XCTAssertEqual(harness.writer.revision, "peer")

    // The new stream starts at the revision the recovery installed, so it only seeds.
    harness.send(snapshot: recovered.storageRows, sequence: 7, revision: "peer", source: 1)
    try await harness.waitForSequence(7)
    XCTAssertEqual(harness.writer.layoutInstallCount, 1)
    let nextPeer = try harness.peerStore()
    _ = nextPeer.renameWorkspace("feature", name: "Peer name")
    let nextBase = try harness.rows(of: nextPeer)
    let pane = try harness.split(nextPeer)
    harness.send(harness.batch(8, "peer3", from: nextBase, to: try harness.rows(of: nextPeer)))
    try await harness.waitForSequence(8)
    XCTAssertEqual(harness.writer.layoutInstallCount, 1)
    XCTAssertEqual(harness.tab("tab-a")?.paneContents.map(\.id).contains(pane), true)
    try await harness.stop()
  }

  func testQueuedWriteTakesTheFullInstallPathOverAPeerBatch() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)

    await harness.transport.pauseNextSubmit(for: "replace")
    await harness.transport.enqueueReply(.mutation("first"))
    _ = harness.store.renameWorkspace("feature", name: "One")
    let first = Task { await harness.coordinator.writeNowAndWait(reason: "test_first") }
    await harness.transport.waitForFirstSubmit()
    _ = harness.store.renameWorkspace("feature", name: "Two")
    XCTAssertTrue(harness.coordinator.writeNow(reason: "test_queued"))
    let pane = try harness.split(peer)
    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    try await Task.sleep(for: .milliseconds(100))
    await harness.transport.resumeFirstSubmit()
    _ = await first.value
    try await harness.waitForSequence(2)

    XCTAssertEqual(harness.writer.layoutInstallCount, 1)
    XCTAssertEqual(harness.writer.revision, "peer1")
    XCTAssertEqual(harness.tab("tab-a")?.paneContents.map(\.id).contains(pane), true)
    try await harness.stop()
  }

  func testDebouncedWriteTakesTheFullInstallPathOverAPeerBatch() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    _ = harness.store.renameWorkspace("feature", name: "Pending edit")
    harness.coordinator.scheduleDebouncedWrite(reason: "pending_edit", delay: 60)
    XCTAssertTrue(harness.coordinator.hasPendingDebouncedWrite)

    let pane = try harness.split(peer)
    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(2)

    XCTAssertEqual(harness.writer.layoutInstallCount, 1)
    XCTAssertFalse(harness.coordinator.hasPendingDebouncedWrite)
    XCTAssertEqual(harness.tab("tab-a")?.paneContents.map(\.id).contains(pane), true)
    try await harness.stop()
  }

  func testLineageChangeReloadsTheViewerAndFailsTheOwner() async throws {
    let reset = ServerSessionService.Lineage(databaseGeneration: "fixture-db", resetCounter: 1)

    let viewer = try await StreamHarness(mode: .viewer)
    try await viewer.start()
    viewer.send(snapshot: viewer.rows, sequence: 2, revision: "reset", cause: "reset", lineage: reset)
    try await eventually { viewer.reloads.count == 1 }
    XCTAssertFalse(viewer.writer.failed)
    try await viewer.stop()

    let owner = try await StreamHarness()
    try await owner.start()
    owner.send(snapshot: owner.rows, sequence: 2, revision: "reset", cause: "reset", lineage: reset)
    try await eventually { owner.writer.failed }
    try await owner.stop()
  }

  func testViewerReloadsWhenTheOwnerHasAResetPending() async throws {
    let harness = try await StreamHarness(mode: .viewer)
    try await harness.start()
    harness.send(
      snapshot: harness.rows, sequence: 2, revision: "initial", cause: "behind",
      resetTerminals: ["pane-a"])

    try await eventually { harness.reloads.count == 1 }
    XCTAssertEqual(harness.mirrorSequence, 1)
    try await harness.stop()
  }

  func testStreamErrorsFallBackToPollingExceptAStaleIdentity() async throws {
    let refused = try await StreamHarness(mode: .viewer)
    try await refused.start()
    refused.sources.continuations[0].finish(
      throwing: ServerServiceError.remote(code: "snapshot_too_large", message: "too large"))
    try await eventually { await !refused.transport.waits.isEmpty }
    XCTAssertTrue(refused.reloads.isEmpty)
    XCTAssertFalse(refused.writer.failed)
    try await refused.stop()

    let stale = try await StreamHarness(mode: .viewer)
    try await stale.start()
    stale.sources.continuations[0].finish(throwing: ServerServiceError.staleIdentity)
    try await eventually { stale.reloads.count == 1 }
    let waits = await stale.transport.waits
    XCTAssertTrue(waits.isEmpty)
    try await stale.stop()
  }

  func testServerWithoutTheStreamKeepsPolling() async throws {
    let harness = try await StreamHarness(advertisesStream: false)
    try await eventually { await harness.transport.waits == [1] }
    XCTAssertEqual(harness.sources.count, 0)
    try await harness.stop()
  }

  func testStoppingObservationStopsTheSource() async throws {
    let harness = try await StreamHarness()
    try await harness.start()

    harness.writer.stopObservingLayout()

    try await eventually { harness.sources.stops == 1 }
    try await harness.stop()
  }

  func testObserverPublishesTheCommandsOfItsStreamAndClearsThemWhenItEnds() async throws {
    let restarted = try await StreamHarness()
    try await restarted.start()
    XCTAssertTrue(restarted.writer.sessionCommands === restarted.sources.commands[0])
    // A batch that skips a sequence restarts the stream: the new one's commands replace the old.
    let peer = try restarted.peerStore()
    let base = try restarted.rows(of: peer)
    try restarted.split(peer)
    restarted.send(restarted.batch(3, "peer2", from: base, to: try restarted.rows(of: peer)))
    try await eventually { restarted.sources.count == 2 }
    XCTAssertTrue(restarted.writer.sessionCommands === restarted.sources.commands[1])
    restarted.writer.stopObservingLayout()
    try await eventually { restarted.writer.sessionCommands == nil }
    try await restarted.stop()

    let fallenBack = try await StreamHarness(mode: .viewer)
    try await fallenBack.start()
    XCTAssertTrue(fallenBack.writer.sessionCommands === fallenBack.sources.commands[0])
    fallenBack.sources.continuations[0].finish(
      throwing: ServerServiceError.remote(code: "snapshot_too_large", message: "too large"))
    try await eventually { await !fallenBack.transport.waits.isEmpty }
    XCTAssertNil(fallenBack.writer.sessionCommands)
    try await fallenBack.stop()
  }

  func testRefreshAfterALayoutInstallLeavesTabsOutsideTheSetAlone() throws {
    let rows = try liveLayoutRows()
    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo")
      .plan(from: rows, restoreOnStartup: .lastSession)
    let store = WorkspaceStore(
      restoredWorkspaces: try XCTUnwrap(AppShellRestorer.restoredWorkspaceRecords(from: plan)),
      selectedWorkspaceID: "base")
    let registry = BonsplitWorkspaceTabSurfaceRegistry()
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: store.selectedTabStore, bonsplitSurfaceRegistry: registry)
    let surfaceA = try XCTUnwrap(projection.bonsplitSurface(for: "tab-a"))
    let surfaceB = try XCTUnwrap(projection.bonsplitSurface(for: "tab-b"))
    func panes(_ surface: BonsplitWorkspaceTabSurface) -> [PaneContentID] {
      surface.currentLayoutSnapshot().slotRecords.flatMap(\.contentIDs)
    }
    let tabStores = Dictionary(
      uniqueKeysWithValues: store.workspaces.flatMap { workspace in
        workspace.tabStore.tabs.map { ($0.id, workspace.tabStore) }
      })
    guard case .created(let paneA) = store.selectedTabStore.createLocalTerminalPane(in: "tab-a"),
      case .created(let paneB) = store.selectedTabStore.createLocalTerminalPane(in: "tab-b")
    else { return XCTFail("Could not add panes") }

    projection.refreshAfterLayoutInstall(
      in: store, previousTabStores: tabStores, isGraphActive: true, only: ["tab-a"])
    XCTAssertTrue(panes(surfaceA).contains(paneA))
    XCTAssertFalse(panes(surfaceB).contains(paneB))

    projection.refreshAfterLayoutInstall(
      in: store, previousTabStores: tabStores, isGraphActive: true)
    XCTAssertTrue(panes(surfaceB).contains(paneB))
  }
}
