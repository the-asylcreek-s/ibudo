import Foundation
import IbudoCommands
import IbudoCore
import XCTest

final class RootSearchEngineTests: XCTestCase {
  func testExactPrefixBeatsWeakFrecencyMatch() {
    let rows = [
      Self.row(id: "action:settings.open", title: "Open Settings", actionID: "settings.open"),
      Self.row(
        id: "action:diagnostics.copy_action_context",
        title: "Copy Action Context",
        actionID: "diagnostics.copy_action_context"),
    ]
    let engine = RootSearchEngine()

    let result = engine.search(
      RootSearchQuery("open"),
      rows: rows,
      usage: ["diagnostics.copy_action_context": 200],
      context: .empty,
      limit: 10
    )

    XCTAssertEqual(result.sections.flatMap(\.rows).first?.id, "action:settings.open")
  }

  func testSubsequenceSearchFindsAction() {
    let engine = RootSearchEngine()

    let result = engine.search(
      RootSearchQuery("cac"),
      rows: [
        Self.row(
          id: "action:diagnostics.copy_action_context",
          title: "Copy Action Context",
          actionID: "diagnostics.copy_action_context")
      ],
      usage: [:],
      context: .empty,
      limit: 10
    )

    XCTAssertEqual(
      result.sections.flatMap(\.rows).map(\.id),
      [
        "action:diagnostics.copy_action_context"
      ])
  }

  func testActionIDPrefixBeatsTitlePrefix() {
    let result = RootSearchEngine().search(
      RootSearchQuery("diag"),
      rows: [
        Self.row(
          id: "action:settings.diagonalize",
          title: "Diagonalize Layout",
          actionID: "settings.diagonalize"),
        Self.row(
          id: "action:diagnostics.copy_action_context",
          title: "Copy Action Context",
          actionID: "diagnostics.copy_action_context"),
      ],
      usage: [:],
      context: .empty,
      limit: 10
    )

    XCTAssertEqual(
      result.sections.flatMap(\.rows).first?.id,
      "action:diagnostics.copy_action_context"
    )
  }

  func testEmptyQueryGroupsRecentAndSystemSections() {
    let rows = [
      Self.row(
        id: "action:settings.open",
        title: "Open Settings",
        category: "Navigation",
        actionID: "settings.open"),
      Self.row(
        id: "action:diagnostics.copy_action_context",
        title: "Copy Action Context",
        category: "System",
        actionID: "diagnostics.copy_action_context"),
    ]
    let engine = RootSearchEngine()

    let result = engine.search(
      RootSearchQuery(""),
      rows: rows,
      usage: ["diagnostics.copy_action_context": 50],
      context: .empty,
      limit: 10
    )

    XCTAssertEqual(result.sections.map(\.title), ["Recent", "Navigation"])
    XCTAssertEqual(result.sections.first?.rows.first?.id, "action:diagnostics.copy_action_context")
    XCTAssertFalse(
      result.sections.dropFirst().flatMap(\.rows).contains {
        $0.id == "action:diagnostics.copy_action_context"
      })
  }

  func testResultLimitAppliesToActiveQuery() {
    let rows = (0..<5).map { index in
      Self.row(
        id: "action:test.\(index)", title: "Test \(index)", actionID: ActionID("test.\(index)"))
    }

    let result = RootSearchEngine().search(
      RootSearchQuery("test"),
      rows: rows,
      usage: [:],
      context: .empty,
      limit: 3
    )

    XCTAssertEqual(result.sections.flatMap(\.rows).count, 3)
  }

  func testEqualScoreAndTitleRowsAreOrderedByActionID() {
    let result = RootSearchEngine().search(
      RootSearchQuery("duplicate"),
      rows: [
        Self.row(id: "action:z.duplicate", title: "Duplicate", actionID: "z.duplicate"),
        Self.row(id: "action:a.duplicate", title: "Duplicate", actionID: "a.duplicate"),
      ],
      usage: [:],
      context: .empty,
      limit: 10
    )

    XCTAssertEqual(
      result.sections.flatMap(\.rows).map(\.id),
      ["action:a.duplicate", "action:z.duplicate"]
    )
  }

