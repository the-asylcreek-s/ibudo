import Bonsplit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapNavigationTests: XCTestCase {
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

  func testTmuxEdgeFocusActionFallsBackToAdjacentIbudoPane() async throws {
    let tmux = NavigationRecordingTmuxCommandRunner(outputs: .available())
    let (runtime, _) = try makeRuntime(tmux: tmux)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try await registerTmux(runtime, tmux, paneID: paneID)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_right")))
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, "pane-2")
    let commands = await tmux.selectPaneCommands()
    XCTAssertTrue(commands.isEmpty)
  }

  func testTmuxNavigationPreflightsFreshActivePaneBeforeSelectingDirection() async throws {
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7")
    )
    let (runtime, _) = try makeRuntime(tmux: tmux)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try await registerTmux(runtime, tmux, paneID: paneID)
    await tmux.setClientPaneID("%7")
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_left"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_left")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    let commands = await tmux.selectPaneCommands()
    XCTAssertEqual(
      commands.first?.argv.suffix(3),
      [
        "select-pane", "-t", "%3",
      ])
  }

  func testZoomedTmuxSourceMovementReportsEdgeWithoutSelectingPane() async throws {
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7", isZoomed: true)
    )
    let (runtime, _) = try makeRuntime(tmux: tmux)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try await registerTmux(runtime, tmux, paneID: paneID)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_right")))
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, "pane-2")
    let commands = await tmux.selectPaneCommands()
    XCTAssertTrue(commands.isEmpty)
  }

  func testExactTmuxSelectionDoesNotDependOnDirectionalMoveInference() async throws {
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7", movesOnSelectPane: false)
    )
    let (runtime, _) = try makeRuntime(tmux: tmux)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try await registerTmux(runtime, tmux, paneID: paneID)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_right")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    let commands = await tmux.selectPaneCommands()
    XCTAssertEqual(
      commands.first?.argv.suffix(3),
      [
        "select-pane", "-t", "%7",
      ])
  }

  func testNoProvenClientTmuxMovementUsesActiveWindowGeometryBeforeIbudoFallback() async throws {
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(
        clients: [], extraActiveWindowPaneID: "%7", staleDisplayPaneAfterMove: true)
    )
    let (runtime, _) = try makeRuntime(tmux: tmux)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try await registerTmux(runtime, tmux, paneID: paneID)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_right")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    let commands = await tmux.selectPaneCommands()
    XCTAssertEqual(
      commands.first?.argv.suffix(3),
      [
        "select-pane", "-t", "%7",
      ])
    let provider = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
    XCTAssertNil(provider.clientIdentity)
    XCTAssertEqual(provider.activePaneID, "%7")
  }

  func testTargetEntrySelectsTmuxEdgePaneAndFocusesNvimIncomingEdge() async throws {
    let rpc = NavigationRecordingNvimRPCClient(navigationResult: .success(.edge))
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: NavigationTmuxOutputs(
        clientSessionID: "$2",
        clientWindowID: "@8",
        clientPaneID: "%9",
        extraActiveWindowPaneID: "%8",
        extraPaneIsLeftEdge: true,
        activePaneCurrentCommand: "nvim"
      )
    )
    let (runtime, _) = try makeRuntime(rpc: rpc, tmux: tmux)
    let sourcePaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try registerNvim(runtime, paneID: sourcePaneID, capabilities: [.tryMove], tmuxPaneID: "%9")
    try registerNvim(runtime, paneID: "pane-2", capabilities: [.focusEdge], tmuxPaneID: "%8")
    try registerTargetTmuxIdentityHint(runtime, paneID: "pane-2")
    recordTargetTmuxProvider(runtime, paneID: "pane-2")
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_right")))
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, "pane-2")
    let commands = await tmux.selectPaneCommands()
    XCTAssertEqual(
      commands.last?.argv.suffix(3),
      [
        "select-pane", "-t", "%8",
      ])
    XCTAssertEqual(rpc.navigationRequests.map(\.kind), [.tryMove, .focusEdge])
    XCTAssertEqual(rpc.navigationRequests.map(\.paneID), [sourcePaneID, "pane-2"])
    XCTAssertEqual(rpc.navigationRequests.map(\.direction), [.right, .left])
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: "pane-2").activePaneID,
      "%8"
    )
  }

  func testTargetEntryNvimFocusUsesContextRefreshedAfterTmuxSelection() async throws {
    let (runtime, surface) = try makeRuntime()
    let sourcePaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let refreshedContext = targetEntryContext(
      runtime,
      paneID: "pane-2",
      instanceID: "nvim-pane-2-after"
    )
    var nvimFocusInstanceIDs: [String?] = []
    let broker = ToolPaneNavigationBroker(
      moveNvimSplit: { _, _, _ in .toolEdge },
      moveTmuxPane: { _, _, _ in .toolEdge },
      focusNvimEdge: { _, _, context in
        nvimFocusInstanceIDs.append(
          context.keyboardOwnerPane?.resolvedTerminalContext?.nvim.instanceID)
        return .toolEdge
      },
      selectTmuxEdgePane: { _, _ in .handledMovement },
      focusIbudoPane: { _, _, _ in
        .succeeded(ActionDispatchReceipt(actionID: "pane.focus_right"))
      },
      targetEntryContext: { _, _ in refreshedContext },
      traceRecorder: ToolPaneNavigationTraceRecorder(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in })
      )
    )

    let result = broker.focusAdjacent(
      direction: .right,
      tabID: tabID,
      paneID: sourcePaneID,
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      store: runtime.workspaceTabStore,
      surface: surface
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_right")))
    XCTAssertEqual(nvimFocusInstanceIDs, ["nvim-pane-2-after"])
  }

  func testTargetEntrySelectsTmuxEdgePaneFromFreshPreflightProvider() async throws {
    let rpc = NavigationRecordingNvimRPCClient(navigationResult: .success(.handled))
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: NavigationTmuxOutputs(
        clientSessionID: "$2",
        clientWindowID: "@8",
        clientPaneID: "%9",
        extraActiveWindowPaneID: "%8",
        extraPaneIsLeftEdge: true,
        activePaneCurrentCommand: "nvim"
      )
    )
    let (runtime, _) = try makeRuntime(rpc: rpc, tmux: tmux)
    try registerNvim(runtime, paneID: "pane-2", capabilities: [.focusEdge], tmuxPaneID: "%8")
    try registerTargetTmuxIdentityHint(runtime, paneID: "pane-2")
    recordStaleTargetTmuxProvider(runtime, paneID: "pane-2")
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_right")))
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, "pane-2")
    let commands = await tmux.selectPaneCommands()
    XCTAssertEqual(
      commands.last?.argv.suffix(3),
      [
        "select-pane", "-t", "%8",
      ])
    XCTAssertEqual(commands.count, 1)
    XCTAssertFalse(commands.contains { $0.argv.contains("%99") })
    XCTAssertEqual(rpc.navigationRequests.map(\.kind), [.focusEdge])
    XCTAssertEqual(rpc.navigationRequests.map(\.paneID), ["pane-2"])
  }

  func testTargetEntryTmuxEdgeSelectionDoesNotHandleWhenRefreshActivePaneDiffersFromTarget()
    async throws
  {
    let traces = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: NavigationTmuxOutputs(
        clientSessionID: "$2",
        clientWindowID: "@8",
        clientPaneID: "%9",
        extraActiveWindowPaneID: "%8",
        extraPaneIsLeftEdge: true,
        exactSelectPaneUpdatesActivePane: false
      )
    )
    let (runtime, _) = try makeRuntime(tmux: tmux, lineSink: traces.enqueue)
    try registerTargetTmuxIdentityHint(runtime, paneID: "pane-2")
    recordTargetTmuxProvider(runtime, paneID: "pane-2")
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.toolPaneNavigationBroker().selectTmuxEdgePane("pane-2", .left)

    XCTAssertNotEqual(result, .handledMovement)
    let commands = await tmux.selectPaneCommands()
    XCTAssertEqual(
      commands.last?.argv.suffix(3),
      [
        "select-pane", "-t", "%8",
      ])
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: "pane-2").activePaneID,
      "%9"
    )
    XCTAssertTrue(
      traces.lines.contains {
        $0.contains(ToolPaneNavigationDiagnosticCase.unhandledSurfaceEdge.rawValue)
          && $0.contains(ToolPaneNavigationResult.toolEdge.rawValue)
      })
  }

  func testZoomedTmuxTargetEntryReportsEdgeWithoutSelectingPane() async throws {
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: NavigationTmuxOutputs(
        clientSessionID: "$2",
        clientWindowID: "@8",
        clientPaneID: "%9",
        extraActiveWindowPaneID: "%8",
        extraPaneIsLeftEdge: true,
        isZoomed: true
      )
    )
    let (runtime, _) = try makeRuntime(tmux: tmux)
    try registerTargetTmuxIdentityHint(runtime, paneID: "pane-2")
    recordTargetTmuxProvider(runtime, paneID: "pane-2", isZoomed: true)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.toolPaneNavigationBroker().selectTmuxEdgePane("pane-2", .left)

    XCTAssertEqual(result, .toolEdge)
    let commands = await tmux.selectPaneCommands()
    XCTAssertTrue(commands.isEmpty)
  }

  func testTargetEntrySkipsAmbiguousTmuxEdgePaneSelection() async throws {
    let tmux = NavigationRecordingTmuxCommandRunner(outputs: .available())
    let (runtime, _) = try makeRuntime(tmux: tmux)
    let sourcePaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try await registerTmux(runtime, tmux, paneID: sourcePaneID)
    recordAmbiguousTargetTmuxProvider(runtime, paneID: "pane-2")
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_right")))
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, "pane-2")
    let commands = await tmux.selectPaneCommands()
    XCTAssertTrue(commands.isEmpty)
  }

  func testNvimTimeoutStopsBeforeTmuxAndIbudoPaneFocus() async throws {
    let traces = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let rpc = NavigationRecordingNvimRPCClient(navigationResult: .failure(.timeout))
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7", activePaneCurrentCommand: "nvim")
    )
    let (runtime, _) = try makeRuntime(rpc: rpc, tmux: tmux, lineSink: traces.enqueue)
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

    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    assertFailedNavigation(result, diagnosticCode: .failedNvimRPC)
    let commands = await tmux.selectPaneCommands()
    XCTAssertTrue(commands.isEmpty)
    XCTAssertTrue(
      traces.lines.contains { $0.contains(ToolPaneNavigationDiagnosticCase.failedNvimRPC.rawValue) }
    )
  }

  func testStaleNvimSourceStopsBeforeTmuxAndIbudoPaneFocus() async throws {
    let traces = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7", activePaneCurrentCommand: "nvim")
    )
    let (runtime, _) = try makeRuntime(tmux: tmux, lineSink: traces.enqueue)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try registerNvim(
      runtime,
      paneID: paneID,
      capabilities: [.tryMove],
      tmuxPaneID: "%3",
      staleAfter: Date().addingTimeInterval(-1).timeIntervalSince1970
    )
    try await registerTmux(runtime, tmux, paneID: paneID)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    assertUnavailableNavigation(result, diagnosticCode: .rejectedStaleRequest)
    let commands = await tmux.selectPaneCommands()
    XCTAssertTrue(commands.isEmpty)
    XCTAssertTrue(
      traces.lines.contains {
        $0.contains(ToolPaneNavigationDiagnosticCase.rejectedStaleRequest.rawValue)
      })
  }

  func testNvimSourceMismatchStopsBeforeTmuxAndIbudoPaneFocus() async throws {
    let traces = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7", activePaneCurrentCommand: "nvim")
    )
    let (runtime, _) = try makeRuntime(tmux: tmux, lineSink: traces.enqueue)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try registerNvim(runtime, paneID: paneID, capabilities: [.tryMove], tmuxPaneID: "%3")
    try await registerTmux(runtime, tmux, paneID: paneID)
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    try registerNvim(
      runtime,
      paneID: paneID,
      capabilities: [.tryMove],
      instanceID: "replacement",
      tmuxPaneID: "%3"
    )
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: context
    )

    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    assertUnavailableNavigation(result, diagnosticCode: .rejectedSourceMismatch)
    let commands = await tmux.selectPaneCommands()
    XCTAssertTrue(commands.isEmpty)
    XCTAssertTrue(
      traces.lines.contains {
        $0.contains(ToolPaneNavigationDiagnosticCase.rejectedSourceMismatch.rawValue)
      })
  }

  func testTmuxCommandFailureStopsBeforeIbudoPaneFocus() async throws {
    let traces = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(
        extraActiveWindowPaneID: "%7", selectPaneResult: .failure(.commandFailed(1)))
    )
    let (runtime, _) = try makeRuntime(tmux: tmux, lineSink: traces.enqueue)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try await registerTmux(runtime, tmux, paneID: paneID)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    assertFailedNavigation(result, diagnosticCode: .failedTmuxCommand)
    let commands = await tmux.selectPaneCommands()
    XCTAssertEqual(commands.count, 1)
    XCTAssertTrue(
      traces.lines.contains {
        $0.contains(ToolPaneNavigationDiagnosticCase.failedTmuxCommand.rawValue)
      })
  }

  func testTmuxCommandTimeoutStopsBeforeIbudoPaneFocus() async throws {
    let traces = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let suspension = NavigationTmuxCommandSuspension(target: .selectPane)
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7")
    )
    let (runtime, _) = try makeRuntime(
      tmux: tmux,
      tmuxNavigationWait: suspension.timeoutWait,
      lineSink: traces.enqueue
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try await registerTmux(runtime, tmux, paneID: paneID)
    await tmux.setSuspension(suspension)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertNil(suspension.failure)
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    assertFailedNavigation(result, diagnosticCode: .failedTmuxCommand)
    XCTAssertTrue(
      traces.lines.contains {
        $0.contains(ToolPaneNavigationDiagnosticCase.failedTmuxCommand.rawValue)
      })
  }

  func testTmuxPreflightRefreshTimeoutStopsBeforeSelectPaneAndIbudoPaneFocus() async throws {
    let traces = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let suspension = NavigationTmuxCommandSuspension(target: .refresh)
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7")
    )
    let (runtime, _) = try makeRuntime(
      tmux: tmux,
      tmuxNavigationWait: suspension.timeoutWait,
      lineSink: traces.enqueue
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try await registerTmux(runtime, tmux, paneID: paneID)
    await tmux.setSuspension(suspension)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertNil(suspension.failure)
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    assertFailedNavigation(result, diagnosticCode: .failedTmuxCommand)
    let commands = await tmux.selectPaneCommands()
    XCTAssertTrue(commands.isEmpty)
    XCTAssertTrue(
      traces.lines.contains {
        $0.contains(ToolPaneNavigationDiagnosticCase.failedTmuxCommand.rawValue)
      })
  }

  func testUnavailableSourceEndpointRecordsDiagnosticAndContinuesToIbudoPaneFocus() async throws {
    let traces = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let (runtime, _) = try makeRuntime(lineSink: traces.enqueue)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_right")))
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, "pane-2")
    XCTAssertTrue(
      traces.lines.contains {
        $0.contains(ToolPaneNavigationDiagnosticCase.unavailableEndpoint.rawValue)
      })
  }

  private func makeRuntime(
    rpc: NavigationRecordingNvimRPCClient = NavigationRecordingNvimRPCClient(),
    tmux: NavigationRecordingTmuxCommandRunner = NavigationRecordingTmuxCommandRunner(),
    tmuxNavigationWait: @escaping @Sendable (DispatchSemaphore, TimeInterval) -> Bool = {
      semaphore, timeout in
      semaphore.wait(timeout: .now() + timeout) == .success
    },
    lineSink: @escaping @Sendable (String) -> Void = { _ in }
  ) throws -> (runtime: IbudoRuntime, surface: BonsplitWorkspaceTabSurface) {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lineSink),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      nvimRPCClient: rpc,
      tmuxCommandRunner: tmux,
      tmuxNavigationWait: tmuxNavigationWait
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let rootPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    _ = surface.performFocus(paneContentID: rootPaneID)
    return (runtime, surface)
  }

  private func registerNvim(
    _ runtime: IbudoRuntime,
    paneID: PaneContentID,
    capabilities: [NvimTerminalContextCapability],
    instanceID: String? = nil,
    tmuxPaneID: String? = nil,
    staleAfter: TimeInterval? = nil
  ) throws {
    let directory = try runtimeTemporaryDirectory()
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: directory.path,
        instanceID: instanceID ?? "nvim-\(paneID.rawValue)",
        bufferFilePaths: [directory.appendingPathComponent("buffer.swift").path],
        rpcAddress: "/tmp/ibudo-\(paneID.rawValue)-nvim.sock",
        tmuxPaneID: tmuxPaneID,
        supportedOpenModes: [.currentWindow, .verticalSplit, .horizontalSplit],
        nvimCapabilities: capabilities,
        lastSeenAt: Date(),
        staleAfter: staleAfter ?? Date().addingTimeInterval(60).timeIntervalSince1970
      ),
      for: paneID
    )
  }

  private func registerTmux(
    _ runtime: IbudoRuntime,
    _ tmux: NavigationRecordingTmuxCommandRunner,
    paneID: PaneContentID
  ) async throws {
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        TmuxTerminalIdentityHint(
          workspaceTabID: tabID,
          paneContentID: paneID,
          socketPath: "/private/tmp/tmux-501/default",
          tmuxPaneID: "%3",
          serverPID: 12345,
          focusedTerminalProofSource: "pane_tty",
          focusedTerminalProofValue: "/dev/ttys001",
          observedAt: Date()
        ),
        instanceID: "tmux-\(paneID.rawValue)"
      )
    )
    await runtime.refreshFocusedTmuxTerminalContext()
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status,
      .available
    )
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()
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

  private func recordTargetTmuxProvider(
    _ runtime: IbudoRuntime,
    paneID: PaneContentID,
    isZoomed: Bool = false
  ) {
    runtime.recordTmuxTerminalContextProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        socketPath: "/private/tmp/tmux-501/default",
        activeSessionID: "$2",
        activeWindowID: "@8",
        activePaneID: "%9",
        selectablePanes: [
          TmuxPaneSnapshot(sessionID: "$2", windowID: "@8", id: "%8"),
          TmuxPaneSnapshot(sessionID: "$2", windowID: "@8", id: "%9"),
        ],
        activeWindowPanes: [
          TmuxActiveWindowPaneSnapshot(
            windowID: "@8",
            id: "%8",
            left: 0,
            top: 0,
            width: 80,
            height: 24,
            isActive: false,
            isZoomed: isZoomed
          ),
          TmuxActiveWindowPaneSnapshot(
            windowID: "@8",
            id: "%9",
            left: 80,
            top: 0,
            width: 80,
            height: 24,
            isActive: true,
            isZoomed: isZoomed
          ),
        ],
        clientIdentity: TmuxClientSnapshot(
          socketPath: "/private/tmp/tmux-501/default",
          clientTarget: "target-client",
          sessionID: "$2",
          windowID: "@8",
          paneID: "%9"
        ),
        lastSeenAt: Date(),
        staleAfter: Date().addingTimeInterval(60).timeIntervalSince1970,
        tmuxCapabilities: [.selectPane]
      ),
      for: paneID
    )
  }

  private func recordStaleTargetTmuxProvider(_ runtime: IbudoRuntime, paneID: PaneContentID) {
    runtime.recordTmuxTerminalContextProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        socketPath: "/private/tmp/tmux-501/default",
        activeSessionID: "$2",
        activeWindowID: "@8",
        activePaneID: "%100",
        selectablePanes: [
          TmuxPaneSnapshot(sessionID: "$2", windowID: "@8", id: "%99"),
          TmuxPaneSnapshot(sessionID: "$2", windowID: "@8", id: "%100"),
        ],
        activeWindowPanes: [
          TmuxActiveWindowPaneSnapshot(
            windowID: "@8",
            id: "%99",
            left: 0,
            top: 0,
            width: 80,
            height: 24,
            isActive: false,
            isZoomed: false
          ),
          TmuxActiveWindowPaneSnapshot(
            windowID: "@8",
            id: "%100",
            left: 80,
            top: 0,
            width: 80,
            height: 24,
            isActive: true,
            isZoomed: false
          ),
        ],
        clientIdentity: TmuxClientSnapshot(
          socketPath: "/private/tmp/tmux-501/default",
          clientTarget: "target-client",
          sessionID: "$2",
          windowID: "@8",
          paneID: "%100"
        ),
        lastSeenAt: Date(timeIntervalSince1970: 1),
        staleAfter: Date(timeIntervalSince1970: 2).timeIntervalSince1970,
        tmuxCapabilities: [.selectPane]
      ),
      for: paneID
    )
  }

  private func registerTargetTmuxIdentityHint(
    _ runtime: IbudoRuntime,
    paneID: PaneContentID
  ) throws {
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        TmuxTerminalIdentityHint(
          workspaceTabID: tabID,
          paneContentID: paneID,
          socketPath: "/private/tmp/tmux-501/default",
          tmuxPaneID: "%9",
          serverPID: 12345,
          focusedTerminalProofSource: "pane_tty",
          focusedTerminalProofValue: "/dev/ttys001",
          observedAt: Date()
        ),
        instanceID: "tmux-\(paneID.rawValue)"
      )
    )
  }

  private func recordAmbiguousTargetTmuxProvider(_ runtime: IbudoRuntime, paneID: PaneContentID) {
    runtime.recordTmuxTerminalContextProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        socketPath: "/private/tmp/tmux-501/default",
        activeSessionID: "$2",
        activeWindowID: "@8",
        activePaneID: "%12",
        selectablePanes: [
          TmuxPaneSnapshot(sessionID: "$2", windowID: "@8", id: "%10"),
          TmuxPaneSnapshot(sessionID: "$2", windowID: "@8", id: "%11"),
          TmuxPaneSnapshot(sessionID: "$2", windowID: "@8", id: "%12"),
        ],
        activeWindowPanes: [
          TmuxActiveWindowPaneSnapshot(
            windowID: "@8",
            id: "%10",
            left: 0,
            top: 0,
            width: 80,
            height: 12,
            isActive: false,
            isZoomed: false
          ),
          TmuxActiveWindowPaneSnapshot(
            windowID: "@8",
            id: "%11",
            left: 0,
            top: 12,
            width: 80,
            height: 12,
            isActive: false,
            isZoomed: false
          ),
          TmuxActiveWindowPaneSnapshot(
            windowID: "@8",
            id: "%12",
            left: 80,
            top: 0,
            width: 80,
            height: 24,
            isActive: true,
            isZoomed: false
          ),
        ],
        clientIdentity: TmuxClientSnapshot(
          socketPath: "/private/tmp/tmux-501/default",
          clientTarget: "target-client",
          sessionID: "$2",
          windowID: "@8",
          paneID: "%12"
        ),
        lastSeenAt: Date(),
        staleAfter: Date().addingTimeInterval(60).timeIntervalSince1970,
        tmuxCapabilities: [.selectPane]
      ),
      for: paneID
    )
  }

  private func targetEntryContext(
    _ runtime: IbudoRuntime,
    paneID: PaneContentID,
    instanceID: String
  ) -> ActionContextSnapshot {
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    let resolvedContext = ResolvedTerminalContextSnapshot(
      workspaceID: context.workspace?.id ?? "workspace-1",
      workspaceTabID: context.workspaceTab?.id ?? "tab-1",
      paneContentID: paneID,
      paneKind: .terminal,
      resolvedAt: Date(),
      nvim: NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/repo",
        instanceID: instanceID,
        bufferFilePaths: ["/repo/buffer.swift"],
        rpcAddress: "/tmp/ibudo-\(paneID.rawValue)-nvim.sock",
        supportedOpenModes: [.currentWindow, .verticalSplit, .horizontalSplit],
        nvimCapabilities: [.focusEdge],
        lastSeenAt: Date(),
        staleAfter: Date().addingTimeInterval(60).timeIntervalSince1970
      )
    )
    var targetContext = context
    targetContext.keyboardOwnerPane = PaneActionContext(
      id: paneID,
      index: 1,
      kind: .terminal,
      title: paneID.rawValue,
      localCWD: "/repo",
      resolvedTerminalContext: resolvedContext
    )
    return targetContext
  }

  private func assertUnavailableNavigation(
    _ result: ActionDispatchResult,
    diagnosticCode: ToolPaneNavigationDiagnosticCase,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    guard case .unavailable(let unavailable) = result else {
      XCTFail("Expected unavailable result, got \(result)", file: file, line: line)
      return
    }
    XCTAssertEqual(unavailable.diagnosticCode, diagnosticCode.rawValue, file: file, line: line)
  }

  private func assertFailedNavigation(
    _ result: ActionDispatchResult,
    diagnosticCode: ToolPaneNavigationDiagnosticCase,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    guard case .failed(let failure) = result else {
      XCTFail("Expected failed result, got \(result)", file: file, line: line)
      return
    }
    XCTAssertEqual(
      failure.diagnostic.diagnosticCode, diagnosticCode.rawValue, file: file, line: line)
  }
}

