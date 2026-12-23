import Foundation
import IbudoCore
import IbudoStorage
import XCTest

/// A browser pane's row holds the page it was last pointed at; this Mac's own page is view state.
@MainActor
final class SessionViewStateBrowserTests: XCTestCase {
  private let shared = "https://shared.example/a"
  private let mine = "https://mine.example/b"

  private func rows(
    url: String?, sshPaneID: PaneContentID? = nil, tab: WorkspaceTabID = "tab-a"
  ) throws -> SessionRowSnapshot {
    try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tab, focusedPaneID: "pane-browser")],
      panes: [
        SessionRestoreFixture.panePayload(
          id: "pane-browser", tabID: tab, kind: .browser, terminalContext: nil,
          browserContext: BrowserPaneContext(
            currentURL: url.flatMap(URL.init(string:)), sshPaneID: sshPaneID))
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tab, paneIDs: ["pane-browser"], slotIDs: ["slot-browser"])
      ])
  }

  private func restoredURL(_ rows: SessionRowSnapshot) throws -> String? {
    try restoredContext(rows)?.currentURL?.absoluteString
  }

  private func restoredContext(_ rows: SessionRowSnapshot) throws -> BrowserPaneContext? {
    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo")
      .plan(from: rows)
    let pane = try XCTUnwrap(plan.workspaces.first?.tabs.first?.paneContents.first)
    return pane.browserContext
  }

  func testThisMacsPageRoundTripsAndOverridesTheSharedOne() throws {
    let state = SessionViewStateRows.extract(try rows(url: mine))
    XCTAssertEqual(state.browsers["pane-browser"]?.url.absoluteString, mine)

    let decoded = try JSONDecoder().decode(
      SessionViewState.self, from: JSONEncoder().encode(state))

    XCTAssertEqual(
      try restoredURL(SessionViewStateRows.overlay(decoded, on: try rows(url: shared))), mine)
  }

  func testThisMacsPageKeepsItsOwnSSHPane() throws {
    let local = "http://localhost:3000/"
    let bound = SessionViewStateRows.extract(try rows(url: local, sshPaneID: "closed-ssh"))
    let unbound = SessionViewStateRows.extract(try rows(url: local))
    var older = bound
    older.browsers["pane-browser"]?.sshPaneID = nil

    let peerLetGo = try rows(url: shared)
    let peerHolds = try rows(url: shared, sshPaneID: "closed-ssh")
    XCTAssertEqual(
      try restoredContext(SessionViewStateRows.overlay(bound, on: peerLetGo))?.sshPaneID, "closed-ssh")
    XCTAssertNil(try restoredContext(SessionViewStateRows.overlay(unbound, on: peerHolds))?.sshPaneID)
    XCTAssertEqual(
      try restoredContext(SessionViewStateRows.overlay(older, on: peerHolds))?.sshPaneID, "closed-ssh")
  }

  func testAStateFileWithoutBrowsersLoadsAndSeedsTheSharedPage() throws {
    var object = try XCTUnwrap(
      JSONSerialization.jsonObject(
        with: JSONEncoder().encode(SessionViewStateRows.extract(try rows(url: mine))))
        as? [String: Any])
    XCTAssertNotNil(object.removeValue(forKey: "browsers"))

    let old = try JSONDecoder().decode(
      SessionViewState.self, from: JSONSerialization.data(withJSONObject: object))

    XCTAssertTrue(old.browsers.isEmpty)
    XCTAssertEqual(
      try restoredURL(SessionViewStateRows.overlay(old, on: try rows(url: shared))), shared)
  }

  func testAPageSavedForAnotherTabIsNotApplied() throws {
    var state = SessionViewStateRows.extract(try rows(url: mine))
    state.browsers["pane-browser"]?.tabID = "tab-elsewhere"

    XCTAssertEqual(
      try restoredURL(SessionViewStateRows.overlay(state, on: try rows(url: shared))), shared)
  }
}
