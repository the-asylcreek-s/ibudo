import CoreGraphics
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import XCTest

extension SessionRestorePlannerTests {
  func testPlannerRestoresValidSessionAndCompactsDisplayIndexes() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let rows = try SessionRestoreFixture.validTwoTabRows(
      tabPositions: [10, 20],
      panePositions: [7, 9],
      reportedCWD: "/repo/app"
    )
    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)
    XCTAssertEqual(plan.mode, .restored)
    let workspace = try restoredWorkspace(plan)
    XCTAssertEqual(plan.selectedWorkspaceID, WorkspaceStore.defaultWorkspaceID)
    XCTAssertEqual(workspace.tabs.map(\.id.rawValue), ["tab-a", "tab-b"])
    XCTAssertEqual(workspace.tabs.map(\.displayIndex), [1, 2])
    XCTAssertEqual(workspace.tabs[0].paneContents.map(\.displayIndex), [1, 2])
    XCTAssertEqual(workspace.tabs[0].paneContents[0].terminalContext?.requestedCWD, "/repo/app")
    XCTAssertNil(workspace.tabs[0].paneContents[0].terminalContext?.reportedCWD)
  }

  func testPlannerDecodesLegacyFlatRowsIntoDefaultWorkspace() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let rows = try SessionRestoreFixture.legacyFlatRows(
      selectedTabID: "tab-a",
      tabs: [SessionRestoreFixture.tabPayload(id: "tab-a", focusedPaneID: "pane-a")],
      panes: [SessionRestoreFixture.panePayload(id: "pane-a", tabID: "tab-a")],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-a",
          paneIDs: ["pane-a"],
          slotIDs: ["slot-a"]
        )
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.mode, .restored)
    XCTAssertEqual(plan.selectedWorkspaceID, WorkspaceStore.defaultWorkspaceID)
    let workspace = try restoredWorkspace(plan)
    XCTAssertEqual(workspace.id, WorkspaceStore.defaultWorkspaceID)
    XCTAssertEqual(workspace.selectedTabID?.rawValue, "tab-a")
    XCTAssertEqual(workspace.tabs.map(\.id.rawValue), ["tab-a"])
  }

  func testPlannerWarnsWhenLegacyFlatRowsRecoverBaseWorkspace() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let rows = try SessionRestoreFixture.legacyFlatRows(
      selectedTabID: "tab-a",
      tabs: [SessionRestoreFixture.tabPayload(id: "tab-a", focusedPaneID: "pane-a")],
      panes: [SessionRestoreFixture.panePayload(id: "pane-a", tabID: "tab-a")],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-a", paneIDs: ["pane-a"], slotIDs: ["slot-a"])
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.workspaces.map(\.id), [WorkspaceStore.defaultWorkspaceID])
    XCTAssertTrue(plan.warnings.contains { $0.code == "legacy_workspace_recovered" })
    XCTAssertTrue(plan.workspaces[0].warnings.contains { $0.code == "legacy_workspace_recovered" })
  }

  func testPlannerPrunesWorkspaceAwareTabsWhenWorkspaceRowsAreMissing() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let projectID = WorkspaceID("project")
    let rows = try SessionRestoreFixture.rows(
      selectedTabID: "project-tab",
      selectedWorkspaceID: projectID,
      workspaceRows: [],
      tabs: [SessionRestoreFixture.tabPayload(id: "project-tab", focusedPaneID: "pane-project")],
      tabWorkspaceIDs: [projectID],
      panes: [SessionRestoreFixture.panePayload(id: "pane-project", tabID: "project-tab")],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "project-tab", paneIDs: ["pane-project"], slotIDs: ["slot-project"])
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.workspaces.map(\.id), [WorkspaceStore.defaultWorkspaceID])
    XCTAssertNotEqual(plan.workspaces[0].tabs.map(\.id.rawValue), ["project-tab"])
    XCTAssertTrue(plan.workspaces[0].tabs[0].id.rawValue.hasPrefix("recovered-tab-base"))
    XCTAssertTrue(plan.restoredTerminalPaneIDs.isEmpty)
    XCTAssertTrue(plan.warnings.contains { $0.code == "tab_missing_workspace" })
    XCTAssertTrue(plan.warnings.contains { $0.code == "missing_base_workspace" })
  }

  func testPlannerDecodesMigratedLegacyWorkspaceWithFractionalTimestamps() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    var rows = try SessionRestoreFixture.legacyFlatRows(
      selectedTabID: "tab-a",
      tabs: [SessionRestoreFixture.tabPayload(id: "tab-a", focusedPaneID: "pane-a")],
      panes: [SessionRestoreFixture.panePayload(id: "pane-a", tabID: "tab-a")],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-a",
          paneIDs: ["pane-a"],
          slotIDs: ["slot-a"]
        )
      ]
    )
    rows.workspaces = [
      SessionWorkspaceRow(
        id: "base",
        windowID: SessionRestoreFixture.windowID,
        position: 0,
        payload: """
          {"version":1,"workspaceID":"base","name":"base","isDefault":true,"selectedWorkspaceTabID":"tab-a","createdAt":"2026-01-01T00:00:02.123Z","updatedAt":"2026-01-01T00:00:02.123Z"}
          """,
        updatedAt: SessionRestoreFixture.now
      )
    ]

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.mode, .restored)
    XCTAssertEqual(plan.workspaces.map(\.id), [WorkspaceStore.defaultWorkspaceID])
    XCTAssertEqual(plan.workspaces[0].tabs.map(\.id.rawValue), ["tab-a"])
    XCTAssertFalse(plan.warnings.contains { $0.recordID == "base" && $0.code == "invalid_json" })
  }

  func testPlannerUsesRowSelectedWorkspaceWhenWindowPayloadIsInvalid() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let projectID = WorkspaceID("project")
    var rows = try SessionRestoreFixture.rows(
      selectedTabID: "project-tab",
      selectedWorkspaceID: projectID,
      workspaceRows: [
        SessionRestoreFixture.workspaceRow(
          id: WorkspaceStore.defaultWorkspaceID, position: 1, name: "base", isDefault: true,
          selectedTabID: "base-tab"),
        SessionRestoreFixture.workspaceRow(
          id: projectID, position: 2, name: "Project", selectedTabID: "project-tab"),
      ],
      tabs: [
        SessionRestoreFixture.tabPayload(id: "base-tab", focusedPaneID: "pane-base"),
        SessionRestoreFixture.tabPayload(id: "project-tab", focusedPaneID: "pane-project"),
      ],
      tabWorkspaceIDs: [WorkspaceStore.defaultWorkspaceID, projectID],
      panes: [
        SessionRestoreFixture.panePayload(id: "pane-base", tabID: "base-tab"),
        SessionRestoreFixture.panePayload(id: "pane-project", tabID: "project-tab"),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "base-tab", paneIDs: ["pane-base"], slotIDs: ["slot-base"]),
        SessionRestoreFixture.layoutPayload(
          tabID: "project-tab", paneIDs: ["pane-project"], slotIDs: ["slot-project"]),
      ]
    )
    rows.windows = [
      SessionWindowRow(
        id: SessionRestoreFixture.windowID,
        selectedWorkspaceID: projectID.rawValue,
        payload: "{",
        updatedAt: SessionRestoreFixture.now
      )
    ]

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.selectedWorkspaceID, projectID)
    XCTAssertNil(plan.window)
    XCTAssertTrue(
      plan.warnings.contains {
        $0.code == "invalid_json" && $0.recordID == SessionRestoreFixture.windowID
      })
  }

  func testPlannerRecoversBaseWorkspaceForLegacyWindowWithoutValidTabs() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let rows = SessionRowSnapshot(
      windows: [
        SessionWindowRow(
          id: SessionRestoreFixture.windowID,
          payload: try SessionRestoreFixture.json(
            SessionWindowPayloadV1(
              workspaceID: "default",
              selectedWorkspaceTabID: nil,
              windowFrame: nil,
              isMiniaturized: false,
              isFullscreen: false,
              updatedAt: SessionRestoreFixture.now
            )
          ),
          updatedAt: SessionRestoreFixture.now
        )
      ],
      workspaceTabs: [],
      paneTabs: [],
      layoutSnapshots: [],
      updatedAt: SessionRestoreFixture.now
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.mode, .restored)
    XCTAssertEqual(plan.selectedWorkspaceID, WorkspaceStore.defaultWorkspaceID)
    XCTAssertEqual(plan.workspaces.map(\.id), [WorkspaceStore.defaultWorkspaceID])
    XCTAssertEqual(plan.workspaces[0].tabs.count, 1)
    XCTAssertTrue(plan.workspaces[0].tabs[0].id.rawValue.hasPrefix("recovered-tab-base"))
  }

  func testPlannerRestoresWorkspaceRowsInPersistedOrderAndCompactsPerWorkspaceIndexes() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let baseID = WorkspaceStore.defaultWorkspaceID
    let projectID = WorkspaceID("project")
    let rows = try SessionRestoreFixture.rows(
      selectedTabID: "project-tab-b",
      selectedWorkspaceID: projectID,
      workspaceRows: [
        SessionRestoreFixture.workspaceRow(
          id: projectID, position: 20, name: "Project", selectedTabID: "project-tab-b"),
        SessionRestoreFixture.workspaceRow(
          id: baseID, position: 10, name: "base", isDefault: true, selectedTabID: "base-tab"),
      ],
      tabs: [
        SessionRestoreFixture.tabPayload(id: "project-tab-a", focusedPaneID: "pane-pa"),
        SessionRestoreFixture.tabPayload(id: "base-tab", focusedPaneID: "pane-base"),
        SessionRestoreFixture.tabPayload(id: "project-tab-b", focusedPaneID: "pane-pb"),
      ],
      tabWorkspaceIDs: [projectID, baseID, projectID],
      tabPositions: [30, 10, 40],
      panes: [
        SessionRestoreFixture.panePayload(id: "pane-pa", tabID: "project-tab-a"),
        SessionRestoreFixture.panePayload(id: "pane-base", tabID: "base-tab"),
        SessionRestoreFixture.panePayload(id: "pane-pb", tabID: "project-tab-b"),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "project-tab-a", paneIDs: ["pane-pa"], slotIDs: ["slot-pa"]),
        SessionRestoreFixture.layoutPayload(
          tabID: "base-tab", paneIDs: ["pane-base"], slotIDs: ["slot-base"]),
        SessionRestoreFixture.layoutPayload(
          tabID: "project-tab-b", paneIDs: ["pane-pb"], slotIDs: ["slot-pb"]),
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.selectedWorkspaceID, projectID)
    XCTAssertEqual(plan.workspaces.map(\.id), [baseID, projectID])
    XCTAssertEqual(plan.workspaces.map(\.displayIndex), [1, 2])
    XCTAssertEqual(plan.workspaces[0].name, "base")
    XCTAssertTrue(plan.workspaces[0].isDefault)
    XCTAssertEqual(plan.workspaces[1].tabs.map(\.id.rawValue), ["project-tab-a", "project-tab-b"])
    XCTAssertEqual(plan.workspaces[1].tabs.map(\.displayIndex), [1, 2])
    XCTAssertEqual(plan.workspaces[1].selectedTabID?.rawValue, "project-tab-b")
  }

  func testPlannerWorkspaceRecordsBuildRestoredWorkspaceStore() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let baseID = WorkspaceStore.defaultWorkspaceID
    let projectID = WorkspaceID("project")
    let rows = try SessionRestoreFixture.rows(
      selectedTabID: "project-tab-b",
      selectedWorkspaceID: projectID,
      workspaceRows: [
        SessionRestoreFixture.workspaceRow(
          id: projectID, position: 20, name: "Project", selectedTabID: "project-tab-b"),
        SessionRestoreFixture.workspaceRow(
          id: baseID, position: 10, name: "base", isDefault: true, selectedTabID: "base-tab"),
      ],
      tabs: [
        SessionRestoreFixture.tabPayload(id: "project-tab-a", focusedPaneID: "pane-pa"),
        SessionRestoreFixture.tabPayload(id: "base-tab", focusedPaneID: "pane-base"),
        SessionRestoreFixture.tabPayload(id: "project-tab-b", focusedPaneID: "pane-pb"),
      ],
      tabWorkspaceIDs: [projectID, baseID, projectID],
      tabPositions: [30, 10, 40],
      panes: [
        SessionRestoreFixture.panePayload(id: "pane-pa", tabID: "project-tab-a"),
        SessionRestoreFixture.panePayload(id: "pane-base", tabID: "base-tab"),
        SessionRestoreFixture.panePayload(id: "pane-pb", tabID: "project-tab-b"),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "project-tab-a", paneIDs: ["pane-pa"], slotIDs: ["slot-pa"]),
        SessionRestoreFixture.layoutPayload(
          tabID: "base-tab", paneIDs: ["pane-base"], slotIDs: ["slot-base"]),
        SessionRestoreFixture.layoutPayload(
          tabID: "project-tab-b", paneIDs: ["pane-pb"], slotIDs: ["slot-pb"]),
      ]
    )
    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let store = WorkspaceStore(
      restoredWorkspaces: plan.workspaces.map { restoredWorkspaceRecord(from: $0) },
      selectedWorkspaceID: try XCTUnwrap(plan.selectedWorkspaceID),
      defaultTerminalCWD: "/Users/example"
    )

    XCTAssertEqual(store.workspaces.map(\.id), [baseID, projectID])
    XCTAssertEqual(store.workspaces.map(\.displayIndex), [1, 2])
    XCTAssertEqual(store.selectedWorkspaceID, projectID)
    XCTAssertEqual(store.workspaces[0].tabStore.tabs.map(\.id.rawValue), ["base-tab"])
    XCTAssertEqual(
      store.workspaces[1].tabStore.tabs.map(\.id.rawValue),
      [
        "project-tab-a", "project-tab-b",
      ])
    XCTAssertEqual(store.workspaces[1].tabStore.selectedTabID, "project-tab-b")
  }

  func testPlannerKeepsCanonicalBaseAndPrunesDuplicateBaseRowsWithOwnedRows() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let baseID = WorkspaceStore.defaultWorkspaceID
    var rows = try SessionRestoreFixture.rows(
      selectedTabID: "base-tab",
      selectedWorkspaceID: baseID,
      workspaceRows: [
        SessionRestoreFixture.workspaceRow(
          id: baseID, position: 1, name: "base", isDefault: true, selectedTabID: "base-tab"),
        SessionRestoreFixture.workspaceRow(
          id: baseID, position: 2, name: "Duplicate Base", isDefault: true,
          selectedTabID: "duplicate-tab"),
      ],
      tabs: [
        SessionRestoreFixture.tabPayload(id: "base-tab", focusedPaneID: "pane-base"),
        SessionRestoreFixture.tabPayload(id: "duplicate-tab", focusedPaneID: "pane-duplicate"),
      ],
      tabWorkspaceIDs: [baseID, baseID],
      panes: [
        SessionRestoreFixture.panePayload(id: "pane-base", tabID: "base-tab"),
        SessionRestoreFixture.panePayload(id: "pane-duplicate", tabID: "duplicate-tab"),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "base-tab", paneIDs: ["pane-base"], slotIDs: ["slot-base"]),
        SessionRestoreFixture.layoutPayload(
          tabID: "duplicate-tab", paneIDs: ["pane-duplicate"], slotIDs: ["slot-duplicate"]),
      ]
    )
    rows.workspaces[1] = try SessionRestoreFixture.workspaceRow(
      id: "default", position: 2, name: "Duplicate Base", isDefault: true,
      selectedTabID: "duplicate-tab", payloadID: "default")
    rows.workspaceTabs[1] = try workspaceTabRow(
      id: "duplicate-tab",
      workspaceID: "default",
      payloadWorkspaceID: "default",
      focusedPaneID: "pane-duplicate"
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.workspaces.map(\.id), [baseID])
    XCTAssertEqual(plan.workspaces[0].name, "base")
    XCTAssertEqual(plan.workspaces[0].selectedTabID?.rawValue, "base-tab")
    XCTAssertEqual(plan.workspaces[0].tabs.map(\.id.rawValue), ["base-tab"])
    XCTAssertTrue(plan.warnings.contains { $0.code == "duplicate_base_workspace" })
  }

  func testPlannerKeepsCanonicalBaseWhenLegacyDefaultBaseSortsFirst() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let baseID = WorkspaceStore.defaultWorkspaceID
    var rows = try SessionRestoreFixture.rows(
      selectedTabID: "base-tab",
      selectedWorkspaceID: baseID,
      workspaceRows: [
        SessionRestoreFixture.workspaceRow(
          id: "default", position: 1, name: "Legacy Default", isDefault: true,
          selectedTabID: "default-tab", payloadID: "default"),
        SessionRestoreFixture.workspaceRow(
          id: baseID, position: 2, name: "base", isDefault: true, selectedTabID: "base-tab"),
      ],
      tabs: [
        SessionRestoreFixture.tabPayload(id: "base-tab", focusedPaneID: "pane-base"),
        SessionRestoreFixture.tabPayload(id: "default-tab", focusedPaneID: "pane-default"),
      ],
      tabWorkspaceIDs: [baseID, baseID],
      panes: [
        SessionRestoreFixture.panePayload(id: "pane-base", tabID: "base-tab"),
        SessionRestoreFixture.panePayload(id: "pane-default", tabID: "default-tab"),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "base-tab", paneIDs: ["pane-base"], slotIDs: ["slot-base"]),
        SessionRestoreFixture.layoutPayload(
          tabID: "default-tab", paneIDs: ["pane-default"], slotIDs: ["slot-default"]),
      ]
    )
    rows.workspaceTabs[1] = try workspaceTabRow(
      id: "default-tab",
      workspaceID: "default",
      payloadWorkspaceID: "default",
      focusedPaneID: "pane-default"
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.workspaces.map(\.id), [baseID])
    XCTAssertEqual(plan.workspaces[0].name, "base")
    XCTAssertEqual(plan.workspaces[0].selectedTabID?.rawValue, "base-tab")
    XCTAssertEqual(plan.workspaces[0].tabs.map(\.id.rawValue), ["base-tab"])
    XCTAssertTrue(plan.warnings.contains { $0.code == "duplicate_base_workspace" })
  }

  func testPlannerRecoversMissingBaseAndKeepsValidNonDefaultWorkspace() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let projectID = WorkspaceID("project")
    var rows = try SessionRestoreFixture.rows(
      selectedTabID: "project-tab",
      selectedWorkspaceID: projectID,
      workspaceRows: [
        SessionRestoreFixture.workspaceRow(
          id: projectID, position: 2, name: "Project", selectedTabID: "project-tab")
      ],
      tabs: [SessionRestoreFixture.tabPayload(id: "project-tab", focusedPaneID: "pane-project")],
      tabWorkspaceIDs: [projectID],
      panes: [SessionRestoreFixture.panePayload(id: "pane-project", tabID: "project-tab")],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "project-tab", paneIDs: ["pane-project"], slotIDs: ["slot-project"])
      ]
    )
    rows.workspaces.insert(
      try SessionRestoreFixture.workspaceRow(
        id: WorkspaceStore.defaultWorkspaceID, position: 1, name: "Broken", isDefault: true,
        selectedTabID: "base-tab", payloadID: "wrong-base"),
      at: 0
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.workspaces.map(\.id), [WorkspaceStore.defaultWorkspaceID, projectID])
    XCTAssertEqual(plan.workspaces.map(\.displayIndex), [1, 2])
    XCTAssertEqual(plan.workspaces[0].name, "base")
    XCTAssertEqual(plan.workspaces[0].tabs.count, 1)
    XCTAssertTrue(plan.workspaces[0].tabs[0].id.rawValue.hasPrefix("recovered-tab-"))
    XCTAssertEqual(plan.workspaces[1].tabs.map(\.id.rawValue), ["project-tab"])
    XCTAssertTrue(plan.warnings.contains { $0.code == "workspace_id_mismatch" })
    XCTAssertTrue(plan.warnings.contains { $0.code == "missing_base_workspace" })
    XCTAssertTrue(plan.workspaces[0].warnings.contains { $0.code == "missing_base_workspace" })
  }

  func testPlannerRecoversTabsForKeptBaseAndEmptyNonDefaultWorkspace() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let projectID = WorkspaceID("project")
    let rows = try SessionRestoreFixture.rows(
      selectedTabID: nil,
      selectedWorkspaceID: projectID,
      workspaceRows: [
        SessionRestoreFixture.workspaceRow(
          id: WorkspaceStore.defaultWorkspaceID, position: 1, name: "base", isDefault: true,
          selectedTabID: "missing-base-tab"),
        SessionRestoreFixture.workspaceRow(
          id: projectID, position: 2, name: "Project", selectedTabID: "missing-project-tab"),
      ],
      tabs: [],
      panes: []
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.mode, .restored)
    XCTAssertEqual(plan.workspaces.map(\.id), [WorkspaceStore.defaultWorkspaceID, projectID])
    XCTAssertEqual(plan.workspaces[0].name, "base")
    XCTAssertEqual(plan.workspaces[1].name, "Project")
    XCTAssertEqual(plan.workspaces.map { $0.tabs.count }, [1, 1])
    XCTAssertTrue(plan.restoredTerminalPaneIDs.isEmpty)
    XCTAssertTrue(plan.warnings.contains { $0.code == "workspace_missing_tabs" })
    XCTAssertTrue(plan.workspaces[0].warnings.contains { $0.code == "workspace_missing_tabs" })
    XCTAssertTrue(plan.workspaces[1].warnings.contains { $0.code == "workspace_missing_tabs" })
  }

  func testPlannerPrunesInvalidWorkspaceAndTabsReferencingMissingWorkspaces() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let projectID = WorkspaceID("project")
    var rows = try SessionRestoreFixture.rows(
      selectedTabID: "base-tab",
      selectedWorkspaceID: projectID,
      workspaceRows: [
        SessionRestoreFixture.workspaceRow(
          id: WorkspaceStore.defaultWorkspaceID, position: 1, name: "base", isDefault: true,
          selectedTabID: "base-tab"),
        SessionRestoreFixture.workspaceRow(
          id: projectID, position: 2, name: "Project", selectedTabID: "project-tab",
          payloadID: "wrong-project"),
      ],
      tabs: [
        SessionRestoreFixture.tabPayload(id: "base-tab", focusedPaneID: "pane-base"),
        SessionRestoreFixture.tabPayload(id: "project-tab", focusedPaneID: "pane-project"),
        SessionRestoreFixture.tabPayload(
          id: "missing-workspace-tab", focusedPaneID: "pane-missing"),
      ],
      tabWorkspaceIDs: [WorkspaceStore.defaultWorkspaceID, projectID, "missing-workspace"],
      panes: [
        SessionRestoreFixture.panePayload(id: "pane-base", tabID: "base-tab"),
        SessionRestoreFixture.panePayload(id: "pane-project", tabID: "project-tab"),
        SessionRestoreFixture.panePayload(id: "pane-missing", tabID: "missing-workspace-tab"),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "base-tab", paneIDs: ["pane-base"], slotIDs: ["slot-base"]),
        SessionRestoreFixture.layoutPayload(
          tabID: "project-tab", paneIDs: ["pane-project"], slotIDs: ["slot-project"]),
        SessionRestoreFixture.layoutPayload(
          tabID: "missing-workspace-tab", paneIDs: ["pane-missing"], slotIDs: ["slot-missing"]),
      ]
    )
    rows.workspaceTabs[2] = try workspaceTabRow(
      id: "missing-workspace-tab",
      workspaceID: "missing-workspace",
      payloadWorkspaceID: "missing-workspace",
      focusedPaneID: "pane-missing"
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.workspaces.map(\.id), [WorkspaceStore.defaultWorkspaceID])
    XCTAssertEqual(plan.workspaces[0].tabs.map(\.id.rawValue), ["base-tab"])
    XCTAssertTrue(plan.warnings.contains { $0.code == "workspace_id_mismatch" })
    XCTAssertTrue(plan.warnings.contains { $0.code == "tab_missing_workspace" })
  }

  func testPlannerPrunesWorkspaceTabIdentityAndOwnershipMismatches() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    var rows = try SessionRestoreFixture.rows(
      selectedTabID: "tab-a",
      selectedWorkspaceID: WorkspaceStore.defaultWorkspaceID,
      workspaceRows: [
        SessionRestoreFixture.workspaceRow(
          id: WorkspaceStore.defaultWorkspaceID, position: 1, name: "base", isDefault: true,
          selectedTabID: "tab-a")
      ],
      tabs: [
        SessionRestoreFixture.tabPayload(id: "tab-a", focusedPaneID: "pane-a"),
        SessionRestoreFixture.tabPayload(id: "tab-b", focusedPaneID: "pane-b"),
        SessionRestoreFixture.tabPayload(id: "tab-c", focusedPaneID: "pane-c"),
      ],
      tabWorkspaceIDs: [
        WorkspaceStore.defaultWorkspaceID, WorkspaceStore.defaultWorkspaceID,
        WorkspaceStore.defaultWorkspaceID,
      ],
      panes: [
        SessionRestoreFixture.panePayload(id: "pane-a", tabID: "tab-a"),
        SessionRestoreFixture.panePayload(id: "pane-b", tabID: "tab-b"),
        SessionRestoreFixture.panePayload(id: "pane-c", tabID: "tab-c"),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-a", paneIDs: ["pane-a"], slotIDs: ["slot-a"]),
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-b", paneIDs: ["pane-b"], slotIDs: ["slot-b"]),
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-c", paneIDs: ["pane-c"], slotIDs: ["slot-c"]),
      ]
    )
    rows.workspaceTabs[1] = try workspaceTabRow(
      id: "tab-b",
      payloadID: "tab-b-payload",
      workspaceID: WorkspaceStore.defaultWorkspaceID.rawValue,
      payloadWorkspaceID: WorkspaceStore.defaultWorkspaceID.rawValue,
      focusedPaneID: "pane-b"
    )
    rows.workspaceTabs[2] = try workspaceTabRow(
      id: "tab-c",
      workspaceID: WorkspaceStore.defaultWorkspaceID.rawValue,
      payloadWorkspaceID: "other-workspace",
      focusedPaneID: "pane-c"
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.workspaces[0].tabs.map(\.id.rawValue), ["tab-a"])
    XCTAssertTrue(plan.warnings.contains { $0.code == "tab_id_mismatch" })
    XCTAssertTrue(plan.warnings.contains { $0.code == "tab_workspace_mismatch" })
  }

  func testPlannerWarnsForWindowSelectedWorkspaceRowPayloadMismatchAndFallsBack() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let projectID = WorkspaceID("project")
    let rows = try SessionRestoreFixture.rows(
      selectedTabID: "base-tab",
      selectedWorkspaceID: WorkspaceStore.defaultWorkspaceID,
      workspaceRows: [
        SessionRestoreFixture.workspaceRow(
          id: WorkspaceStore.defaultWorkspaceID, position: 1, name: "base", isDefault: true,
          selectedTabID: "base-tab"),
        SessionRestoreFixture.workspaceRow(
          id: projectID, position: 2, name: "Project", selectedTabID: "project-tab"),
      ],
      tabs: [
        SessionRestoreFixture.tabPayload(id: "base-tab", focusedPaneID: "pane-base"),
        SessionRestoreFixture.tabPayload(id: "project-tab", focusedPaneID: "pane-project"),
      ],
      tabWorkspaceIDs: [WorkspaceStore.defaultWorkspaceID, projectID],
      panes: [
        SessionRestoreFixture.panePayload(id: "pane-base", tabID: "base-tab"),
        SessionRestoreFixture.panePayload(id: "pane-project", tabID: "project-tab"),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "base-tab", paneIDs: ["pane-base"], slotIDs: ["slot-base"]),
        SessionRestoreFixture.layoutPayload(
          tabID: "project-tab", paneIDs: ["pane-project"], slotIDs: ["slot-project"]),
      ]
    )
    var mismatchedRows = rows
    mismatchedRows.windows[0] = SessionWindowRow(
      id: SessionRestoreFixture.windowID,
      selectedWorkspaceID: "missing-workspace",
      payload: try SessionRestoreFixture.json(
        SessionWindowPayloadV2(
          selectedWorkspaceID: projectID.rawValue,
          windowFrame: nil,
          isMiniaturized: false,
          isFullscreen: false,
          updatedAt: SessionRestoreFixture.now
        )
      ),
      updatedAt: SessionRestoreFixture.now
    )

    let plan = try planner.plan(from: mismatchedRows, restoreOnStartup: .lastSession)

    XCTAssertEqual(plan.selectedWorkspaceID, projectID)
    XCTAssertTrue(plan.warnings.contains { $0.code == "window_selected_workspace_mismatch" })
  }

  func testPlannerDropsInvalidPaneAndRecoversLayout() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let rows = try SessionRestoreFixture.rowsWithMissingPaneRecord()
    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)
    XCTAssertEqual(plan.mode, .restored)
    let workspace = try restoredWorkspace(plan)
    XCTAssertEqual(workspace.tabs.count, 1)
    XCTAssertEqual(workspace.tabs[0].paneContents.map(\.id.rawValue), ["pane-a"])
    XCTAssertFalse(plan.warnings.isEmpty)
    XCTAssertEqual(
      workspace.tabs[0].layoutState.validationResult(
        contentIDs: Set(workspace.tabs[0].paneContents.map(\.id))),
      .valid
    )
  }

  func testPlannerReturnsDefaultWhenRestoreDisabledWithoutDeletingRows() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let plan = try planner.plan(from: rows, restoreOnStartup: .empty)
    XCTAssertEqual(plan.mode, .disabled)
    XCTAssertFalse(plan.containsRestorableStructure)
    XCTAssertNil(plan.selectedWorkspaceID)
    XCTAssertTrue(plan.workspaces.isEmpty)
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

    let workspace = try restoredWorkspace(plan)
    XCTAssertEqual(workspace.tabs.map(\.id.rawValue), ["tab-b"])
    XCTAssertEqual(workspace.tabs[0].paneContents.map(\.id.rawValue), ["recovered-pane-tab-b"])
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

    let workspace = try restoredWorkspace(plan)
    XCTAssertEqual(workspace.tabs.map(\.id.rawValue), ["tab-b"])
    XCTAssertEqual(workspace.tabs[0].paneContents.map(\.id.rawValue), ["recovered-pane-tab-b"])
    XCTAssertGreaterThanOrEqual(plan.warnings.count, 4)
  }

  func testPlannerPrunesPaneKindMismatchesAndUnknownKinds() throws {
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
    rows.paneTabs[2] = SessionPaneTabRow(
      id: "pane-c",
      workspaceTabID: "tab-b",
      position: 1,
      kind: "futurePane",
      payload: try SessionRestoreFixture.json(
        SessionPanePayloadV1(
          workspaceTabID: "tab-b",
          paneContentID: "pane-c",
          kind: "futurePane",
          generatedTitle: "Future Pane",
          lastProgramTitle: nil,
          terminalContext: nil,
          sanitizedEnvironmentOverrides: [:],
          browserContext: nil,
          filePreviewContext: nil,
          changesContext: nil,
          capturedPanelContext: nil,
          createdAt: SessionRestoreFixture.now,
          updatedAt: SessionRestoreFixture.now
        )
      ),
      updatedAt: SessionRestoreFixture.now
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(
      try restoredWorkspace(plan).tabs.flatMap { $0.paneContents.map(\.id.rawValue) },
      [
        "pane-b", "recovered-pane-tab-b",
      ])
    XCTAssertEqual(plan.restoredTerminalPaneIDs.map(\.rawValue), ["pane-b"])
    XCTAssertTrue(plan.restoredSSHTerminalPaneIDs.isEmpty)
    XCTAssertTrue(plan.warnings.contains { $0.code == "pane_kind_mismatch" })
    XCTAssertTrue(plan.warnings.contains { $0.code == "unknown_pane_kind" })
    XCTAssertFalse(plan.warnings.contains { $0.code == "unsupported_pane_kind" })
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

  private func workspaceTabRow(
    id: String,
    payloadID: String? = nil,
    workspaceID: String,
    payloadWorkspaceID: String,
    focusedPaneID: PaneContentID
  ) throws -> SessionWorkspaceTabRow {
    SessionWorkspaceTabRow(
      id: id,
      windowID: SessionRestoreFixture.windowID,
      workspaceID: workspaceID,
      position: 1,
      payload: try SessionRestoreFixture.json(
        SessionWorkspaceTabPayloadV2(
          SessionRestoreFixture.tabPayload(
            id: WorkspaceTabID(payloadID ?? id),
            focusedPaneID: focusedPaneID
          ),
          workspaceID: payloadWorkspaceID
        )
      ),
      updatedAt: SessionRestoreFixture.now
    )
  }

  private func restoredWorkspaceRecord(
    from workspace: RestoredSessionWorkspace
  ) -> RestoredWorkspaceRecord {
    RestoredWorkspaceRecord(
      id: workspace.id,
      displayIndex: workspace.displayIndex,
      name: workspace.name,
      isDefault: workspace.isDefault,
      selectedTabID: workspace.selectedTabID ?? workspace.tabs.first?.id ?? "missing-tab",
      tabs: workspace.tabs,
      createdAt: workspace.createdAt,
      updatedAt: workspace.updatedAt
    )
  }

}
