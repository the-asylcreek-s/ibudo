import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
class ForwardedGitWorkspaceTestCase: XCTestCase {
  @MainActor
  struct LocalGitFixture {
    let runtime: IbudoRuntime
    let local: GitOwnerFixture
    let remote: GitOwnerFixture
    let owner: ServerIdentity
    let viewer: ServerIdentity
    let terminal: RecordingClosePolicyTerminalRuntimeAdapter
    let serverRow = UUID()

    func applyListing(connected: Bool = true, epoch: String? = nil) throws {
      var row: [String: Any] = [
        "id": serverRow.uuidString, "profileID": serverRow.uuidString, "displayName": "Mini",
        "installationID": owner.serverID, "status": connected ? "connected" : "offline",
      ]
      if connected {
        row["endpoint"] = ["socketPath": "/fixture/remote.sock", "epoch": epoch ?? owner.epoch]
      }
      let data = try JSONSerialization.data(withJSONObject: [
        "local": ["hostname": "viewer", "protocolVersion": 3], "servers": [row],
      ])
      servers.apply(try JSONDecoder().decode(RemoteServersSnapshot.self, from: data), identity: viewer)
    }

    var servers: RemoteServersRuntime { runtime.remoteServers }

    var files: [GitChangedFile] {
      runtime.gitFocusedRepoRuntimeStore.model(for: "tab-a")?.state.resolvedContext?
        .snapshot?.workingTree.changedFiles ?? []
    }

    func activateRemote() throws -> ForwardedWorkspaceGraph {
      let result = servers.dispatchSwitcherAction(
        .select(ServerResourceReference(serverID: owner.serverID, resourceID: "base")),
        confirmation: .none)
      guard case .succeeded = result else { throw ServerServiceError.unsupported }
      let graph = try XCTUnwrap(servers.activeGraph)
      graph.serveDiffOpens()
      return graph
    }
  }

  func makeLocalGitFixture(
    ownerAdvertisesGit: Bool = true, ownerPreviewText: String? = nil, ownerReportsDirectory: Bool = false,
    ownerID: String = "mini", githubMethods: Set<String> = [], runtimeTrace: RuntimeTraceRecorder? = nil,
    clientDatabase: AppDatabase? = nil, viewerFile: String = "viewer.txt"
  ) async throws -> LocalGitFixture {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let owner = ServerIdentity(serverID: ownerID, epoch: "owner-process")
    let viewer = ServerIdentity(serverID: "viewer", epoch: "viewer-process")
    let session = SessionPersistenceTransport(
      replies: [.layout("remote", ServerSessionSnapshot(rows: rows)), .mutation("git")]
        + (ownerReportsDirectory ? [.mutation("directory")] : [])
        + (ownerPreviewText == nil ? [] : [.mutation("preview-metadata")]),
      identity: owner)
    let remote = GitOwnerFixture(
      identity: owner, file: "owner.txt", session: session, advertisesGit: ownerAdvertisesGit,
      previewText: ownerPreviewText, githubMethods: githubMethods)
    let local = GitOwnerFixture(identity: viewer, file: viewerFile)
    let client = ServerServiceClient(transport: local)
    let database = try clientDatabase ?? StorageTestFixture.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/fixture/local.sock", client: client),
      filesServices: .localFixture, configuration: nil,
      database: database, runtimeTraceRecorder: runtimeTrace,
      activityEventStore: InMemoryActivityEventSink(),
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      restorePlan: SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
        from: rows),
      defaultTerminalCWD: "/repo",
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    let servers = RemoteServersRuntime(client: client) { _, epoch in
      let handshake = try await ServerServiceClient(transport: remote).handshake()
      let loaded = try await ServerSessionService.loadForwarded(
        client: .init(transport: remote), handshake: handshake, expectedEpoch: epoch)
      return (handshake, loaded.service, loaded.layout)
    }
    runtime.remoteServers = servers
    addTeardownBlock { @MainActor in
      servers.activateLocal()
      await runtime.gitRuntimeCoordinator.stopRefreshRuntime()
    }
    let terminal = RecordingClosePolicyTerminalRuntimeAdapter()
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    servers.configureWorkspaceLoading(
      viewStateRoot: root, configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      clientDatabase: database, adapter: { _ in terminal })
    let fixture = LocalGitFixture(
      runtime: runtime, local: local, remote: remote, owner: owner, viewer: viewer, terminal: terminal)
    try fixture.applyListing()
    try await waitUntil { servers.workspaceSections.first?.status == .connected }
    assertSuccess(runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_git_sidebar"), context: runtime.currentActionContextSnapshot()))
    await runtime.reconcileGitFocusedRepoRuntime()
    try await waitUntil { fixture.files.map(\.path) == [viewerFile] }
    try await local.waitForWatch()
    return fixture
  }

  func waitForPullRequestTarget(in graph: ForwardedWorkspaceGraph) async throws {
    try await waitUntil {
      let context = graph.actionContext()
      guard context.repo?.hasUnstagedChanges == true,
        let model = graph.git?.store.currentActionModel(context: context)
      else { return false }
      // No panel is on screen here to ask for the list.
      let panel = GitPanelPullRequestModel(
        projection: nativeGitHubPullRequestsProjection(model), isAttached: true)
      if let look = panel.loadOnOpenRequest { _ = try? await graph.dispatchAsync(look) }
      guard let id = panel.rows.first?.targetID else { return false }
      let open = ActionRequest(id: "github.open_pull_request", payload: ["target_id": .string(id)])
      return ActionDispatcher(registry: graph.actionRegistry).availability(open, context: context) == .available
    }
  }

  func waitUntil(_ predicate: () async -> Bool) async throws {
    for _ in 0..<200 {
      if await predicate() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw ServerServiceError.timeout
  }

  /// Wakes the viewer's Git watch and returns once the refresh it triggers has reached the fixture,
  /// so a test can prove its assertion holds while background refreshes are in flight.
  func forceBackgroundRefresh(on fixture: GitOwnerFixture) async throws {
    let before = await fixture.gitRequests
    await fixture.changeFile(to: "background-refresh.txt")
    try await waitUntil { await fixture.gitRequests > before }
  }

  func assertSuccess(_ result: ActionDispatchResult) {
    guard case .succeeded = result else { return XCTFail("Action failed: \(result)") }
  }
}
