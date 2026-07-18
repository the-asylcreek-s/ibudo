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
    XCTAssertEqual(commands.count, 1)
    assertNativeTmuxMovement(commands.first, sourceTarget: "@2", directionFlag: "-R")
  }

  func testTmuxNavigationRefreshesStaleProviderBeforeNativeSelection() async throws {
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7")
    )
    let (runtime, _) = try makeRuntime(tmux: tmux)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try await registerTmux(runtime, tmux, paneID: paneID)
    await tmux.setClientPaneID("%7")
    var staleProvider = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
    staleProvider.lastSeenAt = Date(timeIntervalSince1970: 1)
    staleProvider.staleAfter = Date(timeIntervalSince1970: 2).timeIntervalSince1970
    runtime.recordTmuxTerminalContextProvider(staleProvider, for: paneID)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_left"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_left")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    let commands = await tmux.selectPaneCommands()
    assertNativeTmuxMovement(commands.first, sourceTarget: "@2", directionFlag: "-L")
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

  func testTmuxSourceMovementUsesOneNativeDirectionalTransaction() async throws {
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7")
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
    let commands = await tmux.commandSnapshot()
    XCTAssertEqual(commands.count, 1)
    assertNativeTmuxMovement(commands.first, sourceTarget: "@2", directionFlag: "-R")
    XCTAssertFalse(commands.first?.argv.contains("%7") ?? true)
  }

  func testTmuxSourceMovementAcceptsThePaneChosenByNativeTmuxNavigation() async throws {
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(
        extraActiveWindowPaneID: "%7",
        nativeDirectionalPaneID: "%8"
      )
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
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneID,
      "%8"
    )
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
    assertNativeTmuxMovement(commands.first, sourceTarget: "@2", directionFlag: "-R")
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
    try registerTargetTmuxIdentityHint(runtime, paneID: sourcePaneID)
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
    XCTAssertEqual(commands.count, 1)
    assertNativeTmuxMovement(commands.first, sourceTarget: "@2", directionFlag: "-R")
    XCTAssertFalse(commands.contains { $0.argv.contains("%99") })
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
        serverPID: 12345,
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
        serverPID: 12345,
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
        serverPID: 12345,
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

}
