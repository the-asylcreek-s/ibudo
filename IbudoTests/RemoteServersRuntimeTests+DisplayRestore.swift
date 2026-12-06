import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import XCTest

extension RemoteServersRuntimeTests {
  func testViewerWaitsOutAnOwnerResetWithoutARetry() async throws {
    let owner = ServerIdentity(serverID: "mini-installation", epoch: "mini-1")
    let rows = ServerSessionSnapshot(rows: try SessionRestoreFixture.validTwoTabRows())
    let remote = SessionPersistenceTransport(
      replies: [.layout("reset-pending", rows, resetTerminals: ["pane-a"]), .layout("ready", rows)],
      identity: owner)
    let viewer = SessionPersistenceTransport(replies: [])
    let runtime = RemoteServersRuntime(client: .init(transport: viewer)) { _, epoch in
      try await Self.load(remote, epoch: epoch)
    }
    configure(runtime) { _ in RecordingClosePolicyTerminalRuntimeAdapter() }
    runtime.apply(
      try listing(UUID(), owner: owner),
      identity: ServerIdentity(serverID: "local", epoch: "local-process"))
    // The first read finds the owner still resetting; the viewer reads again by itself.
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    let reads = await remote.submissions.map(\.method)
    XCTAssertEqual(reads, ["read", "read"])
    runtime.graph(for: owner.serverID)?.retire()
  }

  func testRestoresDisplayedServerFromDiskAndClearsOnLocalSelection() async throws {
    let root = try makeDisplayRestoreRoot()
    let first = try makeDisplayRestoreRuntime(root: root)
    try await connectDisplayRestoreServer(first)
    let selection = ServerResourceReference(
      serverID: displayRestoreOwner.serverID, resourceID: "project")
    guard case .succeeded = first.dispatchSwitcherAction(.select(selection), confirmation: .none)
    else { return XCTFail("Remote workspace selection failed") }
    XCTAssertEqual(try savedDisplayServerID(root), displayRestoreOwner.serverID)

    let relaunched = try makeDisplayRestoreRuntime(root: root)
    XCTAssertTrue(relaunched.workspaceServices.isLocal)
    try await connectDisplayRestoreServer(relaunched)
    XCTAssertEqual(relaunched.activeServerID, displayRestoreOwner.serverID)
    XCTAssertEqual(relaunched.activeGraph?.isDisplayed, true)
    XCTAssertEqual(relaunched.activeGraph?.workspaceStore.selectedWorkspaceID, "project")
    XCTAssertEqual(relaunched.activeGraph?.tabStripModel.selectedTabID, "tab-b")

    relaunched.activateLocal()
    XCTAssertFalse(FileManager.default.fileExists(atPath: displayRestoreFile(root).path))
    await first.finishWorkspaceSaving()
    await relaunched.finishWorkspaceSaving()
  }

  func testLocalUserActivityCancelsDisplayRestoreWhileServerIsConnecting() async throws {
    let root = try makeDisplayRestoreRoot()
    try seedDisplayedServer(root)
    let monitor = DisplayRestoreActivityMonitor()
    let runtime = try makeDisplayRestoreRuntime(root: root, monitor: monitor)
    let id = UUID()
    let connecting = try JSONDecoder().decode(
      RemoteServersSnapshot.self,
      from: Data(
        """
        {
          "local": {"hostname": "viewer", "protocolVersion": 3},
          "servers": [{
            "id": "\(id.uuidString)", "profileID": "\(UUID().uuidString)", "displayName": "Book",
            "installationID": "\(displayRestoreOwner.serverID)", "status": "connecting"
          }]
        }
        """.utf8))
    runtime.apply(connecting, identity: displayRestoreViewer)
    XCTAssertEqual(runtime.workspaceSections.first?.status, .connecting)

    XCTAssertNotNil(monitor.onActivity)
    runtime.noteLocalUserActivity()
    XCTAssertNil(monitor.onActivity)
    XCTAssertNil(try savedDisplayServerID(root))

    try await connectDisplayRestoreServer(runtime, id: id)
    XCTAssertNil(runtime.activeServerID)
    XCTAssertNil(try savedDisplayServerID(root))
    await runtime.finishWorkspaceSaving()
  }