private final class NavigationRecordingNvimRPCClient: NvimRPCClient, @unchecked Sendable {
  private let navigationResult: Result<NvimRPCNavigationOutcome, NvimRPCNavigationFailure>
  private(set) var navigationRequests: [NvimRPCNavigationRequest] = []

  init(
    navigationResult: Result<NvimRPCNavigationOutcome, NvimRPCNavigationFailure> = .success(
      .unavailable)
  ) {
    self.navigationResult = navigationResult
  }

  func openFile(_ request: NvimRPCOpenFileRequest) -> Result<Void, NvimRPCOpenFileFailure> {
    .success(())
  }

  func navigate(_ request: NvimRPCNavigationRequest)
    -> Result<NvimRPCNavigationOutcome, NvimRPCNavigationFailure>
  {
    navigationRequests.append(request)
    return navigationResult
  }
}

private actor NavigationRecordingTmuxCommandRunner: TmuxCommandRunning {
  private var outputs: NavigationTmuxOutputs
  private var suspension: NavigationTmuxCommandSuspension?
  private var commands: [NavigationTmuxCommand] = []

  init(
    outputs: NavigationTmuxOutputs = .available(),
    suspension: NavigationTmuxCommandSuspension? = nil
  ) {
    self.outputs = outputs
    self.suspension = suspension
  }

  func commandSnapshot() -> [NavigationTmuxCommand] {
    commands
  }

  func selectPaneCommands() -> [NavigationTmuxCommand] {
    commands.filter { $0.commandName == "select-pane" }
  }

  func resetCommands() {
    commands = []
  }

  func setClientPaneID(_ paneID: String) {
    outputs.clientPaneID = paneID
  }

  func setSuspension(_ suspension: NavigationTmuxCommandSuspension) {
    self.suspension = suspension
  }

  func run(_ request: TmuxCommandRequest) async -> TmuxCommandResult {
    let command = NavigationTmuxCommand(request: request)
    commands.append(command)
    if let suspension, suspension.matches(command) {
      await suspension.enterAndWaitForRelease()
      return .failure(.timeout)
    }
    if request.argv.contains("select-pane") {
      if let selectPaneResult = outputs.selectPaneResult {
        return selectPaneResult
      }
      if let directionFlag = directionFlag(in: request.argv) {
        outputs.movePane(from: target(in: request.argv), directionFlag: directionFlag)
      } else if outputs.exactSelectPaneUpdatesActivePane, let target = target(in: request.argv) {
        outputs.clientPaneID = target
      }
    }
    return .success(outputs.output(for: request.argv))
  }

  private func target(in argv: [String]) -> String? {
    guard let index = argv.firstIndex(of: "-t"), argv.indices.contains(index + 1) else {
      return nil
    }
    return argv[index + 1]
  }

  private func directionFlag(in argv: [String]) -> String? {
    guard let index = argv.firstIndex(of: "select-pane") else {
      return nil
    }
    return argv.dropFirst(index + 1).first { ["-L", "-R", "-U", "-D"].contains($0) }
  }
}

