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
  /// `NSApp` is nil until something asks for the shared application, which an app does at launch.
  override func setUp() async throws { _ = NSApplication.shared }

  func testAcceptedCWDUpdatesStoreRegistryAndTrace() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let metadataChanges = TerminalMetadataChangeCollector()
    let harness = try TerminalMetadataCoordinatorHarness.make(
      onSessionMetadataChanged: { [metadataChanges] in metadataChanges.append() }
    )

    harness.coordinator.applyServerMetadata(.init(terminal: ["pane-1": .init(cwd: directory.path)]))

    XCTAssertEqual(
      harness.store.terminalMetadataSnapshot(for: "pane-1")?.reportedCWD, directory.path)
    XCTAssertEqual(harness.registry.metadataSnapshot(for: "pane-1")?.reportedCWD, directory.path)
    XCTAssertEqual(metadataChanges.count, 0)
  }

  func testFolderChangeRefreshesTheNameOfAnUntitledTerminal() throws {
    let harness = try TerminalMetadataCoordinatorHarness.make()

    harness.coordinator.applyServerMetadata(.init(terminal: ["pane-1": .init(cwd: "/usr/local")]))

    XCTAssertEqual(harness.store.tabs.first?.actionContextTitle, "local")
    XCTAssertEqual(harness.invalidationCount, 1)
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
    XCTAssertEqual(metadataChanges.count, 0)
  }

  func testServerOwnedSSHTitleSignalDoesNotScheduleSessionWrite() throws {
    let metadataChanges = TerminalMetadataChangeCollector()
    let harness = try TerminalMetadataCoordinatorHarness.make(
      paneKind: .sshTerminal,
      onSessionMetadataChanged: { [metadataChanges] in metadataChanges.append() }
    )

    harness.coordinator.handle(.title("viewer title"), for: "pane-1")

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

    harness.coordinator.applyServerMetadata(.init(terminal: [
      "pane-1": .init(cwd: "/ignored", title: "server editor"),
    ]))

    XCTAssertEqual(
      harness.store.tabs.first?.paneContents.first?.sshTerminalContext?.titleMetadata.programTitle,
      "server editor")
    XCTAssertEqual(
      harness.registry.metadataSnapshot(for: "pane-1")?.titleMetadata.programTitle, "server editor")
    XCTAssertNil(harness.registry.metadataSnapshot(for: "pane-1")?.reportedCWD)
    XCTAssertEqual(metadataChanges.count, 1)
    harness.coordinator.applyServerMetadata(.init(terminal: ["pane-1": .init()]))
    XCTAssertEqual(harness.store.tabs.first?.paneContents.first?.effectiveTitle, "ssh prod")
  }

  func testServerTitleUpdatesDebugSnapshotPresentationSourceWithoutUserOverride() throws {
    let harness = try TerminalMetadataCoordinatorHarness.make()

    harness.coordinator.applyServerMetadata(.init(terminal: ["pane-1": .init(title: "program")]))

    let snapshot = try XCTUnwrap(harness.registry.debugSnapshot(for: "pane-1"))
    XCTAssertEqual(snapshot.titleMetadata.programTitle, "program")
    XCTAssertEqual(snapshot.titleSource, .program)
    XCTAssertEqual(snapshot.hasUserTitleOverride, false)
  }

  func testServerTitleAppliesForPendingSurfaceRuntime() throws {
    let harness = try TerminalMetadataCoordinatorHarness.make(preparedState: .pendingSurface)

    harness.coordinator.applyServerMetadata(.init(terminal: ["pane-1": .init(title: "program")]))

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

  func testTitlePolicyPreservesUserTitleOverrideWhileStoringProgramTitle() throws {
    let harness = try TerminalMetadataCoordinatorHarness.make()
    var pinned = try XCTUnwrap(harness.store.tabs.first?.paneContents.first)
    pinned.titleOverride = "Pinned"
    _ = harness.store.replacePaneContent(pinned.id, with: pinned, in: "tab-1")

    harness.coordinator.applyServerMetadata(.init(terminal: ["pane-1": .init(title: "program")]))

    let pane = try XCTUnwrap(harness.store.tabs.first?.paneContents.first)
    XCTAssertEqual(pane.effectiveTitle, "Pinned")
    XCTAssertEqual(pane.terminalContext?.titleMetadata.programTitle, "program")
    XCTAssertEqual(harness.registry.debugSnapshot(for: "pane-1")?.titleSource, .userOverride)
    XCTAssertEqual(harness.registry.debugSnapshot(for: "pane-1")?.hasUserTitleOverride, true)
  }

  func testTitleChangeAndEndInvalidateWorkspaceTabProjection() throws {
    let harness = try TerminalMetadataCoordinatorHarness.make()
    harness.coordinator.applyServerMetadata(.init(terminal: ["pane-1": .init(title: "program")]))
    XCTAssertEqual(harness.invalidationCount, 1)
    harness.coordinator.applyServerMetadata(.init(terminal: ["pane-1": .init()]))
    XCTAssertEqual(harness.invalidationCount, 2)
    XCTAssertEqual(harness.registry.debugSnapshot(for: "pane-1")?.titleSource, .fallback)
  }

  func testGhosttyDesktopNotificationsAreOnlyTraced() throws {
    let harness = try TerminalMetadataCoordinatorHarness.make(includeActivityStore: true)
    _ = harness.store.createTab()
    harness.coordinator.handle(
      .desktopNotification(TerminalDesktopNotificationReport(title: "Done", body: "Hidden")),
      for: "pane-1")

    XCTAssertEqual(harness.coordinator.unreadNotificationCount(for: "pane-1"), 0)
    XCTAssertTrue(try XCTUnwrap(harness.activityEventStore).recent(limit: 10).isEmpty)
  }

  func testProgressMetadataSurvivesPersistentSnapshotSync() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let harness = try TerminalMetadataCoordinatorHarness.make()

    harness.coordinator.handle(
      .progress(TerminalProgressMetadata(state: .set, percent: 42)),
      for: "pane-1"
    )
    harness.coordinator.applyServerMetadata(.init(terminal: ["pane-1": .init(cwd: directory.path)]))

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
    XCTAssertEqual(harness.registry.debugSnapshot(for: "pane-1")?.progressMetadata.percent, 50)
  }

  func testProgressReachesStatusStoreAndExpiresWithoutFurtherReports() async throws {
    let harness = try TerminalMetadataCoordinatorHarness.make(progressExpiry: .milliseconds(40))

    harness.coordinator.handle(
      .progress(TerminalProgressMetadata(state: .set, percent: 42)), for: "pane-1")

    XCTAssertEqual(
      harness.statusStore.status(for: "pane-1"),
      PaneStatus(
        indicator: .ring(percent: 42, tone: .accent), bar: .init(percent: 42, tone: .accent)))
    for _ in 0..<1000 where harness.statusStore.status(for: "pane-1") != .none {
      try await Task.sleep(for: .milliseconds(3))
    }
    XCTAssertEqual(harness.statusStore.status(for: "pane-1"), .none)
  }

  func testReleasedCoordinatorsExpiryLeavesTheReplacementsProgress() async throws {
    let harness = try TerminalMetadataCoordinatorHarness.make(progressExpiry: .milliseconds(20))
    harness.coordinator.handle(
      .progress(TerminalProgressMetadata(state: .set, percent: 42)), for: "pane-1")
    harness.coordinator.releasePaneStatus()

    let replacement = NSObject()
    let status = PaneStatus(indicator: .spinner)
    harness.statusStore.setProgress(status, for: "pane-1", owner: replacement)
    try await Task.sleep(for: .milliseconds(60))

    XCTAssertEqual(harness.statusStore.status(for: "pane-1"), status)
  }

  func testStateZeroClearsStatusImmediately() throws {
    let harness = try TerminalMetadataCoordinatorHarness.make(progressExpiry: .seconds(60))

    harness.coordinator.handle(
      .progress(TerminalProgressMetadata(state: .set, percent: 20)), for: "pane-1")
    XCTAssertEqual(harness.statusStore.status(for: "pane-1").bar?.percent, 20)

    harness.coordinator.handle(.progress(TerminalProgressMetadata(state: .none)), for: "pane-1")
    XCTAssertEqual(harness.statusStore.status(for: "pane-1"), .none)
  }

  func testProgramStatusRecordsMergeWithProgressAndClearWhenTheServerDropsThem() throws {
    let harness = try TerminalMetadataCoordinatorHarness.make(progressExpiry: .seconds(60))
    let working = ProgramStatusRecord(state: .working, progress: 60, updatedAt: 10)
    harness.coordinator.handle(
      .progress(TerminalProgressMetadata(state: .set, percent: 20)), for: "pane-1")

    harness.coordinator.applyServerMetadata(
      .init(programStatus: ["pane-1": [working], "unknown-pane": [working]]))
    XCTAssertEqual(harness.statusStore.status(for: "pane-1").bar?.percent, 60)
    XCTAssertEqual(harness.statusStore.records(for: "pane-1"), [working])
    XCTAssertTrue(harness.statusStore.records(for: "unknown-pane").isEmpty)

    let done = ProgramStatusRecord(state: .done, app: "make", updatedAt: 20)
    harness.coordinator.applyServerMetadata(.init(programStatus: ["pane-1": [done]]))
    XCTAssertEqual(harness.statusStore.status(for: "pane-1").indicator, .done)

    harness.coordinator.applyServerMetadata(.init())
    XCTAssertTrue(harness.statusStore.records(for: "pane-1").isEmpty)
    XCTAssertEqual(harness.statusStore.status(for: "pane-1").bar?.percent, 20)
  }

  func testFinishedPaneInFocusIsAcknowledgedWhileTheAppIsActiveAndLeftToTheServerToClear() async throws {
    let fixture = try await ProgramStatusFixture(isActive: true)
    defer { fixture.stop() }
    fixture.focusPane()

    fixture.finish(at: 100)
    try await fixture.waitForAcknowledgements(1)

    let acknowledgements = await fixture.owner.programStatusAcknowledgements
    XCTAssertEqual(acknowledgements, [.init(paneID: fixture.pane.rawValue, throughUpdatedAt: 100)])
    XCTAssertEqual(fixture.statuses.status(for: fixture.pane).indicator, .done)
    fixture.coordinator.applyServerMetadata(.init())
    XCTAssertNil(fixture.statuses.status(for: fixture.pane).indicator)
  }

  func testFinishedPaneWaitsForTheAppToBecomeActiveOrItsWindowToReturn() async throws {
    for shown in [
      NSApplication.didBecomeActiveNotification, NSWindow.didDeminiaturizeNotification,
      NSWindow.didBecomeKeyNotification,
    ] {
      let fixture = try await ProgramStatusFixture(isActive: false)
      defer { fixture.stop() }
      fixture.focusPane()
      fixture.finish(at: 100)
      fixture.finish(at: 200)

      fixture.isActive.value = true
      fixture.center.post(name: shown, object: nil)
      try await fixture.waitForAcknowledgements(1)

      let acknowledgements = await fixture.owner.programStatusAcknowledgements
      XCTAssertEqual(
        acknowledgements, [.init(paneID: fixture.pane.rawValue, throughUpdatedAt: 200)])
    }
  }

  func testFinishedPaneIsAcknowledgedWhenItGainsFocus() async throws {
    let fixture = try await ProgramStatusFixture(isActive: true)
    defer { fixture.stop() }
    fixture.finish(at: 100)
    fixture.finish(at: 200)

    fixture.focusPane()
    try await fixture.waitForAcknowledgements(1)

    let acknowledgements = await fixture.owner.programStatusAcknowledgements
    XCTAssertEqual(acknowledgements, [.init(paneID: fixture.pane.rawValue, throughUpdatedAt: 200)])
  }

  func testRequestedAcknowledgementReachesTheOwningCoordinatorOnly() async throws {
    let fixture = try await ProgramStatusFixture(isActive: false)
    defer { fixture.stop() }
    fixture.finish(at: 100)

    fixture.statuses.requestAcknowledgement(of: [fixture.pane, "someone-elses-pane"])
    try await fixture.waitForAcknowledgements(1)

    let acknowledgements = await fixture.owner.programStatusAcknowledgements
    XCTAssertEqual(acknowledgements, [.init(paneID: fixture.pane.rawValue, throughUpdatedAt: 100)])
  }

  func testFailedProgramStatusAcknowledgementLeavesTheRowAndRetriesOnTheNextTrigger() async throws {
    let fixture = try await ProgramStatusFixture(isActive: true)
    defer { fixture.stop() }
    await fixture.owner.refuseProgramStatusAcknowledgements()
    fixture.focusPane()
    fixture.finish(at: 100)
    for _ in 0..<500 where await !fixture.owner.methods.contains("terminal.acknowledge_program_status") {
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTAssertEqual(fixture.statuses.status(for: fixture.pane).indicator, .done)

    await fixture.owner.refuseProgramStatusAcknowledgements(false)
    for _ in 0..<500 where await fixture.owner.programStatusAcknowledgements.isEmpty {
      fixture.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
      try await Task.sleep(for: .milliseconds(5))
    }
    let acknowledgements = await fixture.owner.programStatusAcknowledgements
    XCTAssertEqual(acknowledgements.first, .init(paneID: fixture.pane.rawValue, throughUpdatedAt: 100))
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

    harness.coordinator.applyServerMetadata(.init(terminal: ["missing-pane": .init(cwd: "/tmp", title: "ignored")]))
    harness.coordinator.handle(.shellIntegrationStatus(.injected), for: "missing-pane")
    nonTerminalHarness.coordinator.applyServerMetadata(.init(terminal: [
      "pane-1": .init(cwd: "/tmp", title: "ignored"),
    ]))
    nonTerminalHarness.coordinator.handle(.shellIntegrationStatus(.injected), for: "pane-1")

    XCTAssertEqual(metadataChanges.count, 0)
  }

  func testCommandFinishedTracesDiagnosticsWithoutCommandText() throws {
    let harness = try TerminalMetadataCoordinatorHarness.make()

    harness.coordinator.handle(
      .commandFinished(TerminalCommandFinishedReport(exitCode: 7, durationNanos: 2_000_000)),
      for: "pane-1"
    )

    let event = try XCTUnwrap(harness.traceEvents.last)
    XCTAssertNil(event.metadataAttributes["terminal_command"])
  }

  func testCommandFinishedIsReportedPerPane() throws {
    var finished: [PaneContentID] = []
    let harness = try TerminalMetadataCoordinatorHarness.make(
      onCommandFinished: { finished.append($0) })
    let report = TerminalCommandFinishedReport(exitCode: 0, durationNanos: 1)

    harness.coordinator.handle(.commandFinished(report), for: "pane-1")

    XCTAssertEqual(finished, ["pane-1"])
  }

  func testServerCommandsFinishedCounterReportsEachRiseButNotTheFirstObservation() throws {
    var finished: [PaneContentID] = []
    let harness = try TerminalMetadataCoordinatorHarness.make(
      onCommandFinished: { finished.append($0) })

    harness.coordinator.applyServerMetadata(.init(terminal: ["pane-1": .init(commandsFinished: 4)]))
    XCTAssertEqual(finished, [])
    harness.coordinator.applyServerMetadata(.init(terminal: ["pane-1": .init(commandsFinished: 6)]))
    XCTAssertEqual(finished, ["pane-1"])
  }

  func testHiddenWorkspaceTitleMetadataUpdatesOwnerWithoutVisibleSync() throws {
    let adapter = RecordingMetadataTerminalRuntimeAdapter()
    var visibleSyncs: [(WorkspaceTabID, PaneContentID)] = []
    var invalidationCount = 0
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/tmp/ibudo-metadata",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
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

    runtime.terminalMetadataCoordinator.applyServerMetadata(.init(terminal: ["pane-1": .init(title: "hidden-vim")]))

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
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/tmp/ibudo-metadata",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let pane = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTab?.paneContents.first?.id)
    let owner = OwnerPaneService(rows: try SessionRestoreFixture.validTwoTabRows(), serverID: "local")
    let coordinator = runtime.terminalMetadataCoordinator
    coordinator.isAppActive = { true }
    let client = ServerServiceClient(transport: owner)
    runtime.restoreSelectedSessionFocus()
    XCTAssertEqual(runtime.terminalRuntimeRegistry.focusedPaneID, pane)
    await owner.addNotification("historical", terminal: pane.rawValue, active: false)
    coordinator.observeNotifications(
      service: ServerActivityService(client: client, owner: owner.identity),
      ownerID: owner.identity.serverID, workspaceStore: runtime.workspaceStore,
      isDisplayed: { true })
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
    XCTAssertEqual(surface.controller.tab(paneTab)?.statusGlyph, .needsYou)
    let attention = try XCTUnwrap(
      PaneStatusStore.shared.attentionItems.first { $0.paneID == pane })
    XCTAssertEqual(attention.level, .needsYou)
    XCTAssertEqual(attention.app, "Done")
    XCTAssertEqual(attention.message, "token=[redacted]")
    runtime.restoreSelectedSessionFocus()
    try await waitForActivity(owner, 5)
    XCTAssertEqual(coordinator.unreadNotificationCount(for: pane), 0)
    XCTAssertNil(surface.controller.tab(paneTab)?.statusGlyph)
    XCTAssertNil(PaneStatusStore.shared.attentionItems.first { $0.paneID == pane })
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
    XCTAssertNotNil(PaneStatusStore.shared.attentionItems.first { $0.paneID == latePane })
    _ = store.closePaneContent(latePane, in: store.selectedTabID)
    runtime.refreshActionContextProjectionWithoutCommandPaletteRefresh()
    XCTAssertNil(PaneStatusStore.shared.attentionItems.first { $0.paneID == latePane })

    let rows = try runtime.activityEventStore.recent(limit: 10)
    XCTAssertFalse(rows.contains { $0.draft.eventType == "terminal.notification" })
  }

  func testFailedAutomaticNotificationAcknowledgementRestoresBadge() async throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in }, defaultTerminalCWD: "/tmp/ibudo-metadata",
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingMetadataTerminalRuntimeAdapter() })
    let pane = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTab?.paneContents.first?.id)
    let owner = OwnerPaneService(rows: try SessionRestoreFixture.validTwoTabRows(), serverID: "local")
    await owner.refuseNotificationAcknowledgements()
    runtime.restoreSelectedSessionFocus()
    XCTAssertEqual(runtime.terminalRuntimeRegistry.focusedPaneID, pane)
    let coordinator = runtime.terminalMetadataCoordinator
    coordinator.isAppActive = { true }
    coordinator.observeNotifications(
      service: ServerActivityService(client: .init(transport: owner), owner: owner.identity),
      ownerID: owner.identity.serverID, workspaceStore: runtime.workspaceStore,
      isDisplayed: { true })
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
    defer {
      graph.retire()
      PaneStatusStore.shared.setNotification(nil, for: "pane-b")
      PaneStatusStore.shared.setNotification(nil, for: "late-pane")
    }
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
    XCTAssertEqual(surface.controller.tab(tab)?.statusGlyph, .needsYou)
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
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/tmp/ibudo-metadata",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let hiddenStore = runtime.selectedWorkspaceTabStore
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let selectedStore = runtime.selectedWorkspaceTabStore

    runtime.terminalMetadataCoordinator.applyServerMetadata(.init(terminal: ["pane-1": .init(cwd: directory.path)]))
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
  let coordinator: TerminalMetadataCoordinator
  let activityEventStore: InMemoryActivityEventSink?
  let statusStore = PaneStatusStore()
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
    progressExpiry: Duration = .seconds(60),
    onSessionMetadataChanged: @escaping () -> Void = {},
    onCommandFinished: @escaping (PaneContentID) -> Void = { _ in }
  ) throws -> TerminalMetadataCoordinatorHarness {
    try TerminalMetadataCoordinatorHarness(
      includeActivityStore: includeActivityStore,
      preparedState: preparedState,
      paneKind: paneKind,
      progressExpiry: progressExpiry,
      onSessionMetadataChanged: onSessionMetadataChanged,
      onCommandFinished: onCommandFinished
    )
  }

  init(
    includeActivityStore: Bool,
    preparedState: TerminalRuntimeState,
    paneKind: PaneKind,
    progressExpiry: Duration,
    onSessionMetadataChanged: @escaping () -> Void,
    onCommandFinished: @escaping (PaneContentID) -> Void
  ) throws {
    store = Self.makeStore(paneKind: paneKind)
    let adapter = RecordingMetadataTerminalRuntimeAdapter(preparedState: preparedState)
    registry = TerminalRuntimeRegistry(adapter: adapter)
    activityEventStore =
      includeActivityStore
      ? InMemoryActivityEventSink()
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
      _ = registry.prepareManagedSSHTerminal(
        ManagedSSHTerminalPreparationRequest(
          workspaceTabID: tab.id,
          paneContentID: pane.id,
          paneIndex: pane.displayIndex,
          launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod"),
          resource: managedSSHTestResource(for: pane.id),
          effectiveConfiguration: nil
        )
      )
    }
    coordinator = TerminalMetadataCoordinator(
      workspaceTabStore: store,
      terminalRuntimeRegistry: registry,
      traceRecorder: { [traceCollector] event in traceCollector.append(event) },
      activityEventStore: activityEventStore,
      paneStatusStore: statusStore,
      progressExpiry: progressExpiry,
      onSessionMetadataChanged: onSessionMetadataChanged,
      onProjectionInvalidated: { [invalidationCollector] in
        invalidationCollector.append()
      },
      onCommandFinished: onCommandFinished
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
}