  func testIdleLaunchRestoresTheRemoteAndRemovesTheActivityMonitor() async throws {
    let root = try makeDisplayRestoreRoot()
    try seedDisplayedServer(root)
    let monitor = DisplayRestoreActivityMonitor()
    let runtime = try makeDisplayRestoreRuntime(root: root, monitor: monitor)
    XCTAssertNotNil(monitor.onActivity)

    try await connectDisplayRestoreServer(runtime)

    XCTAssertEqual(runtime.activeServerID, displayRestoreOwner.serverID)
    XCTAssertNil(monitor.onActivity)
    XCTAssertEqual(try savedDisplayServerID(root), displayRestoreOwner.serverID)
    await runtime.finishWorkspaceSaving()
  }

  func testLocalUserActivityLeavesTheDisplayedRemoteSelected() async throws {
    let root = try makeDisplayRestoreRoot()
    try seedDisplayedServer(root)
    let monitor = DisplayRestoreActivityMonitor()
    let runtime = try makeDisplayRestoreRuntime(root: root, monitor: monitor)
    let onActivity = monitor.onActivity
    XCTAssertNotNil(onActivity)
    try await connectDisplayRestoreServer(runtime)
    let selectionRevision = runtime.workspaceSelectionRevision

    onActivity?()

    XCTAssertEqual(runtime.activeServerID, displayRestoreOwner.serverID)
    XCTAssertEqual(runtime.workspaceSelectionRevision, selectionRevision)
    XCTAssertEqual(try savedDisplayServerID(root), displayRestoreOwner.serverID)
    await runtime.finishWorkspaceSaving()
  }

  func testQuittingRemovesTheActivityMonitorAndKeepsTheSavedRemote() async throws {
    let root = try makeDisplayRestoreRoot()
    try seedDisplayedServer(root)
    let monitor = DisplayRestoreActivityMonitor()
    let runtime = try makeDisplayRestoreRuntime(root: root, monitor: monitor)
    XCTAssertNotNil(monitor.onActivity)

    await runtime.finishWorkspaceSaving()

    XCTAssertNil(monitor.onActivity)
    XCTAssertEqual(try savedDisplayServerID(root), displayRestoreOwner.serverID)
  }

  func testSelectingThisMacCancelsDisplayRestoreDuringConnection() async throws {
    let root = try makeDisplayRestoreRoot()
    try seedDisplayedServer(root)
    let runtime = try makeDisplayRestoreRuntime(root: root)
    runtime.apply(try listing(UUID(), owner: displayRestoreOwner), identity: displayRestoreViewer)
    XCTAssertEqual(runtime.workspaceSections.first?.status, .loading)

    runtime.activateLocal()
    try await assertStaysLocalAfterConnection(runtime, root: root)
  }

  func testMissingServerCancelsDisplayRestoreEvenIfItIsAddedAgain() async throws {
    let root = try makeDisplayRestoreRoot()
    try seedDisplayedServer(root)
    let runtime = try makeDisplayRestoreRuntime(root: root)
    runtime.apply(try listing(nil, owner: displayRestoreOwner), identity: displayRestoreViewer)

    try await connectDisplayRestoreServer(runtime)
    try await assertStaysLocalAfterConnection(runtime, root: root)
  }