private final class NavigationTmuxCommandSuspension: @unchecked Sendable {
  enum Target: Equatable {
    case selectPane
    case refresh
  }

  private let target: Target
  private let entered = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var suspendedContinuation: CheckedContinuation<Void, Never>?
  private var shouldRelease = false
  private var waitInvocationCount = 0
  private var waitFailure: String?

  var failure: String? {
    lock.withLock { waitFailure }
  }

  init(target: Target) {
    self.target = target
  }

  func matches(_ command: NavigationTmuxCommand) -> Bool {
    switch target {
    case .selectPane:
      command.commandName == "select-pane"
    case .refresh:
      command.commandName != "select-pane"
    }
  }

  func enterAndWaitForRelease() async {
    entered.signal()
    await withCheckedContinuation { continuation in
      if installSuspendedContinuation(continuation) {
        continuation.resume()
      }
    }
  }

  func timeoutWait(_ semaphore: DispatchSemaphore, _: TimeInterval) -> Bool {
    let invocation = lock.withLock {
      waitInvocationCount += 1
      return waitInvocationCount
    }
    if target == .selectPane, invocation == 1 {
      guard semaphore.wait(timeout: .now() + 10) == .success else {
        recordWaitFailure("Timed out waiting for tmux navigation preflight")
        return false
      }
      return true
    }
    guard entered.wait(timeout: .now() + 10) == .success else {
      recordWaitFailure("Timed out waiting for suspended tmux navigation command")
      releaseSuspension()
      return false
    }
    releaseSuspension()
    return false
  }

