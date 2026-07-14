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

@MainActor
final class RuntimeLaunchBootstrapSessionRestoreTests: XCTestCase {
  func testRestorePlanSeedsWorkspaceStoreWithoutOverwritingSavedRows() throws {
    let harness = try Self.harness(restoreOnStartup: .lastSession)

    XCTAssertEqual(harness.plan.mode, .restored)
    XCTAssertEqual(harness.plan.selectedWorkspaceID?.rawValue, "workspace-main")
    XCTAssertEqual(harness.plan.workspaces.map(\.id.rawValue), ["base", "workspace-main"])
    XCTAssertEqual(harness.plan.workspaces.flatMap(\.tabs).map(\.id.rawValue), ["tab-a", "tab-b"])
    XCTAssertEqual(harness.runtime.workspaceStore.selectedWorkspaceID.rawValue, "workspace-main")
    XCTAssertEqual(
      harness.runtime.workspaceStore.workspaces.map(\.id.rawValue), ["base", "workspace-main"])
    XCTAssertEqual(harness.runtime.workspaceStore.workspaces.map(\.displayIndex), [1, 2])
    XCTAssertEqual(harness.runtime.workspaceStore.workspaces.map(\.name), ["base", "Feature"])
    XCTAssertEqual(harness.runtime.workspaceTabStore.selectedTabID.rawValue, "tab-b")
    XCTAssertEqual(harness.runtime.workspaceTabStore.tabs.map(\.id.rawValue), ["tab-b"])
    XCTAssertEqual(
      harness.runtime.workspaceTabStore.tabs.flatMap { $0.paneContents.map(\.id.rawValue) },
      ["pane-c"])
    XCTAssertEqual(
      harness.runtime.workspaceStore.workspaces[0].tabStore.tabs[0].paneContents.map(
        \.displayIndex),
      [1, 2])
    XCTAssertEqual(
      harness.runtime.workspaceStore.workspaces[0].tabStore.tabs[0].layoutState.slotRecords.map {
        $0.id.rawValue
      },
      ["stable-slot-a", "stable-slot-b"])
    XCTAssertEqual(
      harness.runtime.workspaceStore.workspaces[0].tabStore.tabs[0].focusState.focusHistory
        .map(\.rawValue),
      ["pane-a", "pane-b"])
    XCTAssertEqual(
      harness.runtime.workspaceStore.workspaces[0].tabStore.tabs[0].focusState
        .lastFocusedTerminalLikePaneContentID?.rawValue,
      "pane-b")
    XCTAssertEqual(harness.runtime.workspaceTabStore.tabs[0].sidebarState.activeMode, .git)
    XCTAssertEqual(harness.runtime.workspaceTabStore.tabs[0].sidebarState.isVisible, false)
    XCTAssertEqual(harness.runtime.workspaceTabStore.tabs[0].sidebarState.modeWidths[.git], 280)
    XCTAssertEqual(harness.runtime.paneOwner(for: "pane-c")?.workspaceID.rawValue, "workspace-main")
    XCTAssertEqual(harness.runtime.currentActionContext().workspace?.id.rawValue, "workspace-main")
    XCTAssertEqual(harness.runtime.currentActionContext().workspaceTab?.id.rawValue, "tab-b")
    XCTAssertEqual(
      harness.runtime.currentActionContext().keyboardOwnerPane?.id.rawValue, "pane-c")
    XCTAssertEqual(harness.runtime.currentActionContext().selectedPane?.id.rawValue, "pane-c")
    XCTAssertEqual(
      harness.runtime.currentActionContext().commandDeliveryTargetPane?.id.rawValue, "pane-c")
    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), harness.savedRows)
  }

  func testRestoredFilesSidebarReloadsLiveLocalRoot() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-restored-files-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = RestoreFileTreeLoader()
    let watcher = SessionRestoreRecordingFileWatchStarter()
    let savedRows = try Self.multiWorkspaceRowsWithFilesSidebar(
      panePayload: SessionRestoreFixture.panePayload(
        id: "pane-c",
        tabID: "tab-b",
        terminalContext: SessionRestoreFixture.terminalContext(requestedCWD: directory.path)
      )
    )
    let harness = try Self.harness(
      restoreOnStartup: .lastSession,
      savedRows: savedRows,
      localFileTreeLoader: { request in await loader.load(request) },
      localFileWatchStarter: { scope in await watcher.start(scope) }
    )

    let loadedRestoredRoot = await waitUntil {
      guard
        case .loaded(let listing, let identity) = harness.runtime.fileTreeRuntimeStore.model(
          for: "tab-b")?.state.directoryState
      else {
        return false
      }
      return identity.rootPath == directory.path && listing.entries.map(\.name) == ["restored.txt"]
    }

    XCTAssertTrue(loadedRestoredRoot)
    XCTAssertEqual(harness.runtime.workspaceTabStore.selectedTab?.sidebarState.activeMode, .files)
    XCTAssertEqual(harness.runtime.workspaceTabStore.selectedTab?.sidebarState.isVisible, true)
    XCTAssertEqual(
      harness.runtime.fileTreeRuntimeStore.model(for: "tab-b")?.state.rootContext?.rootPath,
      directory.path)
    guard
      case .loaded(let listing, let identity) = harness.runtime.fileTreeRuntimeStore.model(
        for: "tab-b")?.state.directoryState
    else {
      return XCTFail("Expected restored Files sidebar to load live root")
    }
    XCTAssertEqual(identity.rootPath, directory.path)
    XCTAssertEqual(listing.entries.map { $0.name }, ["restored.txt"])
    _ = await watcher.waitForStartedCount(1)
    let rootPaths = await loader.rootPaths()
    XCTAssertEqual(rootPaths, [directory.path, directory.path])
  }

  func testRestoredFilesSidebarRemoteContextIsUnavailableWithoutLocalListing() async throws {
    let loader = RestoreFileTreeLoader()
    let savedRows = try Self.multiWorkspaceRowsWithFilesSidebar(
      panePayload: SessionRestoreFixture.panePayload(
        id: "pane-c",
        tabID: "tab-b",
        kind: .sshTerminal,
        generatedTitle: "ssh prod",
        terminalContext: nil,
        sshTerminalContext: SessionRestoreFixture.sshTerminalContext(
          reportedRemoteCWD: RemoteLocation(authority: "prod", path: "/srv/app", trust: .reported)
        )
      )
    )
    let harness = try Self.harness(
      restoreOnStartup: .lastSession,
      savedRows: savedRows,
      localFileTreeLoader: { request in await loader.load(request) }
    )

    await harness.runtime.reconcileFileTreeRuntimes()

    XCTAssertEqual(
      harness.runtime.fileTreeRuntimeStore.model(for: "tab-b")?.state.directoryState,
      FileTreeDirectoryState.unavailable(.remoteUnavailable)
    )
    let rootPaths = await loader.rootPaths()
    XCTAssertEqual(rootPaths, [])
  }

  func testRestoredFilesSidebarMissingCWDShowsUnavailable() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-restored-missing-\(UUID().uuidString)", isDirectory: true)
    let savedRows = try Self.multiWorkspaceRowsWithFilesSidebar(
      panePayload: SessionRestoreFixture.panePayload(
        id: "pane-c",
        tabID: "tab-b",
        terminalContext: SessionRestoreFixture.terminalContext(requestedCWD: directory.path)
      )
    )
    let harness = try Self.harness(restoreOnStartup: .lastSession, savedRows: savedRows)

    await harness.runtime.reconcileFileTreeRuntimes()

    XCTAssertEqual(
      harness.runtime.fileTreeRuntimeStore.model(for: "tab-b")?.state.directoryState,
      FileTreeDirectoryState.unavailable(.missing)
    )
  }

  func testRestoredSelectedFilePreviewPaneBecomesKeyboardOwnerAfterRuntimeLaunch() throws {
    let savedRows = try Self.multiWorkspaceRowsWithSelectedFilePreviewAndLastTerminal()
    let harness = try Self.harness(restoreOnStartup: .lastSession, savedRows: savedRows)

    let context = harness.runtime.currentActionContext()

    XCTAssertEqual(context.keyboardOwnerPane?.id, "pane-preview")
    XCTAssertEqual(context.keyboardOwnerPane?.kind, .filePreview)
    XCTAssertEqual(context.selectedPane?.id, "pane-preview")
    XCTAssertEqual(context.deliveryTargetPane?.id, "pane-preview")
    XCTAssertEqual(context.lastTerminalLikePane?.id, "pane-last-terminal")
    XCTAssertNil(harness.runtime.terminalRuntimeRegistry.focusedPaneID)
    XCTAssertFalse(harness.adapter.focusedPaneIDs.contains("pane-last-terminal"))
    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), savedRows)

    let appliedAttributes = try harness.traceLines.attributes(
      named: "focus.transition.restore_applied")
    XCTAssertEqual(appliedAttributes["focus.reason"] as? String, "session_restore")
    XCTAssertEqual(appliedAttributes["focus.owner.restored"] as? String, "pane")
    XCTAssertEqual(appliedAttributes["pane.focused.id"] as? String, "pane-preview")
    XCTAssertEqual(appliedAttributes["pane.focused.kind"] as? String, "filePreview")
    XCTAssertEqual(appliedAttributes["route.pane_keyboard_focused"] as? Bool, true)
    XCTAssertEqual(appliedAttributes["route.terminal_focused"] as? Bool, false)
  }

  func testRestoredSelectedFilePreviewPaneStartsWatcherAfterRuntimeLaunch() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-restored-watch-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let fileURL = directory.appendingPathComponent("restored-preview.txt")
    try "Current restored preview".write(to: fileURL, atomically: true, encoding: .utf8)

    let savedRows = try Self.multiWorkspaceRowsWithFilePreview(fileURL: fileURL)
    let watcher = SessionRestoreRecordingFileWatchStarter()
    _ = try Self.harness(
      restoreOnStartup: .lastSession,
      savedRows: savedRows,
      localFileWatchStarter: { scope in await watcher.start(scope) }
    )

    let scopes = await watcher.waitForStartedCount(1)
    let scope = try XCTUnwrap(scopes.first)
    guard case .previewPane(let previewScope) = scope else {
      return XCTFail("Expected preview watch scope, got \(scope)")
    }
    XCTAssertEqual(previewScope.workspaceID, SessionRestoreFixture.workspaceID)
    XCTAssertEqual(previewScope.workspaceTabID, "tab-b")
    XCTAssertEqual(previewScope.paneID, "pane-preview")
    XCTAssertEqual(previewScope.context.location.path, fileURL.path)
    XCTAssertEqual(previewScope.recoveryRootPath, directory.path)
  }

  func testRestoredSelectedFilePreviewPaneReplaysBonsplitVisualKeyboardFocus() throws {
    let savedRows = try Self.multiWorkspaceRowsWithSelectedFilePreviewAndLastTerminal()
    let harness = try Self.harness(restoreOnStartup: .lastSession, savedRows: savedRows)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: harness.runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: harness.runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneKeyboardOwner: harness.runtime.paneKeyboardOwner(in:)
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let focusedPaneID = try XCTUnwrap(surface.paneID(for: "pane-preview"))

    XCTAssertEqual(surface.controller.keyboardFocusedPaneId, focusedPaneID)
  }

  func testRestoredSelectedTerminalPaneFocusesTerminalRuntime() throws {
    let harness = try Self.harness(restoreOnStartup: .lastSession)

    XCTAssertEqual(harness.runtime.currentActionContext().keyboardOwnerPane?.id, "pane-c")
    XCTAssertEqual(harness.runtime.currentActionContext().keyboardOwnerPane?.kind, .terminal)
    XCTAssertEqual(harness.runtime.terminalRuntimeRegistry.focusedPaneID, "pane-c")
    XCTAssertEqual(harness.adapter.focusedPaneIDs, ["pane-c"])
    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), harness.savedRows)

    let appliedAttributes = try harness.traceLines.attributes(
      named: "focus.transition.restore_applied")
    XCTAssertEqual(appliedAttributes["focus.reason"] as? String, "session_restore")
    XCTAssertEqual(appliedAttributes["focus.owner.restored"] as? String, "terminal")
    XCTAssertEqual(appliedAttributes["pane.focused.id"] as? String, "pane-c")
    XCTAssertEqual(appliedAttributes["route.terminal_focused"] as? Bool, true)
  }

  func testInvalidRestoreSelectedWorkspaceFallsBackToFreshRuntimeAndRecordsFailure() throws {
    var invalidPlan = try Self.plannedRestore(restoreOnStartup: .lastSession)
    invalidPlan.selectedWorkspaceID = "missing-workspace"
    let harness = try Self.harness(restoreOnStartup: .lastSession, planOverride: invalidPlan)

    XCTAssertEqual(harness.runtime.workspaceStore.selectedWorkspaceID.rawValue, "base")
    XCTAssertEqual(harness.runtime.workspaceStore.workspaces.map(\.id.rawValue), ["base"])
    XCTAssertEqual(harness.runtime.workspaceTabStore.tabs.map(\.id.rawValue), ["tab-1"])
    XCTAssertEqual(
      harness.runtime.workspaceTabStore.tabs.flatMap { $0.paneContents.map(\.id.rawValue) },
      ["pane-1"])
    XCTAssertEqual(harness.adapter.prepareRequests.map(\.paneContentID.rawValue), ["pane-1"])
    XCTAssertEqual(
      harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-1")?.state, .running)
    XCTAssertNil(harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-a"))
    XCTAssertNil(harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-b"))
    XCTAssertNil(harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-c"))
    XCTAssertTrue(harness.traceLines.contains("storage.session.restore_apply_failed"))
    XCTAssertTrue(harness.traceLines.contains("missing_selected_workspace"))
    let event = try XCTUnwrap(try harness.activityEventStore.recent(limit: 1).first?.draft)
    XCTAssertEqual(event.category, .storage)
    XCTAssertEqual(event.eventType, "storage.session.restore_apply.failed")
    XCTAssertEqual(event.status, .failed)
    XCTAssertEqual(event.diagnosticCode, "missing_selected_workspace")
    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), harness.savedRows)
  }

  func testRestoreApplicationRecordsApplyAndLaunchDiagnostics() throws {
    let harness = try Self.harness(restoreOnStartup: .lastSession)

    let applyRecord = try XCTUnwrap(
      harness.traceLines.records(named: "storage.session.restore_apply").first)
    XCTAssertTrue(applyRecord.contains(#""session.restore_mode":"restored""#))
    XCTAssertTrue(applyRecord.contains(#""session.selected_workspace_id":"workspace-main""#))
    XCTAssertTrue(applyRecord.contains(#""session.workspace_count":2"#))
    XCTAssertTrue(applyRecord.contains(#""session.workspace_tab_count":2"#))
    XCTAssertTrue(applyRecord.contains(#""session.pane_count":3"#))
    XCTAssertTrue(applyRecord.contains(#""session.restored_terminal_count":3"#))

    let launchRecords = harness.traceLines.records(named: "terminal.restore.launch")
    XCTAssertEqual(launchRecords.count, 3)
    XCTAssertTrue(launchRecords.contains { $0.contains(#""pane_content_id":"pane-c""#) })
    XCTAssertFalse(harness.traceLines.contains("raw-secret"))
    XCTAssertFalse(harness.traceLines.contains("SECRET_TOKEN"))
  }

  func testInvalidRestoredSSHContextRecordsSSHActivityWithoutLaunching() throws {
    let savedRows = try Self.multiWorkspaceRowsWithInvalidSSHTerminal()
    let harness = try Self.harness(restoreOnStartup: .lastSession, savedRows: savedRows)

    XCTAssertTrue(harness.adapter.sshPrepareRequests.isEmpty)
    let event = try XCTUnwrap(
      try harness.activityEventStore.recent(limit: 10).first {
        $0.draft.eventType == "ssh.restore.context.invalid"
      }?.draft)
    XCTAssertEqual(event.category, .ssh)
    XCTAssertEqual(event.context.paneID, "pane-ssh-invalid")
    XCTAssertEqual(event.context.paneKind, .sshTerminal)
    XCTAssertEqual(event.diagnosticCode, "invalid_ssh_terminal_context")
    XCTAssertTrue(event.metadata.isEmpty)
    XCTAssertFalse(harness.traceLines.contains("-bad"))
    XCTAssertFalse(harness.traceLines.contains(#""argv""#))
  }

  func testSQLiteInspectionHarnessPreservesWorkspaceRowsAfterRuntimeRestore() throws {
    let databaseURL = try Self.sqliteInspectionDatabaseURL()
    try? FileManager.default.removeItem(at: databaseURL)
    let database = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let sessionStore = SessionStore(database: database)
    let savedRows = try Self.inspectionRows()
    try sessionStore.replaceCurrentSession(savedRows, updatedAt: savedRows.updatedAt)

    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let plan = try planner.plan(from: savedRows, restoreOnStartup: .lastSession)
    let adapter = RecordingSessionRestoreTerminalAdapter()
    _ = try RuntimeLaunchBootstrap.runtime(
      configuration: Self.configuration(restoreOnStartup: .lastSession),
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      restorePlan: plan,
      sessionPersistenceScheduler: TestSessionPersistenceScheduler(),
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )

    let restoredRows = try sessionStore.currentSessionRows()
    XCTAssertEqual(plan.mode, .restored)
    XCTAssertEqual(restoredRows, savedRows)
    XCTAssertEqual(restoredRows.workspaces.map(\.id), ["base", "workspace-main"])
    XCTAssertEqual(restoredRows.windows.map(\.selectedWorkspaceID), ["workspace-main"])
    XCTAssertEqual(restoredRows.workspaceTabs.map(\.workspaceID), ["base", "workspace-main"])
    XCTAssertEqual(restoredRows.workspaceTabs.map(\.id), ["tab-a", "tab-b"])
    XCTAssertEqual(restoredRows.paneTabs.map(\.id), ["pane-a", "pane-b", "pane-c"])
    XCTAssertEqual(restoredRows.layoutSnapshots.map(\.workspaceTabID), ["tab-a", "tab-b"])
    XCTAssertEqual(
      adapter.prepareRequests.map(\.paneContentID),
      ["pane-a", "pane-b", "pane-c"]
    )
    XCTAssertEqual(Set(adapter.prepareRequests.map(\.requestedCWD)).count, 2)

    let summary = try DatabaseSummaryStore(database: database).summary(
      databaseURL: databaseURL,
      recoveryState: .opened
    )
    XCTAssertEqual(summary.rowCounts["session_windows"], 1)
    XCTAssertEqual(summary.rowCounts["session_workspaces"], 2)
    XCTAssertEqual(summary.rowCounts["session_workspace_tabs"], 2)
    XCTAssertEqual(summary.rowCounts["session_pane_tabs"], 3)
    XCTAssertEqual(summary.rowCounts["session_layout_snapshots"], 2)
  }

  func testRestoredPlanPreparesFreshLocalTerminalHandlesForAllRestoredWorkspaces() throws {
    let harness = try Self.harness(restoreOnStartup: .lastSession)

    XCTAssertEqual(
      harness.adapter.prepareRequests.map(\.paneContentID), ["pane-a", "pane-b", "pane-c"])
    XCTAssertEqual(
      harness.adapter.prepareRequests.map(\.workspaceTabID), ["tab-a", "tab-a", "tab-b"])
    XCTAssertEqual(
      harness.adapter.prepareRequests.map(\.requestedCWD),
      [
        "/Users/example", "/Users/example", "/Users/example",
      ])
    XCTAssertEqual(
      harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-a")?.state, .running)
    XCTAssertEqual(
      harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-b")?.state, .running)
    XCTAssertEqual(
      harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-c")?.state, .running)
    XCTAssertEqual(
      harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-c")?.environmentKeys
        .sorted(),
      [
        "IBUDO_PANE_ID",
        "IBUDO_PANE_INDEX",
        "IBUDO_WORKSPACE_TAB_ID",
      ])
    XCTAssertTrue(harness.traceLines.contains("terminal.lifecycle.surface_created"))
    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), harness.savedRows)
  }

  func testRestoredPlanPreparesFreshSSHTerminalHandlesSeparatelyFromLocalTerminals() throws {
    let savedRows = try Self.multiWorkspaceRowsWithSSHTerminal()
    let harness = try Self.harness(restoreOnStartup: .lastSession, savedRows: savedRows)

    XCTAssertEqual(harness.adapter.prepareRequests.map(\.paneContentID), ["pane-a", "pane-b"])
    XCTAssertEqual(harness.adapter.sshPrepareRequests.map(\.paneContentID), ["pane-ssh"])
    XCTAssertEqual(harness.adapter.sshPrepareRequests.map(\.workspaceTabID), ["tab-b"])
    XCTAssertEqual(harness.adapter.sshPrepareRequests.first?.hostIntent.rawHost, "prod")
    XCTAssertEqual(harness.adapter.sshPrepareRequests.first?.argv.arguments, ["prod"])
    XCTAssertEqual(
      harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-ssh")?.state,
      .running)
    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), savedRows)
  }

  func testRestoredFilePreviewPaneLoadsCurrentLocalStateWithoutTerminalLaunch() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-session-preview-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let fileURL = directory.appendingPathComponent("restored-preview.txt")
    try "Current restored preview".write(to: fileURL, atomically: true, encoding: .utf8)

    let savedRows = try Self.multiWorkspaceRowsWithFilePreview(fileURL: fileURL)
    let harness = try Self.harness(restoreOnStartup: .lastSession, savedRows: savedRows)

    XCTAssertEqual(harness.adapter.prepareRequests.map(\.paneContentID), ["pane-a", "pane-b"])
    XCTAssertTrue(harness.adapter.sshPrepareRequests.isEmpty)
    XCTAssertNil(harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-preview"))
    XCTAssertEqual(
      harness.runtime.paneOwner(for: "pane-preview")?.workspaceID,
      SessionRestoreFixture.workspaceID
    )

    await harness.runtime.reconcileFilePreviewRuntimes()

    let model = try XCTUnwrap(harness.runtime.filePreviewRuntimeStore.model(for: "pane-preview"))
    XCTAssertEqual(model.context.location.path, fileURL.path)
    XCTAssertEqual(model.state.resolution?.detectedType, .text)
    let snapshot = try SessionSnapshotProjection().snapshot(
      from: harness.runtime.workspaceStore,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 2)
    )
    let previewPayload = try XCTUnwrap(
      snapshot.paneTabs.first { $0.id == "pane-preview" }?.payload
    )
    let payload = try projectionDecoder().decode(
      SessionPanePayloadV1.self,
      from: Data(previewPayload.utf8)
    )
    XCTAssertEqual(payload.filePreviewContext?.metadata?.detectedType, .text)
    XCTAssertEqual(payload.filePreviewContext?.metadata?.displayName, "restored-preview.txt")
    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), savedRows)
  }

  func testRestoredBrowserPaneStaysNativeWithoutTerminalLaunch() throws {
    let savedRows = try Self.multiWorkspaceRowsWithBrowser()
    let harness = try Self.harness(restoreOnStartup: .lastSession, savedRows: savedRows)

    XCTAssertEqual(harness.adapter.prepareRequests.map(\.paneContentID), ["pane-a", "pane-b"])
    XCTAssertTrue(harness.adapter.sshPrepareRequests.isEmpty)
    XCTAssertNil(harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-browser"))
    XCTAssertEqual(
      harness.runtime.paneOwner(for: "pane-browser")?.workspaceID,
      SessionRestoreFixture.workspaceID
    )
    XCTAssertEqual(
      harness.runtime.workspaceStore.workspaces[1].tabStore.tabs[0].paneContents[0].kind,
      .browser
    )
    XCTAssertEqual(
      harness.runtime.workspaceStore.workspaces[1].tabStore.tabs[0].paneContents[0]
        .browserContext?.currentURL?.absoluteString,
      "https://example.com/docs"
    )
    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), savedRows)
  }

  func testRestoredInvalidBrowserPaneRecordsRecoverableFailureWithoutTerminalLaunch() throws {
    let savedRows = try Self.multiWorkspaceRowsWithInvalidBrowser()
    let harness = try Self.harness(restoreOnStartup: .lastSession, savedRows: savedRows)

    XCTAssertEqual(harness.adapter.prepareRequests.map(\.paneContentID), ["pane-a", "pane-b"])
    XCTAssertTrue(harness.adapter.sshPrepareRequests.isEmpty)
    let pane = try XCTUnwrap(
      harness.runtime.workspaceStore.workspaces[1].tabStore.tabs[0].paneContents.first
    )
    XCTAssertEqual(pane.id.rawValue, "pane-browser-invalid")
    XCTAssertEqual(pane.kind, .browser)
    XCTAssertEqual(pane.browserContext?.lastError?.code, "invalid_browser_context")
    XCTAssertNil(harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-browser-invalid"))
  }

  func testLoadedFilePreviewMetadataWritesDurableSessionPayloadWithoutUnrelatedAction() async throws
  {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-session-preview-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let fileURL = directory.appendingPathComponent("durable-preview.txt")
    try "Durable restored preview".write(to: fileURL, atomically: true, encoding: .utf8)

    let savedRows = try Self.multiWorkspaceRowsWithFilePreview(fileURL: fileURL)
    let harness = try Self.harness(restoreOnStartup: .lastSession, savedRows: savedRows)

    await harness.runtime.reconcileFilePreviewRuntimes()
    harness.scheduler.runScheduled()

    let rows = try harness.sessionStore.currentSessionRows()
    let previewPayload = try XCTUnwrap(
      rows.paneTabs.first { $0.id == "pane-preview" }?.payload
    )
    let payload = try projectionDecoder().decode(
      SessionPanePayloadV1.self,
      from: Data(previewPayload.utf8)
    )
    XCTAssertEqual(payload.filePreviewContext?.metadata?.detectedType, .text)
    XCTAssertEqual(payload.filePreviewContext?.metadata?.displayName, "durable-preview.txt")
    XCTAssertTrue(
      harness.traceLines.records(named: "storage.session.write").contains {
        $0.contains(#""reason":"file_preview.metadata""#)
      }
    )
  }

  func testRestoredSSHLaunchFailureRecordsSSHActivityWithoutRawArgv() throws {
    let savedRows = try Self.multiWorkspaceRowsWithSSHTerminal()
    let harness = try Self.harness(
      restoreOnStartup: .lastSession,
      savedRows: savedRows,
      failedSSHTerminalPaneIDs: ["pane-ssh"]
    )

    XCTAssertEqual(harness.adapter.sshPrepareRequests.map(\.paneContentID), ["pane-ssh"])
    XCTAssertEqual(
      harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-ssh")?.state,
      .failed)
    XCTAssertTrue(
      harness.traceLines.records(named: "ssh.restore.launch_failed").contains {
        $0.contains(#""pane_content_id":"pane-ssh""#)
          && $0.contains(#""diagnostic.code":"terminalRuntimeUnavailable""#)
      })
    XCTAssertFalse(harness.traceLines.contains(#""argv""#))

    let event = try XCTUnwrap(
      try harness.activityEventStore.recent(limit: 10).first {
        $0.draft.eventType == "ssh.restore.launch.failed"
      }?.draft)
    XCTAssertEqual(event.category, .ssh)
    XCTAssertEqual(event.context.paneID, "pane-ssh")
    XCTAssertEqual(event.context.paneKind, .sshTerminal)
    XCTAssertEqual(event.diagnosticCode, "terminalRuntimeUnavailable")
    XCTAssertTrue(event.metadata.isEmpty)
  }

  func testInvalidRestoredSSHContextDoesNotProduceLocalTerminalLaunchRequest() throws {
    let savedRows = try Self.multiWorkspaceRowsWithInvalidSSHTerminal()
    let harness = try Self.harness(restoreOnStartup: .lastSession, savedRows: savedRows)

    XCTAssertEqual(harness.adapter.prepareRequests.map(\.paneContentID), ["pane-a", "pane-b"])
    XCTAssertTrue(harness.adapter.sshPrepareRequests.isEmpty)
    XCTAssertNil(harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-ssh-invalid"))
    XCTAssertEqual(
      harness.runtime.paneOwner(for: "pane-ssh-invalid")?.workspaceID,
      SessionRestoreFixture.workspaceID
    )
    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), savedRows)
  }

  func testRestoredTerminalLaunchRequestUsesOnlyRevalidatedEnvironment() throws {
    let harness = try Self.harness(restoreOnStartup: .lastSession)
    let request = try XCTUnwrap(
      harness.adapter.prepareRequests.first { $0.paneContentID == "pane-c" }
    )

    XCTAssertEqual(request.profileID, "profile-restored")
    XCTAssertEqual(request.environment["IBUDO_WORKSPACE_TAB_ID"], "tab-b")
    XCTAssertNil(request.environment["CUSTOM_VALUE"])
    XCTAssertNil(request.environment["SAFE_FLAG"])
    XCTAssertNil(request.environment["SECRET_TOKEN"])
    XCTAssertNil(request.environment["PATH"])
    XCTAssertNil(request.environment["SHELL"])
    XCTAssertNil(request.environment["IBUDO_SOCKET_PATH"])
    XCTAssertNil(
      harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-c")?.environmentKeys
        .first { $0 == "SECRET_TOKEN" })
    XCTAssertFalse(harness.traceLines.contains("SECRET_TOKEN"))
    XCTAssertFalse(harness.traceLines.contains("raw-secret"))
    XCTAssertFalse(harness.traceLines.contains("persisted-secret"))
    XCTAssertFalse(harness.traceLines.contains("IBUDO_SOCKET_PATH"))
  }

  func testRestoredTerminalLaunchFailureKeepsPaneAndRedactsDiagnostics() throws {
    let harness = try Self.harness(
      restoreOnStartup: .lastSession,
      failedTerminalPaneIDs: ["pane-c"]
    )

    XCTAssertEqual(
      harness.runtime.paneOwner(for: "pane-c")?.workspaceID, SessionRestoreFixture.workspaceID)
    XCTAssertEqual(
      harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-c")?.state, .failed)
    XCTAssertEqual(
      harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-c")?.failureCode,
      .terminalRuntimeUnavailable)
    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), harness.savedRows)

    let event = try XCTUnwrap(try harness.activityEventStore.recent(limit: 1).first?.draft)
    XCTAssertEqual(event.eventType, "terminal.restore.launch.failed")
    XCTAssertEqual(event.context.paneID, "pane-c")
    XCTAssertNil(event.metadata["environment"])
    XCTAssertNil(event.metadata["SECRET_TOKEN"])
    XCTAssertFalse(harness.traceLines.contains("raw-secret"))
    XCTAssertTrue(harness.traceLines.contains("terminal.restore.launch_failed"))
  }

  func testRecoveredDefaultPlanBuildsRecoveredRuntimeAndPreparesOnlyFreshDefaultTerminals() throws {
    let recoveredPaneID = PaneContentID("recovered-pane")
    let recoveredTabID = WorkspaceTabID("recovered-tab")
    let recoveredPlan = SessionRestorePlan(
      mode: .recoveredDefault,
      window: nil,
      selectedWorkspaceID: WorkspaceStore.defaultWorkspaceID,
      workspaces: [
        RestoredSessionWorkspace(
          id: WorkspaceStore.defaultWorkspaceID,
          displayIndex: 1,
          name: "base",
          isDefault: true,
          selectedTabID: recoveredTabID,
          tabs: [
            WorkspaceTabRecord(
              id: recoveredTabID,
              displayIndex: 1,
              fallbackTitle: "Recovered",
              layoutState: SessionRestoreFixture.layoutState(
                paneIDs: [recoveredPaneID],
                slotIDs: ["recovered-slot"]
              ),
              paneContents: [
                PaneContentRecord(
                  id: recoveredPaneID,
                  displayIndex: 1,
                  kind: .terminal,
                  terminalContext: SessionRestoreFixture.terminalContext(
                    requestedCWD: "/Users/example"
                  ),
                  fallbackTitle: "Recovered Terminal"
                )
              ],
              focusState: WorkspaceTabFocusState(
                selectedPaneContentID: recoveredPaneID,
                lastFocusedTerminalLikePaneContentID: recoveredPaneID,
                focusHistory: [recoveredPaneID]
              ),
              createdAt: SessionRestoreFixture.now,
              updatedAt: SessionRestoreFixture.now
            )
          ],
          warnings: [
            SessionRestoreWarning(
              code: "invalid_session_rows",
              message: "Recovered default workspace",
              recordID: nil
            )
          ],
          createdAt: SessionRestoreFixture.now,
          updatedAt: SessionRestoreFixture.now
        )
      ],
      restoredTerminalPaneIDs: [],
      restoredSSHTerminalPaneIDs: [],
      warnings: [],
      preservesExistingRowsOnFreshStartup: true
    )
    let harness = try Self.harness(restoreOnStartup: .lastSession, planOverride: recoveredPlan)

    XCTAssertEqual(
      harness.runtime.workspaceStore.selectedWorkspaceID, WorkspaceStore.defaultWorkspaceID)
    XCTAssertEqual(harness.runtime.workspaceTabStore.selectedTabID, recoveredTabID)
    XCTAssertEqual(harness.runtime.workspaceTabStore.tabs.map(\.id), [recoveredTabID])
    XCTAssertEqual(
      harness.runtime.workspaceTabStore.tabs.flatMap { $0.paneContents.map(\.id) },
      [recoveredPaneID])
    XCTAssertEqual(harness.adapter.prepareRequests.map(\.paneContentID), [recoveredPaneID])
    XCTAssertEqual(
      harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: recoveredPaneID)?.state,
      .running)
    XCTAssertNil(harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-a"))
    XCTAssertNil(harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-b"))
    XCTAssertNil(harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-c"))
    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), harness.savedRows)
  }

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
    XCTAssertTrue(harness.traceLines.contains("restore_applying"))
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

  func testEmptyRestoreModePreservesRowsUntilDurableAction() throws {
    let harness = try Self.harness(restoreOnStartup: .empty)

    XCTAssertEqual(harness.plan.mode, .disabled)

    harness.runtime.sessionPersistenceCoordinator?.writeNow(reason: "window.metadata")
    harness.runtime.sessionPersistenceCoordinator?.flushForAppTermination()

    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), harness.savedRows)

    try harness.dispatchSuccessfulDurableAction()

    let rows = try harness.sessionStore.currentSessionRows()
    XCTAssertEqual(rows.workspaceTabs.map(\.id), ["tab-1", "tab-2"])
    XCTAssertNotEqual(rows, harness.savedRows)
  }

  private static func harness(
    restoreOnStartup: IbudoConfig.RestoreOnStartup,
    savedRows: SessionRowSnapshot? = nil,
    planOverride: SessionRestorePlan? = nil,
    failedTerminalPaneIDs: Set<PaneContentID> = [],
    failedSSHTerminalPaneIDs: Set<PaneContentID> = [],
    terminalMetadataSignalsDuringPrepare: [TerminalMetadataSignal] = [],
    restoreApplicationCoordinatorHook: (@MainActor (SessionPersistenceCoordinator) -> Void)? = nil,
    localFileTreeLoader: LocalFileTreeRuntimeLoader? = nil,
    localFileWatchStarter: LocalFileWatchStarter? = nil
  ) throws -> SessionRestoreHarness {
    let database = try StorageTestFixture.migratedDatabase()
    let sessionStore = SessionStore(database: database)
    let savedRows = try savedRows ?? Self.multiWorkspaceRows()
    try sessionStore.replaceCurrentSession(savedRows, updatedAt: savedRows.updatedAt)

    let plannedRestore = try Self.plannedRestore(
      restoreOnStartup: restoreOnStartup,
      rows: try sessionStore.currentSessionRows()
    )
    let plan = planOverride ?? plannedRestore
    let adapter = RecordingSessionRestoreTerminalAdapter()
    adapter.failedPaneIDs = failedTerminalPaneIDs
    adapter.failedSSHPaneIDs = failedSSHTerminalPaneIDs
    adapter.metadataSignalsDuringPrepare = terminalMetadataSignalsDuringPrepare
    let scheduler = TestSessionPersistenceScheduler()
    let traceLines = TraceLineSink()
    let activityEventStore = ActivityEventStore(database: database)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: Self.configuration(restoreOnStartup: restoreOnStartup),
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue),
      activityEventStore: activityEventStore,
      copyToPasteboard: { _ in },
      restorePlan: plan,
      sessionPersistenceScheduler: scheduler,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      restoreApplicationCoordinatorHook: restoreApplicationCoordinatorHook,
      localFileTreeLoader: localFileTreeLoader,
      localFileWatchStarter: localFileWatchStarter
    )
    return SessionRestoreHarness(
      runtime: runtime,
      sessionStore: sessionStore,
      savedRows: savedRows,
      plan: plan,
      adapter: adapter,
      scheduler: scheduler,
      traceLines: traceLines,
      activityEventStore: activityEventStore
    )
  }

  private static func plannedRestore(
    restoreOnStartup: IbudoConfig.RestoreOnStartup,
    rows: SessionRowSnapshot? = nil
  ) throws -> SessionRestorePlan {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    return try planner.plan(
      from: rows ?? Self.multiWorkspaceRows(),
      restoreOnStartup: restoreOnStartup
    )
  }

  private static func configuration(
    restoreOnStartup: IbudoConfig.RestoreOnStartup
  ) -> ConfigurationBootstrapResult {
    var config = IbudoConfig.defaults
    config.session.restoreOnStartup = restoreOnStartup
    return ConfigurationBootstrapResult(
      config: config,
      keymap: IbudoKeymap(bindings: []),
      paths: ConfigurationPaths(
        configURL: URL(fileURLWithPath: "/tmp/ibudo-config.toml"),
        keymapURL: URL(fileURLWithPath: "/tmp/ibudo-keymap.jsonc")
      ),
      createdFiles: [],
      configState: .loaded,
      keymapState: .loaded,
      diagnostics: []
    )
  }

  private static func multiWorkspaceRows() throws -> SessionRowSnapshot {
    let baseWorkspaceID = WorkspaceStore.defaultWorkspaceID
    let restoredWorkspaceID = SessionRestoreFixture.workspaceID
    let tabA = WorkspaceTabID("tab-a")
    let tabB = WorkspaceTabID("tab-b")
    let paneA = PaneContentID("pane-a")
    let paneB = PaneContentID("pane-b")
    let paneC = PaneContentID("pane-c")

    return try SessionRestoreFixture.rows(
      selectedTabID: tabB,
      selectedWorkspaceID: restoredWorkspaceID,
      workspaceRows: [
        SessionRestoreFixture.workspaceRow(
          id: baseWorkspaceID,
          position: 0,
          name: "base",
          isDefault: true,
          selectedTabID: tabA
        ),
        SessionRestoreFixture.workspaceRow(
          id: restoredWorkspaceID,
          position: 1,
          name: "Feature",
          selectedTabID: tabB
        ),
      ],
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: tabA,
          generatedTitle: "Base",
          focusedPaneID: paneA,
          lastFocusedTerminalLikePaneID: paneB,
          focusHistory: [paneA, paneB]
        ),
        SessionRestoreFixture.tabPayload(
          id: tabB,
          generatedTitle: "Feature",
          focusedPaneID: paneC,
          sidebarState: RightSidebarTabState(
            activeMode: .git,
            isVisible: false,
            modeWidths: [.git: 280]
          )
        ),
      ],
      tabWorkspaceIDs: [baseWorkspaceID, restoredWorkspaceID],
      panes: [
        SessionRestoreFixture.panePayload(id: paneA, tabID: tabA),
        SessionRestoreFixture.panePayload(id: paneB, tabID: tabA),
        SessionRestoreFixture.panePayload(
          id: paneC,
          tabID: tabB,
          terminalContext: SessionRestoreFixture.terminalContext(
            environmentOverrides: [
              "CUSTOM_VALUE": "raw",
              "IBUDO_SOCKET_PATH": "/tmp/socket",
              "PATH": "/custom",
              "SECRET_TOKEN": "raw-secret",
              "SHELL": "/bin/zsh",
            ],
            terminalProfileID: "profile-restored"
          ),
          sanitizedEnvironmentOverrides: [
            "CUSTOM_VALUE": "restored",
            "IBUDO_SOCKET_PATH": "/persisted/socket",
            "PATH": "/persisted/path",
            "SAFE_FLAG": "1",
            "SECRET_TOKEN": "persisted-secret",
          ]
        ),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabA,
          paneIDs: [paneA, paneB],
          slotIDs: ["stable-slot-a", "stable-slot-b"]
        ),
        SessionRestoreFixture.layoutPayload(
          tabID: tabB,
          paneIDs: [paneC],
          slotIDs: ["stable-slot-c"]
        ),
      ]
    )
  }

  private static func multiWorkspaceRowsWithFilesSidebar(
    panePayload: SessionPanePayloadV1
  ) throws -> SessionRowSnapshot {
    var rows = try multiWorkspaceRowsWithPaneC(
      panePayload,
      paneC: PaneContentID(panePayload.paneContentID)
    )
    rows.workspaceTabs[1] = SessionWorkspaceTabRow(
      id: "tab-b",
      windowID: SessionRestoreFixture.windowID,
      workspaceID: SessionRestoreFixture.workspaceID.rawValue,
      position: 2,
      payload: try SessionRestoreFixture.json(
        SessionWorkspaceTabPayloadV2(
          SessionRestoreFixture.tabPayload(
            id: "tab-b",
            generatedTitle: "Feature",
            focusedPaneID: PaneContentID(panePayload.paneContentID),
            lastFocusedTerminalLikePaneID: PaneContentID(panePayload.paneContentID),
            focusHistory: [PaneContentID(panePayload.paneContentID)],
            sidebarState: RightSidebarTabState(
              activeMode: .files,
              isVisible: true,
              modeWidths: [.files: 260]
            )
          ),
          workspaceID: SessionRestoreFixture.workspaceID.rawValue
        )
      ),
      updatedAt: SessionRestoreFixture.now
    )
    return rows
  }

  private static func multiWorkspaceRowsWithSSHTerminal() throws -> SessionRowSnapshot {
    try multiWorkspaceRowsWithPaneC(
      SessionRestoreFixture.panePayload(
        id: "pane-ssh",
        tabID: "tab-b",
        kind: .sshTerminal,
        generatedTitle: "ssh prod",
        lastProgramTitle: "ssh prod",
        terminalContext: nil,
        sshTerminalContext: SessionRestoreFixture.sshTerminalContext(rawHost: "prod")
      ),
      paneC: "pane-ssh"
    )
  }

  private static func multiWorkspaceRowsWithInvalidSSHTerminal() throws -> SessionRowSnapshot {
    try multiWorkspaceRowsWithPaneC(
      SessionRestoreFixture.panePayload(
        id: "pane-ssh-invalid",
        tabID: "tab-b",
        kind: .sshTerminal,
        generatedTitle: "ssh invalid",
        terminalContext: nil,
        sshTerminalContext: SessionRestoreFixture.sshTerminalContext(rawHost: "-bad")
      ),
      paneC: "pane-ssh-invalid"
    )
  }

  private static func multiWorkspaceRowsWithFilePreview(fileURL: URL) throws -> SessionRowSnapshot {
    try multiWorkspaceRowsWithPaneC(
      SessionRestoreFixture.panePayload(
        id: "pane-preview",
        tabID: "tab-b",
        kind: .filePreview,
        generatedTitle: fileURL.lastPathComponent,
        terminalContext: nil,
        filePreviewContext: FilePreviewPaneContext(
          location: try LocalFileLocation(
            path: fileURL.path,
            rootPath: fileURL.deletingLastPathComponent().path
          ),
          mode: .text,
          scroll: FilePreviewScrollPosition(line: 2, column: 1, verticalOffset: 12),
          selection: FilePreviewSelection(start: 0, end: 7),
          metadata: FilePreviewPersistedMetadata(
            displayName: fileURL.lastPathComponent,
            detectedType: .missing
          )
        )
      ),
      paneC: "pane-preview"
    )
  }

  private static func multiWorkspaceRowsWithBrowser() throws -> SessionRowSnapshot {
    try multiWorkspaceRowsWithPaneC(
      browserPanePayload(
        id: "pane-browser",
        tabID: "tab-b",
        browserContext: [
          "currentURL": "https://example.com/docs",
          "profileID": "work",
          "title": "Example Docs",
          "lastCommittedURL": "https://example.com/home",
        ]
      ),
      paneC: "pane-browser"
    )
  }

  private static func multiWorkspaceRowsWithInvalidBrowser() throws -> SessionRowSnapshot {
    try multiWorkspaceRowsWithPaneC(
      browserPanePayload(
        id: "pane-browser-invalid",
        tabID: "tab-b",
        browserContext: [
          "currentURL": "https://example.com/docs",
          "profileID": "",
        ]
      ),
      paneC: "pane-browser-invalid"
    )
  }

  private static func multiWorkspaceRowsWithSelectedFilePreviewAndLastTerminal() throws
    -> SessionRowSnapshot
  {
    let baseWorkspaceID = WorkspaceStore.defaultWorkspaceID
    let restoredWorkspaceID = SessionRestoreFixture.workspaceID
    let tabA = WorkspaceTabID("tab-a")
    let tabB = WorkspaceTabID("tab-b")
    let paneA = PaneContentID("pane-a")
    let paneB = PaneContentID("pane-b")
    let terminalPane = PaneContentID("pane-last-terminal")
    let previewPane = PaneContentID("pane-preview")
    let fileURL = URL(fileURLWithPath: "/Users/example/restored-preview.txt")

    return try SessionRestoreFixture.rows(
      selectedTabID: tabB,
      selectedWorkspaceID: restoredWorkspaceID,
      workspaceRows: [
        SessionRestoreFixture.workspaceRow(
          id: baseWorkspaceID,
          position: 0,
          name: "base",
          isDefault: true,
          selectedTabID: tabA
        ),
        SessionRestoreFixture.workspaceRow(
          id: restoredWorkspaceID,
          position: 1,
          name: "Feature",
          selectedTabID: tabB
        ),
      ],
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: tabA,
          generatedTitle: "Base",
          focusedPaneID: paneA,
          lastFocusedTerminalLikePaneID: paneB,
          focusHistory: [paneA, paneB]
        ),
        SessionRestoreFixture.tabPayload(
          id: tabB,
          generatedTitle: "Feature",
          focusedPaneID: previewPane,
          lastFocusedTerminalLikePaneID: terminalPane,
          focusHistory: [previewPane, terminalPane]
        ),
      ],
      tabWorkspaceIDs: [baseWorkspaceID, restoredWorkspaceID],
      panes: [
        SessionRestoreFixture.panePayload(id: paneA, tabID: tabA),
        SessionRestoreFixture.panePayload(id: paneB, tabID: tabA),
        SessionRestoreFixture.panePayload(id: terminalPane, tabID: tabB),
        SessionRestoreFixture.panePayload(
          id: previewPane,
          tabID: tabB,
          kind: .filePreview,
          generatedTitle: fileURL.lastPathComponent,
          terminalContext: nil,
          filePreviewContext: FilePreviewPaneContext(
            location: try LocalFileLocation(
              path: fileURL.path,
              rootPath: fileURL.deletingLastPathComponent().path
            )
          )
        ),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabA,
          paneIDs: [paneA, paneB],
          slotIDs: ["stable-slot-a", "stable-slot-b"]
        ),
        SessionRestoreFixture.layoutPayload(
          tabID: tabB,
          paneIDs: [previewPane, terminalPane],
          slotIDs: ["stable-slot-preview", "stable-slot-terminal"]
        ),
      ]
    )
  }

  private static func multiWorkspaceRowsWithPaneC(
    _ paneCPayload: SessionPanePayloadV1,
    paneC: PaneContentID
  ) throws -> SessionRowSnapshot {
    var rows = try multiWorkspaceRows()
    rows.workspaceTabs[1] = SessionWorkspaceTabRow(
      id: "tab-b",
      windowID: SessionRestoreFixture.windowID,
      workspaceID: SessionRestoreFixture.workspaceID.rawValue,
      position: 2,
      payload: try SessionRestoreFixture.json(
        SessionWorkspaceTabPayloadV2(
          SessionRestoreFixture.tabPayload(
            id: "tab-b",
            generatedTitle: "Feature",
            focusedPaneID: paneC,
            lastFocusedTerminalLikePaneID: paneC,
            focusHistory: [paneC],
            sidebarState: RightSidebarTabState(
              activeMode: .git,
              isVisible: false,
              modeWidths: [.git: 280]
            )
          ),
          workspaceID: SessionRestoreFixture.workspaceID.rawValue
        )
      ),
      updatedAt: SessionRestoreFixture.now
    )
    rows.paneTabs[2] = SessionPaneTabRow(
      id: paneCPayload.paneContentID,
      workspaceTabID: paneCPayload.workspaceTabID,
      position: 3,
      kind: paneCPayload.kind,
      payload: try SessionRestoreFixture.json(paneCPayload),
      updatedAt: SessionRestoreFixture.now
    )
    rows.layoutSnapshots[1] = SessionLayoutSnapshotRow(
      workspaceTabID: "tab-b",
      layoutVersion: 1,
      payload: try SessionRestoreFixture.json(
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-b",
          paneIDs: [paneC],
          slotIDs: ["stable-slot-c"]
        )
      ),
      updatedAt: SessionRestoreFixture.now
    )
    return rows
  }

  private static func browserPanePayload(
    id: PaneContentID,
    tabID: WorkspaceTabID,
    browserContext: [String: Any]
  ) throws -> SessionPanePayloadV1 {
    let payload = SessionRestoreFixture.panePayload(
      id: id,
      tabID: tabID,
      kind: .browser,
      generatedTitle: "Browser 1",
      terminalContext: nil
    )
    let data = try JSONEncoder().encode(payload)
    guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw SessionRestoreTestError.invalidBrowserPayload
    }
    object["browserContext"] = browserContext
    let browserPayloadData = try JSONSerialization.data(withJSONObject: object)
    return try JSONDecoder().decode(SessionPanePayloadV1.self, from: browserPayloadData)
  }

  private static func inspectionRows() throws -> SessionRowSnapshot {
    let baseWorkspaceID = WorkspaceStore.defaultWorkspaceID
    let restoredWorkspaceID = SessionRestoreFixture.workspaceID
    let tabA = WorkspaceTabID("tab-a")
    let tabB = WorkspaceTabID("tab-b")
    let paneA = PaneContentID("pane-a")
    let paneB = PaneContentID("pane-b")
    let paneC = PaneContentID("pane-c")
    let homeCWD = FileManager.default.homeDirectoryForCurrentUser.path
    let tempCWD = "/private/tmp"

    return try SessionRestoreFixture.rows(
      selectedTabID: tabB,
      selectedWorkspaceID: restoredWorkspaceID,
      workspaceRows: [
        SessionRestoreFixture.workspaceRow(
          id: baseWorkspaceID,
          position: 0,
          name: "base",
          isDefault: true,
          selectedTabID: tabA
        ),
        SessionRestoreFixture.workspaceRow(
          id: restoredWorkspaceID,
          position: 1,
          name: "Feature",
          selectedTabID: tabB
        ),
      ],
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: tabA,
          generatedTitle: "Base",
          focusedPaneID: paneA,
          lastFocusedTerminalLikePaneID: paneB,
          focusHistory: [paneA, paneB]
        ),
        SessionRestoreFixture.tabPayload(
          id: tabB,
          generatedTitle: "Feature",
          focusedPaneID: paneC
        ),
      ],
      tabWorkspaceIDs: [baseWorkspaceID, restoredWorkspaceID],
      tabPositions: [1, 1],
      panes: [
        SessionRestoreFixture.panePayload(
          id: paneA,
          tabID: tabA,
          terminalContext: SessionRestoreFixture.terminalContext(
            requestedCWD: "/stale",
            reportedCWD: homeCWD
          )
        ),
        SessionRestoreFixture.panePayload(
          id: paneB,
          tabID: tabA,
          terminalContext: SessionRestoreFixture.terminalContext(requestedCWD: tempCWD)
        ),
        SessionRestoreFixture.panePayload(
          id: paneC,
          tabID: tabB,
          terminalContext: SessionRestoreFixture.terminalContext(requestedCWD: homeCWD)
        ),
      ],
      panePositions: [
        paneA.rawValue: 1, paneB.rawValue: 2, paneC.rawValue: 1,
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabA,
          paneIDs: [paneA, paneB],
          slotIDs: ["stable-slot-a", "stable-slot-b"]
        ),
        SessionRestoreFixture.layoutPayload(
          tabID: tabB,
          paneIDs: [paneC],
          slotIDs: ["stable-slot-c"]
        ),
      ]
    )
  }

  private static func sqliteInspectionDatabaseURL() throws -> URL {
    let environmentKey = "IBUDO_SESSION_RESTORE_SQLITE_INSPECTION_DATABASE_URL"
    if let rawValue = ProcessInfo.processInfo.environment[environmentKey], !rawValue.isEmpty {
      return URL(fileURLWithPath: rawValue)
    }
    let markerURL = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Caches/ibudo-session-restore-inspection-db-path.txt")
    guard
      let marker = try? String(contentsOf: markerURL, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines),
      !marker.isEmpty
    else {
      throw XCTSkip("\(environmentKey) is not set")
    }
    return URL(fileURLWithPath: marker)
  }
}

extension FilePreviewLoadState {
  fileprivate var resolution: FilePreviewResolution? {
    switch self {
    case .idle, .loading:
      nil
    case .ready(let resolution, _), .failed(let resolution, _):
      resolution
    }
  }
}

private func projectionDecoder() -> JSONDecoder {
  let decoder = JSONDecoder()
  decoder.dateDecodingStrategy = .iso8601
  return decoder
}

private enum SessionRestoreTestError: Error {
  case invalidBrowserPayload
}

private actor SessionRestoreRecordingFileWatchStarter {
  private var started: [LocalFileWatchScope] = []

  func start(_ scope: LocalFileWatchScope) async -> any LocalFileWatchSubscription {
    started.append(scope)
    return SessionRestoreRecordingFileWatchSubscription()
  }

  func waitForStartedCount(_ count: Int) async -> [LocalFileWatchScope] {
    for _ in 0..<50 {
      if started.count >= count {
        return started
      }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return started
  }
}

private final class SessionRestoreRecordingFileWatchSubscription: LocalFileWatchSubscription,
  @unchecked Sendable
{
  let items: AsyncStream<LocalFileWatchItem>

  init() {
    self.items = AsyncStream { _ in }
  }

  func stop() {}
}

extension TraceLineSink {
  func attributes(named name: String) throws -> [String: Any] {
    let record = try XCTUnwrap(records(named: name).first)
    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(record.utf8)) as? [String: Any]
    )
    return try XCTUnwrap(object["attributes"] as? [String: Any])
  }
}

private func waitUntil(
  timeout: Duration = .seconds(2),
  interval: Duration = .milliseconds(10),
  condition: @MainActor @escaping () -> Bool
) async -> Bool {
  let start = ContinuousClock.now
  while ContinuousClock.now - start < timeout {
    if await condition() {
      return true
    }
    try? await Task.sleep(for: interval)
  }
  return await condition()
}

@MainActor
private struct SessionRestoreHarness {
  let runtime: IbudoRuntime
  let sessionStore: SessionStore
  let savedRows: SessionRowSnapshot
  let plan: SessionRestorePlan
  let adapter: RecordingSessionRestoreTerminalAdapter
  let scheduler: TestSessionPersistenceScheduler
  let traceLines: TraceLineSink
  let activityEventStore: ActivityEventStore

  func dispatchSuccessfulDurableAction() throws {
    let request = ActionRequest(id: "workspace_tab.create")
    let result = RuntimeLaunchBootstrap.dispatchWithTrace(
      request,
      context: runtime.currentActionContext(focusedWindowID: "main-window"),
      runtime: runtime.commandRoutingRuntime,
      source: "test"
    )
    runtime.postDispatchObserver?(request, result)
    guard case .succeeded = result else {
      XCTFail("Expected workspace_tab.create to succeed")
      return
    }
  }
}

private actor RestoreFileTreeLoader {
  private var requests: [LocalFileTreeListRequest] = []

  func load(_ request: LocalFileTreeListRequest) async -> LocalFileTreeListResult {
    requests.append(request)
    let identity = try! FileTreeRequestIdentity(
      workspaceID: request.workspaceID,
      workspaceTabID: request.workspaceTabID,
      panelMode: request.panelMode,
      rootPath: request.rootPath,
      directoryPath: request.directoryPath,
      sourcePaneContentID: request.sourcePaneContentID,
      contextGeneration: request.contextGeneration,
      requestID: request.requestID
    )
    let entry = try! FileTreeEntry(
      rootPath: request.rootPath,
      absolutePath: URL(fileURLWithPath: request.rootPath).appendingPathComponent("restored.txt")
        .path,
      kind: .file
    )
    return LocalFileTreeListResult(
      identity: identity,
      state: .loaded(
        FileTreeDirectoryListing(entries: [entry], isLimited: false, totalEntryCount: 1),
        identity
      ),
      diagnostics: LocalFileTreeDiagnostics(
        request: request,
        returnedRowCount: 1,
        totalEntryCount: 1,
        rowLimit: FileTreePolicy.defaultRowLimit,
        isLimited: false,
        resultState: .loaded,
        executedOnMainThread: false
      )
    )
  }

  func rootPaths() -> [String] {
    requests.map(\.rootPath)
  }
}

@MainActor
private final class RecordingSessionRestoreTerminalAdapter: TerminalRuntimeAdapter,
  TerminalMetadataReportingAdapter, SSHTerminalRuntimeAdapter
{
  private(set) var prepareRequests: [LocalTerminalLaunchRequest] = []
  private(set) var sshPrepareRequests: [SSHTerminalLaunchRequest] = []
  private(set) var focusedPaneIDs: [PaneContentID] = []
  private var handles: Set<PaneContentID> = []
  private var environmentKeys: [PaneContentID: [String]] = [:]
  var failedPaneIDs = Set<PaneContentID>()
  var failedSSHPaneIDs = Set<PaneContentID>()
  var metadataHandler: TerminalMetadataHandler?
  var metadataSignalsDuringPrepare: [TerminalMetadataSignal] = []

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareRequests.append(request)
    handles.insert(request.paneContentID)
    environmentKeys[request.paneContentID] = request.environment.keys.sorted()
    for signal in metadataSignalsDuringPrepare {
      metadataHandler?(request.paneContentID, signal)
    }
    if failedPaneIDs.contains(request.paneContentID) {
      return .failed(
        TerminalRuntimeFailure(
          code: .terminalRuntimeUnavailable,
          paneContentID: request.paneContentID
        )
      )
    }
    return .running(request.paneContentID)
  }

  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    sshPrepareRequests.append(request)
    if failedSSHPaneIDs.contains(request.paneContentID) {
      return .failed(
        TerminalRuntimeFailure(
          code: .terminalRuntimeUnavailable,
          paneContentID: request.paneContentID
        )
      )
    }
    handles.insert(request.paneContentID)
    environmentKeys[request.paneContentID] = request.environment.keys.sorted()
    return .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    NSView()
  }

  func focus(_ paneContentID: PaneContentID) {
    focusedPaneIDs.append(paneContentID)
  }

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
    return TerminalRuntimeDebugSnapshot(
      paneContentID: paneContentID,
      state: .running,
      environmentKeys: environmentKeys[paneContentID] ?? []
    )
  }
}
