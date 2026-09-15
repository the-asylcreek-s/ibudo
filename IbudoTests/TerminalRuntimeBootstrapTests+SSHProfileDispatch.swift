import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoTerminalRuntime

@MainActor
extension TerminalRuntimeBootstrapTests {
  func testProfileDispatchUsesCurrentImmutableSnapshotAndIsolatedArgv() async throws {
    let profileID = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!
    let stale = try Self.sshProfile(id: profileID, revision: 1, address: "stale.example.com")
    let edited = try Self.sshProfile(id: profileID, revision: 2, address: "edited.example.com")
    let later = try Self.sshProfile(id: profileID, revision: 3, address: "later.example.com")
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: { [.valid(stale)] })
    let reader = MutableSSHProfileReader(result: nil)
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeLaunchBootstrapTests.testTraceRecorder(),
      copyToPasteboard: { _ in },
      sshProfileSearchRuntime: profileRuntime,
      sshCurrentProfileRead: reader.read,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/tmp/ibudo-bootstrap",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil }
    )

    profileRuntime.refresh()
    await profileRuntime.waitForPendingLoadForTesting()
    runtime.commandPaletteController.open(
      context: runtime.currentActionContext(focusedWindowID: "window-1"))
    runtime.commandPaletteController.updateQuery("Production")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.runSelected()
    await runtime.commandPaletteController.waitForPendingDispatchForTesting()

    XCTAssertEqual(runtime.commandPaletteController.feedback, "SSH profile is unavailable.")
    XCTAssertTrue(adapter.sshPrepareRequests.isEmpty)

    reader.result = .invalid(
      try SSHProfileInvalidResult(profileID: profileID, reasonCodes: [.emptyAddress]))
    runtime.commandPaletteController.runSelected()
    await runtime.commandPaletteController.waitForPendingDispatchForTesting()

    XCTAssertEqual(runtime.commandPaletteController.feedback, "SSH profile is unavailable.")
    XCTAssertTrue(adapter.sshPrepareRequests.isEmpty)

    reader.result = .valid(edited)
    runtime.commandPaletteController.runSelected()
    await runtime.commandPaletteController.waitForPendingDispatchForTesting()
    reader.result = .valid(later)

    XCTAssertFalse(reader.calledOnMainThread)
    XCTAssertEqual(
      adapter.sshPrepareRequests.last?.argv.arguments.prefix(3), ["-tt", "-F", "/dev/null"])
    XCTAssertTrue(adapter.sshPrepareCalledOnMainThread)
    let pane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.last?.sshTerminalContext)
    XCTAssertEqual(pane.launchIdentity, try SSHPaneLaunchIdentity(profile: edited))

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "ssh.new_pane", payload: ["host": .string("manual-host")]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    XCTAssertEqual(
      adapter.sshPrepareRequests.last?.argv.arguments,
      ["-o", "SendEnv=IBUDO_REMOTE_CWD_CHANNEL", "manual-host"]
    )
  }

  func testOverlappingSameProfileDispatchCancelsStaleInvocationWithoutCrossConsumption()
    async throws
  {
    let profileID = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!
    let revisionA = try Self.sshProfile(id: profileID, revision: 1, address: "a.example.com")
    let revisionB = try Self.sshProfile(id: profileID, revision: 2, address: "b.example.com")
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: { [.valid(revisionA)] })
    let reader = ControlledSSHProfileReader(results: [.valid(revisionA), .valid(revisionB)])
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let panePrepared = expectation(description: "surviving SSH pane prepared")
    adapter.sshPrepareExpectation = panePrepared
    let traceLines = RuntimeTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue),
      copyToPasteboard: { _ in },
      sshProfileSearchRuntime: profileRuntime,
      sshCurrentProfileRead: reader.read,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/tmp/ibudo-bootstrap",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil }
    )
    profileRuntime.refresh()
    await profileRuntime.waitForPendingLoadForTesting()
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    let baselineRestorationCount =
      runtime.focusTransitionCoordinator.activeRestorationCountForTesting

    runtime.commandPaletteController.open(context: context)
    runtime.commandPaletteController.updateQuery("Production")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.runSelected()
    await reader.waitForCallCount(1)

    runtime.commandPaletteController.open(context: context)
    runtime.commandPaletteController.updateQuery("Production")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.runSelected()
    await reader.waitForCallCount(2)

    reader.releaseCall(at: 1)
    await fulfillment(of: [panePrepared], timeout: 10)

    XCTAssertEqual(adapter.sshPrepareRequests.count, 1)
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.last?.sshTerminalContext?.launchIdentity,
      try SSHPaneLaunchIdentity(profile: revisionB)
    )

    reader.releaseCall(at: 0)
    await runtime.commandPaletteController.waitForPendingDispatchForTesting()

    XCTAssertEqual(adapter.sshPrepareRequests.count, 1)
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.filter { $0.kind == .sshTerminal }.count,
      1
    )
    XCTAssertFalse(reader.calledOnMainThread)
    XCTAssertFalse(runtime.commandPaletteController.isOpen)
    XCTAssertNil(runtime.commandPaletteController.feedback)
    XCTAssertEqual(
      runtime.focusTransitionCoordinator.activeRestorationCountForTesting,
      baselineRestorationCount
    )
    let cancelledClaims = try traceLines.records(named: "focus.transition.restore_claim_cancelled")
    XCTAssertEqual(cancelledClaims.count, 1)
    let cancellationAttributes = try XCTUnwrap(
      cancelledClaims.first?["attributes"] as? [String: Any])
    XCTAssertEqual(cancellationAttributes["focus.owner.claiming"] as? String, "command_palette")
    XCTAssertEqual(
      cancellationAttributes["focus.reason"] as? String, "command_palette_action_completed")
    XCTAssertTrue(cancellationAttributes["diagnostic.code"] is NSNull)
  }

  func testStartupProgressBindingRefreshesExistingSurfaceWithoutTerminalMetadata() throws {
    var projection: WorkspaceTabActionContextProjection?
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingBootstrapTerminalRuntimeAdapter() },
      workspaceProjectionInvalidationObserver: { projection?.refresh() },
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil }
    )
    let profile = try Self.sshProfile(id: UUID(), revision: 1, address: "example.com")
    guard case .created(let paneID) = runtime.workspaceTabStore.createSSHTerminalPane(
      launchIdentity: try SSHPaneLaunchIdentity(profile: profile))
    else { return XCTFail("Expected profile pane") }
    projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry)
    let surface = try XCTUnwrap(projection?.selectedBonsplitSurface())
    let nativePane = try XCTUnwrap(surface.controller.allPaneIds.first)
    let nativeTab = try XCTUnwrap(surface.controller.allTabIds.first {
      surface.renderRequest(for: $0, in: nativePane)?.paneContent.id == paneID
    })
    var progress = SSHStartupProgress(
      paneContentID: paneID, processGeneration: SSHProcessGeneration(),
      capabilityGeneration: SSHCapabilityConnectionGeneration())
    for event: SSHStartupEvent in [.checkingEnvironment, .environmentChecked, .helperReady] {
      progress.apply(
        event, processGeneration: progress.processGeneration,
        capabilityGeneration: progress.capabilityGeneration)
      runtime.terminalRuntimeRegistry.sshStartupProgressHandler?(paneID, progress)
      XCTAssertEqual(
        runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == paneID }?
          .sshTerminalContext?.startupProgress, progress)
      XCTAssertEqual(
        surface.renderRequest(for: nativeTab, in: nativePane)?.paneContent
          .sshTerminalContext?.startupProgress, progress)
      XCTAssertTrue(projection?.selectedBonsplitSurface() === surface)
    }
  }

  private static func sshProfile(
    id: UUID,
    revision: UInt64,
    address: String
  ) throws -> SSHProfile {
    try SSHProfile(
      id: id,
      profileRevision: revision,
      displayName: "Production",
      address: address,
      username: "deploy",
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
  }
}