  private func installSuspendedContinuation(
    _ continuation: CheckedContinuation<Void, Never>
  ) -> Bool {
    lock.withLock {
      guard !shouldRelease else {
        return true
      }
      suspendedContinuation = continuation
      return false
    }
  }

  private func recordWaitFailure(_ failure: String) {
    lock.withLock {
      waitFailure = failure
    }
  }

  private func releaseSuspension() {
    lock.lock()
    shouldRelease = true
    let suspendedContinuation = suspendedContinuation
    self.suspendedContinuation = nil
    lock.unlock()
    suspendedContinuation?.resume()
  }

}

private struct NavigationTmuxCommand: Equatable {
  let argv: [String]
  let commandName: String?

  init(request: TmuxCommandRequest) {
    argv = request.argv
    let requestArgv = request.argv
    commandName =
      ["display-message", "list-sessions", "list-windows", "list-panes", "list-clients"]
      .first { requestArgv.contains($0) }
      ?? ["switch-client", "select-window", "select-pane"].first { requestArgv.contains($0) }
  }
}

private struct NavigationTmuxOutputs {
  var socketPath = "/private/tmp/tmux-501/default"
  var clients: [String]?
  var clientSessionID = "$1"
  var clientWindowID = "@2"
  var clientPaneID = "%3"
  var extraActiveWindowPaneID: String?
  var extraPaneIsLeftEdge = false
  var movesOnSelectPane = true
  var exactSelectPaneUpdatesActivePane = true
  var staleDisplayPaneAfterMove = false
  var activePaneCurrentCommand = "zsh"
  var isZoomed = false
  var selectPaneResult: TmuxCommandResult?

