import AppKit
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class TerminalMetadataCoordinatorTests: XCTestCase {
  func testAcceptedCWDUpdatesStoreRegistryAndTrace() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let metadataChanges = TerminalMetadataChangeCollector()
    let harness = try TerminalMetadataCoordinatorHarness.make(
      onSessionMetadataChanged: { [metadataChanges] in metadataChanges.append() }
    )

    harness.coordinator.handle(.workingDirectory(directory.path), for: "pane-1")

    XCTAssertEqual(
      harness.store.terminalMetadataSnapshot(for: "pane-1")?.reportedCWD, directory.path)
    XCTAssertEqual(harness.registry.metadataSnapshot(for: "pane-1")?.reportedCWD, directory.path)
    XCTAssertEqual(harness.traceEvents.map(\.name).last, "terminal.metadata.cwd_changed")
    XCTAssertEqual(metadataChanges.count, 1)
  }

  func testInvalidCWDDoesNotClearPreviousReportedCWDAndTracesIgnored() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let metadataChanges = TerminalMetadataChangeCollector()
    let harness = try TerminalMetadataCoordinatorHarness.make(
      onSessionMetadataChanged: { [metadataChanges] in metadataChanges.append() }
    )

    harness.coordinator.handle(.workingDirectory(directory.path), for: "pane-1")
    metadataChanges.reset()
    harness.coordinator.handle(.workingDirectory("relative/path"), for: "pane-1")

    XCTAssertEqual(
      harness.store.terminalMetadataSnapshot(for: "pane-1")?.reportedCWD, directory.path)
    XCTAssertEqual(harness.registry.metadataSnapshot(for: "pane-1")?.reportedCWD, directory.path)
    XCTAssertEqual(harness.traceEvents.map(\.name).last, "terminal.metadata.cwd_ignored")
    XCTAssertEqual(metadataChanges.count, 0)
  }

  func testSSHTerminalIgnoresWorkingDirectoryMetadata() throws {
    let metadataChanges = TerminalMetadataChangeCollector()
    let harness = try TerminalMetadataCoordinatorHarness.make(
      paneKind: .sshTerminal,
      onSessionMetadataChanged: { [metadataChanges] in metadataChanges.append() }
    )

    harness.coordinator.handle(.workingDirectory("/Users/asyl/project"), for: "pane-1")

    XCTAssertNil(
      harness.store.tabs.first?.paneContents.first?.sshTerminalContext?.reportedRemoteCWD)
    XCTAssertNil(harness.registry.metadataSnapshot(for: "pane-1")?.reportedCWD)
    XCTAssertEqual(harness.traceEvents.map(\.name).last, "terminal.metadata.cwd_ignored")
    XCTAssertEqual(metadataChanges.count, 0)
  }

  func testSSHTerminalTitleUpdatesSSHContext() throws {
    let metadataChanges = TerminalMetadataChangeCollector()
    let harness = try TerminalMetadataCoordinatorHarness.make(
      paneKind: .sshTerminal,
      onSessionMetadataChanged: { [metadataChanges] in metadataChanges.append() }
    )

    harness.coordinator.handle(.title("prod shell"), for: "pane-1")
    harness.scheduler.run()

    XCTAssertEqual(
      harness.store.tabs.first?.paneContents.first?.sshTerminalContext?.titleMetadata.programTitle,
      "prod shell"
    )
    XCTAssertEqual(
      harness.registry.metadataSnapshot(for: "pane-1")?.titleMetadata.programTitle,
      "prod shell"
    )
    XCTAssertEqual(metadataChanges.count, 1)
  }

  func testServerOwnedSSHTitleSignalDoesNotScheduleSessionWrite() throws {
    let metadataChanges = TerminalMetadataChangeCollector()
    let harness = try TerminalMetadataCoordinatorHarness.make(
      paneKind: .sshTerminal,
      onSessionMetadataChanged: { [metadataChanges] in metadataChanges.append() }
    )
    harness.coordinator.serverOwnsOrdinaryMetadata = true

    harness.coordinator.handle(.title("viewer title"), for: "pane-1")
    harness.scheduler.run()

    XCTAssertNil(
      harness.store.tabs.first?.paneContents.first?.sshTerminalContext?.titleMetadata.programTitle)
    XCTAssertEqual(metadataChanges.count, 0)
  }

  func testServerMetadataSetsSSHTitleAndReportsItOnceForThisMacsHint() throws {
    let metadataChanges = TerminalMetadataChangeCollector()
    let harness = try TerminalMetadataCoordinatorHarness.make(
      paneKind: .sshTerminal,
      onSessionMetadataChanged: { [metadataChanges] in metadataChanges.append() }
    )
    harness.coordinator.serverOwnsOrdinaryMetadata = true
    let metadata = try JSONDecoder().decode(
      [String: ServerSessionService.TerminalMetadata].self,
      from: Data(#"{"pane-1":{"title":"server editor","cwd":"/ignored"}}"#.utf8))

    harness.coordinator.applyServerMetadata(metadata)

    XCTAssertEqual(
      harness.store.tabs.first?.paneContents.first?.sshTerminalContext?.titleMetadata.programTitle,
      "server editor")
    XCTAssertEqual(
      harness.registry.metadataSnapshot(for: "pane-1")?.titleMetadata.programTitle, "server editor")
    XCTAssertNil(harness.registry.metadataSnapshot(for: "pane-1")?.reportedCWD)
    XCTAssertEqual(metadataChanges.count, 1)
  }

  func testTitleDebounceAppliesLatestAcceptedTitleOnlyAfterSchedulerRun() throws {
    let metadataChanges = TerminalMetadataChangeCollector()
    let harness = try TerminalMetadataCoordinatorHarness.make(
      onSessionMetadataChanged: { [metadataChanges] in metadataChanges.append() }
    )

    harness.coordinator.handle(.title("first"), for: "pane-1")
    harness.coordinator.handle(.title("second"), for: "pane-1")

    XCTAssertNil(harness.store.terminalMetadataSnapshot(for: "pane-1")?.titleMetadata.programTitle)
    XCTAssertEqual(metadataChanges.count, 0)

    harness.scheduler.run()

    XCTAssertEqual(
      harness.store.terminalMetadataSnapshot(for: "pane-1")?.titleMetadata.programTitle,
      "second"
    )
    XCTAssertEqual(
      harness.registry.metadataSnapshot(for: "pane-1")?.titleMetadata.programTitle,
      "second"
    )
    XCTAssertEqual(
      harness.traceEvents.filter { $0.name == "terminal.metadata.title_changed" }.count, 1)
    XCTAssertEqual(metadataChanges.count, 1)
  }

  func testTitleDebounceUsesThirtyMilliseconds() throws {
    let harness = try TerminalMetadataCoordinatorHarness.make()

    harness.coordinator.handle(.title("program"), for: "pane-1")

    XCTAssertEqual(harness.scheduler.delays, [0.03])
  }

  func testDebouncedTitleUpdatesDebugSnapshotPresentationSourceWithoutUserOverride() throws {
    let harness = try TerminalMetadataCoordinatorHarness.make()

    harness.coordinator.handle(.title("program"), for: "pane-1")
    harness.scheduler.run()

    let snapshot = try XCTUnwrap(harness.registry.debugSnapshot(for: "pane-1"))
    XCTAssertEqual(snapshot.titleMetadata.programTitle, "program")
    XCTAssertEqual(snapshot.titleSource, .program)
    XCTAssertEqual(snapshot.hasUserTitleOverride, false)
  }

  func testDebouncedTitleFlushesForPendingSurfaceRuntime() throws {
    let harness = try TerminalMetadataCoordinatorHarness.make(preparedState: .pendingSurface)

    harness.coordinator.handle(.title("program"), for: "pane-1")
    harness.scheduler.run()

    XCTAssertEqual(
      harness.store.terminalMetadataSnapshot(for: "pane-1")?.titleMetadata.programTitle,
      "program"
    )
    XCTAssertEqual(
      harness.registry.metadataSnapshot(for: "pane-1")?.titleMetadata.programTitle,
      "program"
    )
    let snapshot = try XCTUnwrap(harness.registry.debugSnapshot(for: "pane-1"))
    XCTAssertEqual(snapshot.titleMetadata.programTitle, "program")
    XCTAssertEqual(snapshot.titleSource, .program)
  }

  func testDebouncedTitleDoesNotFlushAfterPaneIsClosed() throws {
    let metadataChanges = TerminalMetadataChangeCollector()
    let harness = try TerminalMetadataCoordinatorHarness.make(
      onSessionMetadataChanged: { [metadataChanges] in metadataChanges.append() }
    )
    let tabID = try harness.addSecondTerminalPane()

    harness.coordinator.handle(.title("program"), for: "pane-1")
    _ = harness.store.closePaneContent("pane-1", in: tabID)
    harness.scheduler.run()

    XCTAssertNil(harness.store.terminalMetadataSnapshot(for: "pane-1")?.titleMetadata.programTitle)
    XCTAssertNil(harness.registry.metadataSnapshot(for: "pane-1")?.titleMetadata.programTitle)
    XCTAssertEqual(harness.invalidationCount, 0)
    XCTAssertFalse(harness.traceEvents.contains { $0.name == "terminal.metadata.title_changed" })
    XCTAssertEqual(metadataChanges.count, 0)
  }

  func testDebouncedTitleDoesNotFlushAfterRegistryDestroy() throws {
    let metadataChanges = TerminalMetadataChangeCollector()
    let harness = try TerminalMetadataCoordinatorHarness.make(
      onSessionMetadataChanged: { [metadataChanges] in metadataChanges.append() }
    )

    harness.coordinator.handle(.title("program"), for: "pane-1")
    harness.registry.destroy("pane-1")
    harness.scheduler.run()

    XCTAssertNil(harness.store.terminalMetadataSnapshot(for: "pane-1")?.titleMetadata.programTitle)
    XCTAssertNil(harness.registry.metadataSnapshot(for: "pane-1")?.titleMetadata.programTitle)
    XCTAssertEqual(harness.invalidationCount, 0)
    XCTAssertFalse(harness.traceEvents.contains { $0.name == "terminal.metadata.title_changed" })
    XCTAssertEqual(metadataChanges.count, 0)
  }

  func testTitlePolicyPreservesUserTitleOverrideWhileStoringProgramTitle() throws {
    let harness = try TerminalMetadataCoordinatorHarness.make()
    var pinned = try XCTUnwrap(harness.store.tabs.first?.paneContents.first)
    pinned.titleOverride = "Pinned"
    _ = harness.store.replacePaneContent(pinned.id, with: pinned, in: "tab-1")

    harness.coordinator.handle(.title("program"), for: "pane-1")
    harness.scheduler.run()

    let pane = try XCTUnwrap(harness.store.tabs.first?.paneContents.first)
    XCTAssertEqual(pane.effectiveTitle, "Pinned")
    XCTAssertEqual(pane.terminalContext?.titleMetadata.programTitle, "program")
    XCTAssertEqual(harness.registry.debugSnapshot(for: "pane-1")?.titleSource, .userOverride)
    XCTAssertEqual(harness.registry.debugSnapshot(for: "pane-1")?.hasUserTitleOverride, true)
  }

  func testTitleChangeInvalidatesWorkspaceTabProjection() throws {
    let harness = try TerminalMetadataCoordinatorHarness.make()

    harness.coordinator.handle(.title("program"), for: "pane-1")
    harness.scheduler.run()

    XCTAssertEqual(harness.invalidationCount, 1)
  }

  func testGhosttyAndTmuxSignalsOnlyTraceDesktopNotifications() throws {
    let harness = try TerminalMetadataCoordinatorHarness.make(includeActivityStore: true)
    _ = harness.store.createTab()
    harness.coordinator.handle(
      .desktopNotification(TerminalDesktopNotificationReport(title: "Done", body: "Hidden")),
      for: "pane-1")
    harness.coordinator.handleTmuxEvent(
      .desktopNotification(title: "Done", body: "Hidden"),
      from: "%7", for: "pane-1", isActivePane: false)

    XCTAssertEqual(harness.coordinator.unreadNotificationCount(for: "pane-1"), 0)
    XCTAssertTrue(try XCTUnwrap(harness.activityEventStore).recent(limit: 10).isEmpty)
    let traces = harness.traceEvents.filter { $0.name == "terminal.metadata.notification_signal" }
    XCTAssertEqual(traces.count, 2)
    XCTAssertEqual(traces.last?.metadataAttributes["tmux.pane.id"], "%7")
  }

  func testTmuxCommandCompletionOnlyRecordsOriginScopedDiagnostics() throws {
    _ = NSApplication.shared
    let harness = try TerminalMetadataCoordinatorHarness.make(includeActivityStore: true)

    harness.coordinator.handleTmuxEvent(
      .commandFinished(exitCode: 7, durationNanos: 2_000_000),
      from: "%7", for: "pane-1", isActivePane: false)

    let trace = try XCTUnwrap(harness.traceEvents.last)
    XCTAssertEqual(trace.name, "terminal.metadata.command_finished")
    XCTAssertEqual(trace.metadataAttributes["tmux.pane.id"], "%7")
    XCTAssertEqual(trace.metadataAttributes["terminal_command_exit_code"], "7")
    XCTAssertEqual(trace.metadataAttributes["terminal_command_duration_ms"], "2")
    XCTAssertNil(trace.metadataAttributes["terminal_command"])
    XCTAssertEqual(harness.coordinator.unreadNotificationCount(for: "pane-1"), 0)
    XCTAssertTrue(try harness.activityEventStore?.recent(limit: 1).isEmpty ?? false)
  }

  func testProgressMetadataSurvivesPersistentSnapshotSync() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let harness = try TerminalMetadataCoordinatorHarness.make()

    harness.coordinator.handle(
      .progress(TerminalProgressMetadata(state: .set, percent: 42)),
      for: "pane-1"
    )
    harness.coordinator.handle(.workingDirectory(directory.path), for: "pane-1")

    XCTAssertEqual(harness.registry.debugSnapshot(for: "pane-1")?.progressMetadata.state, .set)
    XCTAssertEqual(harness.registry.debugSnapshot(for: "pane-1")?.progressMetadata.percent, 42)
  }

  func testProgressUsesPolicyNormalization() throws {
    let harness = try TerminalMetadataCoordinatorHarness.make()

    harness.coordinator.handle(
      .progress(TerminalProgressMetadata(state: .set, percent: 142)),
      for: "pane-1"
    )
    harness.coordinator.handle(
      .progress(TerminalProgressMetadata(state: .paused, percent: 50)),
      for: "pane-1"
    )

    XCTAssertEqual(harness.registry.debugSnapshot(for: "pane-1")?.progressMetadata.state, .paused)
    XCTAssertNil(harness.registry.debugSnapshot(for: "pane-1")?.progressMetadata.percent)
  }

  func testProgressTraceOnlyEmitsOnStateBoundaryNotPercentOnlyUpdates() throws {
    let harness = try TerminalMetadataCoordinatorHarness.make()

    harness.coordinator.handle(
      .progress(TerminalProgressMetadata(state: .set, percent: 10)),
      for: "pane-1"
    )
    harness.coordinator.handle(
      .progress(TerminalProgressMetadata(state: .set, percent: 20)),
      for: "pane-1"
    )
    harness.coordinator.handle(
      .progress(TerminalProgressMetadata(state: .paused, percent: 20)),
      for: "pane-1"
    )

    XCTAssertEqual(harness.traceEvents.filter { $0.name == "terminal.metadata.progress" }.count, 2)
  }

  func testUnavailableShellIntegrationRecordsOneActivityEventPerUnavailableRun() throws {
    let metadataChanges = TerminalMetadataChangeCollector()
    let harness = try TerminalMetadataCoordinatorHarness.make(
      includeActivityStore: true,
      onSessionMetadataChanged: { [metadataChanges] in metadataChanges.append() }
    )

    harness.coordinator.handle(.shellIntegrationStatus(.unavailable), for: "pane-1")
    harness.coordinator.handle(.shellIntegrationStatus(.unavailable), for: "pane-1")
    harness.coordinator.handle(.shellIntegrationStatus(.injected), for: "pane-1")
    harness.coordinator.handle(.shellIntegrationStatus(.unavailable), for: "pane-1")

    let events = try XCTUnwrap(harness.activityEventStore?.recent(limit: 10).map(\.draft))
    XCTAssertEqual(
      events.filter { $0.eventType == "terminal.shell_integration.unavailable" }.count, 2)
    XCTAssertEqual(
      harness.store.terminalMetadataSnapshot(for: "pane-1")?.shellIntegrationStatus, .unavailable)
    XCTAssertEqual(
      harness.registry.metadataSnapshot(for: "pane-1")?.shellIntegrationStatus, .unavailable)
    XCTAssertEqual(metadataChanges.count, 0)
  }

  func testAcceptedMetadataCallbackIgnoresStaleAndNonTerminalPaneIDs() throws {
    let metadataChanges = TerminalMetadataChangeCollector()
    let harness = try TerminalMetadataCoordinatorHarness.make(
      onSessionMetadataChanged: { [metadataChanges] in metadataChanges.append() }
    )
    let nonTerminalHarness = try TerminalMetadataCoordinatorHarness.make(
      paneKind: .browser,
      onSessionMetadataChanged: { [metadataChanges] in metadataChanges.append() }
    )

    harness.coordinator.handle(.workingDirectory("/tmp"), for: "missing-pane")
    harness.coordinator.handle(.shellIntegrationStatus(.injected), for: "missing-pane")
    nonTerminalHarness.coordinator.handle(.workingDirectory("/tmp"), for: "pane-1")
    nonTerminalHarness.coordinator.handle(.shellIntegrationStatus(.injected), for: "pane-1")

    XCTAssertEqual(metadataChanges.count, 0)
  }

  func testCommandFinishedTracesDiagnosticsWithoutCommandText() throws {
    _ = NSApplication.shared
    let harness = try TerminalMetadataCoordinatorHarness.make()

    harness.coordinator.handle(
      .commandFinished(TerminalCommandFinishedReport(exitCode: 7, durationNanos: 2_000_000)),
      for: "pane-1"
    )

    let event = try XCTUnwrap(harness.traceEvents.last)
    XCTAssertEqual(event.name, "terminal.metadata.command_finished")
    XCTAssertEqual(event.metadataAttributes["terminal_command_exit_code"], "7")
    XCTAssertEqual(event.metadataAttributes["terminal_command_duration_ms"], "2")
    XCTAssertNil(event.metadataAttributes["terminal_command"])
  }

  func testHiddenWorkspaceTitleMetadataUpdatesOwnerWithoutVisibleSync() throws {
    let adapter = RecordingMetadataTerminalRuntimeAdapter()
    let scheduler = TerminalMetadataTestScheduler()
    var visibleSyncs: [(WorkspaceTabID, PaneContentID)] = []
    var invalidationCount = 0
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/tmp/ibudo-metadata",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      terminalMetadataScheduler: scheduler,
      terminalMetadataProjectionInvalidationObserver: {
        invalidationCount += 1
      },
      terminalMetadataVisiblePaneSync: { tabID, pane in
        visibleSyncs.append((tabID, pane.id))
      }
    )
    let hiddenStore = runtime.selectedWorkspaceTabStore
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let selectedStore = runtime.selectedWorkspaceTabStore

    adapter.emitMetadata("pane-1", .title("hidden-vim"))
    scheduler.run()

    XCTAssertEqual(
      hiddenStore.terminalMetadataSnapshot(for: "pane-1")?.titleMetadata.programTitle,
      "hidden-vim"
    )
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.metadataSnapshot(for: "pane-1")?.titleMetadata.programTitle,
      "hidden-vim"
    )
    XCTAssertNil(selectedStore.terminalMetadataSnapshot(for: "pane-1")?.titleMetadata.programTitle)
    XCTAssertEqual(visibleSyncs.map(\.1), [])
    XCTAssertEqual(invalidationCount, 0)
  }

  func testLocalOwnerNotificationRowsProjectOwnerReadState() async throws {
    let adapter = RecordingMetadataTerminalRuntimeAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeLaunchBootstrapTests.testTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/tmp/ibudo-metadata",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let pane = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTab?.paneContents.first?.id)
    let owner = OwnerPaneService(rows: try SessionRestoreFixture.validTwoTabRows(), serverID: "local")
    let coordinator = runtime.terminalMetadataCoordinator
    let client = ServerServiceClient(transport: owner)
    runtime.restoreSelectedSessionFocus()
    XCTAssertEqual(runtime.terminalRuntimeRegistry.focusedPaneID, pane)
    await owner.addNotification("historical", terminal: pane.rawValue, active: false)
    coordinator.observeNotifications(
      service: ServerActivityService(client: client, owner: owner.identity),
      ownerID: owner.identity.serverID, workspaceStore: runtime.workspaceStore,
      surfaces: runtime.bonsplitWorkspaceTabSurfaceRegistry, isDisplayed: { true })
    defer { coordinator.stopObservingNotifications() }
    try await waitForActivity(owner, 1)
    XCTAssertEqual(coordinator.unreadNotificationCount(for: pane), 1)

    await owner.addNotification("focused", terminal: pane.rawValue, active: true)
    try await waitForActivity(owner, 3)
    XCTAssertEqual(coordinator.unreadNotificationCount(for: pane), 0)
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.debugSnapshot(for: pane)?.notificationMetadata.title, "Done")

    await owner.addNotification(
      "inactive", terminal: pane.rawValue, active: false, body: "token=secret-value")
    try await waitForActivity(owner, 4)
    XCTAssertEqual(coordinator.unreadNotificationCount(for: pane), 1)
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.debugSnapshot(for: pane)?.notificationMetadata.body,
      "token=[redacted]")

    let storeBeforeSwitch = runtime.selectedWorkspaceTabStore
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: storeBeforeSwitch,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry)
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let paneTab = try XCTUnwrap(surface.tabID(for: pane))
    XCTAssertEqual(surface.controller.tab(paneTab)?.showsNotificationBadge, true)
    runtime.restoreSelectedSessionFocus()
    try await waitForActivity(owner, 5)
    XCTAssertEqual(coordinator.unreadNotificationCount(for: pane), 0)
    XCTAssertEqual(surface.controller.tab(paneTab)?.showsNotificationBadge, false)
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.debugSnapshot(for: pane)?.notificationMetadata.unreadCount, 0)

    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    await owner.addNotification("hidden", terminal: pane.rawValue)
    try await waitForActivity(owner, 6)
    XCTAssertEqual(coordinator.unreadNotificationCount(for: pane), 1)

    let store = runtime.selectedWorkspaceTabStore
    guard case .created(let sshPane) = store.createSSHTerminalPane(
      launchIdentity: .testProfile(address: "prod"), in: store.selectedTabID
    ) else { return XCTFail("Expected a managed SSH pane") }
    let resource = OwnerPaneService.persistedResource(owner: owner.identity)
    XCTAssertNotEqual(sshPane.rawValue, resource.terminalID)
    await owner.addNotification("managed", terminal: resource.terminalID, active: false)
    try await waitForActivity(owner, 7)
    XCTAssertEqual(coordinator.unreadNotificationCount(for: sshPane), 0)
    var managed = try XCTUnwrap(
      store.selectedTab?.paneContents.first { $0.id == sshPane })
    managed.sshTerminalContext?.serverResource = resource
    store.replacePaneContent(sshPane, with: managed, in: store.selectedTabID)
    runtime.refreshActionContextProjectionWithoutCommandPaletteRefresh()
    XCTAssertEqual(coordinator.unreadNotificationCount(for: sshPane), 1)

    let latePane: PaneContentID = "late-activity-pane"
    await owner.addNotification("early-local", terminal: latePane.rawValue, active: false)
    try await waitForActivity(owner, 8)
    XCTAssertEqual(store.createLocalTerminalPane(paneID: latePane), .created(latePane))
    XCTAssertEqual(coordinator.unreadNotificationCount(for: latePane), 0)
    await owner.invalidateActivity()
    try await waitForActivity(owner, 9)
    XCTAssertEqual(coordinator.unreadNotificationCount(for: latePane), 1)

    let rows = try runtime.activityEventStore.recent(limit: 10)
    XCTAssertFalse(rows.contains { $0.draft.eventType == "terminal.notification" })
  }

  func testFailedAutomaticNotificationAcknowledgementRestoresBadge() async throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in }, defaultTerminalCWD: "/tmp/ibudo-metadata",
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingMetadataTerminalRuntimeAdapter() })
    let pane = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTab?.paneContents.first?.id)
    let owner = OwnerPaneService(rows: try SessionRestoreFixture.validTwoTabRows(), serverID: "local")
    await owner.refuseNotificationAcknowledgements()
    runtime.restoreSelectedSessionFocus()
    XCTAssertEqual(runtime.terminalRuntimeRegistry.focusedPaneID, pane)
    let coordinator = runtime.terminalMetadataCoordinator
    coordinator.observeNotifications(
      service: ServerActivityService(client: .init(transport: owner), owner: owner.identity),
      ownerID: owner.identity.serverID, workspaceStore: runtime.workspaceStore,
      surfaces: runtime.bonsplitWorkspaceTabSurfaceRegistry, isDisplayed: { true })
    defer { coordinator.stopObservingNotifications() }
    try await waitForActivity(owner, 1)
    await owner.addNotification("unread", terminal: pane.rawValue, active: true)
    for _ in 0..<100 {
      if coordinator.unreadNotificationCount(for: pane) == 1 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(coordinator.unreadNotificationCount(for: pane), 1)
    coordinator.retryPendingNotifications()
    XCTAssertEqual(coordinator.unreadNotificationCount(for: pane), 1)
    let attempts = await owner.methods.filter { $0 == "activity.acknowledge_terminal_notifications" }
    XCTAssertEqual(attempts.count, 1)
  }

  func testForwardedNotificationWaitsForOwnerLayout() async throws {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let owner = OwnerPaneService(rows: rows, liveLayout: true, advertisesActivity: true)
    let client = ServerServiceClient(transport: owner)
    let handshake = try await client.handshake()
    let loaded = try await ServerSessionService.loadForwarded(
      client: client, handshake: handshake, expectedEpoch: owner.identity.epoch)
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let graph = try ForwardedWorkspaceGraph(
      handshake: handshake, service: loaded.service, layout: loaded.layout.value,
      viewStateRoot: root, configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      adapter: RecordingMetadataTerminalRuntimeAdapter(),
      onWriteFailure: { XCTFail("Layout write failed: \($0)") }, onReconnect: {})
    defer { graph.retire() }
    await owner.addNotification("before-connect", terminal: "pane-b", active: false)
    graph.isDisplayed = true
    let sources = StreamSources()
    graph.observeLayout(
      loaded: loaded.layout, isCurrent: { true },
      reload: { XCTFail("Layout observation failed: \($0)") },
      streamSource: { sources.make() })
    try await eventually { sources.count == 1 }
    let pane: PaneContentID = "late-pane"
    try await waitForActivity(owner, 1)
    XCTAssertEqual(graph.terminalMetadata.unreadNotificationCount(for: "pane-b"), 1)
    await owner.addNotification("early", terminal: pane.rawValue, active: false)
    try await waitForActivity(owner, 2)
    XCTAssertNil(graph.workspaceStore.workspace(containingPaneContentID: pane))

    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/owner")
      .plan(from: rows)
    let peer = WorkspaceStore(
      restoredWorkspaces: try XCTUnwrap(AppShellRestorer.restoredWorkspaceRecords(from: plan)),
      selectedWorkspaceID: graph.workspaceStore.selectedWorkspaceID)
    XCTAssertEqual(peer.selectedTabStore.createLocalTerminalPane(paneID: pane), .created(pane))
    let peerRows = try SessionSnapshotProjection().snapshot(
      from: peer, selectedWindowID: SessionRestoreFixture.windowID, now: rows.updatedAt)
    sources.continuations[0].yield(
      StreamFixtures.snapshot(
        identity: owner.identity, rows: peerRows, sequence: 1, revision: "peer"))
    for _ in 0..<200 {
      if graph.workspaceStore.workspace(containingPaneContentID: pane) != nil { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let surface = try XCTUnwrap(graph.selectedSurface())
    let tab = try XCTUnwrap(surface.tabID(for: pane))
    XCTAssertEqual(surface.controller.tab(tab)?.showsNotificationBadge, true)
    XCTAssertEqual(
      graph.terminalRuntimeRegistry.debugSnapshot(for: pane)?.notificationMetadata.unreadCount, 1)

    await owner.addNotification("next-refresh", terminal: "pane-b")
    try await waitForActivity(owner, 3)
    XCTAssertEqual(
      graph.terminalRuntimeRegistry.debugSnapshot(for: pane)?.notificationMetadata.unreadCount, 1)
  }

  private func waitForActivity(_ owner: OwnerPaneService, _ count: Int) async throws {
    for _ in 0..<200 {
      if await owner.activityWaits >= count { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Activity observer did not reach wait \(count)")
  }

  func testHiddenWorkspaceCWDAndShellIntegrationMetadataUpdateOwnerStore() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let adapter = RecordingMetadataTerminalRuntimeAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/tmp/ibudo-metadata",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let hiddenStore = runtime.selectedWorkspaceTabStore
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let selectedStore = runtime.selectedWorkspaceTabStore

    adapter.emitMetadata("pane-1", .workingDirectory(directory.path))
    adapter.emitMetadata("pane-1", .shellIntegrationStatus(.injected))

    XCTAssertEqual(hiddenStore.terminalMetadataSnapshot(for: "pane-1")?.reportedCWD, directory.path)
    XCTAssertEqual(
      hiddenStore.terminalMetadataSnapshot(for: "pane-1")?.shellIntegrationStatus,
      .injected
    )
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.metadataSnapshot(for: "pane-1")?.reportedCWD,
      directory.path
    )
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.metadataSnapshot(for: "pane-1")?.shellIntegrationStatus,
      .injected
    )
    XCTAssertNil(selectedStore.terminalMetadataSnapshot(for: "pane-1")?.reportedCWD)
  }
}

