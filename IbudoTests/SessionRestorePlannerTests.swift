import CoreGraphics
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@MainActor
final class SessionRestorePlannerTests: XCTestCase {
  func testPlannerPrunesDuplicatesAndPanesReferencingMissingTabsDeterministically() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabA = SessionRestoreFixture.tabPayload(id: "tab-a")
    let duplicateTab = SessionRestoreFixture.tabPayload(id: "tab-a")
    let paneA = SessionRestoreFixture.panePayload(id: "pane-a", tabID: "tab-a")
    let duplicatePane = SessionRestoreFixture.panePayload(id: "pane-a", tabID: "tab-a")
    let missingTabPane = SessionRestoreFixture.panePayload(
      id: "pane-missing-tab", tabID: "tab-missing")
    var rows = try SessionRestoreFixture.rows(
      tabs: [tabA, duplicateTab],
      tabPositions: [2, 1],
      panes: [paneA, duplicatePane, missingTabPane],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-a", paneIDs: ["pane-a"], slotIDs: ["slot-a"]),
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-a", paneIDs: ["pane-a"], slotIDs: ["slot-b"]),
      ]
    )
    rows.layoutSnapshots[1] = SessionLayoutSnapshotRow(
      workspaceTabID: "tab-a",
      layoutVersion: 2,
      payload: rows.layoutSnapshots[1].payload,
      updatedAt: SessionRestoreFixture.now
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let workspace = try restoredWorkspace(plan)
    XCTAssertEqual(workspace.tabs.map(\.id.rawValue), ["tab-a"])
    XCTAssertEqual(workspace.tabs[0].paneContents.map(\.id.rawValue), ["pane-a"])
    XCTAssertEqual(plan.restoredTerminalPaneIDs.map(\.rawValue), ["pane-a"])
    XCTAssertFalse(plan.warnings.isEmpty)
  }

  func testPlannerRequiresTerminalContextAndDoesNotMarkRecoveredPanesRestored() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let missingContext = SessionRestoreFixture.panePayload(
      id: "pane-a", tabID: tabID, terminalContext: nil)
    let rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: "pane-a")],
      panes: [missingContext],
      layouts: [
        SessionRestoreFixture.layoutPayload(tabID: tabID, paneIDs: ["pane-a"], slotIDs: ["slot-a"])
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let workspace = try restoredWorkspace(plan)
    XCTAssertEqual(workspace.tabs[0].paneContents.map(\.id.rawValue), ["recovered-pane-tab-a"])
    XCTAssertEqual(
      workspace.tabs[0].paneContents[0].terminalContext?.requestedCWD, "/Users/example")
    XCTAssertTrue(plan.restoredTerminalPaneIDs.isEmpty)
    XCTAssertFalse(plan.warnings.isEmpty)
  }

  func testPlannerDecodesPanePayloadsWithOmittedOrNullReservedContextSlots() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneIDs = [PaneContentID("pane-omitted"), PaneContentID("pane-null")]
    var rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneIDs[0])],
      panes: [],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: paneIDs,
          slotIDs: ["slot-omitted", "slot-null"]
        )
      ]
    )
    rows.paneTabs = try [
      specPaneRow(id: paneIDs[0], tabID: tabID, position: 1, usesNullReservedContextSlots: false),
      specPaneRow(id: paneIDs[1], tabID: tabID, position: 2, usesNullReservedContextSlots: true),
    ]

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(try restoredWorkspace(plan).tabs[0].paneContents.map(\.id), paneIDs)
    XCTAssertEqual(plan.restoredTerminalPaneIDs.map(\.rawValue), paneIDs.map(\.rawValue))
    XCTAssertFalse(plan.warnings.contains { $0.code == "invalid_pane_json" })
  }

  func testPlannerWarnsWhenRecoveredPaneIsInsertedForTabWithoutUsablePanes() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: "missing-pane")],
      panes: [],
      layouts: []
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.mode, .restored)
    XCTAssertEqual(
      try restoredWorkspace(plan).tabs[0].paneContents.map(\.id.rawValue),
      ["recovered-pane-tab-a"])
    XCTAssertTrue(
      plan.warnings.contains { $0.code == "missing_restorable_panes" && $0.recordID == "tab-a" })
  }

  func testPlannerRecoversAllInvalidRowsAsRecoveredDefaultWithWarnings() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let rows = SessionRowSnapshot(
      windows: [],
      workspaceTabs: [
        SessionWorkspaceTabRow(
          id: "tab-a",
          windowID: SessionRestoreFixture.windowID,
          position: 1,
          payload: "{",
          updatedAt: SessionRestoreFixture.now
        )
      ],
      paneTabs: [],
      layoutSnapshots: [],
      updatedAt: SessionRestoreFixture.now
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.mode, .recoveredDefault)
    XCTAssertTrue(plan.containsRestorableStructure)
    XCTAssertEqual(try restoredWorkspace(plan).tabs.count, 1)
    XCTAssertFalse(plan.warnings.isEmpty)
  }

  func testPlannerFiltersDeduplicatesBoundsFocusHistoryAndAppliesFocusFallbacks() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneIDs = (1...25).map { PaneContentID("pane-\($0)") }
    let panes = paneIDs.map { SessionRestoreFixture.panePayload(id: $0, tabID: tabID) }
    let tab = SessionRestoreFixture.tabPayload(
      id: tabID,
      focusedPaneID: "missing-focused",
      lastFocusedTerminalLikePaneID: "pane-4",
      focusHistory: (paneIDs + [paneIDs[0], PaneContentID("missing")]).reversed()
    )
    let rows = try SessionRestoreFixture.rows(
      tabs: [tab],
      panes: panes,
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID, paneIDs: paneIDs, slotIDs: paneIDs.map(\.rawValue))
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let workspace = try restoredWorkspace(plan)
    XCTAssertEqual(workspace.tabs[0].focusState.selectedPaneContentID?.rawValue, "pane-4")
    XCTAssertEqual(workspace.tabs[0].focusState.focusHistory.count, 20)
    XCTAssertEqual(Set(workspace.tabs[0].focusState.focusHistory).count, 20)
    XCTAssertFalse(workspace.tabs[0].focusState.focusHistory.contains("missing"))
  }

  func testPlannerFallsBackToLastValidTerminalLikePaneWhenSavedFocusIsInvalid() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneIDs = [PaneContentID("pane-a"), PaneContentID("pane-b"), PaneContentID("pane-c")]
    let panes = paneIDs.map { SessionRestoreFixture.panePayload(id: $0, tabID: tabID) }

    let rowsWithoutTerminalFallback = try SessionRestoreFixture.rows(
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: tabID,
          focusedPaneID: "missing-focused",
          lastFocusedTerminalLikePaneID: nil
        )
      ],
      panes: panes,
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID, paneIDs: paneIDs, slotIDs: paneIDs.map(\.rawValue))
      ]
    )
    let rowsWithInvalidTerminalFallback = try SessionRestoreFixture.rows(
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: tabID,
          focusedPaneID: "missing-focused",
          lastFocusedTerminalLikePaneID: "missing-terminal"
        )
      ],
      panes: panes,
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID, paneIDs: paneIDs, slotIDs: paneIDs.map(\.rawValue))
      ]
    )

    let planWithoutTerminalFallback = try planner.plan(
      from: rowsWithoutTerminalFallback,
      restoreOnStartup: .lastSession
    )
    let planWithInvalidTerminalFallback = try planner.plan(
      from: rowsWithInvalidTerminalFallback,
      restoreOnStartup: .lastSession
    )
    let workspaceWithoutTerminalFallback = try restoredWorkspace(planWithoutTerminalFallback)
    let workspaceWithInvalidTerminalFallback = try restoredWorkspace(
      planWithInvalidTerminalFallback)

    XCTAssertEqual(
      workspaceWithoutTerminalFallback.tabs[0].focusState.selectedPaneContentID?.rawValue, "pane-c")
    XCTAssertEqual(
      workspaceWithoutTerminalFallback.tabs[0].focusState.lastFocusedTerminalLikePaneContentID?
        .rawValue,
      "pane-c")
    XCTAssertEqual(
      workspaceWithInvalidTerminalFallback.tabs[0].focusState.selectedPaneContentID?.rawValue,
      "pane-c")
    XCTAssertEqual(
      workspaceWithInvalidTerminalFallback.tabs[0].focusState.lastFocusedTerminalLikePaneContentID?
        .rawValue, "pane-c")
  }

  func testPlannerPreservesValidLayoutSlotsAndRecoversInvalidLayoutsWithDeterministicSlots() throws
  {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    var validRows = try SessionRestoreFixture.validTwoTabRows()
    var validPlan = try planner.plan(from: validRows, restoreOnStartup: .lastSession)
    XCTAssertEqual(
      try restoredWorkspace(validPlan).tabs[0].layoutState.root.leafSlotIDs.map(\.rawValue),
      [
        "stable-slot-a", "stable-slot-b",
      ])

    validRows.layoutSnapshots[0] = try layoutRow(
      rowTabID: "tab-a",
      payloadTabID: "tab-a",
      rowVersion: 1,
      layoutVersion: 2
    )
    validPlan = try planner.plan(from: validRows, restoreOnStartup: .lastSession)

    XCTAssertEqual(
      try restoredWorkspace(validPlan).tabs[0].layoutState.root.leafSlotIDs.map(\.rawValue),
      [
        "recovered-slot-tab-a-1", "recovered-slot-tab-a-2",
      ])
    XCTAssertFalse(validPlan.warnings.isEmpty)
  }

  func testPlannerRecoversLayoutWhenSnapshotOmitsValidPaneRows() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneIDs = [PaneContentID("pane-a"), PaneContentID("pane-b")]
    let rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: "pane-a")],
      panes: paneIDs.map { SessionRestoreFixture.panePayload(id: $0, tabID: tabID) },
      layouts: [
        SessionRestoreFixture.layoutPayload(tabID: tabID, paneIDs: ["pane-a"], slotIDs: ["slot-a"])
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let workspace = try restoredWorkspace(plan)
    let restoredPaneIDs = workspace.tabs[0].paneContents.map(\.id.rawValue)
    let layoutPaneIDs = workspace.tabs[0].layoutState.slotRecords.flatMap(\.contentIDs).map(
      \.rawValue)
    XCTAssertEqual(restoredPaneIDs, ["pane-a", "pane-b"])
    XCTAssertEqual(layoutPaneIDs, restoredPaneIDs)
    XCTAssertEqual(plan.restoredTerminalPaneIDs.map(\.rawValue), restoredPaneIDs)
    XCTAssertEqual(
      workspace.tabs[0].layoutState.root.leafSlotIDs.map(\.rawValue),
      [
        "recovered-slot-tab-a-1", "recovered-slot-tab-a-2",
      ])
    XCTAssertEqual(
      workspace.tabs[0].layoutState.validationResult(
        contentIDs: Set(workspace.tabs[0].paneContents.map(\.id))),
      .valid
    )
    XCTAssertTrue(
      plan.warnings.contains { $0.code == "layout_missing_panes" && $0.recordID == "tab-a" })
  }

  func testPlannerRevalidatesPersistedSanitizedEnvironmentOverridesForRestoredTerminals() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let rawEnvironment = [
      "IBUDO_WORKSPACE_ID": "workspace-main",
      "IBUDO_WORKSPACE_TAB_ID": "tab-a",
      "IBUDO_PANE_ID": "pane-a",
      "IBUDO_PANE_INDEX": "1",
      "IBUDO_SOCKET_PATH": "/tmp/socket",
      "IBUDO_APP_BOOT_ID": "boot-1",
      "PATH": "/custom",
      "SECRET_TOKEN": "secret",
      "SHELL": "/bin/zsh",
      "CUSTOM_VALUE": "kept-by-storage-not-restore",
    ]
    let persistedSanitizedEnvironment = [
      "CUSTOM_VALUE": "restored",
      "IBUDO_SOCKET_PATH": "/tmp/socket",
      "IBUDO_APP_BOOT_ID": "boot-1",
      "PATH": "/custom",
      "SAFE_FLAG": "1",
      "SECRET_TOKEN": "secret",
    ]
    let rows = try SessionRestoreFixture.validTwoTabRows(reportedCWD: "/repo")
    let pane = rows.paneTabs[0]
    var mutableRows = rows
    mutableRows.paneTabs[0] = try paneRow(
      id: pane.id,
      rowTabID: pane.workspaceTabID,
      payloadPaneID: pane.id,
      payloadTabID: pane.workspaceTabID,
      rowKind: .terminal,
      payloadKind: .terminal,
      context: SessionRestoreFixture.terminalContext(environmentOverrides: rawEnvironment),
      sanitizedEnvironmentOverrides: persistedSanitizedEnvironment
    )

    let plan = try planner.plan(from: mutableRows, restoreOnStartup: .lastSession)

    let workspace = try restoredWorkspace(plan)
    XCTAssertEqual(
      workspace.tabs[0].paneContents[0].terminalContext?.environmentOverrides,
      [:])
    XCTAssertNil(
      workspace.tabs[0].paneContents[0].terminalContext?.environmentOverrides["CUSTOM_VALUE"])
    XCTAssertNil(
      workspace.tabs[0].paneContents[0].terminalContext?.environmentOverrides["SECRET_TOKEN"])
    XCTAssertNil(workspace.tabs[0].paneContents[0].terminalContext?.environmentOverrides["PATH"])
    XCTAssertNil(
      workspace.tabs[0].paneContents[0].terminalContext?.environmentOverrides[
        "IBUDO_WORKSPACE_TAB_ID"])
    XCTAssertNil(
      workspace.tabs[0].paneContents[0].terminalContext?.environmentOverrides[
        "IBUDO_SOCKET_PATH"])
    XCTAssertNil(
      workspace.tabs[0].paneContents[0].terminalContext?.environmentOverrides[
        "IBUDO_APP_BOOT_ID"])
    XCTAssertEqual(
      workspace.tabs[0].paneContents[0].terminalContext?.shellIntegrationStatus, .requested)
  }

  func testPlannerRoundTripsSidebarFocusDisplayMetadataAndFallbackTitles() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let rows = try SessionRestoreFixture.validTwoTabRows(
      tabPositions: [10, 20],
      panePositions: [9, 10],
      reportedCWD: "/repo"
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.window?.id, SessionRestoreFixture.windowID)
    XCTAssertEqual(plan.window?.isFullscreen, true)
    let workspace = try restoredWorkspace(plan)
    XCTAssertEqual(workspace.selectedTabID?.rawValue, "tab-a")
    XCTAssertEqual(workspace.tabs[0].sidebarState.activeMode, .git)
    XCTAssertEqual(workspace.tabs[0].sidebarState.isVisible, false)
    XCTAssertEqual(workspace.tabs[0].sidebarState.modeWidths[.git], 320)
    XCTAssertEqual(workspace.tabs[0].focusState.selectedPaneContentID?.rawValue, "pane-a")
    XCTAssertEqual(
      workspace.tabs[0].focusState.lastFocusedTerminalLikePaneContentID?.rawValue, "pane-b")
    XCTAssertEqual(workspace.tabs[0].fallbackTitle, "Tab 1")
    XCTAssertEqual(workspace.tabs[0].paneContents[0].fallbackTitle, "Terminal 1")
    XCTAssertEqual(workspace.tabs[0].paneContents[1].fallbackTitle, "Terminal 2")
    XCTAssertNil(workspace.tabs[0].userTitleOverride)
  }

  func testPlannerPreservesWindowMetadataWhenSavedSelectedTabIsInvalid() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let rows = try SessionRestoreFixture.rows(
      selectedTabID: "missing-tab",
      tabs: [
        SessionRestoreFixture.tabPayload(id: "tab-a", focusedPaneID: "pane-a"),
        SessionRestoreFixture.tabPayload(id: "tab-b", focusedPaneID: "pane-b"),
      ],
      panes: [
        SessionRestoreFixture.panePayload(id: "pane-a", tabID: "tab-a"),
        SessionRestoreFixture.panePayload(id: "pane-b", tabID: "tab-b"),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-a", paneIDs: ["pane-a"], slotIDs: ["slot-a"]),
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-b", paneIDs: ["pane-b"], slotIDs: ["slot-b"]),
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(try restoredWorkspace(plan).selectedTabID?.rawValue, "tab-a")
    XCTAssertEqual(plan.window?.id, SessionRestoreFixture.windowID)
    XCTAssertEqual(plan.window?.frame?.origin.x, 10)
    XCTAssertEqual(plan.window?.frame?.size.width, 900)
    XCTAssertEqual(plan.window?.isFullscreen, true)
  }

  func testPlannerWarnsForDuplicateWindowRowsAndUsesDeterministicWindow() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    var rows = try SessionRestoreFixture.rows(
      selectedTabID: "tab-a",
      tabs: [
        SessionRestoreFixture.tabPayload(id: "tab-a", focusedPaneID: "pane-a"),
        SessionRestoreFixture.tabPayload(id: "tab-b", focusedPaneID: "pane-b"),
      ],
      panes: [
        SessionRestoreFixture.panePayload(id: "pane-a", tabID: "tab-a"),
        SessionRestoreFixture.panePayload(id: "pane-b", tabID: "tab-b"),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-a", paneIDs: ["pane-a"], slotIDs: ["slot-a"]),
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-b", paneIDs: ["pane-b"], slotIDs: ["slot-b"]),
      ]
    )
    rows.windows = [
      try windowRow(id: "window-z", selectedTabID: "tab-a", x: 90, width: 1200),
      try windowRow(id: "window-a", selectedTabID: "tab-b", x: 10, width: 800),
    ]

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.window?.id, "window-a")
    XCTAssertEqual(plan.selectedWorkspaceID, WorkspaceStore.defaultWorkspaceID)
    XCTAssertEqual(try restoredWorkspace(plan).selectedTabID?.rawValue, "tab-a")
    XCTAssertEqual(plan.window?.frame?.origin.x, 10)
    XCTAssertEqual(plan.window?.frame?.size.width, 800)
    XCTAssertTrue(
      plan.warnings.contains { $0.code == "duplicate_window" && $0.recordID == "window-z" })
  }

  func testPlannerNormalizesContaminatedTabGeneratedTitleAndPreservesPaneProgramFallback() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let rows = try SessionRestoreFixture.rows(
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: tabID,
          generatedTitle: "vim",
          lastProgramTitle: "vim",
          focusedPaneID: "pane-a"
        )
      ],
      panes: [
        SessionRestoreFixture.panePayload(
          id: "pane-a",
          tabID: tabID,
          generatedTitle: "Terminal 9",
          lastProgramTitle: "top"
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(tabID: tabID, paneIDs: ["pane-a"], slotIDs: ["slot-a"])
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let workspace = try restoredWorkspace(plan)
    XCTAssertEqual(workspace.tabs[0].fallbackTitle, "Tab 1")
    XCTAssertEqual(workspace.tabs[0].effectiveTitle, "Tab 1")
    XCTAssertEqual(workspace.tabs[0].paneContents[0].fallbackTitle, "top")
    XCTAssertEqual(workspace.tabs[0].paneContents[0].effectiveTitle, "top")
    XCTAssertNil(workspace.tabs[0].userTitleOverride)
    XCTAssertNil(workspace.tabs[0].paneContents[0].titleOverride)
  }

  func testPlannerNormalizesNonDefaultTabGeneratedFallbackTitlesWithoutUserTitleOverrides() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let rows = try SessionRestoreFixture.rows(
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: tabID,
          generatedTitle: "Project Logs",
          focusedPaneID: "pane-a"
        )
      ],
      panes: [
        SessionRestoreFixture.panePayload(
          id: "pane-a",
          tabID: tabID,
          generatedTitle: "Dev Server"
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(tabID: tabID, paneIDs: ["pane-a"], slotIDs: ["slot-a"])
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let workspace = try restoredWorkspace(plan)
    XCTAssertEqual(workspace.tabs[0].fallbackTitle, "Tab 1")
    XCTAssertEqual(workspace.tabs[0].paneContents[0].fallbackTitle, "Dev Server")
    XCTAssertNil(workspace.tabs[0].userTitleOverride)
    XCTAssertNil(workspace.tabs[0].paneContents[0].titleOverride)
  }

  func testLayoutPayloadJSONFixtureDecodesIntoRuntimeLayoutState() throws {
    let payload = SessionRestoreFixture.layoutPayload(
      tabID: "tab-a",
      paneIDs: ["pane-a", "pane-b"],
      slotIDs: ["slot-a", "slot-b"]
    )
    let json = try SessionRestoreFixture.json(payload)

    let decoded = try JSONDecoder().decode(SessionLayoutPayloadV1.self, from: Data(json.utf8))

    XCTAssertEqual(decoded.layoutState.validationResult(contentIDs: ["pane-a", "pane-b"]), .valid)
  }

  func testPlanStructureFlagsMatchModes() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let disabled = try planner.plan(
      from: try SessionRestoreFixture.validTwoTabRows(), restoreOnStartup: .empty)
    let empty = try planner.plan(
      from: SessionRowSnapshot(
        windows: [], workspaceTabs: [], paneTabs: [], layoutSnapshots: [], updatedAt: .distantPast),
      restoreOnStartup: .lastSession
    )
    let restored = try planner.plan(
      from: try SessionRestoreFixture.validTwoTabRows(), restoreOnStartup: .lastSession)
    let recovered = SessionRestorePlan.recoveredDefaultPlan(
      defaultTerminalCWD: "/Users/example",
      warnings: [SessionRestoreWarning(code: "test", message: "test", recordID: "test")]
    )

    XCTAssertEqual(disabled.mode, .disabled)
    XCTAssertEqual(empty.mode, .emptyDefault)
    XCTAssertNil(empty.selectedWorkspaceID)
    XCTAssertEqual(empty.workspaces, [])
    XCTAssertFalse(disabled.containsRestorableStructure)
    XCTAssertFalse(empty.containsRestorableStructure)
    XCTAssertTrue(restored.containsRestorableStructure)
    XCTAssertTrue(recovered.containsRestorableStructure)
  }

  func testViewStateRoundTripsLegacyPlanAndIgnoresRemovedTab() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let preview = FilePreviewPaneContext(
      location: try LocalFileLocation(path: "/repo/README.md"),
      scroll: FilePreviewScrollPosition(line: 7, column: 3, verticalOffset: 98),
      selection: FilePreviewSelection(start: 20, end: 24))
    var changesPane = SessionRestoreFixture.panePayload(
      id: "pane-changes", tabID: "tab-b", kind: .changes, terminalContext: nil)
    changesPane.changesContext = ChangesPaneContext(
      repoRoot: "/repo", sourceWorkspaceID: "base", sourceWorkspaceTabID: "tab-b",
      sourcePaneContentID: "pane-c", selectedFile: "README.md",
      fileRailState: try ChangesPaneFileRailState(isVisible: true, filterText: "read"),
      rendererRestoreState: ChangesPaneRendererRestoreState(values: ["focused_file": "README.md"]))
    let legacy = try SessionRestoreFixture.legacyFlatRows(
      selectedTabID: "tab-b",
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: "tab-a", lastProgramTitle: "zsh", focusedPaneID: "pane-a",
          sidebarState: RightSidebarTabState(
            activeMode: .git, isVisible: true, modeWidths: [.git: 320])),
        SessionRestoreFixture.tabPayload(id: "tab-b", focusedPaneID: "pane-c"),
      ],
      panes: [
        SessionRestoreFixture.panePayload(id: "pane-a", tabID: "tab-a"),
        SessionRestoreFixture.panePayload(
          id: "pane-b", tabID: "tab-a", kind: .filePreview, terminalContext: nil,
          filePreviewContext: preview),
        SessionRestoreFixture.panePayload(id: "pane-c", tabID: "tab-b"),
        changesPane,
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-a", paneIDs: ["pane-a", "pane-b"], slotIDs: ["slot-a", "slot-b"]),
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-b", paneIDs: ["pane-c", "pane-changes"], slotIDs: ["slot-c", "slot-d"]),
      ])
    let original = try planner.plan(from: legacy, restoreOnStartup: .lastSession)
    let state = SessionViewStateRows.extract(legacy)
    XCTAssertEqual(state.workspaces["base"]?.selectedTabID, "tab-b")
    var shared = try SessionViewStateRows.stripped(legacy)
    let neutral = try planner.plan(from: shared, restoreOnStartup: .lastSession)

    XCTAssertEqual(original.workspaces.first?.selectedTabID, "tab-b")
    XCTAssertEqual(neutral.workspaces.first?.selectedTabID, "tab-a")
    XCTAssertNil(neutral.window?.frame)
    XCTAssertEqual(neutral.restoredTerminalPaneIDs, original.restoredTerminalPaneIDs)
    let neutralPanes = neutral.workspaces.flatMap(\.tabs).flatMap(\.paneContents)
    XCTAssertEqual(
      neutralPanes.first { $0.id == "pane-b" }?.filePreviewContext?.location,
      preview.location)
    XCTAssertEqual(
      neutralPanes.first { $0.id == "pane-b" }?.filePreviewContext?.scroll,
      FilePreviewScrollPosition())
    XCTAssertNil(neutralPanes.first { $0.id == "pane-changes" }?.changesContext?.selectedFile)
    XCTAssertFalse(try XCTUnwrap(shared.workspaceTabs.first).payload.contains("lastProgramTitle"))
    XCTAssertEqual(
      neutral.workspaces.first?.tabs.map { $0.layoutState.root },
      original.workspaces.first?.tabs.map { $0.layoutState.root })
    XCTAssertEqual(
      try planner.plan(
        from: SessionViewStateRows.overlay(state, on: shared), restoreOnStartup: .lastSession),
      original)

    shared.workspaceTabs.removeAll { $0.id == "tab-b" }
    shared.paneTabs.removeAll { $0.workspaceTabID == "tab-b" }
    shared.layoutSnapshots.removeAll { $0.workspaceTabID == "tab-b" }
    let reopened = try planner.plan(
      from: SessionViewStateRows.overlay(state, on: shared), restoreOnStartup: .lastSession)
    XCTAssertEqual(reopened.workspaces.first?.selectedTabID, "tab-a")
    XCTAssertEqual(reopened.workspaces.first?.tabs.first?.sidebarState.modeWidths[.git], 320)
    XCTAssertEqual(reopened.window, original.window)
    XCTAssertFalse(reopened.warnings.contains { $0.code == "selected_tab_missing" })
  }

  func testSharedContentIgnoresSplitBranchIDsButNotRatios() throws {
    let rows = try SessionRestoreFixture.legacyFlatRows(
      tabs: [SessionRestoreFixture.tabPayload(id: "tab-a", focusedPaneID: "pane-a")],
      panes: [
        SessionRestoreFixture.panePayload(id: "pane-a", tabID: "tab-a"),
        SessionRestoreFixture.panePayload(id: "pane-b", tabID: "tab-a"),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-a", paneIDs: ["pane-a", "pane-b"], slotIDs: ["slot-a", "slot-b"])
      ])
    func replacing(_ old: String, with new: String) -> SessionRowSnapshot {
      var changed = rows
      changed.layoutSnapshots = rows.layoutSnapshots.map {
        SessionLayoutSnapshotRow(
          workspaceTabID: $0.workspaceTabID, layoutVersion: $0.layoutVersion,
          payload: $0.payload.replacingOccurrences(of: old, with: new), updatedAt: $0.updatedAt)
      }
      return changed
    }
    let baseline = try SessionViewStateRows.sharedContent(rows)

    let renamed = replacing("branch-slot-b", with: "rebuilt-branch")
    XCTAssertNotEqual(renamed, rows)
    XCTAssertEqual(try SessionViewStateRows.sharedContent(renamed), baseline)
    XCTAssertNotEqual(
      try SessionViewStateRows.sharedContent(replacing("\"ratio\":0.5", with: "\"ratio\":0.3")),
      baseline)
  }

  private func windowRow(
    id: String,
    selectedTabID: WorkspaceTabID,
    x: Double,
    width: Double
  ) throws -> SessionWindowRow {
    SessionWindowRow(
      id: id,
      payload: try SessionRestoreFixture.json(
        SessionWindowPayloadV1(
          workspaceID: SessionRestoreFixture.workspaceID.rawValue,
          selectedWorkspaceTabID: selectedTabID.rawValue,
          windowFrame: SessionWindowFramePayloadV1(x: x, y: 20, width: width, height: 700),
          isMiniaturized: false,
          isFullscreen: false,
          updatedAt: SessionRestoreFixture.now
        )
      ),
      updatedAt: SessionRestoreFixture.now
    )
  }

  private func specPaneRow(
    id: PaneContentID,
    tabID: WorkspaceTabID,
    position: Int,
    usesNullReservedContextSlots: Bool
  ) throws -> SessionPaneTabRow {
    SessionPaneTabRow(
      id: id.rawValue,
      workspaceTabID: tabID.rawValue,
      position: position,
      kind: PaneKind.terminal.rawValue,
      payload: try specPanePayloadJSON(
        id: id,
        tabID: tabID,
        usesNullReservedContextSlots: usesNullReservedContextSlots
      ),
      updatedAt: SessionRestoreFixture.now
    )
  }

  private func specPanePayloadJSON(
    id: PaneContentID,
    tabID: WorkspaceTabID,
    usesNullReservedContextSlots: Bool
  ) throws -> String {
    let payload = SessionRestoreFixture.panePayload(id: id, tabID: tabID)
    let data = try JSONEncoder().encode(payload)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    object.removeValue(forKey: "browser")
    object.removeValue(forKey: "filePreview")
    object.removeValue(forKey: "changes")
    object.removeValue(forKey: "capturedPanel")
    if usesNullReservedContextSlots {
      object["browserContext"] = NSNull()
      object["filePreviewContext"] = NSNull()
      object["changesContext"] = NSNull()
      object["capturedPanelContext"] = NSNull()
    }
    let specData = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return String(decoding: specData, as: UTF8.self)
  }

}
