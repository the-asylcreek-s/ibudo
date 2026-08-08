import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapTests {
  func testDirectionalPaneFocusSelectsAdjacentTerminalWithoutToolNavigation() async throws {
    let cases: [(actionID: ActionID, source: PaneContentID, target: PaneContentID)] = [
      ("pane.focus_left", "pane-2", "pane-1"),
      ("pane.focus_right", "pane-1", "pane-2"),
      ("pane.focus_up", "pane-3", "pane-1"),
      ("pane.focus_down", "pane-1", "pane-3"),
    ]

    for testCase in cases {
      let fixture = try Self.paneNavigationAcceptanceFixture()
      XCTAssertEqual(
        fixture.runtime.actionDispatcher.dispatch(
          ActionRequest(
            id: "pane.focus",
            payload: [
              "workspace_tab_id": .string("tab-1"),
              "pane_id": .string(testCase.source.rawValue),
            ]
          ),
          context: fixture.runtime.currentActionContext(focusedWindowID: "window-1")
        ),
        .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      )
      let tmuxProvidersBefore = fixture.runtime.terminalContextProviderSnapshot()
      let traceCountBefore = fixture.traceLines.lines.count

      let result = fixture.runtime.actionDispatcher.dispatch(
        ActionRequest(id: testCase.actionID),
        context: fixture.runtime.currentActionContext(focusedWindowID: "window-1")
      )

      XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: testCase.actionID)))
      XCTAssertEqual(
        fixture.runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID,
        testCase.target
      )
      XCTAssertEqual(
        fixture.surface.controller.focusedPaneId,
        fixture.surface.paneID(for: testCase.target)
      )
      let focusClaim = try XCTUnwrap(
        try Self.parseTraceObjects(
          from: Array(fixture.traceLines.lines.dropFirst(traceCountBefore)),
          named: "focus.transition.restore_applied"
        ).last
      )
      let focusAttributes = try XCTUnwrap(focusClaim["attributes"] as? [String: Any])
      XCTAssertEqual(focusAttributes["focus.reason"] as? String, "pane_focus_action")
      XCTAssertEqual(fixture.runtime.terminalContextProviderSnapshot(), tmuxProvidersBefore)
      let tmuxCommands = await fixture.tmuxRunner.commandSnapshot()
      XCTAssertTrue(tmuxCommands.isEmpty)
      XCTAssertTrue(fixture.nvimRPC.requests.isEmpty)
    }
  }

  private static func paneNavigationAcceptanceFixture() throws -> PaneNavigationAcceptanceFixture {
    let terminalAdapter = RecordingRuntimeMetadataTerminalAdapter()
    let tmuxRunner = RecordingTmuxCommandRunner()
    let nvimRPC = RecordingNvimRPCClient()
    let traceLines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: migratedDatabase(),
      runtimeTraceRecorder: testTraceRecorder(lineSink: traceLines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in terminalAdapter },
      nvimRPCClient: nvimRPC,
      tmuxCommandRunner: tmuxRunner
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "pane.split_right"),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "pane.split_right"))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "pane.focus",
          payload: [
            "workspace_tab_id": .string("tab-1"),
            "pane_id": .string("pane-1"),
          ]
        ),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "pane.split_down"),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "pane.split_down"))
    )
    let paneIDs: [PaneContentID] = ["pane-1", "pane-2", "pane-3"]
    for (index, paneID) in paneIDs.enumerated() {
      registerNavigationProviders(runtime, paneID: paneID, index: index)
    }
    return PaneNavigationAcceptanceFixture(
      runtime: runtime,
      surface: surface,
      terminalAdapter: terminalAdapter,
      tmuxRunner: tmuxRunner,
      nvimRPC: nvimRPC,
      traceLines: traceLines
    )
  }

  private static func registerNavigationProviders(
    _ runtime: IbudoRuntime,
    paneID: PaneContentID,
    index: Int
  ) {
    let tmuxPaneID = "%\(index + 1)"
    let now = Date()
    runtime.recordTmuxTerminalContextProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        socketPath: "/private/tmp/ibudo-navigation-test",
        serverPID: 1234,
        activePaneID: tmuxPaneID,
        activePaneCurrentCommand: "nvim",
        lastSeenAt: now,
        staleAfter: now.addingTimeInterval(60).timeIntervalSince1970
      ),
      for: paneID
    )
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/repo",
        instanceID: "nvim-\(index + 1)",
        rpcAddress: "/private/tmp/ibudo-nvim-\(index + 1).sock",
        tmuxPaneID: tmuxPaneID,
        surfaceIdentity: .tmux(
          NvimTmuxTerminalSurfaceIdentity(
            socketPath: "/private/tmp/ibudo-navigation-test",
            serverPID: 1234,
            tmuxPaneID: tmuxPaneID
          )),
        lastSeenAt: now,
        staleAfter: now.addingTimeInterval(60).timeIntervalSince1970
      ),
      for: paneID
    )
  }
}

private struct PaneNavigationAcceptanceFixture {
  let runtime: IbudoRuntime
  let surface: BonsplitWorkspaceTabSurface
  let terminalAdapter: RecordingRuntimeMetadataTerminalAdapter
  let tmuxRunner: RecordingTmuxCommandRunner
  let nvimRPC: RecordingNvimRPCClient
  let traceLines: RuntimeLaunchBootstrapTests.InMemoryTraceLineSink
}