  func testResultLimitAppliesToEmptyQueryAcrossSections() {
    let rows = (0..<8).map { index in
      Self.row(
        id: "action:test.\(index)",
        title: "Test \(index)",
        category: index.isMultiple(of: 2) ? "Navigation" : "System",
        actionID: ActionID("test.\(index)")
      )
    }

    let result = RootSearchEngine().search(
      RootSearchQuery(""),
      rows: rows,
      usage: ["test.0": 10],
      context: .empty,
      limit: 3
    )

    XCTAssertLessThanOrEqual(result.sections.flatMap(\.rows).count, 3)
  }

  func testEmptyQueryCapsRecentSectionAtThreeRows() {
    let rows = (0..<6).map { index in
      Self.row(
        id: "action:recent.\(index)",
        title: "Recent \(index)",
        category: index.isMultiple(of: 2) ? "Navigation" : "System",
        actionID: ActionID("recent.\(index)")
      )
    }

    let result = RootSearchEngine().search(
      RootSearchQuery(""),
      rows: rows,
      usage: [
        "recent.0": 6,
        "recent.1": 5,
        "recent.2": 4,
        "recent.3": 3,
        "recent.4": 2,
        "recent.5": 1,
      ],
      context: .empty,
      limit: 10
    )

    XCTAssertEqual(result.sections.first?.title, "Recent")
    XCTAssertEqual(
      result.sections.first?.rows.map(\.id),
      [
        "action:recent.0",
        "action:recent.1",
        "action:recent.2",
      ])
    XCTAssertEqual(result.sections.dropFirst().flatMap(\.rows).count, 3)
  }

  func testRowsCarryPrimaryAndSecondaryActionMetadata() {
    let value = Self.row(
      id: "action:diagnostics.copy_action_context",
      title: "Copy Action Context",
      actionID: "diagnostics.copy_action_context"
    )

    XCTAssertEqual(value.kind, .action)
    XCTAssertEqual(value.typeLabel, "Command")
    XCTAssertEqual(value.primaryAction.title, "Open Command")
    XCTAssertEqual(value.secondaryActions.first?.title, "Actions")
  }

  func testActiveQueryRowsCarryScoreAndMatchedRanges() {
    let result = RootSearchEngine().search(
      RootSearchQuery("copy"),
      rows: [
        Self.row(
          id: "action:diagnostics.copy_action_context",
          title: "Copy Action Context",
          actionID: "diagnostics.copy_action_context")
      ],
      usage: [:],
      context: .empty,
      limit: 10
    )

    let row = result.sections.flatMap(\.rows).first
    XCTAssertEqual(row?.score, 900)
    XCTAssertEqual(row?.matchedRanges, [RootSearchMatchRange(location: 0, length: 4)])
  }

  func testEmptyQueryGroupsCurrentSurfaceRows() {
    let result = RootSearchEngine().search(
      RootSearchQuery(""),
      rows: [
        Self.row(
          id: "action:terminal.clear", title: "Clear Terminal", category: "Navigation",
          actionID: "terminal.clear", context: .terminalPane),
        Self.row(
          id: "action:settings.open", title: "Open Settings", category: "Navigation",
          actionID: "settings.open"),
      ],
      usage: [:],
      context: RootSearchContext(
        capturedActionContext: ActionContextSnapshot(
          focusedPane: PaneActionContext(id: "pane-1", index: 0, kind: .terminal, title: "Terminal")
        ),
        activeContexts: [.terminalPane, .workspace],
        paletteOpen: false
      ),
      limit: 10
    )

    XCTAssertEqual(result.sections.map(\.title), ["Current Surface", "Navigation"])
    XCTAssertEqual(result.sections.first?.rows.map(\.id), ["action:terminal.clear"])
  }

  func testEmptyQueryGroupsCurrentSurfaceRowsByActionContext() {
    let result = RootSearchEngine().search(
      RootSearchQuery(""),
      rows: [
        Self.row(
          id: "action:stage_changes", title: "Stage Changes", category: "System",
          actionID: "stage_changes", context: .gitPanel),
        Self.row(
          id: "action:settings.open", title: "Open Settings", category: "Navigation",
          actionID: "settings.open", context: .workspace),
      ],
      usage: [:],
      context: RootSearchContext(
        capturedActionContext: ActionContextSnapshot(activePanelMode: .git),
        activeContexts: [.gitPanel, .workspace],
        paletteOpen: false
      ),
      limit: 10
    )

    XCTAssertEqual(result.sections.map(\.title), ["Current Surface", "Navigation"])
    XCTAssertEqual(result.sections.first?.rows.map(\.id), ["action:stage_changes"])
  }

