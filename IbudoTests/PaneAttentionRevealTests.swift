import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

extension ForwardedFilesOwnershipTests {
  private func twoPaneOwner() throws -> FilesOwnerFixture {
    FilesOwnerFixture(replies: [
      .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows(secondPane: true)))
    ])
  }

  func testLocatorNamesLocalAndForwardedPanesAndDropsClosedOnes() async throws {
    let (viewer, graph) = try await makeRuntime(owner: try twoPaneOwner())
    let localPane = try XCTUnwrap(
      viewer.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let locator = viewer.paneAttentionLocator()

    let remote = try XCTUnwrap(locator.locate("files-terminal"))
    XCTAssertEqual(remote.machine, "Owner")
    XCTAssertEqual(remote.workspaceName, graph.workspaceStore.workspaces.first?.name)
    XCTAssertEqual(
      remote.tabTitle, graph.workspaceStore.selectedTabStore.selectedTab?.actionContextTitle)
    XCTAssertNil(try XCTUnwrap(locator.locate(localPane)).machine)
    XCTAssertNil(locator.locate("closed-pane"))

    let store = PaneStatusStore()
    store.setRecords([ProgramStatusRecord(state: .blocked, updatedAt: 3)], for: localPane)
    store.setRecords([ProgramStatusRecord(state: .done, updatedAt: 2)], for: "files-terminal")
    store.setRecords([ProgramStatusRecord(state: .blocked, updatedAt: 1)], for: "closed-pane")
    let inbox = viewer.paneAttentionInbox(store: store)
    XCTAssertEqual(inbox.needsYou.map(\.item.paneID), [localPane])
    XCTAssertEqual(inbox.finished.map(\.item.paneID), ["files-terminal"])
    XCTAssertEqual(inbox.count, 2)
  }

  func testRevealPaneShowsALocalPaneWhileAForwardedWorkspaceIsDisplayed() async throws {
    let (viewer, graph) = try await makeRuntime(owner: try twoPaneOwner())
    XCTAssertTrue(viewer.remoteServers.activeGraph === graph)
    let localTabs = viewer.workspaceTabStore
    guard case .created(let tabID) = localTabs.createTab(select: false) else {
      return XCTFail("Expected a new local tab")
    }
    let pane = try XCTUnwrap(
      localTabs.tabs.first { $0.id == tabID }?.paneContents.first
    ).id

    guard case .succeeded = viewer.revealPane(pane) else {
      return XCTFail("Expected the local pane to be revealed")
    }

    XCTAssertNil(viewer.remoteServers.activeGraph)
    XCTAssertEqual(localTabs.selectedTabID, tabID)
    XCTAssertEqual(localTabs.selectedTab?.focusState.selectedPaneContentID, pane)
  }

  func testRevealPaneShowsAForwardedPaneAndItsWorkspace() async throws {
    let (viewer, graph) = try await makeRuntime(owner: try twoPaneOwner())
    viewer.remoteServers.activateLocal()
    XCTAssertNil(viewer.remoteServers.activeGraph)

    guard case .succeeded = viewer.revealPane("other-terminal") else {
      return XCTFail("Expected the forwarded pane to be revealed")
    }

    XCTAssertTrue(viewer.remoteServers.activeGraph === graph)
    XCTAssertEqual(
      graph.workspaceStore.selectedTabStore.selectedTab?.focusState.selectedPaneContentID,
      "other-terminal")
    XCTAssertTrue(graph.paneHasKeyboardFocus("other-terminal", in: "files-tab"))
  }

  func testRevealPaneRefusesAPaneThatIsGone() async throws {
    let (viewer, _) = try await makeRuntime(owner: try twoPaneOwner())

    guard case .unavailable = viewer.revealPane("closed-pane") else {
      return XCTFail("Expected a refusal")
    }
  }
}