  static func available(
    clients: [String]? = nil,
    extraActiveWindowPaneID: String? = nil,
    extraPaneIsLeftEdge: Bool = false,
    movesOnSelectPane: Bool = true,
    exactSelectPaneUpdatesActivePane: Bool = true,
    staleDisplayPaneAfterMove: Bool = false,
    activePaneCurrentCommand: String = "zsh",
    isZoomed: Bool = false,
    selectPaneResult: TmuxCommandResult? = nil
  ) -> NavigationTmuxOutputs {
    NavigationTmuxOutputs(
      clients: clients,
      extraActiveWindowPaneID: extraActiveWindowPaneID,
      extraPaneIsLeftEdge: extraPaneIsLeftEdge,
      movesOnSelectPane: movesOnSelectPane,
      exactSelectPaneUpdatesActivePane: exactSelectPaneUpdatesActivePane,
      staleDisplayPaneAfterMove: staleDisplayPaneAfterMove,
      activePaneCurrentCommand: activePaneCurrentCommand,
      isZoomed: isZoomed,
      selectPaneResult: selectPaneResult
    )
  }

  private var displayPaneID: String {
    staleDisplayPaneAfterMove ? "%3" : clientPaneID
  }

  func output(for argv: [String]) -> String {
    if argv.contains("display-message") {
      return paneRow(
        sessionID: clientSessionID,
        windowID: clientWindowID,
        paneID: displayPaneID,
        isActive: true
      )
    }
    if argv.contains("list-sessions") {
      return "\(clientSessionID)\u{1F}main\u{1F}1\u{1F}1\n"
    }
    if argv.contains("list-windows") {
      return "\(clientSessionID)\u{1F}\(clientWindowID)\u{1F}0\u{1F}editor\u{1F}1\n"
    }
    if argv.contains("list-panes") {
      if argv.contains(where: { $0.contains("#{pane_left}") }) {
        let clientLeft = extraPaneIsLeftEdge ? 80 : 0
        let extraLeft = extraPaneIsLeftEdge ? 0 : 80
        var rows = [
          activeWindowPaneRow(
            paneID: "%3",
            left: clientLeft,
            top: 0,
            width: 80,
            height: 24,
            isActive: clientPaneID == "%3",
            isZoomed: isZoomed
          )
        ]
        if let extraActiveWindowPaneID, extraActiveWindowPaneID != "%3" {
          rows.append(
            activeWindowPaneRow(
              paneID: extraActiveWindowPaneID,
              left: extraLeft,
              top: 0,
              width: 80,
              height: 24,
              isActive: clientPaneID == extraActiveWindowPaneID,
              isZoomed: isZoomed
            ))
        }
        return rows.joined(separator: "\n") + "\n"
      }
      var rows = [
        paneRow(
          sessionID: clientSessionID,
          windowID: clientWindowID,
          paneID: clientPaneID,
          isActive: true
        )
      ]
      if let extraActiveWindowPaneID, extraActiveWindowPaneID != clientPaneID {
        rows.append(
          paneRow(
            sessionID: clientSessionID,
            windowID: clientWindowID,
            paneID: extraActiveWindowPaneID,
            isActive: false
          ))
      }
      return rows.joined(separator: "\n") + "\n"
    }
    if argv.contains("list-clients") {
      if let clients {
        return clients.joined(separator: "\n") + (clients.isEmpty ? "" : "\n")
      }
      return
        "\(socketPath)\u{1F}default\u{1F}client-1\u{1F}\(clientSessionID)\u{1F}\(clientWindowID)\u{1F}\(clientPaneID)\u{1F}pane_tty\u{1F}/dev/ttys001\n"
    }
    return ""
  }

