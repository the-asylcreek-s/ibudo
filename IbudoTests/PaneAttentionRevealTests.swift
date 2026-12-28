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

  /// Dispatches as the palette does: aimed at the server on screen.
  private func goToPane(
    _ paneID: PaneContentID, server: String, in viewer: IbudoRuntime
  ) -> ActionDispatchResult {
    RemoteServersRuntime.$actionTarget.withValue(viewer.remoteServers.workspaceActionTarget) {
      viewer.actionDispatcher.dispatch(
        ActionRequest(
          id: "pane.reveal",
          payload: ["pane_id": .string(paneID.rawValue), "server": .string(server)]),
        context: viewer.currentActionContextSnapshot(focusedWindowID: "main-window"))
    }
  }

  private func assertThisMacShows(
    _ paneID: PaneContentID, in workspaceID: WorkspaceID, _ viewer: IbudoRuntime,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertNil(viewer.remoteServers.activeServerID, file: file, line: line)
    XCTAssertEqual(viewer.workspaceStore.selectedWorkspaceID, workspaceID, file: file, line: line)
    XCTAssertTrue(viewer.isPaneDisplayed(paneID), file: file, line: line)
    XCTAssertEqual(
      viewer.currentActionContext().keyboardOwnerPane?.id, paneID, file: file, line: line)
    XCTAssertEqual(viewer.terminalRuntimeRegistry.focusedPaneID, paneID, file: file, line: line)
  }

  private func assertOwnerShows(
    _ paneID: PaneContentID, _ viewer: IbudoRuntime, _ graph: ForwardedWorkspaceGraph,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertTrue(viewer.remoteServers.activeGraph === graph, file: file, line: line)
    XCTAssertTrue(viewer.isPaneDisplayed(paneID), file: file, line: line)
    XCTAssertTrue(graph.paneHasKeyboardFocus(paneID, in: "files-tab"), file: file, line: line)
  }

  func testGoToPaneShowsAPaneInAnotherWorkspaceOnThisMac() async throws {
    let (viewer, _) = try await makeRuntime(owner: try twoPaneOwner())
    viewer.remoteServers.activateLocal()
    let workspaceID = viewer.workspaceStore.selectedWorkspaceID
    let pane = try XCTUnwrap(
      viewer.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    _ = viewer.workspaceStore.createWorkspace(name: "Feature")

    XCTAssertEqual(
      goToPane(pane, server: "local", in: viewer),
      .succeeded(ActionDispatchReceipt(actionID: "pane.reveal")))

    assertThisMacShows(pane, in: workspaceID, viewer)
  }

  func testGoToPaneCrossesToTheOtherMacAndBack() async throws {
    let (viewer, graph) = try await makeRuntime(owner: try twoPaneOwner())
    viewer.remoteServers.activateLocal()
    let workspaceID = viewer.workspaceStore.selectedWorkspaceID
    let pane = try XCTUnwrap(
      viewer.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)

    XCTAssertEqual(
      goToPane("other-terminal", server: graph.serverID, in: viewer),
      .succeeded(ActionDispatchReceipt(actionID: "pane.reveal")))
    assertOwnerShows("other-terminal", viewer, graph)

    XCTAssertEqual(
      goToPane(pane, server: "local", in: viewer),
      .succeeded(ActionDispatchReceipt(actionID: "pane.reveal")))
    assertThisMacShows(pane, in: workspaceID, viewer)
  }

  func testGoToPaneOpensTheNamedServersPaneWhenBothHoldTheID() async throws {
    let (viewer, graph) = try await makeRuntime(owner: try twoPaneOwner())
    viewer.remoteServers.activateLocal()
    let defaultID = viewer.workspaceStore.selectedWorkspaceID
    guard
      case .created(let twinID) = viewer.workspaceStore.createWorkspace(paneID: "files-terminal"),
      case .selected = viewer.selectWorkspace(defaultID)
    else { return XCTFail("Expected a second local workspace") }

    _ = goToPane("files-terminal", server: graph.serverID, in: viewer)
    assertOwnerShows("files-terminal", viewer, graph)
    XCTAssertEqual(viewer.workspaceStore.selectedWorkspaceID, defaultID)

    _ = goToPane("files-terminal", server: "local", in: viewer)
    assertThisMacShows("files-terminal", in: twinID, viewer)
  }

  func testGoToPaneRefusalsLeaveTheScreenAlone() async throws {
    let (viewer, graph) = try await makeRuntime(owner: try twoPaneOwner())
    _ = viewer.workspaceStore.createWorkspace(name: "Feature")
    let localWorkspaceID = viewer.workspaceStore.selectedWorkspaceID
    let localTabID = viewer.workspaceTabStore.selectedTabID
    let remoteWorkspaceID = graph.workspaceStore.selectedWorkspaceID
    let refusals: [(PaneContentID, String, String?)] = [
      ("closed-pane", "local", "pane_reveal_target_missing"),
      ("closed-pane", graph.serverID, "pane_reveal_target_missing"),
      ("other-terminal", "local", "pane_reveal_target_missing"),
      ("other-terminal", "nowhere", "unknown_server"),
    ]

    for showsOwner in [true, false] {
      if !showsOwner { viewer.remoteServers.activateLocal() }
      let shown = viewer.remoteServers.activeServerID
      for (paneID, server, code) in refusals {
        guard case .unavailable(let refusal) = goToPane(paneID, server: server, in: viewer) else {
          return XCTFail("Expected \(paneID) on \(server) to be refused")
        }
        XCTAssertEqual(refusal.diagnosticCode, code)
        XCTAssertEqual(viewer.remoteServers.activeServerID, shown)
        XCTAssertEqual(viewer.workspaceStore.selectedWorkspaceID, localWorkspaceID)
        XCTAssertEqual(viewer.workspaceTabStore.selectedTabID, localTabID)
        XCTAssertEqual(graph.workspaceStore.selectedWorkspaceID, remoteWorkspaceID)
        XCTAssertEqual(
          graph.workspaceStore.selectedTabStore.selectedTab?.focusState.selectedPaneContentID,
          "files-terminal")
      }
    }
  }

  func testGoToPaneLeavesAShownServerThatLostItsConnection() async throws {
    let owner = try twoPaneOwner()
    let (viewer, graph) = try await makeRuntime(owner: owner)
    let workspaceID = viewer.workspaceStore.selectedWorkspaceID
    let pane = try XCTUnwrap(
      viewer.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    viewer.remoteServers.apply(
      try JSONDecoder().decode(
        RemoteServersSnapshot.self,
        from: JSONSerialization.data(withJSONObject: [
          "local": ["hostname": "viewer", "protocolVersion": 3],
          "servers": [
            [
              "id": UUID().uuidString, "profileID": UUID().uuidString, "displayName": "Owner",
              "installationID": owner.identity.serverID, "status": "offline",
            ]
          ],
        ])),
      identity: .init(serverID: "viewer", epoch: "viewer-run"))
    XCTAssertEqual(viewer.remoteServers.activeServerID, graph.serverID)
    XCTAssertNil(viewer.remoteServers.activeGraph)

    guard
      case .unavailable(let refusal) = goToPane(
        "other-terminal", server: graph.serverID, in: viewer)
    else { return XCTFail("Expected the offline server to be refused") }
    XCTAssertEqual(refusal.diagnosticCode, ForwardedWorkspaceGraph.offlineAction.diagnosticCode)
    XCTAssertEqual(viewer.remoteServers.activeServerID, graph.serverID)

    XCTAssertEqual(
      goToPane(pane, server: "local", in: viewer),
      .succeeded(ActionDispatchReceipt(actionID: "pane.reveal")))
    assertThisMacShows(pane, in: workspaceID, viewer)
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
    let inbox = viewer.paneAttentionInbox(store: store, bell: BellStore())
    XCTAssertEqual(inbox.needsYou.map(\.item.paneID), [localPane])
    XCTAssertEqual(inbox.finished.map(\.item.paneID), ["files-terminal"])
    XCTAssertEqual(inbox.count, 2)
  }

  func testTheNextPaneThatNeedsYouIsCountedFromTheOneOnScreen() async throws {
    let (viewer, _) = try await makeRuntime(owner: try twoPaneOwner())
    let localPane = try XCTUnwrap(
      viewer.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let store = PaneStatusStore()
    store.setRecords([ProgramStatusRecord(state: .blocked, updatedAt: 2)], for: localPane)
    store.setRecords([ProgramStatusRecord(state: .blocked, updatedAt: 1)], for: "files-terminal")
    func next() -> PaneContentID? {
      viewer.nextPaneNeedingAttention(store: store, bell: BellStore())
    }

    _ = viewer.revealPane("files-terminal")
    XCTAssertEqual(next(), localPane)
    _ = viewer.revealPane(localPane)
    XCTAssertEqual(next(), "files-terminal")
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

  func testTheKeyboardStaysOnScreenWhenAForwardedPaneIsMaximized() async throws {
    let (viewer, graph) = try await makeRuntime(owner: try twoPaneOwner())
    let surface = try XCTUnwrap(graph.selectedSurface())
    let maximize = ActionRequest(
      id: "pane.toggle_maximize",
      payload: ["workspace_tab_id": .string("files-tab"), "pane_id": .string("files-terminal")])
    _ = graph.dispatch(maximize)
    XCTAssertTrue(surface.controller.isSplitZoomed)
    XCTAssertFalse(viewer.isPaneDisplayed("other-terminal"))

    guard case .succeeded = viewer.revealPane("other-terminal") else {
      return XCTFail("Expected the hidden pane to be revealed")
    }

    XCTAssertFalse(surface.controller.isSplitZoomed)
    XCTAssertTrue(viewer.isPaneDisplayed("other-terminal"))
    XCTAssertTrue(graph.paneHasKeyboardFocus("other-terminal", in: "files-tab"))

    _ = graph.dispatch(maximize)
    XCTAssertTrue(surface.controller.isSplitZoomed)
    XCTAssertTrue(viewer.isPaneDisplayed("files-terminal"))
    XCTAssertTrue(graph.paneHasKeyboardFocus("files-terminal", in: "files-tab"))
  }

  func testMaximizingALocalPaneSucceedsWhileAForwardedWorkspaceIsDisplayed() async throws {
    let (viewer, graph) = try await makeRuntime(owner: try twoPaneOwner())
    let tabs = viewer.workspaceTabStore
    let first = try XCTUnwrap(tabs.selectedTab?.focusState.selectedPaneContentID)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: tabs, bonsplitSurfaceRegistry: viewer.bonsplitWorkspaceTabSurfaceRegistry)
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let second = try XCTUnwrap(tabs.splitTestPane(from: first, surface: surface))
    XCTAssertEqual(surface.performFocus(paneContentID: first), .succeeded)

    let result = RemoteServersRuntime.$actionTarget.withValue(.local) {
      viewer.actionDispatcher.dispatch(
        ActionRequest(
          id: "pane.toggle_maximize",
          payload: [
            "workspace_tab_id": .string(tabs.selectedTabID.rawValue),
            "pane_id": .string(second.rawValue),
          ]),
        context: tabs.actionContext(tabID: tabs.selectedTabID, focusedWindowID: "main-window"))
    }

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.toggle_maximize")))
    XCTAssertEqual(tabs.selectedTab?.maximizedPaneContentID, second)
    XCTAssertEqual(tabs.selectedTab?.focusState.selectedPaneContentID, second)
    XCTAssertTrue(viewer.remoteServers.activeGraph === graph)
  }

  func testOnlyPanesOfTheDisplayedServerAndTabAreDisplayed() async throws {
    let (viewer, graph) = try await makeRuntime(owner: try twoPaneOwner())
    let localTabs = viewer.workspaceTabStore
    let localPane = try XCTUnwrap(localTabs.selectedTab?.focusState.selectedPaneContentID)
    let remotePane = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(viewer.isPaneDisplayed(remotePane))
    XCTAssertFalse(viewer.isPaneDisplayed(localPane))

    viewer.remoteServers.activateLocal()
    XCTAssertTrue(viewer.isPaneDisplayed(localPane))
    XCTAssertFalse(viewer.isPaneDisplayed(remotePane))

    guard case .created = localTabs.createTab(select: true) else {
      return XCTFail("Expected a new local tab")
    }
    XCTAssertFalse(viewer.isPaneDisplayed(localPane))
  }

  func testRevealPaneRefusesAPaneThatIsGone() async throws {
    let (viewer, _) = try await makeRuntime(owner: try twoPaneOwner())

    guard case .unavailable = viewer.revealPane("closed-pane") else {
      return XCTFail("Expected a refusal")
    }
  }
}
