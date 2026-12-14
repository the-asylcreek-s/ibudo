import IbudoCore
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapSessionRestoreTests {
  func testEmptyRestoreModeResetsThenBootstrapsOnOwnerLaunch() async throws {
    let empty = ServerSessionSnapshot(
      windows: [], workspaces: [], workspaceTabs: [], paneTabs: [], layoutSnapshots: [])
    let replacement = try SessionRestoreFixture.bootstrappedRows()
    let transport = SessionPersistenceTransport(replies: [
      .read("old", terminal: "retired-pane"), .mutation("reset"),
      .layout("reset", empty, resetTerminals: ["retired-pane"]), .mutation("acknowledged"),
      .layout("reset", empty), .bootstrap, .layout("bootstrapped", .init(rows: replacement)),
    ])
    let localServer = LocalServerService(socketPath: "/nonexistent/ibudo-session-restore.sock")
    let service = ServerSessionService(
      client: .init(transport: transport), identity: transport.identity)
    let configuration = Self.configuration(restoreOnStartup: .empty)
    let (loaded, didReset) = try await LocalTerminalServer.readSession(
      afterCleaningUp: service, on: localServer,
      startingFresh: configuration.config.session.restoreOnStartup == .empty,
      close: { await transport.closeResetTerminals($0) })
    XCTAssertTrue(didReset)
    let submissions = await transport.submissions
    XCTAssertEqual(submissions.map(\.method), [
      "read", "reset", "read", "close", "acknowledgeReset", "read", "bootstrap", "read",
    ])
    XCTAssertEqual(submissions.compactMap(\.revision), ["old"])
    XCTAssertEqual(
      submissions.compactMap(\.resetTerminals), Array(repeating: ["retired-pane"], count: 3))
    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
      from: loaded.value.snapshot.storageRows)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: localServer, filesServices: .localFixture, configuration: configuration,
      database: StorageTestFixture.migratedDatabase(), activityEventStore: InMemoryActivityEventSink(), restorePlan: plan,
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingSessionRestoreTerminalAdapter() })
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID.rawValue, "server-tab")
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID?.rawValue,
      "server-pane")
  }
}
