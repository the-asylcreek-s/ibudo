import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

/// Reads the rows the server's `tab.create` and `workspace.create` write with the app's decoder and
/// applies them as a stream batch. The rows come from TerminalServer/testdata/creates, exported by
/// TestSessionCreateExportFixtures with `IBUDO_CREATE_FIXTURE_DIR`.
@MainActor
final class SessionCreateFixtureTests: XCTestCase {
  private let start = Date(timeIntervalSince1970: 10)

  private func fixtureRows(_ name: String) throws -> SessionRowSnapshot {
    let url = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("TerminalServer/testdata/creates/\(name).json")
    return try JSONDecoder().decode(ServerSessionSnapshot.self, from: Data(contentsOf: url))
      .storageRows
  }

  /// A viewer with the fixture's `ws` workspace holding three tabs, and the base workspace shown.
  private func makeViewer() -> WorkspaceStore {
    let store = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/repo", now: start)
    store.createWorkspace(
      id: "ws", tabID: "tab-ws", paneID: "pane-ws", now: start)
    for _ in 0..<2 { store.workspaces[1].tabStore.createTab(select: false, now: start) }
    store.selectWorkspace(WorkspaceStore.defaultWorkspaceID)
    return store
  }

  private func apply(_ rows: SessionRowSnapshot, to store: WorkspaceStore) throws -> SessionBatchResult {
    let applier = SessionBatchApplier(
      workspaceStore: store,
      planner: SessionRestorePlanner(defaultTerminalCWD: "/repo", usesReportedCWDForRelaunch: false))
    applier.mirror = SessionRowMirror(
      snapshot: try SessionSnapshotProjection().snapshot(
        from: store, selectedWindowID: "window", now: start),
      sequence: 1, sessionRevision: "r1")
    let batch = SessionRowBatch(
      sequence: 2, sessionRevision: "r2", workspaces: rows.workspaces,
      workspaceTabs: rows.workspaceTabs, paneTabs: rows.paneTabs,
      layoutSnapshots: rows.layoutSnapshots)
    guard case .applied(let result) = applier.apply(batch) else {
      XCTFail("the batch was not applied")
      throw CancellationError()
    }
    return result
  }

  func testCreatedTabRowsDecodeWithoutWarnings() throws {
    let rows = try fixtureRows("tab-create")
    var restore = try SessionRestoreFixture.rows(
      selectedTabID: "tab-a",
      workspaceRows: [SessionRestoreFixture.workspaceRow(id: "ws", selectedTabID: "tab-a")],
      tabs: [SessionRestoreFixture.tabPayload(id: "tab-a")], tabWorkspaceIDs: ["ws"], panes: [])
    restore.workspaceTabs = rows.workspaceTabs
    restore.paneTabs = rows.paneTabs
    restore.layoutSnapshots = rows.layoutSnapshots

    let decoded = SessionRestoreRowDecoder().decodeRows(restore)

    XCTAssertTrue(decoded.warnings.isEmpty, "\(decoded.warnings)")
    XCTAssertEqual(decoded.tabs.map(\.payload.generatedTitle), ["Tab 4"])
    guard case .terminal(let context?) = decoded.panes.first?.context else {
      return XCTFail("expected a terminal context")
    }
    XCTAssertEqual(context.requestedCWD, "/work/p1")
  }

  func testCreatedTabAppendsWithoutMovingTheSelection() throws {
    let store = makeViewer()
    let shown = store.selectedWorkspaceID
    let selectedTab = store.workspaces[1].tabStore.selectedTabID

    let result = try apply(try fixtureRows("tab-create"), to: store)

    let tabs = store.workspaces[1].tabStore.tabs
    XCTAssertEqual(tabs.count, 4)
    XCTAssertEqual(tabs.last?.id, "7B5C1E2A-0000-4000-8000-0000000000C1")
    XCTAssertEqual(tabs.last?.paneContents.count, 1)
    XCTAssertEqual(result.panes.inserted.map(\.content.id), ["7B5C1E2A-0000-4000-8000-0000000000C2"])
    XCTAssertEqual(store.selectedWorkspaceID, shown)
    XCTAssertEqual(store.workspaces[1].tabStore.selectedTabID, selectedTab)
  }

  func testCreatedWorkspaceAppendsWithItsTabAndKeepsTheSelection() throws {
    let store = makeViewer()
    let shown = store.selectedWorkspaceID

    let result = try apply(try fixtureRows("workspace-create"), to: store)

    let created = try XCTUnwrap(
      store.workspaces.first { $0.id == "7B5C1E2A-0000-4000-8000-0000000000D1" })
    XCTAssertEqual(created.name, "Workspace 2")
    XCTAssertFalse(created.isDefault)
    XCTAssertEqual(created.tabStore.tabs.map(\.id), ["7B5C1E2A-0000-4000-8000-0000000000D2"])
    XCTAssertEqual(created.tabStore.selectedTabID, "7B5C1E2A-0000-4000-8000-0000000000D2")
    XCTAssertEqual(result.panes.inserted.map(\.content.id), ["7B5C1E2A-0000-4000-8000-0000000000D3"])
    XCTAssertEqual(store.selectedWorkspaceID, shown)
  }
}
