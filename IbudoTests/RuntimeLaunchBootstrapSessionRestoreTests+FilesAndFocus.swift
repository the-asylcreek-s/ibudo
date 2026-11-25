import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
@testable import IbudoTerminalRuntime
import Observation
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapSessionRestoreTests {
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

  func testRestoredSelectedFilePreviewPaneFocusStaysPendingUntilHostAttaches() throws {
    let savedRows = try Self.multiWorkspaceRowsWithSelectedFilePreviewAndLastTerminal()
    let harness = try Self.harness(restoreOnStartup: .lastSession, savedRows: savedRows)

    let context = harness.runtime.currentActionContext()

    XCTAssertNil(context.keyboardOwnerPane)
    XCTAssertEqual(context.selectedPane?.id, "pane-preview")
    XCTAssertEqual(context.deliveryTargetPane?.id, "pane-preview")
    XCTAssertEqual(context.lastTerminalLikePane?.id, "pane-last-terminal")
    XCTAssertNil(harness.runtime.terminalRuntimeRegistry.focusedPaneID)
    XCTAssertFalse(harness.adapter.focusedPaneIDs.contains("pane-last-terminal"))
    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), savedRows)

    let appliedAttributes = try harness.traceLines.attributes(
      named: "focus.transition.restore_applied")
    XCTAssertEqual(appliedAttributes["focus.reason"] as? String, "session_restore")
    XCTAssertNil(appliedAttributes["focus.owner.restored"] as? String)
    XCTAssertTrue(appliedAttributes["pane.focused.id"] is NSNull)
    XCTAssertTrue(appliedAttributes["pane.focused.kind"] is NSNull)
    XCTAssertEqual(
      appliedAttributes["diagnostic.code"] as? String,
      "pane_focus_realization_pending"
    )
    XCTAssertEqual(appliedAttributes["route.pane_keyboard_focused"] as? Bool, false)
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

  func testRestoredSelectedFilePreviewPaneDoesNotProjectVisualFocusBeforeHostAttaches() throws {
    let savedRows = try Self.multiWorkspaceRowsWithSelectedFilePreviewAndLastTerminal()
    let harness = try Self.harness(restoreOnStartup: .lastSession, savedRows: savedRows)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: harness.runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: harness.runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneKeyboardOwner: harness.runtime.paneKeyboardOwner(in:)
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertNotNil(surface.paneID(for: "pane-preview"))
    XCTAssertNil(surface.controller.keyboardFocusedPaneId)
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

  func testRestoreApplicationRecordsApplyAndPreparationDiagnostics() throws {
    let harness = try Self.harness(restoreOnStartup: .lastSession)

    let applyRecord = try XCTUnwrap(
      harness.traceLines.records(named: "storage.session.restore_apply").first)
    XCTAssertTrue(applyRecord.contains(#""session.restore_mode":"restored""#))
    XCTAssertTrue(applyRecord.contains(#""session.selected_workspace_id":"workspace-main""#))
    XCTAssertTrue(applyRecord.contains(#""session.workspace_count":2"#))
    XCTAssertTrue(applyRecord.contains(#""session.workspace_tab_count":2"#))
    XCTAssertTrue(applyRecord.contains(#""session.pane_count":3"#))
    XCTAssertTrue(applyRecord.contains(#""session.restored_terminal_count":3"#))

    let preparationRecords = harness.traceLines.records(named: "terminal.restore.prepare")
    XCTAssertEqual(preparationRecords.count, 3)
    XCTAssertTrue(preparationRecords.contains { $0.contains(#""pane_content_id":"pane-c""#) })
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
    XCTAssertEqual(Set(event.metadata.keys), ["producer_kind", "producer_instance"])
    XCTAssertEqual(event.metadata["producer_kind"], .string("client"))
    XCTAssertFalse(harness.traceLines.contains("-bad"))
    XCTAssertFalse(harness.traceLines.contains(#""argv""#))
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
    let priorRuntimeGeneration = SSHProcessGeneration()
    let savedRows = try Self.multiWorkspaceRowsWithSSHTerminal()
    let harness = try Self.harness(restoreOnStartup: .lastSession, savedRows: savedRows)

    XCTAssertEqual(harness.adapter.prepareRequests.map(\.paneContentID), ["pane-a", "pane-b"])
    XCTAssertEqual(harness.adapter.sshPrepareRequests.map(\.paneContentID), ["pane-ssh"])
    XCTAssertEqual(harness.adapter.sshPrepareRequests.map(\.workspaceTabID), ["tab-b"])
    XCTAssertNotNil(harness.adapter.sshPrepareRequests.first?.ownedConnection)
    let restoredRequest = try XCTUnwrap(harness.adapter.sshPrepareRequests.first)
    let restoredProcess = try XCTUnwrap(
      harness.runtime.terminalRuntimeRegistry.sshProcessSnapshot(for: "pane-ssh")
    )
    XCTAssertNotEqual(restoredRequest.generation, priorRuntimeGeneration)
    XCTAssertEqual(restoredRequest.generation, restoredProcess.generation)
    XCTAssertEqual(restoredProcess.state, .launching)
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
    // Startup watch setup can refresh the preview independently of runtime reconciliation.
    if case .loading = model.state {
      let loadCompleted = expectation(description: "Restored preview load completed")
      withObservationTracking {
        _ = model.state
      } onChange: {
        loadCompleted.fulfill()
      }
      await fulfillment(of: [loadCompleted], timeout: 5)
    }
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
