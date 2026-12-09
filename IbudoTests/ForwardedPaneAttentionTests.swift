import IbudoCore
import XCTest

@testable import IbudoAppShell

extension ForwardedPaneOwnershipTests {
  func testRetiredGraphReleasesItsPaneAttention() async throws {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let owner = OwnerPaneService(rows: rows, advertisesActivity: true)
    let graph = try makeGraph(await load(owner))
    defer { graph.retire() }
    graph.isDisplayed = true
    let pane = try unselectedPane(in: graph)
    let statuses = PaneStatusStore.shared
    defer { statuses.setNotification(nil, for: pane) }
    try await wait("activity baseline") { await owner.activityWaits >= 1 }

    await owner.addNotification("first", terminal: pane.rawValue)
    try await wait("attention row") { statuses.attentionItems.contains { $0.paneID == pane } }
    graph.retire()

    XCTAssertFalse(statuses.attentionItems.contains { $0.paneID == pane })
  }

  func testSuspendedGraphReleasesItsAttentionButAReplacementKeepsTheSamePane() async throws {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let owner = OwnerPaneService(rows: rows, advertisesActivity: true)
    let graph = try makeGraph(await load(owner))
    defer { graph.retire() }
    graph.isDisplayed = true
    let pane = try unselectedPane(in: graph)
    let statuses = PaneStatusStore.shared
    defer { statuses.setNotification(nil, for: pane) }
    try await wait("activity baseline") { await owner.activityWaits >= 1 }
    await owner.addNotification("first", terminal: pane.rawValue)
    try await wait("attention row") { statuses.attentionItems.contains { $0.paneID == pane } }

    // A suspended graph no longer hears from its owner, so its row is stale.
    graph.suspend()
    XCTAssertFalse(statuses.attentionItems.contains { $0.paneID == pane })

    let replacementOwner = OwnerPaneService(
      rows: rows, epoch: "replacement-epoch", advertisesActivity: true)
    await replacementOwner.addNotification("first", terminal: pane.rawValue)
    let replacement = try makeGraph(await load(replacementOwner), replacing: graph)
    defer { replacement.retire() }
    replacement.isDisplayed = true
    try await wait("replacement row") { statuses.attentionItems.contains { $0.paneID == pane } }

    // The previous graph retires after the replacement claimed the pane.
    graph.retire()
    XCTAssertTrue(statuses.attentionItems.contains { $0.paneID == pane })

    replacement.retire()
    XCTAssertFalse(statuses.attentionItems.contains { $0.paneID == pane })
  }

  private func unselectedPane(in graph: ForwardedWorkspaceGraph) throws -> PaneContentID {
    let tab = try XCTUnwrap(graph.workspaceStore.selectedTabStore.selectedTab)
    let selected = try XCTUnwrap(tab.focusState.selectedPaneContentID)
    return try XCTUnwrap(tab.paneContents.first { $0.id != selected }).id
  }
}
