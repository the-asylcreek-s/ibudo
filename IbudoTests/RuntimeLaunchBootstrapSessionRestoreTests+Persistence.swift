import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapSessionRestoreTests {
  func testPostInstallMetadataWritePersistsRestoredWorkspaceSnapshot() throws {
    let harness = try Self.harness(restoreOnStartup: .lastSession)

    harness.runtime.sessionPersistenceCoordinator?.writeNow(reason: "window.metadata")

    let rows = try harness.sessionStore.currentSessionRows()
    XCTAssertEqual(rows.workspaces.map(\.id), ["base", "workspace-main"])
    XCTAssertEqual(rows.windows.map(\.selectedWorkspaceID), ["workspace-main"])
    XCTAssertEqual(rows.workspaceTabs.map(\.workspaceID), ["base", "workspace-main"])
    XCTAssertEqual(rows.workspaceTabs.map(\.id), ["tab-a", "tab-b"])
    XCTAssertEqual(rows.paneTabs.map(\.id), ["pane-a", "pane-b", "pane-c"])
    XCTAssertEqual(rows.layoutSnapshots.map(\.workspaceTabID), ["tab-a", "tab-b"])
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
    XCTAssertFalse(harness.traceLines.contains("startup_preserving_saved_rows"))
  }

  func testRestoreApplicationSuppressesStartupWritesThenAllowsDurableMutation() throws {
    var flushedForTerminationDuringApply = false
    let harness = try Self.harness(
      restoreOnStartup: .lastSession,
      terminalMetadataSignalsDuringPrepare: [.shellIntegrationStatus(.unavailable)],
      restoreApplicationCoordinatorHook: { coordinator in
        flushedForTerminationDuringApply = true
        coordinator.flushForAppTermination()
      }
    )

    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), harness.savedRows)
    XCTAssertTrue(flushedForTerminationDuringApply)
    XCTAssertTrue(harness.traceLines.contains("restore_applying"))
    XCTAssertTrue(
      harness.traceLines.records(named: "storage.session.write_skipped").contains {
        $0.contains("app_termination") && $0.contains("restore_applying")
      }
    )
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 0)

    harness.runtime.sessionPersistenceCoordinator?.writeNow(reason: "window.metadata")

    let rows = try harness.sessionStore.currentSessionRows()
    XCTAssertEqual(rows.workspaces.map(\.id), ["base", "workspace-main"])
    XCTAssertEqual(rows.workspaceTabs.map(\.id), ["tab-a", "tab-b"])
    XCTAssertEqual(rows.paneTabs.map(\.id), ["pane-a", "pane-b", "pane-c"])
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
    XCTAssertTrue(
      try XCTUnwrap(harness.traceLines.records(named: "storage.session.write").first)
        .contains(#""workspace_tab_count":2"#)
    )
  }

  func testRestoredTerminalLaunchFailureStillEndsStartupPreservationAfterAttempt() throws {
    let harness = try Self.harness(
      restoreOnStartup: .lastSession,
      failedTerminalPaneIDs: ["pane-c"],
      terminalMetadataSignalsDuringPrepare: [.shellIntegrationStatus(.unavailable)]
    )

    harness.runtime.sessionPersistenceCoordinator?.flushForAppTermination()

    XCTAssertEqual(
      harness.runtime.paneOwner(for: "pane-c")?.workspaceID, SessionRestoreFixture.workspaceID)
    XCTAssertEqual(
      harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-c")?.state, .failed)
    let rows = try harness.sessionStore.currentSessionRows()
    XCTAssertEqual(rows.workspaces.map(\.id), ["base", "workspace-main"])
    XCTAssertEqual(rows.workspaceTabs.map(\.id), ["tab-a", "tab-b"])
    XCTAssertEqual(rows.paneTabs.map(\.id), ["pane-a", "pane-b", "pane-c"])
    XCTAssertFalse(harness.traceLines.contains("restore_applying"))
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
  }

  func testStartupPreservationAllowsSuccessfulWorkspaceTabStoreMutationToReplaceRows() throws {
    let harness = try Self.harness(restoreOnStartup: .lastSession)

    harness.runtime.sessionPersistenceCoordinator?.recordWorkspaceTabStoreMutation(
      WorkspaceTabStoreMutationNotification(
        workspaceTabAction: ActionRequest(id: "workspace_tab.close"),
        result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close"))
      )
    )

    let rows = try harness.sessionStore.currentSessionRows()
    XCTAssertEqual(rows.workspaceTabs.map(\.id), ["tab-a", "tab-b"])
    XCTAssertEqual(rows.paneTabs.map(\.id), ["pane-a", "pane-b", "pane-c"])
    XCTAssertNotEqual(rows, harness.savedRows)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
  }

  func testAppTerminationFlushAfterRestoreInstallWritesRestoredSnapshot() throws {
    let harness = try Self.harness(restoreOnStartup: .lastSession)

    harness.runtime.sessionPersistenceCoordinator?.scheduleDebouncedWrite(
      reason: "terminal.metadata")
    harness.runtime.sessionPersistenceCoordinator?.flushForAppTermination()
    harness.scheduler.runScheduled()

    let rows = try harness.sessionStore.currentSessionRows()
    XCTAssertEqual(rows.workspaces.map(\.id), ["base", "workspace-main"])
    XCTAssertEqual(rows.workspaceTabs.map(\.id), ["tab-a", "tab-b"])
    XCTAssertEqual(rows.paneTabs.map(\.id), ["pane-a", "pane-b", "pane-c"])
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
  }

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
    let service = ServerSessionService(client: .init(transport: transport), identity: transport.identity)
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
    XCTAssertEqual(submissions.compactMap(\.resetTerminals), Array(repeating: ["retired-pane"], count: 3))
    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
      from: loaded.value.snapshot.storageRows)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: localServer, filesServices: .localFixture, configuration: configuration,
      database: StorageTestFixture.migratedDatabase(), restorePlan: plan,
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingSessionRestoreTerminalAdapter() })
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID.rawValue, "server-tab")
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID?.rawValue, "server-pane")
  }

  func testSQLiteFixtureEmptyModePreservesRowsUntilDurableAction() throws {
    let harness = try Self.harness(restoreOnStartup: .empty)

    XCTAssertEqual(harness.plan.mode, .disabled)

    harness.runtime.sessionPersistenceCoordinator?.writeNow(reason: "window.metadata")
    harness.runtime.sessionPersistenceCoordinator?.flushForAppTermination()

    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), harness.savedRows)

    try harness.dispatchSuccessfulDurableAction()

    let rows = try harness.sessionStore.currentSessionRows()
    XCTAssertEqual(rows.workspaceTabs.map(\.id), ["tab-1"])
    XCTAssertNotEqual(rows, harness.savedRows)
  }

}

extension SessionRestoreHarness {
  fileprivate func dispatchSuccessfulDurableAction() throws {
    let request = ActionRequest(
      id: "workspace_tab.select", payload: ["workspace_tab_id": .string("tab-1")])
    let result = RuntimeLaunchBootstrap.dispatchWithTrace(
      request,
      context: runtime.currentActionContext(focusedWindowID: "main-window"),
      runtime: runtime.commandRoutingRuntime,
      source: "test"
    )
    runtime.postDispatchObserver?(request, result)
    guard case .succeeded = result else {
      XCTFail("Expected workspace_tab.select to succeed")
      return
    }
  }
}