  func testOfflineServerCancelsDisplayRestoreEvenIfItReconnects() async throws {
    let root = try makeDisplayRestoreRoot()
    try seedDisplayedServer(root)
    let runtime = try makeDisplayRestoreRuntime(root: root)
    let id = UUID()
    runtime.apply(
      try listing(id, owner: displayRestoreOwner, connected: false), identity: displayRestoreViewer)
    XCTAssertEqual(runtime.workspaceSections.first?.status, .offline)

    try await connectDisplayRestoreServer(runtime, id: id)
    try await assertStaysLocalAfterConnection(runtime, root: root)
  }

  func testFailedGraphLoadCancelsDisplayRestoreEvenIfRetryConnects() async throws {
    let root = try makeDisplayRestoreRoot()
    try seedDisplayedServer(root)
    var firstAttempt = true
    let runtime = try makeDisplayRestoreRuntime(root: root) {
      if firstAttempt { throw ServerServiceError.disconnected }
    }
    runtime.apply(try listing(UUID(), owner: displayRestoreOwner), identity: displayRestoreViewer)
    try await waitUntil {
      if case .unavailable = runtime.workspaceSections.first?.status { return true }
      return false
    }

    firstAttempt = false
    try await runtime.retry(serverID: displayRestoreOwner.serverID)
    try await assertStaysLocalAfterConnection(runtime, root: root)
  }

  private var displayRestoreOwner: ServerIdentity {
    ServerIdentity(serverID: "book-installation", epoch: "book-process")
  }

  private var displayRestoreViewer: ServerIdentity {
    ServerIdentity(serverID: "local", epoch: "local-process")
  }

  private func makeDisplayRestoreRoot() throws -> URL {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    addTeardownBlock { try FileManager.default.removeItem(at: root) }
    return root
  }

  private func displayRestoreFile(_ root: URL) -> URL {
    root.appendingPathComponent("displayed-server.json")
  }

  private func seedDisplayedServer(_ root: URL) throws {
    try JSONEncoder().encode(displayRestoreOwner.serverID).write(to: displayRestoreFile(root))
  }

  private func savedDisplayServerID(_ root: URL) throws -> String? {
    let file = displayRestoreFile(root)
    guard FileManager.default.fileExists(atPath: file.path) else { return nil }
    return try JSONDecoder().decode(String.self, from: Data(contentsOf: file))
  }

  private func makeDisplayRestoreRuntime(
    root: URL, monitor: DisplayRestoreActivityMonitor? = nil,
    beforeLoad: @escaping @MainActor () throws -> Void = {}
  ) throws -> RemoteServersRuntime {
    let rows = try twoWorkspaceRows()
    let transport = SessionPersistenceTransport(
      replies: [.layout("book", ServerSessionSnapshot(rows: rows))], identity: displayRestoreOwner)
    let runtime = RemoteServersRuntime(client: .init(transport: LocalRequestSpy())) { _, epoch in
      try beforeLoad()
      return try await Self.load(transport, epoch: epoch)
    }
    let installMonitor: RemoteServersRuntime.LocalActivityMonitorInstaller = { onActivity in
      guard let monitor else { return {} }
      return monitor.install(onActivity)
    }
    runtime.configureWorkspaceLoading(
      viewStateRoot: root, configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      installLocalActivityMonitor: installMonitor,
      adapter: { _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    return runtime
  }

  private func connectDisplayRestoreServer(_ runtime: RemoteServersRuntime, id: UUID = UUID())
    async throws
  {
    runtime.apply(try listing(id, owner: displayRestoreOwner), identity: displayRestoreViewer)
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
  }

  private func assertStaysLocalAfterConnection(_ runtime: RemoteServersRuntime, root: URL) async throws {
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    XCTAssertTrue(runtime.workspaceServices.isLocal)
    XCTAssertNil(try savedDisplayServerID(root))
    await runtime.finishWorkspaceSaving()
  }
}

@MainActor
private final class DisplayRestoreActivityMonitor {
  private(set) var onActivity: (@MainActor () -> Void)?

  func install(_ onActivity: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
    self.onActivity = onActivity
    return { self.onActivity = nil }
  }
}