/// A coordinator with its own status store, app-active flag and notification center, observing a
/// fake owner, over a real runtime whose first pane can be focused.
@MainActor
final class ProgramStatusFixture {
  final class Flag {
    var value: Bool

    init(_ value: Bool) { self.value = value }
  }

  let runtime: IbudoRuntime
  let owner: OwnerPaneService
  let statuses = PaneStatusStore()
  let center = NotificationCenter()
  let isActive: Flag
  let coordinator: TerminalMetadataCoordinator
  let pane: PaneContentID

  init(isActive: Bool) async throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in }, defaultTerminalCWD: "/tmp/ibudo-metadata",
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingMetadataTerminalRuntimeAdapter() })
    self.runtime = runtime
    owner = OwnerPaneService(rows: try SessionRestoreFixture.validTwoTabRows(), serverID: "local")
    pane = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTab?.paneContents.first?.id)
    let flag = Flag(isActive)
    self.isActive = flag
    coordinator = TerminalMetadataCoordinator(
      workspaceTabStore: runtime.selectedWorkspaceTabStore,
      terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
      paneStatusStore: statuses, isAppActive: { flag.value }, notificationCenter: center,
      paneOwnerProvider: { [runtime] in runtime.workspaceStore.workspace(containingPaneContentID: $0) },
      selectedWorkspaceTabStoreProvider: { [runtime] in runtime.selectedWorkspaceTabStore })
    coordinator.observeNotifications(
      service: ServerActivityService(client: .init(transport: owner), owner: owner.identity),
      ownerID: owner.identity.serverID, workspaceStore: runtime.workspaceStore,
      isDisplayed: { true })
  }

  func stop() { coordinator.stopObservingNotifications() }

  /// A second coordinator over the same panes and store, observing the same owner.
  func startCoordinator(replacing previous: TerminalMetadataCoordinator? = nil)
    -> TerminalMetadataCoordinator
  {
    let next = TerminalMetadataCoordinator(
      workspaceTabStore: runtime.selectedWorkspaceTabStore,
      terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
      paneStatusStore: statuses, isAppActive: { [isActive] in isActive.value },
      notificationCenter: center,
      paneOwnerProvider: { [runtime] in runtime.workspaceStore.workspace(containingPaneContentID: $0) },
      selectedWorkspaceTabStoreProvider: { [runtime] in runtime.selectedWorkspaceTabStore })
    next.observeNotifications(
      service: ServerActivityService(client: .init(transport: owner), owner: owner.identity),
      ownerID: owner.identity.serverID, workspaceStore: runtime.workspaceStore,
      isDisplayed: { true }, replacing: previous)
    return next
  }

  func focusPane() {
    runtime.restoreSelectedSessionFocus()
    XCTAssertEqual(runtime.terminalRuntimeRegistry.focusedPaneID, pane)
  }

  func finish(at updatedAt: Int64) {
    coordinator.applyServerMetadata(
      .init(programStatus: [pane.rawValue: [.init(state: .done, updatedAt: updatedAt)]]))
  }

  func waitForAcknowledgements(_ count: Int) async throws {
    for _ in 0..<500 {
      if await owner.programStatusAcknowledgements.count >= count { return }
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTFail("The owner never received \(count) program status acknowledgements")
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
  ManagedSSHTerminalRuntimeAdapter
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

  func prepareManagedSSH(
    _ request: ManagedSSHTerminalPreparationRequest, generation: SSHProcessGeneration
  ) -> TerminalAdapterPrepareResult {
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
