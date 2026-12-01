import Foundation
import IbudoCore
@_spi(WorkspaceLifecycle) import IbudoPaneRuntime
import IbudoStorage
import XCTest

@MainActor
final class SessionPaneTitleTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 10)

  func testManualWorkspaceTabTitleSurvivesSnapshotRestore() throws {
    let store = WorkspaceStore(defaultTerminalCWD: "/repo", now: now)
    let tabs = store.selectedTabStore
    let tabID = tabs.selectedTabID
    XCTAssertEqual(tabs.renameTab(tabID, title: "Named Tab"), .renamed(tabID))

    let rows = try snapshot(store)
    let restored = try XCTUnwrap(restorePlan(from: rows).tabs.first { $0.id == tabID })
    XCTAssertEqual(restored.userTitleOverride, "Named Tab")
  }

  func testPassiveInstallUsesPeerWorkspaceTabRenameAndClear() throws {
    let store = WorkspaceStore(defaultTerminalCWD: "/repo", now: now)
    let tabs = store.selectedTabStore
    let tabID = tabs.selectedTabID
    let oldRows = try snapshot(store)
    XCTAssertTrue(SessionViewStateRows.workspaceTabTitles(in: oldRows).isEmpty)
    XCTAssertNil(try restorePlan(from: oldRows).tabs.first?.userTitleOverride)

    XCTAssertEqual(tabs.renameTab(tabID, title: "Peer title"), .renamed(tabID))
    let peerRows = try snapshot(store)
    XCTAssertTrue(tabs.clearTabTitle(tabID))
    try install(peerRows, in: store)
    XCTAssertEqual(tabs.selectedTab?.userTitleOverride, "Peer title")

    try install(
      oldRows, in: store,
      savedWorkspaceTabTitles: SessionViewStateRows.workspaceTabTitles(in: peerRows))
    XCTAssertNil(tabs.selectedTab?.userTitleOverride)
  }

  func testPassiveInstallKeepsUnsavedLocalWorkspaceTabRenameAndClear() throws {
    let store = WorkspaceStore(defaultTerminalCWD: "/repo", now: now)
    let tabs = store.selectedTabStore
    let tabID = tabs.selectedTabID
    XCTAssertEqual(tabs.renameTab(tabID, title: "Peer title"), .renamed(tabID))
    let peerRows = try snapshot(store)
    XCTAssertEqual(tabs.renameTab(tabID, title: "Saved title"), .renamed(tabID))
    let savedRows = try snapshot(store)
    XCTAssertEqual(tabs.renameTab(tabID, title: "Local title"), .renamed(tabID))

    try install(
      peerRows, in: store,
      savedWorkspaceTabTitles: SessionViewStateRows.workspaceTabTitles(in: savedRows))
    XCTAssertEqual(tabs.selectedTab?.userTitleOverride, "Local title")
    XCTAssertTrue(tabs.clearTabTitle(tabID))

    let baseline = try SessionViewStateRows.sharedContent(
      snapshot(store), workspaceTabTitles: SessionViewStateRows.workspaceTabTitles(in: peerRows))
    try install(
      savedRows, in: store,
      savedWorkspaceTabTitles: SessionViewStateRows.workspaceTabTitles(in: baseline))
    XCTAssertNil(tabs.selectedTab?.userTitleOverride)
  }

  func testSnapshotStoresManualTitleAndOmitsItAfterClear() throws {
    let store = WorkspaceStore(defaultTerminalCWD: "/repo", now: now)
    let tabs = store.selectedTabStore
    let paneID = try XCTUnwrap(tabs.selectedTab?.paneContents.first?.id)
    XCTAssertEqual(
      tabs.renamePaneContent(paneID, in: tabs.selectedTabID, title: "Named Pane"),
      .renamed(paneID))

    let namedRows = try snapshot(store)
    let namedPayload = try panePayload(in: namedRows)
    XCTAssertEqual(namedPayload["titleOverride"] as? String, "Named Pane")
    XCTAssertEqual(try restoredPane(from: namedRows).titleOverride, "Named Pane")

    XCTAssertEqual(
      tabs.clearPaneContentTitle(paneID, in: tabs.selectedTabID), .cleared(paneID))

    let clearedRows = try snapshot(store)
    let clearedPayload = try panePayload(in: clearedRows)
    XCTAssertNil(clearedPayload["titleOverride"])
    XCTAssertNil(try restoredPane(from: clearedRows).titleOverride)
    XCTAssertEqual(
      namedPayload["generatedTitle"] as? String, clearedPayload["generatedTitle"] as? String)
  }

  func testRestoreReadsManualTitleAndAcceptsOlderRowsWithoutIt() throws {
    let store = WorkspaceStore(defaultTerminalCWD: "/repo", now: now)
    let oldRows = try snapshot(store)
    XCTAssertNil(try panePayload(in: oldRows)["titleOverride"])
    XCTAssertNil(try restoredPane(from: oldRows).titleOverride)

    let namedRows = try settingPaneTitle("Named Pane", in: oldRows)
    XCTAssertEqual(try restoredPane(from: namedRows).effectiveTitle, "Named Pane")
  }

  func testPassiveInstallUsesPeerTitle() throws {
    let store = WorkspaceStore(defaultTerminalCWD: "/repo", now: now)
    let oldRows = try snapshot(store)
    let namedRows = try settingPaneTitle("Peer title", in: oldRows)

    try install(namedRows, in: store)

    XCTAssertEqual(
      store.selectedTabStore.selectedTab?.paneContents.first?.titleOverride, "Peer title")
  }

  func testPassiveInstallClearsPeerTitle() throws {
    let store = WorkspaceStore(defaultTerminalCWD: "/repo", now: now)
    let oldRows = try snapshot(store)
    let namedRows = try settingPaneTitle("Saved title", in: oldRows)
    try install(namedRows, in: store)
    XCTAssertEqual(
      store.selectedTabStore.selectedTab?.paneContents.first?.titleOverride, "Saved title")

    try install(oldRows, in: store, savedPaneTitles: SessionViewStateRows.paneTitles(in: namedRows))

    XCTAssertNil(store.selectedTabStore.selectedTab?.paneContents.first?.titleOverride)
  }

  func testPassiveInstallKeepsUnsavedLocalRenameAndClear() throws {
    let store = WorkspaceStore(defaultTerminalCWD: "/repo", now: now)
    let oldRows = try snapshot(store)
    let namedRows = try settingPaneTitle("Saved title", in: oldRows)
    let peerRows = try settingPaneTitle("Peer title", in: oldRows)
    try install(namedRows, in: store)
    let savedTitles = SessionViewStateRows.paneTitles(in: namedRows)
    let tabs = store.selectedTabStore
    let paneID = try XCTUnwrap(tabs.selectedTab?.paneContents.first?.id)
    XCTAssertEqual(
      tabs.renamePaneContent(paneID, in: tabs.selectedTabID, title: "Local title"), .renamed(paneID)
    )

    try install(peerRows, in: store, savedPaneTitles: savedTitles)

    XCTAssertEqual(tabs.selectedTab?.paneContents.first?.titleOverride, "Local title")
    XCTAssertEqual(tabs.clearPaneContentTitle(paneID, in: tabs.selectedTabID), .cleared(paneID))

    let peerTitles = SessionViewStateRows.paneTitles(in: peerRows)
    let baseline = try SessionViewStateRows.sharedContent(snapshot(store), paneTitles: peerTitles)
    try install(
      namedRows, in: store, savedPaneTitles: SessionViewStateRows.paneTitles(in: baseline))

    XCTAssertNil(tabs.selectedTab?.paneContents.first?.titleOverride)
  }

  func testSharedRowsStripSSHProgramTitleAndKeepUserTitle() throws {
    let store = WorkspaceStore(defaultTerminalCWD: "/repo", now: now)
    let tabs = store.selectedTabStore
    guard
      case .created(let paneID) = tabs.createSSHTerminalPane(
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "build-box"), now: now)
    else {
      XCTFail("Expected SSH pane creation")
      return
    }
    XCTAssertEqual(
      tabs.renamePaneContent(paneID, in: tabs.selectedTabID, title: "Named Pane"),
      .renamed(paneID))
    let baseline = try SessionViewStateRows.sharedContent(
      snapshot(store), stripsProgramMetadata: true)
    XCTAssertTrue(tabs.recordSSHTerminalProgramTitle("editor", for: paneID))
    let rows = try snapshot(store)

    func payload(in rows: SessionRowSnapshot) throws -> SessionPanePayloadV1 {
      let row = try XCTUnwrap(rows.paneTabs.first { $0.id == paneID.rawValue })
      return try SessionRestoreRowDecoder.makeDecoder()
        .decode(SessionPanePayloadV1.self, from: Data(row.payload.utf8))
    }

    XCTAssertEqual(try payload(in: rows).sshTerminalContext?.titleMetadata.programTitle, "editor")
    XCTAssertEqual(try payload(in: rows).lastProgramTitle, "editor")

    XCTAssertEqual(
      try SessionViewStateRows.sharedContent(rows, stripsProgramMetadata: true), baseline)
    let shared = try payload(in: SessionViewStateRows.stripped(rows, stripsProgramMetadata: true))
    XCTAssertNotNil(shared.sshTerminalContext)
    XCTAssertNil(shared.sshTerminalContext?.titleMetadata.programTitle)
    XCTAssertNil(shared.lastProgramTitle)
    XCTAssertEqual(shared.titleOverride, "Named Pane")
  }

  private func snapshot(_ store: WorkspaceStore) throws -> SessionRowSnapshot {
    try SessionSnapshotProjection().snapshot(from: store, selectedWindowID: "window", now: now)
  }

  private func panePayload(in rows: SessionRowSnapshot) throws -> [String: Any] {
    let row = try XCTUnwrap(rows.paneTabs.first)
    return try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(row.payload.utf8)) as? [String: Any])
  }

  private func settingPaneTitle(_ title: String, in rows: SessionRowSnapshot) throws
    -> SessionRowSnapshot
  {
    let pane = try XCTUnwrap(rows.paneTabs.first)
    var payload = try panePayload(in: rows)
    payload["titleOverride"] = title
    let data = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)
    var result = rows
    result.paneTabs = [
      SessionPaneTabRow(
        id: pane.id, workspaceTabID: pane.workspaceTabID, position: pane.position,
        kind: pane.kind, payload: String(decoding: data, as: UTF8.self), updatedAt: pane.updatedAt)
    ]
    return result
  }

  private func restoredPane(from rows: SessionRowSnapshot) throws -> PaneContentRecord {
    try XCTUnwrap(restorePlan(from: rows).tabs.first?.paneContents.first)
  }

  private func restorePlan(from rows: SessionRowSnapshot) throws -> SessionRestorePlan {
    try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
      from: rows, restoreOnStartup: .lastSession)
  }

  private func install(
    _ rows: SessionRowSnapshot, in store: WorkspaceStore,
    savedPaneTitles: [PaneContentID: String] = [:],
    savedWorkspaceTabTitles: [WorkspaceTabID: String] = [:]
  ) throws {
    let plan = try restorePlan(from: SessionViewStateRows.stripped(rows))
    let workspace = try XCTUnwrap(plan.workspaces.first)
    store.installRestoredWorkspaces(
      [
        RestoredWorkspaceRecord(
          id: workspace.id, displayIndex: workspace.displayIndex, name: workspace.name,
          isDefault: workspace.isDefault, selectedTabID: try XCTUnwrap(workspace.selectedTabID),
          tabs: workspace.tabs, createdAt: workspace.createdAt, updatedAt: workspace.updatedAt)
      ], savedPaneTitles: savedPaneTitles, savedWorkspaceTabTitles: savedWorkspaceTabTitles,
      now: now)
  }
}
