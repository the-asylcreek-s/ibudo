import CoreGraphics
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@MainActor
final class SessionRestorePlannerTests: XCTestCase {
  func testPlannerRestoresValidSessionAndCompactsDisplayIndexes() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let rows = try SessionRestoreFixture.validTwoTabRows(
      tabPositions: [10, 20],
      panePositions: [7, 9],
      reportedCWD: "/repo/app"
    )
    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)
    XCTAssertEqual(plan.mode, .restored)
    XCTAssertEqual(plan.tabs.map(\.id.rawValue), ["tab-a", "tab-b"])
    XCTAssertEqual(plan.tabs.map(\.displayIndex), [1, 2])
    XCTAssertEqual(plan.tabs[0].paneContents.map(\.displayIndex), [1, 2])
    XCTAssertEqual(plan.tabs[0].paneContents[0].terminalContext?.requestedCWD, "/repo/app")
    XCTAssertNil(plan.tabs[0].paneContents[0].terminalContext?.reportedCWD)
  }

  func testPlannerDropsInvalidPaneAndRecoversLayout() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let rows = try SessionRestoreFixture.rowsWithMissingPaneRecord()
    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)
    XCTAssertEqual(plan.mode, .restored)
    XCTAssertEqual(plan.tabs.count, 1)
    XCTAssertEqual(plan.tabs[0].paneContents.map(\.id.rawValue), ["pane-a"])
    XCTAssertFalse(plan.warnings.isEmpty)
    XCTAssertEqual(
      plan.tabs[0].layoutState.validationResult(
        contentIDs: Set(plan.tabs[0].paneContents.map(\.id))),
      .valid
    )
  }

  func testPlannerReturnsDefaultWhenRestoreDisabledWithoutDeletingRows() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let plan = try planner.plan(from: rows, restoreOnStartup: .empty)
    XCTAssertEqual(plan.mode, .disabled)
    XCTAssertFalse(plan.containsRestorableStructure)
    XCTAssertNil(plan.selectedTabID)
    XCTAssertTrue(plan.tabs.isEmpty)
  }

  func testPlannerRejectsUnsupportedPayloadVersionsAndInvalidJSONWithWarnings() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    var rows = try SessionRestoreFixture.validTwoTabRows()
    rows.workspaceTabs[0] = SessionWorkspaceTabRow(
      id: "tab-a",
      windowID: SessionRestoreFixture.windowID,
      position: 1,
      payload: try SessionRestoreFixture.json(
        SessionRestoreFixture.tabPayload(id: "tab-a", version: 2)
      ),
      updatedAt: SessionRestoreFixture.now
    )
    rows.paneTabs[2] = SessionPaneTabRow(
      id: "pane-c",
      workspaceTabID: "tab-b",
      position: 1,
      kind: PaneKind.terminal.rawValue,
      payload: "{",
      updatedAt: SessionRestoreFixture.now
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.tabs.map(\.id.rawValue), ["tab-b"])
    XCTAssertEqual(plan.tabs[0].paneContents.map(\.id.rawValue), ["recovered-pane-tab-b"])
    XCTAssertTrue(plan.warnings.contains { $0.recordID == "tab-a" })
    XCTAssertTrue(plan.warnings.contains { $0.recordID == "pane-c" })
  }

  func testPlannerPrunesMirroredIdentityMismatches() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    var rows = try SessionRestoreFixture.validTwoTabRows()
    rows.workspaceTabs[0] = try tabRow(id: "tab-a", payloadID: "tab-mismatch")
    rows.paneTabs[1] = try paneRow(
      id: "pane-b",
      rowTabID: "tab-a",
      payloadPaneID: "pane-b",
      payloadTabID: "tab-mismatch",
      rowKind: .terminal,
      payloadKind: .terminal
    )
    rows.paneTabs[2] = try paneRow(
      id: "pane-c",
      rowTabID: "tab-b",
      payloadPaneID: "pane-mismatch",
      payloadTabID: "tab-b",
      rowKind: .terminal,
      payloadKind: .terminal
    )
    rows.layoutSnapshots[1] = try layoutRow(
      rowTabID: "tab-b",
      payloadTabID: "tab-mismatch",
      rowVersion: 1,
      layoutVersion: 1
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.tabs.map(\.id.rawValue), ["tab-b"])
    XCTAssertEqual(plan.tabs[0].paneContents.map(\.id.rawValue), ["recovered-pane-tab-b"])
    XCTAssertGreaterThanOrEqual(plan.warnings.count, 4)
  }

  func testPlannerPrunesPaneKindMismatchesUnknownKindsAndUnsupportedKnownKinds() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    var rows = try SessionRestoreFixture.validTwoTabRows()
    rows.paneTabs[0] = try paneRow(
      id: "pane-a",
      rowTabID: "tab-a",
      payloadPaneID: "pane-a",
      payloadTabID: "tab-a",
      rowKind: .terminal,
      payloadKind: .browser
    )
    rows.paneTabs[1] = try paneRow(
      id: "pane-b",
      rowTabID: "tab-a",
      payloadPaneID: "pane-b",
      payloadTabID: "tab-a",
      rowKind: .sshTerminal,
      payloadKind: .sshTerminal
    )
    rows.paneTabs[2] = SessionPaneTabRow(
      id: "pane-c",
      workspaceTabID: "tab-b",
      position: 1,
      kind: "futurePane",
      payload: try SessionRestoreFixture.json(
        SessionRestoreFixture.panePayload(id: "pane-c", tabID: "tab-b", kind: .terminal)
      ),
      updatedAt: SessionRestoreFixture.now
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(
      plan.tabs.flatMap { $0.paneContents.map(\.id.rawValue) },
      [
        "recovered-pane-tab-a", "recovered-pane-tab-b",
      ])
    XCTAssertTrue(plan.restoredTerminalPaneIDs.isEmpty)
  }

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

    XCTAssertEqual(plan.tabs.map(\.id.rawValue), ["tab-a"])
    XCTAssertEqual(plan.tabs[0].paneContents.map(\.id.rawValue), ["pane-a"])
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

    XCTAssertEqual(plan.tabs[0].paneContents.map(\.id.rawValue), ["recovered-pane-tab-a"])
    XCTAssertEqual(plan.tabs[0].paneContents[0].terminalContext?.requestedCWD, "/Users/example")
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

    XCTAssertEqual(plan.tabs[0].paneContents.map(\.id), paneIDs)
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
    XCTAssertEqual(plan.tabs[0].paneContents.map(\.id.rawValue), ["recovered-pane-tab-a"])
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
    XCTAssertEqual(plan.tabs.count, 1)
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

    XCTAssertEqual(plan.tabs[0].focusState.focusedPaneContentID?.rawValue, "pane-4")
    XCTAssertEqual(plan.tabs[0].focusState.focusHistory.count, 20)
    XCTAssertEqual(Set(plan.tabs[0].focusState.focusHistory).count, 20)
    XCTAssertFalse(plan.tabs[0].focusState.focusHistory.contains("missing"))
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

    XCTAssertEqual(
      planWithoutTerminalFallback.tabs[0].focusState.focusedPaneContentID?.rawValue, "pane-c")
    XCTAssertEqual(
      planWithoutTerminalFallback.tabs[0].focusState.lastFocusedTerminalLikePaneContentID?.rawValue,
      "pane-c")
    XCTAssertEqual(
      planWithInvalidTerminalFallback.tabs[0].focusState.focusedPaneContentID?.rawValue, "pane-c")
    XCTAssertEqual(
      planWithInvalidTerminalFallback.tabs[0].focusState.lastFocusedTerminalLikePaneContentID?
        .rawValue, "pane-c")
  }

  func testPlannerPreservesValidLayoutSlotsAndRecoversInvalidLayoutsWithDeterministicSlots() throws
  {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    var validRows = try SessionRestoreFixture.validTwoTabRows()
    var validPlan = try planner.plan(from: validRows, restoreOnStartup: .lastSession)
    XCTAssertEqual(
      validPlan.tabs[0].layoutState.root.leafSlotIDs.map(\.rawValue),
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
      validPlan.tabs[0].layoutState.root.leafSlotIDs.map(\.rawValue),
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

    let restoredPaneIDs = plan.tabs[0].paneContents.map(\.id.rawValue)
    let layoutPaneIDs = plan.tabs[0].layoutState.slotRecords.flatMap(\.contentIDs).map(\.rawValue)
    XCTAssertEqual(restoredPaneIDs, ["pane-a", "pane-b"])
    XCTAssertEqual(layoutPaneIDs, restoredPaneIDs)
    XCTAssertEqual(plan.restoredTerminalPaneIDs.map(\.rawValue), restoredPaneIDs)
    XCTAssertEqual(
      plan.tabs[0].layoutState.root.leafSlotIDs.map(\.rawValue),
      [
        "recovered-slot-tab-a-1", "recovered-slot-tab-a-2",
      ])
    XCTAssertEqual(
      plan.tabs[0].layoutState.validationResult(
        contentIDs: Set(plan.tabs[0].paneContents.map(\.id))),
      .valid
    )
    XCTAssertTrue(
      plan.warnings.contains { $0.code == "layout_missing_panes" && $0.recordID == "tab-a" })
  }

  func testPlannerClearsRestoredTerminalEnvironmentOverrides() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let denied = [
      "IBUDO_WORKSPACE_ID": "workspace-main",
      "IBUDO_WORKSPACE_TAB_ID": "tab-a",
      "IBUDO_PANE_ID": "pane-a",
      "IBUDO_PANE_INDEX": "1",
      "IBUDO_SOCKET_PATH": "/tmp/socket",
      "PATH": "/custom",
      "SECRET_TOKEN": "secret",
      "SHELL": "/bin/zsh",
      "CUSTOM_VALUE": "kept-by-storage-not-restore",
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
      context: SessionRestoreFixture.terminalContext(environmentOverrides: denied)
    )

    let plan = try planner.plan(from: mutableRows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.tabs[0].paneContents[0].terminalContext?.environmentOverrides, [:])
    XCTAssertEqual(plan.tabs[0].paneContents[0].terminalContext?.shellIntegrationStatus, .requested)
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
    XCTAssertEqual(plan.selectedTabID?.rawValue, "tab-a")
    XCTAssertEqual(plan.tabs[0].sidebarState.activeMode, .git)
    XCTAssertEqual(plan.tabs[0].sidebarState.isVisible, false)
    XCTAssertEqual(plan.tabs[0].sidebarState.modeWidths[.git], 320)
    XCTAssertEqual(plan.tabs[0].focusState.focusedPaneContentID?.rawValue, "pane-a")
    XCTAssertEqual(plan.tabs[0].focusState.lastFocusedTerminalLikePaneContentID?.rawValue, "pane-b")
    XCTAssertEqual(plan.tabs[0].fallbackTitle, "Tab 1")
    XCTAssertEqual(plan.tabs[0].paneContents[0].fallbackTitle, "Terminal 1")
    XCTAssertEqual(plan.tabs[0].paneContents[1].fallbackTitle, "Terminal 2")
    XCTAssertNil(plan.tabs[0].userTitleOverride)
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

    XCTAssertEqual(plan.selectedTabID?.rawValue, "tab-a")
    XCTAssertEqual(plan.window?.id, SessionRestoreFixture.windowID)
    XCTAssertEqual(plan.window?.selectedTabID.rawValue, "tab-a")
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
    XCTAssertEqual(plan.window?.selectedTabID.rawValue, "tab-b")
    XCTAssertEqual(plan.selectedTabID?.rawValue, "tab-b")
    XCTAssertEqual(plan.window?.frame?.origin.x, 10)
    XCTAssertEqual(plan.window?.frame?.size.width, 800)
    XCTAssertTrue(
      plan.warnings.contains { $0.code == "duplicate_window" && $0.recordID == "window-z" })
  }

  func testPlannerPreservesProgramFallbackTitlesWithoutUserTitleOverrides() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let rows = try SessionRestoreFixture.rows(
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: tabID,
          generatedTitle: "Tab 10",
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

    XCTAssertEqual(plan.tabs[0].fallbackTitle, "vim")
    XCTAssertEqual(plan.tabs[0].paneContents[0].fallbackTitle, "top")
    XCTAssertNil(plan.tabs[0].userTitleOverride)
    XCTAssertNil(plan.tabs[0].paneContents[0].titleOverride)
  }

  func testPlannerPreservesNonDefaultGeneratedFallbackTitlesWithoutUserTitleOverrides() throws {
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

    XCTAssertEqual(plan.tabs[0].fallbackTitle, "Project Logs")
    XCTAssertEqual(plan.tabs[0].paneContents[0].fallbackTitle, "Dev Server")
    XCTAssertNil(plan.tabs[0].userTitleOverride)
    XCTAssertNil(plan.tabs[0].paneContents[0].titleOverride)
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
    XCTAssertNil(empty.selectedTabID)
    XCTAssertEqual(empty.tabs, [])
    XCTAssertFalse(disabled.containsRestorableStructure)
    XCTAssertFalse(empty.containsRestorableStructure)
    XCTAssertTrue(restored.containsRestorableStructure)
    XCTAssertTrue(recovered.containsRestorableStructure)
  }

  private func tabRow(id: String, payloadID: String) throws -> SessionWorkspaceTabRow {
    SessionWorkspaceTabRow(
      id: id,
      windowID: SessionRestoreFixture.windowID,
      position: 1,
      payload: try SessionRestoreFixture.json(
        SessionRestoreFixture.tabPayload(id: WorkspaceTabID(payloadID))),
      updatedAt: SessionRestoreFixture.now
    )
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

  private func paneRow(
    id: String,
    rowTabID: String,
    payloadPaneID: String,
    payloadTabID: String,
    rowKind: PaneKind,
    payloadKind: PaneKind,
    context: TerminalPaneContext? = SessionRestoreFixture.terminalContext()
  ) throws -> SessionPaneTabRow {
    SessionPaneTabRow(
      id: id,
      workspaceTabID: rowTabID,
      position: 1,
      kind: rowKind.rawValue,
      payload: try SessionRestoreFixture.json(
        SessionRestoreFixture.panePayload(
          id: PaneContentID(payloadPaneID),
          tabID: WorkspaceTabID(payloadTabID),
          kind: payloadKind,
          terminalContext: context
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

  private func layoutRow(
    rowTabID: String,
    payloadTabID: String,
    rowVersion: Int,
    layoutVersion: Int
  ) throws -> SessionLayoutSnapshotRow {
    SessionLayoutSnapshotRow(
      workspaceTabID: rowTabID,
      layoutVersion: rowVersion,
      payload: try SessionRestoreFixture.json(
        SessionRestoreFixture.layoutPayload(
          tabID: WorkspaceTabID(payloadTabID),
          paneIDs: ["pane-a"],
          slotIDs: ["slot-a"],
          layoutVersion: layoutVersion
        )
      ),
      updatedAt: SessionRestoreFixture.now
    )
  }
}
