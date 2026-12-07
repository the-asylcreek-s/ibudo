import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoServices

/// A tool opened a pane next to the one the user is typing in: the owner Mac's binding of the
/// session stream brings it forward, or leaves the keyboard where it is.
@MainActor
final class SessionStreamObserverRevealTests: XCTestCase {
  func testRevealBringsAToolPreviewForwardWhenTheKeyboardIsOnItsSourcePane() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    harness.viewer.focusSelectedLocalWorkspacePane()
    XCTAssertEqual(harness.viewer.paneKeyboardOwner(in: "tab-a"), "pane-a")
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)

    let preview = try StreamFixtures.preview(peer)
    harness.send(
      harness.batch(
        2, "peer1", from: base, to: try harness.rows(of: peer),
        reveal: .init(paneID: preview.rawValue, sourcePaneID: "pane-a")))
    try await harness.waitForSequence(2)

    // A preview takes the keyboard once its view attaches, so the harness sees it selected and
    // the keyboard gone from the source pane.
    XCTAssertEqual(harness.tab("tab-a")?.focusState.selectedPaneContentID, preview)
    XCTAssertNotEqual(harness.viewer.paneKeyboardOwner(in: "tab-a"), "pane-a")
    try await harness.stop()
  }

  func testRevealOfAReusedPreviewCarriesNoRowsAndStillBringsItForward() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    harness.viewer.focusSelectedLocalWorkspacePane()
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let preview = try StreamFixtures.preview(peer)
    let withPreview = try harness.rows(of: peer)
    harness.send(harness.batch(2, "peer1", from: base, to: withPreview))
    try await harness.waitForSequence(2)
    XCTAssertEqual(harness.viewer.paneKeyboardOwner(in: "tab-a"), "pane-a")

    harness.send(
      harness.batch(
        3, "peer2", from: withPreview, to: withPreview,
        reveal: .init(paneID: preview.rawValue, sourcePaneID: "pane-a")))
    try await harness.waitForSequence(3)

    XCTAssertEqual(harness.tab("tab-a")?.focusState.selectedPaneContentID, preview)
    XCTAssertNotEqual(harness.viewer.paneKeyboardOwner(in: "tab-a"), "pane-a")
    XCTAssertEqual(harness.writer.revision, "peer2")
    XCTAssertEqual(harness.writer.layoutInstallCount, 0)
    XCTAssertEqual(harness.sources.count, 1)
    try await harness.stop()
  }

  func testRevealLeavesTheKeyboardAloneWhenItIsOnAnotherTerminal() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let context = try XCTUnwrap(harness.viewer.actionContext(tabID: "tab-a"))
    _ = harness.viewer.focusPaneKeyboardOwner(
      "pane-b", tabID: "tab-a", context: context, reason: .paneFocusAction,
      scheduleFileWatchReconcile: false)
    XCTAssertEqual(harness.viewer.paneKeyboardOwner(in: "tab-a"), "pane-b")
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)

    let preview = try StreamFixtures.preview(peer)
    harness.send(
      harness.batch(
        2, "peer1", from: base, to: try harness.rows(of: peer),
        reveal: .init(paneID: preview.rawValue, sourcePaneID: "pane-a")))
    try await harness.waitForSequence(2)

    XCTAssertNotNil(harness.tab("tab-a")?.paneContents.first { $0.id == preview })
    XCTAssertEqual(harness.viewer.paneKeyboardOwner(in: "tab-a"), "pane-b")
    XCTAssertEqual(harness.tab("tab-a")?.focusState.selectedPaneContentID, "pane-b")
    try await harness.stop()
  }

  func testRevealLeavesTheSelectionAloneWhenAPreviewIsFocused() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let first = try StreamFixtures.preview(peer, path: "/repo/a.txt")
    let withFirst = try harness.rows(of: peer)
    harness.send(harness.batch(2, "peer1", from: base, to: withFirst))
    try await harness.waitForSequence(2)
    let context = try XCTUnwrap(harness.viewer.actionContext(tabID: "tab-a"))
    _ = harness.viewer.focusPaneKeyboardOwner(
      first, tabID: "tab-a", context: context, reason: .paneFocusAction,
      scheduleFileWatchReconcile: false)
    XCTAssertEqual(harness.tab("tab-a")?.focusState.selectedPaneContentID, first)

    let second = try StreamFixtures.preview(peer, path: "/repo/b.txt")
    harness.send(
      harness.batch(
        3, "peer2", from: withFirst, to: try harness.rows(of: peer),
        reveal: .init(paneID: second.rawValue, sourcePaneID: "pane-a")))
    try await harness.waitForSequence(3)

    XCTAssertNotNil(harness.tab("tab-a")?.paneContents.first { $0.id == second })
    XCTAssertEqual(harness.tab("tab-a")?.focusState.selectedPaneContentID, first)
    XCTAssertNotEqual(harness.viewer.paneKeyboardOwner(in: "tab-a"), "pane-a")
    try await harness.stop()
  }
}
