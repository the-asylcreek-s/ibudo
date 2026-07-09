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

  func testPlannerRestoresValidSSHTerminalContextAsSSHPane() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-ssh")
    let rows = try SessionRestoreFixture.rows(
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: tabID,
          focusedPaneID: paneID,
          lastFocusedTerminalLikePaneID: paneID,
          focusHistory: [paneID]
        )
      ],
      panes: [
        SessionRestoreFixture.panePayload(
          id: paneID,
          tabID: tabID,
          kind: .sshTerminal,
          generatedTitle: "ssh prod",
          lastProgramTitle: "ssh prod",
          terminalContext: nil,
          sshTerminalContext: SessionRestoreFixture.sshTerminalContext(
            rawHost: "prod",
            reportedRemoteCWD: RemoteLocation(
              authority: "prod",
              path: "/reported",
              trust: .reported
            ),
            remoteCapabilitySessionID: "old-session",
            remoteCapabilityState: .unavailable,
            connectionState: .failed,
            programTitle: "ssh prod"
          )
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-ssh"]
        )
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, .sshTerminal)
    XCTAssertNil(pane.terminalContext)
    XCTAssertEqual(pane.sshTerminalContext?.hostIntent.rawHost, "prod")
    XCTAssertEqual(pane.sshTerminalContext?.requestedRemoteCWD?.path, "/srv/app")
    XCTAssertNil(pane.sshTerminalContext?.reportedRemoteCWD)
    XCTAssertNil(pane.sshTerminalContext?.remoteCapabilitySessionID)
    XCTAssertEqual(pane.sshTerminalContext?.remoteCapabilityState, .notStarted)
    XCTAssertEqual(pane.sshTerminalContext?.connectionState, .idle)
    XCTAssertTrue(plan.restoredTerminalPaneIDs.isEmpty)
    XCTAssertEqual(plan.restoredSSHTerminalPaneIDs.map(\.rawValue), [paneID.rawValue])
    XCTAssertFalse(plan.warnings.contains { $0.code == "unsupported_pane_kind" })
  }

  func testPlannerRestoresValidFilePreviewContextAsPreviewPaneWithoutLaunchCandidate() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-preview")
    let context = FilePreviewPaneContext(
      location: try LocalFileLocation(path: "/repo/docs/../README.md", rootPath: "/repo"),
      mode: .text,
      scroll: FilePreviewScrollPosition(line: 4, column: 2, verticalOffset: 18),
      selection: FilePreviewSelection(start: 3, end: 8),
      metadata: FilePreviewPersistedMetadata(
        displayName: "README.md",
        detectedType: .missing,
        byteCount: 42,
        contentTypeIdentifier: "public.plain-text"
      )
    )
    let rows = try SessionRestoreFixture.rows(
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: tabID,
          focusedPaneID: paneID,
          lastFocusedTerminalLikePaneID: nil,
          focusHistory: [paneID]
        )
      ],
      panes: [
        SessionRestoreFixture.panePayload(
          id: paneID,
          tabID: tabID,
          kind: .filePreview,
          generatedTitle: "README.md",
          terminalContext: nil,
          filePreviewContext: context
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-preview"]
        )
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, .filePreview)
    XCTAssertEqual(pane.filePreviewContext, context)
    XCTAssertNil(pane.terminalContext)
    XCTAssertNil(pane.sshTerminalContext)
    XCTAssertTrue(plan.restoredTerminalPaneIDs.isEmpty)
    XCTAssertTrue(plan.restoredSSHTerminalPaneIDs.isEmpty)
    XCTAssertFalse(plan.warnings.contains { $0.code == "unsupported_pane_kind" })
  }

  func testPlannerRestoresValidBrowserContextAsBrowserPaneWithoutLaunchCandidate() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-browser")
    let rows = try SessionRestoreFixture.rows(
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: tabID,
          focusedPaneID: paneID,
          lastFocusedTerminalLikePaneID: nil,
          focusHistory: [paneID]
        )
      ],
      panes: [
        browserPanePayload(
          id: paneID,
          tabID: tabID,
          browserContext: [
            "currentURL": "https://example.com/docs",
            "profileID": "work",
            "title": "Example Docs",
            "lastCommittedURL": "https://example.com/home",
          ]
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-browser"]
        )
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, .browser)
    XCTAssertEqual(pane.browserContext?.currentURL?.absoluteString, "https://example.com/docs")
    XCTAssertEqual(pane.browserContext?.profileID.rawValue, "work")
    XCTAssertEqual(pane.browserContext?.title, "Example Docs")
    XCTAssertEqual(
      pane.browserContext?.lastCommittedURL?.absoluteString,
      "https://example.com/home"
    )
    XCTAssertNil(pane.terminalContext)
    XCTAssertNil(pane.sshTerminalContext)
    XCTAssertNil(pane.filePreviewContext)
    XCTAssertTrue(plan.restoredTerminalPaneIDs.isEmpty)
    XCTAssertTrue(plan.restoredSSHTerminalPaneIDs.isEmpty)
    XCTAssertFalse(plan.warnings.contains { $0.code == "unsupported_pane_kind" })
  }

  func testPlannerRestoresTypedChangesPaneContext() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let changesContext = ChangesPaneContext(
      repoRoot: "/repo/../repo",
      sourceWorkspaceID: WorkspaceStore.defaultWorkspaceID,
      sourceWorkspaceTabID: "tab-a",
      sourcePaneContentID: "pane-terminal",
      selectedFile: "Package.swift"
    )
    let rows = try SessionRestoreFixture.legacyFlatRows(
      selectedTabID: "tab-a",
      tabs: [SessionRestoreFixture.tabPayload(id: "tab-a", focusedPaneID: "pane-changes")],
      panes: [
        changesPanePayload(
          id: "pane-changes",
          tabID: "tab-a",
          changesContext: changesContext
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-a", paneIDs: ["pane-changes"], slotIDs: ["slot-changes"])
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, PaneKind.changes)
    XCTAssertEqual(pane.changesContext, changesContext)
    XCTAssertTrue(plan.restoredTerminalPaneIDs.isEmpty)
    XCTAssertTrue(plan.restoredSSHTerminalPaneIDs.isEmpty)
    XCTAssertFalse(plan.warnings.contains { $0.recordID == "pane-changes" })
  }

  func testPlannerDoesNotInventChangesContextForMissingNullOrLegacyEmptyPayloads() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    for payloadValue in [Optional<Any>.none, NSNull(), [:]] {
      var rows = try SessionRestoreFixture.legacyFlatRows(
        selectedTabID: "tab-a",
        tabs: [SessionRestoreFixture.tabPayload(id: "tab-a", focusedPaneID: "pane-changes")],
        panes: [
          SessionRestoreFixture.panePayload(
            id: "pane-changes",
            tabID: "tab-a",
            kind: .changes,
            generatedTitle: "Changes 1",
            terminalContext: nil
          )
        ],
        layouts: [
          SessionRestoreFixture.layoutPayload(
            tabID: "tab-a", paneIDs: ["pane-changes"], slotIDs: ["slot-changes"])
        ]
      )
      rows.paneTabs[0] = try changesPaneRow(
        id: "pane-changes",
        tabID: "tab-a",
        changesContextValue: payloadValue
      )

      let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

      XCTAssertEqual(try restoredWorkspace(plan).tabs[0].paneContents.map(\.kind), [.terminal])
      XCTAssertTrue(plan.warnings.contains { $0.code == "missing_changes_context" })
      XCTAssertTrue(
        try restoredWorkspace(plan).tabs[0].paneContents.allSatisfy { $0.changesContext == nil })
    }
  }

  func testPlannerKeepsInvalidBrowserContextFirstClassWithoutDefaultProfileFallback() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-browser")
    let rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneID)],
      panes: [
        browserPanePayload(
          id: paneID,
          tabID: tabID,
          browserContext: [
            "currentURL": "https://example.com/docs",
            "profileID": "",
          ]
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-browser"]
        )
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.id, paneID)
    XCTAssertEqual(pane.kind, .browser)
    XCTAssertNil(pane.terminalContext)
    XCTAssertNil(pane.browserContext?.currentURL)
    XCTAssertNotEqual(pane.browserContext?.profileID.rawValue, BrowserProfileID.default.rawValue)
    XCTAssertEqual(pane.browserContext?.lastError?.code, "invalid_browser_context")
    XCTAssertTrue(plan.warnings.contains { $0.code == "invalid_browser_context" })
    XCTAssertFalse(plan.warnings.contains { $0.code == "missing_restorable_panes" })
  }

  func testPlannerRestoresAboutBlankBrowserContextAsEmptyBrowserPane() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-browser")
    let rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneID)],
      panes: [
        browserPanePayload(
          id: paneID,
          tabID: tabID,
          browserContext: [
            "currentURL": "about:blank",
            "profileID": "default",
          ]
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-browser"]
        )
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, .browser)
    XCTAssertEqual(pane.browserContext?.currentURL?.absoluteString, "about:blank")
    XCTAssertEqual(pane.browserContext?.profileID, .default)
    XCTAssertNil(pane.browserContext?.lastError)
    XCTAssertFalse(plan.warnings.contains { $0.code == "unsupported_browser_url" })
  }

  func testPlannerNormalizesHostLikeRestoredBrowserURLs() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-browser")
    var rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneID)],
      panes: [],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-browser"]
        )
      ]
    )
    rows.paneTabs = [
      try rawBrowserPaneRow(
        id: paneID,
        tabID: tabID,
        browserContext: [
          "currentURL": "example.com/docs",
          "profileID": "default",
          "lastCommittedURL": "example.com/home",
        ]
      )
    ]

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, .browser)
    XCTAssertEqual(pane.browserContext?.currentURL?.absoluteString, "https://example.com/docs")
    XCTAssertEqual(
      pane.browserContext?.lastCommittedURL?.absoluteString,
      "https://example.com/home"
    )
    XCTAssertNil(pane.browserContext?.lastError)
  }

  func testPlannerKeepsMalformedBrowserContextFirstClassWithSpecificWarning() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-browser")
    var rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneID)],
      panes: [],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-browser"]
        )
      ]
    )
    rows.paneTabs = [
      try rawBrowserPaneRow(
        id: paneID,
        tabID: tabID,
        browserContext: "not-an-object"
      )
    ]

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, .browser)
    XCTAssertEqual(pane.browserContext?.lastError?.code, "malformed_browser_context")
    XCTAssertTrue(plan.warnings.contains { $0.code == "malformed_browser_context" })
    XCTAssertFalse(plan.warnings.contains { $0.code == "missing_browser_context" })
  }

  func testPlannerOmitsUnsafeRestoredBrowserLastCommittedURLs() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let unsafePaneID = PaneContentID("pane-unsafe-browser")
    let overlongPaneID = PaneContentID("pane-overlong-browser")
    let overlongURL = "https://example.com/" + String(repeating: "a", count: 2_100)
    var rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: unsafePaneID)],
      panes: [],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [unsafePaneID, overlongPaneID],
          slotIDs: ["slot-unsafe-browser", "slot-overlong-browser"]
        )
      ]
    )
    rows.paneTabs = [
      try rawBrowserPaneRow(
        id: unsafePaneID,
        tabID: tabID,
        browserContext: [
          "currentURL": "https://example.com/docs",
          "profileID": "default",
          "lastCommittedURL": "javascript:alert(1)",
        ]
      ),
      try rawBrowserPaneRow(
        id: overlongPaneID,
        tabID: tabID,
        browserContext: [
          "currentURL": "https://example.com/docs",
          "profileID": "default",
          "lastCommittedURL": overlongURL,
        ]
      ),
    ]

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let panes = try restoredWorkspace(plan).tabs[0].paneContents
    XCTAssertEqual(panes.count, 2)
    XCTAssertTrue(panes.allSatisfy { $0.kind == .browser })
    XCTAssertTrue(panes.allSatisfy { $0.browserContext?.lastCommittedURL == nil })
    XCTAssertTrue(panes.allSatisfy { $0.browserContext?.lastError == nil })
  }

  func testPlannerKeepsOverlongBrowserCurrentURLAsRecoverableFailure() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-browser")
    let overlongURL = "https://example.com/" + String(repeating: "a", count: 2_100)
    var rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneID)],
      panes: [],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-browser"]
        )
      ]
    )
    rows.paneTabs = [
      try rawBrowserPaneRow(
        id: paneID,
        tabID: tabID,
        browserContext: [
          "currentURL": overlongURL,
          "profileID": "default",
        ]
      )
    ]

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, .browser)
    XCTAssertNil(pane.browserContext?.currentURL)
    XCTAssertEqual(pane.browserContext?.lastError?.code, "invalid_browser_context")
    XCTAssertTrue(plan.warnings.contains { $0.code == "invalid_browser_context" })
  }

  func testPlannerBoundsRestoredFilePreviewMetadata() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-preview")
    let rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneID)],
      panes: [
        SessionRestoreFixture.panePayload(
          id: paneID,
          tabID: tabID,
          kind: .filePreview,
          generatedTitle: "README.md",
          terminalContext: nil,
          filePreviewContext: FilePreviewPaneContext(
            location: try LocalFileLocation(path: "/repo/README.md", rootPath: "/repo"),
            metadata: FilePreviewPersistedMetadata(
              displayName: String(repeating: "d", count: 1_000),
              detectedType: .text,
              byteCount: 12,
              contentTypeIdentifier: String(repeating: "u", count: 1_000)
            )
          )
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-preview"]
        )
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let metadata = try XCTUnwrap(
      restoredWorkspace(plan).tabs[0].paneContents[0].filePreviewContext?.metadata
    )
    XCTAssertLessThanOrEqual(metadata.displayName.count, 256)
    XCTAssertLessThanOrEqual(try XCTUnwrap(metadata.contentTypeIdentifier).count, 128)
    XCTAssertEqual(metadata.detectedType, .text)
    XCTAssertEqual(metadata.byteCount, 12)
  }

  func testPlannerPrunesFilePreviewWithoutRequiredContext() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-preview")
    let rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneID)],
      panes: [
        SessionRestoreFixture.panePayload(
          id: paneID,
          tabID: tabID,
          kind: .filePreview,
          generatedTitle: "README.md",
          terminalContext: nil
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-preview"]
        )
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(
      try restoredWorkspace(plan).tabs[0].paneContents.map(\.id.rawValue),
      ["recovered-pane-tab-a"]
    )
    XCTAssertTrue(plan.warnings.contains { $0.code == "missing_file_preview_context" })
    XCTAssertTrue(plan.warnings.contains { $0.code == "missing_restorable_panes" })
  }

  func testPlannerKeepsInvalidSSHTerminalContextFirstClassWithoutLocalFallback() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let missingContextPaneID = PaneContentID("pane-ssh-missing")
    let invalidContextPaneID = PaneContentID("pane-ssh-invalid")
    let rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: missingContextPaneID)],
      panes: [
        SessionRestoreFixture.panePayload(
          id: missingContextPaneID,
          tabID: tabID,
          kind: .sshTerminal,
          terminalContext: nil,
          sshTerminalContext: nil
        ),
        SessionRestoreFixture.panePayload(
          id: invalidContextPaneID,
          tabID: tabID,
          kind: .sshTerminal,
          terminalContext: nil,
          sshTerminalContext: SessionRestoreFixture.sshTerminalContext(rawHost: "-bad")
        ),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [missingContextPaneID, invalidContextPaneID],
          slotIDs: ["slot-missing", "slot-invalid"]
        )
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let panes = try restoredWorkspace(plan).tabs[0].paneContents
    XCTAssertEqual(panes.map(\.kind), [.sshTerminal, .sshTerminal])
    XCTAssertEqual(panes.map(\.terminalContext), [nil, nil])
    XCTAssertTrue(plan.restoredTerminalPaneIDs.isEmpty)
    XCTAssertTrue(plan.restoredSSHTerminalPaneIDs.isEmpty)
    XCTAssertTrue(plan.warnings.contains { $0.code == "missing_ssh_terminal_context" })
    XCTAssertTrue(plan.warnings.contains { $0.code == "invalid_ssh_terminal_context" })
  }

  func testPlannerDoesNotUpgradeLocalTerminalWithSSHEvidence() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-local")
    let rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneID)],
      panes: [
        SessionRestoreFixture.panePayload(
          id: paneID,
          tabID: tabID,
          generatedTitle: "ssh prod",
          lastProgramTitle: "ssh prod",
          terminalContext: SessionRestoreFixture.terminalContext(programTitle: "ssh prod")
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-local"]
        )
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, .terminal)
    XCTAssertNotNil(pane.terminalContext)
    XCTAssertNil(pane.sshTerminalContext)
    XCTAssertEqual(plan.restoredTerminalPaneIDs.map(\.rawValue), [paneID.rawValue])
    XCTAssertTrue(plan.restoredSSHTerminalPaneIDs.isEmpty)
  }

  func testPlannerDoesNotUpgradeLocalTerminalWithFilePathTitleIntoPreviewPane() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-terminal")
    let rows = try SessionRestoreFixture.rows(
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: tabID,
          focusedPaneID: paneID,
          lastFocusedTerminalLikePaneID: paneID,
          focusHistory: [paneID]
        )
      ],
      panes: [
        SessionRestoreFixture.panePayload(
          id: paneID,
          tabID: tabID,
          generatedTitle: "/repo/README.md",
          lastProgramTitle: "/repo/README.md",
          terminalContext: SessionRestoreFixture.terminalContext(programTitle: "/repo/README.md")
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-terminal"]
        )
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, .terminal)
    XCTAssertNotNil(pane.terminalContext)
    XCTAssertNil(pane.filePreviewContext)
    XCTAssertEqual(plan.restoredTerminalPaneIDs.map(\.rawValue), [paneID.rawValue])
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
    context: TerminalPaneContext? = SessionRestoreFixture.terminalContext(),
    sanitizedEnvironmentOverrides: [String: String] = [:]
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
          terminalContext: context,
          sanitizedEnvironmentOverrides: sanitizedEnvironmentOverrides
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

  private func browserPanePayload(
    id: PaneContentID,
    tabID: WorkspaceTabID,
    browserContext: [String: Any]
  ) throws -> SessionPanePayloadV1 {
    let browserPayloadData = try rawBrowserPanePayloadData(
      id: id,
      tabID: tabID,
      browserContext: browserContext
    )
    return try JSONDecoder().decode(SessionPanePayloadV1.self, from: browserPayloadData)
  }

  private func rawBrowserPaneRow(
    id: PaneContentID,
    tabID: WorkspaceTabID,
    browserContext: Any
  ) throws -> SessionPaneTabRow {
    let payloadData = try rawBrowserPanePayloadData(
      id: id,
      tabID: tabID,
      browserContext: browserContext
    )
    return SessionPaneTabRow(
      id: id.rawValue,
      workspaceTabID: tabID.rawValue,
      position: 1,
      kind: PaneKind.browser.rawValue,
      payload: String(decoding: payloadData, as: UTF8.self),
      updatedAt: SessionRestoreFixture.now
    )
  }

  private func changesPanePayload(
    id: PaneContentID,
    tabID: WorkspaceTabID,
    changesContext: ChangesPaneContext
  ) -> SessionPanePayloadV1 {
    SessionPanePayloadV1(
      version: 1,
      workspaceTabID: tabID.rawValue,
      paneContentID: id.rawValue,
      kind: PaneKind.changes.rawValue,
      generatedTitle: "Changes 1",
      lastProgramTitle: nil,
      terminalContext: nil,
      sshTerminalContext: nil,
      sanitizedEnvironmentOverrides: [:],
      browserContext: nil,
      filePreviewContext: nil,
      changesContext: changesContext,
      capturedPanelContext: nil,
      createdAt: SessionRestoreFixture.now,
      updatedAt: SessionRestoreFixture.now
    )
  }

  private func changesPaneRow(
    id: PaneContentID,
    tabID: WorkspaceTabID,
    changesContext: ChangesPaneContext
  ) throws -> SessionPaneTabRow {
    try changesPaneRow(
      id: id,
      tabID: tabID,
      changesContextValue: JSONSerialization.jsonObject(
        with: JSONEncoder().encode(changesContext)
      )
    )
  }

  private func changesPaneRow(
    id: PaneContentID,
    tabID: WorkspaceTabID,
    changesContextValue: Any?
  ) throws -> SessionPaneTabRow {
    let payload = SessionRestoreFixture.panePayload(
      id: id,
      tabID: tabID,
      kind: .changes,
      generatedTitle: "Changes 1",
      terminalContext: nil
    )
    let data = try JSONEncoder().encode(payload)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    if let changesContextValue {
      object["changesContext"] = changesContextValue
    } else {
      object.removeValue(forKey: "changesContext")
    }
    let payloadData = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return SessionPaneTabRow(
      id: id.rawValue,
      workspaceTabID: tabID.rawValue,
      position: 1,
      kind: PaneKind.changes.rawValue,
      payload: String(decoding: payloadData, as: UTF8.self),
      updatedAt: SessionRestoreFixture.now
    )
  }

  private func rawBrowserPanePayloadData(
    id: PaneContentID,
    tabID: WorkspaceTabID,
    browserContext: Any
  ) throws -> Data {
    let payload = SessionRestoreFixture.panePayload(
      id: id,
      tabID: tabID,
      kind: .browser,
      generatedTitle: "Browser 1",
      terminalContext: nil
    )
    let data = try JSONEncoder().encode(payload)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    object["browserContext"] = browserContext
    return try JSONSerialization.data(withJSONObject: object)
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

private func restoredWorkspace(_ plan: SessionRestorePlan) throws -> RestoredSessionWorkspace {
  try XCTUnwrap(plan.workspaces.first)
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
