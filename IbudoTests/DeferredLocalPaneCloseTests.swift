import IbudoAppShell
import IbudoCommands
import IbudoCore
import XCTest

extension RemoteServersRuntimeTests {
  func testDeferredLocalPaneCloseDoesNotPromptOverRemoteWorkspace() async throws {
    try await checkDeferredLocalPaneClose(requiresConfirmation: true)
  }

  func testDeferredLocalPaneCloseStillClosesPaneWithoutMovingRemoteFocus() async throws {
    try await checkDeferredLocalPaneClose(requiresConfirmation: false)
  }

  /// The switcher routes a This Mac workspace action locally while a remote workspace is showing.
  func testLocalCloseRequestedFromRemoteViewStillAsksForConfirmation() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let (local, remote, _) = try await localControlFixture(localAdapter: adapter)
    local.remoteServers.activateLocal()
    local.workspaceStore.selectWorkspace("project")
    _ = try TerminalRuntimeClosePolicyTests.selectedSurface(local)
    let paneID: PaneContentID = "project-pane"
    adapter.closeResults[paneID] = .requiresConfirmation(
      TerminalRuntimeClosePolicyTests.prompt(id: "busy-local-pane"))
    XCTAssertEqual(
      local.remoteServers.dispatchSwitcherAction(
        .select(ServerResourceReference(serverID: remote.serverID, resourceID: "project")),
        confirmation: .none),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.select")))
    let request = ActionRequest(
      id: "pane.close",
      payload: ["workspace_tab_id": .string("tab-b"), "pane_id": .string(paneID.rawValue)])
    let asked = expectation(description: "Confirmation requested")

    _ = RemoteServersRuntime.$actionTarget.withValue(.local) {
      dispatchCloseActionIfAsync(
        request, context: local.currentActionContext(), runtime: local,
        source: "workspace_switcher", tracing: ActionDispatchTraceContext(), refresh: {},
        confirmAction: { _ in
          asked.fulfill()
          return false
        },
        showFailure: { _ in })
    }

    await fulfillment(of: [asked], timeout: 2)
    XCTAssertTrue(local.remoteServers.activeGraph === remote)
  }

  private func checkDeferredLocalPaneClose(requiresConfirmation: Bool) async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let (local, remote, _) = try await localControlFixture(localAdapter: adapter)
    let remoteWorkspace = ServerResourceReference(serverID: remote.serverID, resourceID: "project")
    local.remoteServers.activateLocal()
    local.workspaceStore.selectWorkspace("project")
    _ = try TerminalRuntimeClosePolicyTests.selectedSurface(local)
    let paneID: PaneContentID = "project-pane"
    if requiresConfirmation {
      adapter.closeResults[paneID] = .requiresConfirmation(
        TerminalRuntimeClosePolicyTests.prompt(id: "busy-local-pane"))
    }
    let request = ActionRequest(
      id: "pane.close",
      payload: ["workspace_tab_id": .string("tab-b"), "pane_id": .string(paneID.rawValue)])
    let dispatched = expectation(description: "Deferred close dispatched")

    let result = dispatchCloseActionIfAsync(
      request, context: local.currentActionContext(), runtime: local, source: "pane_surface",
      tracing: ActionDispatchTraceContext(appendActivity: { _, _, _, _ in
        dispatched.fulfill()
        return nil
      }),
      refresh: { XCTFail("Refreshed a hidden workspace") },
      confirmAction: { _ in
        XCTFail("Requested confirmation for a hidden pane")
        return false
      },
      showFailure: { _ in XCTFail("Displayed an error for a hidden pane") })
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: request.id)))

    XCTAssertEqual(
      local.remoteServers.dispatchSwitcherAction(.select(remoteWorkspace), confirmation: .none),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.select")))
    local.focusActiveWorkspace(in: nil)
    let localFocus = adapter.focusedPaneContentIDs
    let remoteTabs = remote.tabStripModel

    await fulfillment(of: [dispatched], timeout: 2)

    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), [paneID])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, requiresConfirmation ? [] : [paneID])
    XCTAssertEqual(
      local.selectedWorkspaceTabStore.selectedTab?.paneContents.contains { $0.id == paneID },
      requiresConfirmation)
    XCTAssertEqual(adapter.focusedPaneContentIDs, localFocus)
    XCTAssertEqual(remote.terminalRuntimeRegistry.focusedPaneID, paneID)
    XCTAssertEqual(remote.tabStripModel, remoteTabs)
    XCTAssertTrue(local.remoteServers.activeGraph === remote)
  }
}
