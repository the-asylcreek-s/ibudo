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

  func testNvimRoutingFollowsVisibleTmuxSurfaceWithoutCallingHiddenProvider() async throws {
    let rpc = NavigationRecordingNvimRPCClient(navigationResult: .success(.handled))
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7", activePaneCurrentCommand: "nvim")
    )
    let (runtime, _) = try makeRuntime(rpc: rpc, tmux: tmux)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try registerNvim(
      runtime,
      paneID: paneID,
      capabilities: [.tryMove],
      instanceID: "nvim-3",
      tmuxPaneID: "%3"
    )
    try registerNvim(
      runtime,
      paneID: paneID,
      capabilities: [.tryMove],
      instanceID: "nvim-7",
      tmuxPaneID: "%7"
    )
    try await registerTmux(runtime, tmux, paneID: paneID)

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    await tmux.setClientPaneID("%7")
    await runtime.refreshFocusedTmuxTerminalContext()
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(rpc.navigationRequests.map(\.instanceID), ["nvim-3", "nvim-7"])
  }

  func testNvimFileActionRefreshesLiveTmuxSurfaceBeforeSelectingProvider() async throws {
    let rpc = NavigationRecordingNvimRPCClient()
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7", activePaneCurrentCommand: "nvim")
    )
    let (runtime, _) = try makeRuntime(rpc: rpc, tmux: tmux)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("visible.swift")
    try "let visible = true\n".write(to: file, atomically: true, encoding: .utf8)
    try registerNvim(
      runtime,
      paneID: paneID,
      capabilities: [.openFileInCurrentWindow],
      instanceID: "nvim-3",
      tmuxPaneID: "%3",
      directory: directory
    )
    try registerNvim(
      runtime,
      paneID: paneID,
      capabilities: [.openFileInCurrentWindow],
      instanceID: "nvim-7",
      tmuxPaneID: "%7",
      directory: directory
    )
    try await registerTmux(runtime, tmux, paneID: paneID)

    _ = runtime.openFileInRegisteredNvim(
      NvimOpenFileRequest(path: file.path, mode: .currentWindow, paneID: nil),
      context: runtime.currentActionContext()
    )
    await tmux.setClientPaneID("%7")
    _ = runtime.openFileInRegisteredNvim(
      NvimOpenFileRequest(path: file.path, mode: .currentWindow, paneID: nil),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(rpc.openFileRequests.map(\.instanceID), ["nvim-3", "nvim-7"])
  }

  func testRestartedRuntimeReconstructsEmptyRegistryAndRoutesRecoveredNvim() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    let before = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let paneID = try XCTUnwrap(
      before.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    before.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        instanceID: "old-instance",
        lastSeenAt: Date(),
        staleAfter: Date().addingTimeInterval(60).timeIntervalSince1970
      ),
      for: paneID
    )

    let rpc = NavigationRecordingNvimRPCClient(navigationResult: .success(.handled))
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(activePaneCurrentCommand: "nvim"))
    let traces = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    var localControlEndpoint: LocalControlEndpoint?
    let restarted = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traces.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      nvimRPCClient: rpc,
      tmuxCommandRunner: tmux,
      localControlEndpointFactory: {
        identity,
        workspaceStore,
        commandRoutingRuntime,
        runtimeTraceRecorder,
        _,
        terminalContextProviders,
        nvimLifecycle,
        tmuxLifecycle in
        var acceptedNvimLifecycle = nvimLifecycle
        acceptedNvimLifecycle.tmuxIdentityValidator.paneValidationFailure = { _, _ in nil }
        localControlEndpoint = LocalControlEndpoint(
          identity: identity,
          workspaceStore: workspaceStore,
          bundleID: "com.ibudo.tests",
          pid: getpid(),
          bridge: LocalControlDispatchBridge(
            resolver: LocalControlTargetResolver(
              workspaceStore: workspaceStore,
              identity: identity,
              terminalContextProviders: terminalContextProviders
            ),
            dispatcher: commandRoutingRuntime.dispatcher
          ),
          traceRecorder: LocalControlTraceRecorder(
            runtimeTraceRecorder: runtimeTraceRecorder,
            identity: identity
          ),
          nvimTraceRecorder: NvimRuntimeTraceRecorder(
            runtimeTraceRecorder: runtimeTraceRecorder),
          tmuxTraceRecorder: TmuxRuntimeTraceRecorder(
            runtimeTraceRecorder: runtimeTraceRecorder),
          nvimLifecycle: acceptedNvimLifecycle,
          tmuxLifecycle: tmuxLifecycle,
          contextPreflight: tmuxLifecycle.contextPreflight
        )
        return nil
      }
    )
    let restoredPaneID = try XCTUnwrap(
      restarted.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertEqual(restoredPaneID, paneID)
    XCTAssertEqual(
      restarted.terminalContextProviderSnapshot().nvimProvider(for: restoredPaneID).status,
      .notRegistered
    )
    let endpoint = try XCTUnwrap(localControlEndpoint)
    let workspaceID = restarted.workspaceStore.selectedWorkspaceID
    let tabID = try XCTUnwrap(restarted.workspaceTabStore.selectedTabID)
    _ = restarted.workspaceTabStore.replacePaneContent(
      restoredPaneID,
      with: PaneContentRecord(
        id: restoredPaneID,
        displayIndex: 1,
        kind: .terminal,
        terminalContext: TerminalPaneContext(requestedCWD: "/workspace/restarted"),
        fallbackTitle: "Terminal"
      ),
      in: tabID
    )
    let tmuxIdentity: [String: Any] = [
      "socket_path": "/private/tmp/tmux-501/default",
      "server_pid": 12345,
      "tmux_pane": "%3",
      "client_name": "client-restarted",
      "client_tty": "/dev/ttys001",
      "pane_tty": "/dev/ttys001",
    ]
    func address(appBootID: String? = nil) -> [String: Any] {
      [
        "workspace": "workspace:\(workspaceID.rawValue)",
        "workspace_tab": "tab:\(tabID.rawValue)",
        "pane": "pane:\(restoredPaneID.rawValue)",
        "origin_workspace": "workspace:\(workspaceID.rawValue)",
        "origin_workspace_tab": "tab:\(tabID.rawValue)",
        "origin_pane": "pane:\(restoredPaneID.rawValue)",
        "app_boot_id": appBootID ?? restarted.localControlRuntimeIdentity.appBootID,
        "context_generation": restarted.localControlRuntimeIdentity.contextGeneration,
      ]
    }
    func send(_ request: [String: Any], expectedFailure: Bool = false) async throws -> Bool {
      let data = try JSONSerialization.data(withJSONObject: request)
      let response = try JSONSerialization.jsonObject(with: await endpoint.handleAsync(data))
      let object = try XCTUnwrap(response as? [String: Any])
      let ok = object["ok"] as? Bool ?? false
      if !ok && !expectedFailure {
        XCTFail("unexpected local-control response: \(object)")
      }
      return ok
    }
    let recovery: [String: Any] = [
      "reason": "app_boot_id_mismatch",
      "attempt": 1,
      "binding_epoch": String(repeating: "a", count: 64),
    ]
    let tmuxRegistered = try await send([
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "restart-tmux-current",
      "source": ["kind": "helper", "tool": "tmux", "instance_id": "tmux-restarted"],
      "address": address(),
      "intent": [
        "kind": "tool_context.tmux.register",
        "payload": tmuxIdentity.merging(["recovery": recovery]) { _, new in new },
      ],
    ])
    XCTAssertTrue(tmuxRegistered)
    await restarted.waitForPendingTmuxWork()
    let nvimRegistered = try await send([
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "restart-nvim-current",
      "source": [
        "kind": "helper", "tool": "nvim", "instance_id": "same-process-instance",
      ],
      "address": address(),
      "intent": [
        "kind": "tool_context.nvim.register",
        "payload": [
          "rpc_address": "/tmp/recovered-nvim.sock",
          "capabilities": ["tool.nvim.try_move"],
          "tmux_identity": tmuxIdentity,
          "recovery": recovery,
        ],
      ],
    ])
    XCTAssertTrue(nvimRegistered)
    let staleRegistration = try await send(
      [
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "restart-nvim-stale-boot",
        "source": ["kind": "helper", "tool": "nvim", "instance_id": "stale-instance"],
        "address": address(appBootID: "stale-app-boot"),
        "intent": [
          "kind": "tool_context.nvim.register",
          "payload": ["tmux_identity": tmuxIdentity, "recovery": recovery],
        ],
      ], expectedFailure: true)
    XCTAssertFalse(staleRegistration)

    let result = await restarted.moveNvimSplit(
      paneID: restoredPaneID,
      direction: .right,
      context: restarted.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .handledMovement)
    XCTAssertEqual(rpc.navigationRequests.map(\.instanceID), ["same-process-instance"])
    XCTAssertTrue(
      traces.lines.contains {
        $0.contains(ToolPaneNavigationDiagnosticCase.handledNvimSplit.rawValue)
      }
    )
    XCTAssertFalse(traces.lines.joined().contains("/tmp/recovered-nvim.sock"))
    XCTAssertTrue(
      traces.lines.contains {
        $0.contains(#""name":"terminal.context.nvim.rebound""#)
          && $0.contains(#""request.id":"restart-nvim-current""#)
      }
    )
    XCTAssertFalse(
      traces.lines.contains {
        $0.contains(#""name":"terminal.context.nvim.rebound""#)
          && $0.contains(#""request.id":"restart-nvim-stale-boot""#)
      }
    )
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

  func testLocalNvimProviderIsHiddenAfterTmuxIdentityBecomesActive() async throws {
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

    XCTAssertNil(runtime.terminalContextProviderSnapshot().nvimProvider(for: paneID).tmuxPaneID)
    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_right")))
    XCTAssertTrue(rpc.navigationRequests.isEmpty)
    let commands = await tmux.selectPaneCommands()
    XCTAssertFalse(commands.isEmpty)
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
        serverPID: 12345,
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
