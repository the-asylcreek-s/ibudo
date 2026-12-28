import Foundation
import IbudoBrowserRuntime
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
  /// The `(identity, after)` of every source made to resume from a read's sequence.
  private(set) var resumed: [(identity: ServerIdentity, after: UInt64)] = []
  private let stopCount = OSAllocatedUnfairLock(initialState: 0)
  var count: Int { continuations.count }
  var stops: Int { stopCount.withLock { $0 } }

  func makeResumed(_ identity: ServerIdentity, _ after: UInt64) -> SessionEventSource {
    resumed.append((identity, after))
    return make()
  }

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
      .plan(from: rows)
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
        resetTerminals: resetTerminals, terminalMetadata: [:], programStatus: [:]))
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
  let root: URL
  private(set) var reloads: [Error] = []
  let lineage = StreamFixtures.lineage

  init(
    mode: Mode = .owner, sshService: ServerSSHService? = nil, pinsOwner: Bool = false,
    resumes: Bool = false, heldRevision: String? = nil,
    browserWebViewFactory: any BrowserWebViewFactory = WKBrowserWebViewFactory(),
    portScanner: (any LocalPortScanning)? = nil,
    configuration: ConfigurationBootstrapResult? = nil
  ) async throws {
    let rows = try liveLayoutRows()
    self.rows = rows
    let transport = SessionPersistenceTransport(
      replies: [.layout("initial", ServerSessionSnapshot(rows: rows), resetCounter: 0)])
    self.transport = transport
    root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    var client = ServerServiceClient(transport: transport)
    if pinsOwner {
      // The app pins the client of its own server, so it follows that server through a restart.
      let methods = ServerSessionService.methods.map { "\"\($0)\"" }.joined(separator: ",")
      let info = try JSONDecoder().decode(ServerInfo.self, from: Data(
        #"{"hostname":"owner","home":"/repo","os":"darwin","directOwnerGUI":true,"serverOwnedStorage":true,"methods":[\#(methods)]}"#.utf8))
      client = try client.pinLocalOwner(
        ServerHandshake(info: info, cursor: .init(identity: transport.identity, revision: 1)))
    }
    let service = ServerSessionService(client: client, identity: transport.identity)
    let viewState = SessionViewStateStore(root: root, serverID: transport.identity.serverID)
    let loaded = try await service.read()
    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
      from: viewState.load(loaded.value.snapshot.storageRows))
    let writer = ServerSessionPersistence(
      service: service, revision: heldRevision ?? loaded.value.sessionRevision,
      owner: .local, viewState: viewState)
    self.writer = writer
    let adapter = self.adapter
    weak var liveProjection: WorkspaceTabActionContextProjection?
    let viewer = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/nonexistent/ibudo-stream.sock"),
      filesServices: .localFixture, configuration: configuration,
      database: try StorageTestFixture.migratedDatabase(), sshService: sshService,
      restorePlan: plan, serverSessionPersistence: writer,
      windowMetadataProvider: {
        SessionPersistenceWindowSnapshotContext(windowID: SessionRestoreFixture.windowID)
      },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceProjectionInvalidationObserver: { liveProjection?.refresh() },
      browserWebViewFactory: browserWebViewFactory, localPortScanner: portScanner)
    self.viewer = viewer
    store = viewer.workspaceStore
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { viewer.workspaceStore.selectedTabStore },
      bonsplitSurfaceRegistry: viewer.bonsplitWorkspaceTabSurfaceRegistry,
      onSessionLayoutChanged: {
        viewer.recordObservedSessionLayoutMutation()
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
      var makeResumed: (@MainActor (ServerIdentity, UInt64) -> SessionEventSource)?
      if resumes { makeResumed = { sources.makeResumed($0, $1) } }
      writer.streamBinding = SessionStreamBinding(
        makeSource: { sources.make() },
        makeResumedSource: makeResumed, applier: applier,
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

  func tab(_ id: WorkspaceTabID) -> WorkspaceTabRecord? {
    store.workspaces.flatMap(\.tabStore.tabs).first { $0.id == id }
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

  func testFirstStreamResumesFromTheReadSequence() async throws {
    let harness = try await StreamHarness(mode: .viewer, resumes: true)
    try await eventually { harness.sources.count == 1 }

    XCTAssertEqual(harness.sources.resumed.count, 1)
    XCTAssertEqual(harness.sources.resumed.first?.identity, harness.transport.identity)
    XCTAssertEqual(harness.sources.resumed.first?.after, 1)
    XCTAssertEqual(harness.mirrorSequence, 1)
    try await harness.stop()
  }

  func testBatchAfterSeededResumeAppliesWithoutASnapshot() async throws {
    let harness = try await StreamHarness(mode: .viewer, resumes: true)
    try await eventually { harness.sources.count == 1 }
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)

    let pane = try harness.split(peer)
    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(2)

    XCTAssertEqual(harness.tab("tab-a")?.paneContents.map(\.id).contains(pane), true)
    XCTAssertEqual(harness.writer.revision, "peer1")
    XCTAssertEqual(harness.writer.layoutInstallCount, 0)
    XCTAssertEqual(harness.sources.count, 1)
    try await harness.stop()
  }

  func testRestartedStreamStartsFromASnapshot() async throws {
    let harness = try await StreamHarness(mode: .viewer, resumes: true)
    try await eventually { harness.sources.count == 1 }
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)

    // A batch past the next sequence cannot apply, so the observer takes a new stream.
    try harness.split(peer)
    harness.send(harness.batch(5, "gap", from: base, to: try harness.rows(of: peer)))
    try await eventually { harness.sources.count == 2 }

    XCTAssertEqual(harness.sources.resumed.count, 1)
    try await harness.stop()
  }

  func testStaleRevisionDoesNotSeed() async throws {
    let harness = try await StreamHarness(mode: .viewer, resumes: true, heldRevision: "older")
    try await eventually { harness.sources.count == 1 }

    XCTAssertTrue(harness.sources.resumed.isEmpty)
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

  func testRemoteSplitInstallsOnePaneAndAdvancesRevision() async throws {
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
    XCTAssertFalse(harness.writer.failed)
    try await harness.stop()
  }

  func testRemoteCloseDetachesOnceAndAdvancesRevision() async throws {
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

    XCTAssertEqual(
      harness.viewer.terminalRuntimeRegistry.debugSnapshot(for: "pane-a")?.lastProcessExitStatus,
      .exited(code: 3))
    XCTAssertEqual(harness.store.selectedTabStore.tabs, tabs)
    XCTAssertEqual(harness.adapter.prepareRequests.count, prepared)
    XCTAssertEqual(harness.adapter.destroyedPaneContentIDs.count, destroyed)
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

    harness.send(.metadata(.init(terminal: [pane.rawValue: .init(cwd: "/elsewhere", title: nil)])))
    try await eventually { harness.writer.terminalMetadata[pane.rawValue] != nil }
    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(2)

    let location = harness.store.selectedTabStore.terminalPaneLocation(for: pane)
    XCTAssertEqual(location?.reportedCWD, "/elsewhere")
    try await harness.stop()
  }

  func testProgramStatusSentBeforeTheRowsReachesTheNewPane() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let pane = try harness.split(peer)
    defer { PaneStatusStore.shared.setRecords([], for: pane) }

    let record = ProgramStatusRecord(state: .done, app: "make", updatedAt: 5)
    harness.send(.metadata(.init(programStatus: [pane.rawValue: [record]])))
    try await eventually { harness.writer.metadata.programStatus[pane.rawValue] != nil }
    XCTAssertTrue(PaneStatusStore.shared.records(for: pane).isEmpty)
    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(2)

    XCTAssertEqual(PaneStatusStore.shared.records(for: pane), [record])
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

  func testSnapshotFromARestartedServerReloadsTheViewer() async throws {
    let viewer = try await StreamHarness(mode: .viewer)
    try await viewer.start()
    let restarted = ServerIdentity(serverID: viewer.transport.identity.serverID, epoch: "restarted")
    viewer.send(
      StreamFixtures.snapshot(
        identity: restarted, rows: viewer.rows, sequence: 2, revision: "restarted",
        cause: "subscribe", lineage: viewer.lineage, resetTerminals: []))
    try await eventually { viewer.reloads.count == 1 }
    XCTAssertEqual(viewer.writer.revision, "initial")
    try await viewer.stop()
  }

  func testOwnerFollowsItsRestartedServerUnlessTheSessionWasReset() async throws {
    let owner = try await StreamHarness(pinsOwner: true)
    try await owner.start()
    let serverID = owner.transport.identity.serverID
    let renamed = try renamedLayout(owner.rows, "After restart").storageRows
    owner.send(
      StreamFixtures.snapshot(
        identity: ServerIdentity(serverID: serverID, epoch: "restarted"), rows: renamed,
        sequence: 1, revision: "restarted", cause: "subscribe", lineage: owner.lineage,
        resetTerminals: []))
    try await eventually { owner.store.workspaces.last?.name == "After restart" }
    XCTAssertEqual(owner.writer.revision, "restarted")
    XCTAssertFalse(owner.writer.failed)

    owner.send(
      StreamFixtures.snapshot(
        identity: ServerIdentity(serverID: serverID, epoch: "restarted-again"), rows: renamed,
        sequence: 1, revision: "reset", cause: "subscribe",
        lineage: .init(databaseGeneration: owner.lineage.databaseGeneration, resetCounter: 1),
        resetTerminals: []))
    try await eventually { owner.writer.failed }
    XCTAssertEqual(owner.writer.revision, "restarted")
    try await owner.stop()
  }

  func testOwnerFollowsTheLayoutAgainWhenAResetFails() async throws {
    let owner = try await StreamHarness()
    try await owner.start()
    let layout = SessionPersistenceTransport.Reply.layout(
      "initial", ServerSessionSnapshot(rows: owner.rows), resetCounter: 0)
    // Each attempt reads, then loses to a writer on another Mac; the last read restarts the stream.
    for reply in [layout, .conflict, layout, .conflict, layout] {
      await owner.transport.enqueueReply(reply)
    }

    do {
      try await owner.writer.reset()
      XCTFail("Expected the reset to fail")
    } catch ServerServiceError.remote("session_conflict", _) {}

    try await eventually { owner.sources.count == 2 }
    XCTAssertFalse(owner.writer.failed)
    owner.send(snapshot: owner.rows, sequence: 5, revision: "initial")
    try await owner.waitForSequence(5)
    XCTAssertNotNil(owner.writer.sessionCommands)
    let renamed = try renamedLayout(owner.rows, "After a failed reset").storageRows
    owner.send(owner.batch(6, "renamed", from: owner.rows, to: renamed))
    try await eventually { owner.store.workspaces.last?.name == "After a failed reset" }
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

  func testStreamErrorsReloadTheViewerAndFailTheOwnerWithoutPolling() async throws {
    for error: Error in [
      ServerServiceError.remote(code: "snapshot_too_large", message: "too large"),
      ServerServiceError.staleIdentity,
    ] {
      let viewer = try await StreamHarness(mode: .viewer)
      try await viewer.start()
      viewer.sources.continuations[0].finish(throwing: error)
      try await eventually { viewer.reloads.count == 1 }
      let viewerWaits = await viewer.transport.waits
      XCTAssertTrue(viewerWaits.isEmpty)
      try await viewer.stop()

      let owner = try await StreamHarness()
      try await owner.start()
      owner.sources.continuations[0].finish(throwing: error)
      try await eventually { owner.writer.failed }
      let ownerWaits = await owner.transport.waits
      XCTAssertTrue(ownerWaits.isEmpty)
      try await owner.stop()
    }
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

    let errored = try await StreamHarness(mode: .viewer)
    try await errored.start()
    XCTAssertTrue(errored.writer.sessionCommands === errored.sources.commands[0])
    errored.sources.continuations[0].finish(
      throwing: ServerServiceError.remote(code: "snapshot_too_large", message: "too large"))
    try await eventually { errored.reloads.count == 1 }
    XCTAssertNil(errored.writer.sessionCommands)
    try await errored.stop()
  }

  func testRefreshAfterALayoutInstallLeavesTabsOutsideTheSetAlone() throws {
    let rows = try liveLayoutRows()
    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo")
      .plan(from: rows)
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

  func testOwnerMixedSessionSendsCommandsWithoutReplace() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    _ = harness.projection.selectedBonsplitSurface()
    let channel = RecordingCommandChannel.attach(to: try XCTUnwrap(harness.writer.sessionCommands))
    let peer = try StreamFixtures.peerStore(from: harness.rows)
    var currentRows = harness.rows
    var seq: UInt64 = 1

    func deliverPeerBatch() async throws {
      seq += 1
      let next = try StreamFixtures.rows(of: peer, now: currentRows.updatedAt)
      harness.send(harness.batch(seq, "r\(seq)", from: currentRows, to: next))
      currentRows = next
      try await harness.waitForSequence(seq)
    }

    // 1. Split
    let splitPane = try StreamFixtures.split(peer, tab: "tab-a")
    channel.createdPaneID = splitPane.rawValue
    let splitReq = ActionRequest(
      id: "pane.split_right",
      payload: ["workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-a")])
    let splitting = Task { @MainActor in
      try await harness.viewer.actionDispatcher.dispatchAsync(
        splitReq, context: harness.viewer.currentActionContext())
    }
    try await eventually { channel.sent.count == 1 }
    try await deliverPeerBatch()
    let splitRes = try await splitting.value
    XCTAssertEqual(
      splitRes,
      .succeeded(ActionDispatchReceipt(actionID: "pane.split_right", details: ["pane_id": .string(splitPane.rawValue)])))
    XCTAssertTrue(harness.tab("tab-a")?.paneContents.contains { $0.id == splitPane } == true)

    // 2. Rename
    let renameReq = ActionRequest(
      id: "pane.rename",
      payload: [
        "workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-a"),
        "title": .string("Renamed"),
      ])
    let renameRes = try await harness.viewer.actionDispatcher.dispatchAsync(
      renameReq, context: harness.viewer.currentActionContext())
    XCTAssertEqual(renameRes, .succeeded(ActionDispatchReceipt(actionID: "pane.rename")))
    var renamed = try XCTUnwrap(
      peer.selectedTabStore.tabs.first { $0.id == "tab-a" }?.paneContents.first { $0.id == "pane-a" })
    renamed.titleOverride = "Renamed"
    _ = peer.selectedTabStore.replacePaneContent("pane-a", with: renamed, in: "tab-a")
    try await deliverPeerBatch()
    XCTAssertEqual(
      harness.tab("tab-a")?.paneContents.first { $0.id == "pane-a" }?.titleOverride, "Renamed")

    // 3. Move
    let targetSlot = try XCTUnwrap(
      harness.tab("tab-a")?.layoutState.slotRecords.first { $0.contentIDs.contains("pane-a") }?.id)
    let moveReq = ActionRequest(
      id: "pane.move_to_slot",
      payload: [
        "workspace_tab_id": .string("tab-a"), "pane_id": .string(splitPane.rawValue),
        "target_slot_id": .string(targetSlot.rawValue),
      ])
    let moveRes = try await harness.viewer.actionDispatcher.dispatchAsync(
      moveReq, context: harness.viewer.currentActionContext())
    XCTAssertEqual(moveRes, .succeeded(ActionDispatchReceipt(actionID: "pane.move_to_slot")))
    _ = peer.selectedTabStore.movePaneContent(splitPane, to: targetSlot, in: "tab-a")
    try await deliverPeerBatch()
    XCTAssertTrue(
      harness.tab("tab-a")?.layoutState.slotRecords.first { $0.id == targetSlot }?.contentIDs
        .contains(splitPane) == true)

    // 4. Close
    let closeReq = ActionRequest(
      id: "pane.close",
      payload: ["workspace_tab_id": .string("tab-a"), "pane_id": .string(splitPane.rawValue)])
    let closing = Task { @MainActor in
      try await harness.viewer.actionDispatcher.dispatchAsync(
        closeReq, context: harness.viewer.currentActionContext())
    }
    try await eventually { channel.sent.count == 4 }
    _ = peer.selectedTabStore.closePaneContent(splitPane, in: "tab-a")
    try await deliverPeerBatch()
    let closeRes = try await closing.value
    XCTAssertEqual(closeRes, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
    XCTAssertFalse(harness.tab("tab-a")?.paneContents.contains { $0.id == splitPane } == true)

    // 5. Focus
    let focusReq = ActionRequest(
      id: "pane.focus",
      payload: ["workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-b")])
    let focusRes = harness.viewer.actionDispatcher.dispatch(
      focusReq, context: harness.viewer.currentActionContext())
    XCTAssertEqual(focusRes, .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    harness.viewer.postDispatchObserver?(focusReq, focusRes)

    // 6. Sidebar
    let sidebarReq = ActionRequest(id: "workspace_tab.toggle_files_sidebar")
    let sidebarRes = harness.viewer.actionDispatcher.dispatch(
      sidebarReq, context: harness.viewer.currentActionContext())
    XCTAssertEqual(
      sidebarRes, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_files_sidebar")))
    harness.viewer.postDispatchObserver?(sidebarReq, sidebarRes)

    // 7. Quit
    await harness.viewer.sessionLifecycleRuntimeCoordinator.applicationWillTerminate().value

    let key = harness.transport.identity.serverID.utf8.map { String(format: "%02x", $0) }.joined()
    let saved = try JSONDecoder().decode(
      SessionViewState.self,
      from: Data(contentsOf: harness.root.appendingPathComponent("session-view-state/\(key).json")))
    XCTAssertEqual(saved.tabs["tab-a"]?.selectedPaneID, "pane-b")
    XCTAssertEqual(saved.tabs["tab-a"]?.sidebar.isVisible, true)
    XCTAssertEqual(saved.tabs["tab-a"]?.sidebar.activeMode, PanelModeID.files.rawValue)

    XCTAssertEqual(
      channel.sent.map(\.operation), ["pane.create", "pane.rename", "pane.move_to_slot", "pane.close"])
    let allowed: Set<String> = ["read", "subscribe", "command", "reset"]
    let methods = await harness.transport.submissions.map(\.method)
    XCTAssertTrue(methods.allSatisfy(allowed.contains), "Unexpected transport methods: \(methods)")
  }
}