@MainActor
private final class TerminalMetadataCoordinatorHarness {
  let store: WorkspaceTabStore
  let registry: TerminalRuntimeRegistry
  let scheduler: TerminalMetadataTestScheduler
  let coordinator: TerminalMetadataCoordinator
  let activityEventStore: ActivityEventStore?
  private let traceCollector = TerminalMetadataTraceCollector()
  private let invalidationCollector = TerminalMetadataInvalidationCollector()

  var traceEvents: [TerminalRuntimeTraceEvent] {
    traceCollector.events
  }

  var invalidationCount: Int {
    invalidationCollector.count
  }

  static func make(
    includeActivityStore: Bool = false,
    preparedState: TerminalRuntimeState = .running,
    paneKind: PaneKind = .terminal,
    onSessionMetadataChanged: @escaping () -> Void = {}
  ) throws -> TerminalMetadataCoordinatorHarness {
    try TerminalMetadataCoordinatorHarness(
      includeActivityStore: includeActivityStore,
      preparedState: preparedState,
      paneKind: paneKind,
      onSessionMetadataChanged: onSessionMetadataChanged
    )
  }

  init(
    includeActivityStore: Bool,
    preparedState: TerminalRuntimeState,
    paneKind: PaneKind,
    onSessionMetadataChanged: @escaping () -> Void
  ) throws {
    store = Self.makeStore(paneKind: paneKind)
    let adapter = RecordingMetadataTerminalRuntimeAdapter(preparedState: preparedState)
    registry = TerminalRuntimeRegistry(adapter: adapter)
    scheduler = TerminalMetadataTestScheduler()
    activityEventStore =
      includeActivityStore
      ? ActivityEventStore(database: try StorageTestFixture.migratedDatabase())
      : nil
    let tab = try XCTUnwrap(store.tabs.first)
    let pane = try XCTUnwrap(tab.paneContents.first)
    if pane.kind == .terminal {
      _ = registry.prepareLocalTerminal(
        LocalTerminalLaunchRequest(
          workspaceTabID: tab.id,
          paneContentID: pane.id,
          paneIndex: pane.displayIndex,
          requestedCWD: pane.terminalContext?.requestedCWD ?? "/tmp/ibudo-metadata"
        )
      )
    } else if pane.kind == .sshTerminal {
      _ = registry.prepareSSHTerminal(
        SSHTerminalPreparationRequest(
          workspaceTabID: tab.id,
          paneContentID: pane.id,
          paneIndex: pane.displayIndex,
          launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod"),
          argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["prod"])
        )
      )
    }
    coordinator = TerminalMetadataCoordinator(
      workspaceTabStore: store,
      terminalRuntimeRegistry: registry,
      traceRecorder: { [traceCollector] event in traceCollector.append(event) },
      activityEventStore: activityEventStore,
      scheduler: scheduler,
      onSessionMetadataChanged: onSessionMetadataChanged,
      onProjectionInvalidated: { [invalidationCollector] in
        invalidationCollector.append()
      }
    )
  }

  private static func makeStore(paneKind: PaneKind) -> WorkspaceTabStore {
    guard paneKind != .terminal else {
      return WorkspaceTabStore(
        idGenerator: .deterministic(prefix: "tab"),
        defaultTerminalCWD: "/tmp/ibudo-metadata"
      )
    }
    let now = Date(timeIntervalSince1970: 1)
    let pane =
      paneKind == .sshTerminal
      ? PaneContentRecord(
        id: "pane-1",
        displayIndex: 1,
        kind: paneKind,
        sshTerminalContext: SSHTerminalPaneContext(launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod")),
        fallbackTitle: "ssh prod"
      )
      : PaneContentRecord(
        id: "pane-1",
        displayIndex: 1,
        kind: paneKind,
        fallbackTitle: "Browser"
      )
    let tab = WorkspaceTabRecord(
      id: "tab-1",
      displayIndex: 1,
      fallbackTitle: "Tab 1",
      layoutState: .initial(slotID: "slot-1", paneContentID: "pane-1", now: now),
      paneContents: [pane],
      focusState: WorkspaceTabFocusState(selectedPaneContentID: "pane-1"),
      createdAt: now,
      updatedAt: now
    )
    return WorkspaceTabStore(
      restoredTabs: [tab],
      selectedTabID: tab.id,
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/tmp/ibudo-metadata"
    )
  }

  func addSecondTerminalPane() throws -> WorkspaceTabID {
    let tabID = try XCTUnwrap(store.tabs.first?.id)
    let now = Date()
    let secondPane = PaneContentRecord(
      id: "pane-2",
      displayIndex: 2,
      kind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: "/tmp/ibudo-metadata"),
      fallbackTitle: "Terminal"
    )
    _ = store.createLocalTerminalPane(in: tabID, paneID: "pane-2", now: now)
    _ = store.replacePaneContent("pane-2", with: secondPane, in: tabID, now: now)
    _ = store.applyBonsplitLayoutSnapshot(
      WorkspaceTabLayoutState(
        root: .split(
          SerializedSplitLayoutBranch(
            id: "split-1",
            axis: .horizontal,
            ratio: 0.5,
            first: .leaf(slotID: "slot-1"),
            second: .leaf(slotID: "slot-2")
          )),
        selectedSlotID: "slot-2",
        slotRecords: [
          PaneSlotRecord(
            id: "slot-1",
            contentIDs: ["pane-1"],
            selectedContentID: "pane-1",
            createdAt: now,
            updatedAt: now
          ),
          PaneSlotRecord(
            id: "slot-2",
            contentIDs: ["pane-2"],
            selectedContentID: "pane-2",
            createdAt: now,
            updatedAt: now
          ),
        ]
      ),
      to: tabID,
      now: now
    )
    return tabID
  }
}

