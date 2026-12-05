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

    let savedRows = try Self.multiWorkspaceRowsWithFilePreview(fileURL: fileURL)
    let harness = try Self.harness(
      restoreOnStartup: .lastSession,
      savedRows: savedRows,
      localFilePreviewLoader: { request in
        FilePreviewRuntimeLoadResult(
          request: request,
          resolution: .text(.complete),
          metadata: FilePreviewPersistedMetadata(
            displayName: "durable-preview.txt",
            detectedType: .text
          ),
          content: .text(LocalFilePreviewTextContent(text: "Preview", totalByteCount: 7))
        )
      }
    )

    await harness.runtime.reconcileFilePreviewRuntimes()
    harness.scheduler.runScheduled()

    XCTAssertTrue(
      harness.traceLines.records(named: "storage.session.write").contains {
        $0.contains(#""reason":"file_preview.metadata""#)
      }
    )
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
    XCTAssertEqual(Set(event.metadata.keys), ["producer_kind", "producer_instance"])
    XCTAssertEqual(event.metadata["producer_kind"], .string("client"))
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

  func testRestoredTerminalPreparationFailureKeepsPaneAndRedactsDiagnostics() throws {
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

    // The same failure also records `terminal.surface.failed`; at millisecond resolution the two
    // tie on `occurred_at`, so "the latest event" is not stable.
    let event = try XCTUnwrap(
      try harness.activityEventStore.recent(limit: 10).first {
        $0.draft.eventType == "terminal.restore.prepare.failed"
      }?.draft)
    XCTAssertEqual(event.context.paneID, "pane-c")
    XCTAssertNil(event.metadata["environment"])
    XCTAssertNil(event.metadata["SECRET_TOKEN"])
    XCTAssertFalse(harness.traceLines.contains("raw-secret"))
    XCTAssertTrue(harness.traceLines.contains("terminal.restore.prepare_failed"))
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

}

private enum SessionRestoreTestError: Error {
  case invalidBrowserPayload
}

extension RuntimeLaunchBootstrapSessionRestoreTests {
  func testUUIDPaneContentIDGeneratorNamesPanesAddedAfterRestore() throws {
    let harness = try Self.harness(restoreOnStartup: .lastSession, paneContentIDGenerator: .uuid())
    let runtime = harness.runtime
    let restoredIDs = Set(try XCTUnwrap(runtime.workspaceTabStore.selectedTab).paneContents.map(\.id))
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.split_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let paneIDs = Set(try XCTUnwrap(runtime.workspaceTabStore.selectedTab).paneContents.map(\.id))
    let addedIDs = paneIDs.subtracting(restoredIDs)
    XCTAssertEqual(addedIDs.count, 1)
    XCTAssertNotNil(addedIDs.first.flatMap { UUID(uuidString: $0.rawValue) }, "\(addedIDs)")
  }
}