  func testPaneRowsIncludePaneIndexAndTitle() {
    let source = PaneRootSearchSource()
    let rows = source.rows(
      context: RootSearchContext(
        capturedActionContext: ActionContextSnapshot(
          workspaceTab: WorkspaceTabContext(id: "tab-1", index: 1, title: "Tab 1"),
          focusedPane: PaneActionContext(id: "pane-2", index: 2, kind: .terminal, title: "server")
        ),
        activeContexts: [.terminalPane],
        paletteOpen: true,
        panes: [
          PaneSearchContext(
            id: "pane-1",
            index: 1,
            kind: .terminal,
            title: "Terminal 1",
            workspaceTabID: "tab-1"
          ),
          PaneSearchContext(
            id: "pane-2",
            index: 2,
            kind: .terminal,
            title: "server",
            workspaceTabID: "tab-1"
          ),
        ]
      )
    )

    XCTAssertEqual(rows.map(\.title), ["Pane 1: Terminal 1", "Pane 2: server"])
    XCTAssertEqual(rows.first?.primaryAction.actionID, "pane.focus")
    XCTAssertFalse(rows.flatMap(\.secondaryActions).contains { $0.actionID == "pane.rename" })
  }

  func testPaneRowsUseSharedAvailabilityForSecondaryActions() {
    let capture = ActionRequestCapture()

    let source = PaneRootSearchSource(
      availability: { request, _ in
        capture.append(request)
        return request.id == "pane.close"
          ? ActionAvailability.unavailable(
            ActionUnavailable(reason: "Cannot close.", diagnosticCode: "close_unavailable")
          )
          : .available
      }
    )

    let rows = source.rows(
      context: RootSearchContext(
        capturedActionContext: ActionContextSnapshot(
          workspaceTab: WorkspaceTabContext(id: "tab-1", index: 1, title: "Tab 1"),
          focusedPane: PaneActionContext(
            id: "pane-1", index: 1, kind: .terminal, title: "Terminal 1")
        ),
        activeContexts: [.terminalPane],
        paletteOpen: true,
        panes: [
          PaneSearchContext(
            id: "pane-1",
            index: 1,
            kind: .terminal,
            title: "Terminal 1",
            workspaceTabID: "tab-1"
          )
        ]
      )
    )

    let close = rows.first?.secondaryActions.first { $0.actionID == "pane.close" }
    let splitRight = rows.first?.secondaryActions.first { $0.actionID == "pane.split_right" }
    let focus = rows.first?.primaryAction

    let expectedPayload: [String: ActionPayload] = [
      "workspace_tab_id": .string("tab-1"),
      "pane_id": .string("pane-1"),
    ]
    XCTAssertEqual(capture.request(for: "pane.close")?.payload, expectedPayload)
    XCTAssertEqual(capture.request(for: "pane.split_right")?.payload, expectedPayload)
    XCTAssertEqual(focus?.payload, expectedPayload)
    XCTAssertEqual(close?.enabled, false)
    XCTAssertEqual(splitRight?.enabled, true)
  }

  private static func row(
    id: String,
    title: String,
    category: String = "System",
    actionID: ActionID,
    context: ActionContext = .workspace
  ) -> RootSearchRow {
    RootSearchRowFixture.action(
      actionID: actionID,
      title: title,
      category: category,
      context: context,
      secondaryActions: [RootSearchAction(title: "Actions", actionID: nil, enabled: false)]
    )
  }

  private final class ActionRequestCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [ActionRequest] = []

    func append(_ request: ActionRequest) {
      lock.lock()
      requests.append(request)
      lock.unlock()
    }

    func request(for actionID: ActionID) -> ActionRequest? {
      lock.lock()
      defer { lock.unlock() }
      return requests.first { $0.id == actionID }
    }
  }
}