  mutating func movePane(from target: String?, directionFlag: String) {
    guard movesOnSelectPane else {
      return
    }
    guard let extraActiveWindowPaneID else {
      return
    }
    let sourcePaneID = target ?? clientPaneID
    switch directionFlag {
    case "-R" where sourcePaneID == "%3":
      clientPaneID = extraActiveWindowPaneID
    case "-L" where sourcePaneID == extraActiveWindowPaneID:
      clientPaneID = "%3"
    default:
      break
    }
  }

  private func paneRow(
    sessionID: String,
    windowID: String,
    paneID: String,
    isActive: Bool
  ) -> String {
    let command = paneID == clientPaneID ? activePaneCurrentCommand : "zsh"
    return
      "\(sessionID)\u{1F}\(windowID)\u{1F}\(paneID)\u{1F}0\u{1F}\(isActive ? "1" : "0")\u{1F}/repo\u{1F}\(command)\u{1F}4321\u{1F}editor"
  }

  private func activeWindowPaneRow(
    paneID: String,
    left: Int,
    top: Int,
    width: Int,
    height: Int,
    isActive: Bool,
    isZoomed: Bool
  ) -> String {
    "\(clientWindowID)\u{1F}\(paneID)\u{1F}\(left)\u{1F}\(top)\u{1F}\(width)\u{1F}\(height)\u{1F}\(isActive ? "1" : "0")\u{1F}\(isZoomed ? "1" : "0")"
  }
}