@MainActor
private final class TerminalMetadataChangeCollector {
  private(set) var count = 0

  func append() {
    count += 1
  }

  func reset() {
    count = 0
  }
}

@MainActor
private final class TerminalMetadataTraceCollector {
  private(set) var events: [TerminalRuntimeTraceEvent] = []

  func append(_ event: TerminalRuntimeTraceEvent) {
    events.append(event)
  }
}

@MainActor
private final class TerminalMetadataInvalidationCollector {
  private(set) var count = 0

  func append() {
    count += 1
  }
}

@MainActor
private final class RecordingMetadataTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  TerminalMetadataReportingAdapter,
  SSHTerminalRuntimeAdapter
{
  private let preparedState: TerminalRuntimeState
  var metadataHandler: TerminalMetadataHandler?
  private var handles: Set<PaneContentID> = []
  private var hostViews: [PaneContentID: NSView] = [:]

  init(preparedState: TerminalRuntimeState = .running) {
    self.preparedState = preparedState
  }

  func emitMetadata(_ paneContentID: PaneContentID, _ signal: TerminalMetadataSignal) {
    metadataHandler?(paneContentID, signal)
  }

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    handles.insert(request.paneContentID)
    guard preparedState != .running else {
      return .running(request.paneContentID)
    }
    return .prepared(request.paneContentID, state: preparedState)
  }

  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    handles.insert(request.paneContentID)
    guard preparedState != .running else {
      return .running(request.paneContentID)
    }
    return .prepared(request.paneContentID, state: preparedState)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let hostView = hostViews[paneContentID] {
      return hostView
    }
    let hostView = NSView()
    hostViews[paneContentID] = hostView
    return hostView
  }

  func focus(_ paneContentID: PaneContentID) {}

  func blur(_ paneContentID: PaneContentID) {}

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    handles.remove(paneContentID)
    return .closed(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {
    handles.remove(paneContentID)
  }

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    guard handles.contains(paneContentID) else {
      return nil
    }
    return TerminalRuntimeDebugSnapshot(paneContentID: paneContentID, state: .running)
  }
}

private func temporaryDirectory() throws -> URL {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("ibudo-terminal-metadata-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  return directory
}
