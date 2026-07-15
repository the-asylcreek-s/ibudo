import Bonsplit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapNavigationTests {
  func testNvimHandledFocusActionStopsBeforeTmuxAndIbudoPaneFocus() async throws {
    let rpc = NavigationRecordingNvimRPCClient(navigationResult: .success(.handled))
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7", activePaneCurrentCommand: "nvim")
    )
    let (runtime, _) = try makeRuntime(rpc: rpc, tmux: tmux)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try registerNvim(runtime, paneID: paneID, capabilities: [.tryMove], tmuxPaneID: "%3")
    try await registerTmux(runtime, tmux, paneID: paneID)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_right")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    XCTAssertEqual(rpc.navigationRequests.map(\.kind), [.tryMove])
    XCTAssertEqual(rpc.navigationRequests.map(\.direction), [.right])
    let commands = await tmux.commandSnapshot()
    XCTAssertTrue(commands.isEmpty)
  }

  func testNvimHandledFocusActionUsesFreshTmuxProviderWithoutRefresh() async throws {
    let rpc = NavigationRecordingNvimRPCClient(navigationResult: .success(.handled))
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7", activePaneCurrentCommand: "zsh")
    )
    let (runtime, _) = try makeRuntime(rpc: rpc, tmux: tmux)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try registerNvim(runtime, paneID: paneID, capabilities: [.tryMove], tmuxPaneID: "%3")
    try await registerTmux(runtime, tmux, paneID: paneID)
    recordFreshSourceTmuxProvider(runtime, paneID: paneID, activePaneCurrentCommand: "nvim")
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_right")))
    XCTAssertEqual(rpc.navigationRequests.map(\.kind), [.tryMove])
    let commands = await tmux.commandSnapshot()
    XCTAssertTrue(commands.isEmpty)
  }

  func testNvimHandledFocusActionRefreshesStaleTmuxProviderBeforeVisibilityDecision()
    async throws
  {
    let rpc = NavigationRecordingNvimRPCClient(navigationResult: .success(.handled))
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7", activePaneCurrentCommand: "nvim")
    )
    let (runtime, _) = try makeRuntime(rpc: rpc, tmux: tmux)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try registerNvim(runtime, paneID: paneID, capabilities: [.tryMove], tmuxPaneID: "%3")
    try await registerTmux(runtime, tmux, paneID: paneID)
    recordStaleSourceTmuxProvider(runtime, paneID: paneID, activePaneCurrentCommand: "zsh")
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_right")))
    XCTAssertEqual(rpc.navigationRequests.map(\.kind), [.tryMove])
    let commands = await tmux.commandSnapshot()
    XCTAssertTrue(commands.contains { $0.commandName == "display-message" })
    XCTAssertTrue(commands.contains { $0.commandName == "list-panes" })
  }

  func testNvimEdgeFocusActionFallsBackToTmuxBeforeIbudoPaneFocus() async throws {
    let rpc = NavigationRecordingNvimRPCClient(navigationResult: .success(.edge))
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7", activePaneCurrentCommand: "nvim")
    )
    let (runtime, _) = try makeRuntime(rpc: rpc, tmux: tmux)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try registerNvim(runtime, paneID: paneID, capabilities: [.tryMove], tmuxPaneID: "%3")
    try await registerTmux(runtime, tmux, paneID: paneID)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_right")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    XCTAssertEqual(rpc.navigationRequests.map(\.kind), [.tryMove])
    let commands = await tmux.selectPaneCommands()
    XCTAssertEqual(
      commands.first?.argv.suffix(3),
      [
        "select-pane", "-t", "%7",
      ])
  }

  func testNvimProviderIsIgnoredWhenVisibleTmuxPaneIsDifferentNvimPane() async throws {
    let rpc = NavigationRecordingNvimRPCClient(navigationResult: .success(.handled))
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: NavigationTmuxOutputs(
        clientPaneID: "%7",
        extraActiveWindowPaneID: "%7",
        activePaneCurrentCommand: "nvim"
      )
    )
    let (runtime, _) = try makeRuntime(rpc: rpc, tmux: tmux)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try registerNvim(runtime, paneID: paneID, capabilities: [.tryMove], tmuxPaneID: "%3")
    try await registerTmux(runtime, tmux, paneID: paneID)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_left"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_left")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    XCTAssertTrue(rpc.navigationRequests.isEmpty)
    let commands = await tmux.selectPaneCommands()
    XCTAssertEqual(
      commands.first?.argv.suffix(3),
      [
        "select-pane", "-t", "%3",
      ])
  }

  func testNvimProviderIsIgnoredWhenVisibleTmuxPaneIsNotNvim() async throws {
    let rpc = NavigationRecordingNvimRPCClient(navigationResult: .success(.handled))
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7", activePaneCurrentCommand: "zsh")
    )
    let (runtime, _) = try makeRuntime(rpc: rpc, tmux: tmux)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try registerNvim(runtime, paneID: paneID, capabilities: [.tryMove])
    try await registerTmux(runtime, tmux, paneID: paneID)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_right")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    XCTAssertTrue(rpc.navigationRequests.isEmpty)
    let commands = await tmux.selectPaneCommands()
    XCTAssertEqual(
      commands.first?.argv.suffix(3),
      [
        "select-pane", "-t", "%7",
      ])
  }

  func testNvimProviderIsIgnoredWhenMatchingTmuxPaneCommandIsNotNvim() async throws {
    let rpc = NavigationRecordingNvimRPCClient(navigationResult: .success(.handled))
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7", activePaneCurrentCommand: "zsh")
    )
    let (runtime, _) = try makeRuntime(rpc: rpc, tmux: tmux)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try registerNvim(runtime, paneID: paneID, capabilities: [.tryMove], tmuxPaneID: "%3")
    try await registerTmux(runtime, tmux, paneID: paneID)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_right")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    XCTAssertTrue(rpc.navigationRequests.isEmpty)
    let commands = await tmux.selectPaneCommands()
    XCTAssertEqual(
      commands.first?.argv.suffix(3),
      [
        "select-pane", "-t", "%7",
      ])
  }

  func testNvimProviderRegisteredBeforeTmuxIdentityGetsTmuxPaneIDBackfill() async throws {
    let rpc = NavigationRecordingNvimRPCClient(navigationResult: .success(.handled))
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7", activePaneCurrentCommand: "nvim")
    )
    let (runtime, _) = try makeRuntime(rpc: rpc, tmux: tmux)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try registerNvim(runtime, paneID: paneID, capabilities: [.tryMove])
    XCTAssertNil(runtime.terminalContextProviderSnapshot().nvimProvider(for: paneID).tmuxPaneID)

    try await registerTmux(runtime, tmux, paneID: paneID)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().nvimProvider(for: paneID).tmuxPaneID,
      "%3"
    )
    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_right")))
    XCTAssertEqual(rpc.navigationRequests.map(\.kind), [.tryMove])
    let commands = await tmux.selectPaneCommands()
    XCTAssertTrue(commands.isEmpty)
  }

  private func recordFreshSourceTmuxProvider(
    _ runtime: IbudoRuntime,
    paneID: PaneContentID,
    activePaneCurrentCommand: String
  ) {
    recordSourceTmuxProvider(
      runtime,
      paneID: paneID,
      activePaneCurrentCommand: activePaneCurrentCommand,
      lastSeenAt: Date(),
      staleAfter: Date().addingTimeInterval(60).timeIntervalSince1970
    )
  }

  private func recordStaleSourceTmuxProvider(
    _ runtime: IbudoRuntime,
    paneID: PaneContentID,
    activePaneCurrentCommand: String
  ) {
    recordSourceTmuxProvider(
      runtime,
      paneID: paneID,
      activePaneCurrentCommand: activePaneCurrentCommand,
      lastSeenAt: Date(timeIntervalSince1970: 1),
      staleAfter: Date(timeIntervalSince1970: 2).timeIntervalSince1970
    )
  }

  private func recordSourceTmuxProvider(
    _ runtime: IbudoRuntime,
    paneID: PaneContentID,
    activePaneCurrentCommand: String,
    lastSeenAt: Date,
    staleAfter: TimeInterval
  ) {
    runtime.recordTmuxTerminalContextProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        socketPath: "/private/tmp/tmux-501/default",
        activeSessionID: "$1",
        activeWindowID: "@2",
        activePaneID: "%3",
        activePaneCurrentCommand: activePaneCurrentCommand,
        selectablePanes: [
          TmuxPaneSnapshot(sessionID: "$1", windowID: "@2", id: "%3"),
          TmuxPaneSnapshot(sessionID: "$1", windowID: "@2", id: "%7"),
        ],
        activeWindowPanes: [
          TmuxActiveWindowPaneSnapshot(
            windowID: "@2",
            id: "%3",
            left: 0,
            top: 0,
            width: 80,
            height: 24,
            isActive: true,
            isZoomed: false
          ),
          TmuxActiveWindowPaneSnapshot(
            windowID: "@2",
            id: "%7",
            left: 80,
            top: 0,
            width: 80,
            height: 24,
            isActive: false,
            isZoomed: false
          ),
        ],
        clientIdentity: TmuxClientSnapshot(
          socketPath: "/private/tmp/tmux-501/default",
          clientTarget: "client-1",
          sessionID: "$1",
          windowID: "@2",
          paneID: "%3"
        ),
        lastSeenAt: lastSeenAt,
        staleAfter: staleAfter,
        tmuxCapabilities: [.selectPane]
      ),
      for: paneID
    )
  }

}
