import Bonsplit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import Observation
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapTmuxTests {
  func testProjectionDirectCloseRemovesTmuxProviderAndIdentityState() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default"))
    let (runtime, surface) = try RuntimeLaunchBootstrapTests.runtimeWithSplitSurface(
      tmuxCommandRunner: runner
    )
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(tabID: tabID, paneID: paneID, observedAt: Date()),
        instanceID: "tmux-1"
      )
    )
    await runtime.refreshFocusedTmuxTerminalContext()
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status, .available)
    XCTAssertNotNil(runtime.tmuxIdentityHint(for: paneID))

    let result = surface.performClose(paneContentID: paneID)

    XCTAssertEqual(result, .succeeded)
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status, .notRegistered)
    XCTAssertNil(runtime.tmuxIdentityHint(for: paneID))
  }

  func testAsyncTmuxWindowSelectionDispatchesAndReturnsBeforeCompletion() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default"))
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(tabID: tabID, paneID: paneID, observedAt: Date()),
        instanceID: "tmux-1"
      )
    )
    await runtime.refreshFocusedTmuxTerminalContext()
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()
    await runner.suspendNextCommand(named: "select-window")

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.tmux.select_window",
        payload: ["tmux_window_id": .string("@5"), "pane_id": .string(paneID.rawValue)]
      ),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "tool.tmux.select_window")))
    try await runner.waitForCommandEntry(named: "select-window")
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activeWindowID,
      "@2"
    )
    await runner.releaseCommand(named: "select-window")
    await runtime.waitForPendingTmuxWork()
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands.first?.selector, .socketPath("/private/tmp/tmux-501/default"))
    XCTAssertEqual(commands.first?.commandName, "select-window")
    XCTAssertEqual(commands.first?.target, "@5")
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activeWindowID,
      "@5"
    )
  }

  func testRuntimeDispatchesTmuxSessionSelectionWithProvenClientTarget() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default"))
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(tabID: tabID, paneID: paneID, observedAt: Date()),
        instanceID: "tmux-1"
      )
    )
    await runtime.refreshFocusedTmuxTerminalContext()
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.tmux.select_session",
        payload: ["tmux_session_id": .string("$2"), "pane_id": .string(paneID.rawValue)]
      ),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "tool.tmux.select_session")))
    await runtime.waitForPendingTmuxWork()
    let sessionCommands = await runner.commandSnapshot()
    let command = try XCTUnwrap(sessionCommands.first)
    XCTAssertEqual(command.selector, .socketPath("/private/tmp/tmux-501/default"))
    XCTAssertEqual(command.commandName, "switch-client")
    XCTAssertEqual(command.clientTarget, "client-1")
    XCTAssertEqual(command.target, "$2")
    XCTAssertFalse(command.argv.contains("/dev/ttys001"))
  }

  func testRuntimeOmitsRunnerCallForAlreadyActiveTmuxPane() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default"))
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(tabID: tabID, paneID: paneID, observedAt: Date()),
        instanceID: "tmux-1"
      )
    )
    await runtime.refreshFocusedTmuxTerminalContext()
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.tmux.select_pane",
        payload: ["tmux_pane_id": .string("%3"), "pane_id": .string(paneID.rawValue)]
      ),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "tool.tmux.select_pane")))
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands, [])
  }

  func testAsyncTmuxPaneSuccessRefreshesProviderFromCurrentClientPane() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        extraActiveWindowPaneID: "%7"
      )
    )
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(tabID: tabID, paneID: paneID, tmuxPaneID: "%3", observedAt: Date()),
        instanceID: "tmux-1"
      )
    )
    await runtime.refreshFocusedTmuxTerminalContext()
    XCTAssertTrue(
      runtime.terminalContextProviderSnapshot()
        .tmuxProvider(for: paneID)
        .selectablePanes
        .contains { $0.id == "%7" }
    )
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.tmux.select_pane",
        payload: ["tmux_pane_id": .string("%7"), "pane_id": .string(paneID.rawValue)]
      ),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "tool.tmux.select_pane")))
    await runtime.waitForPendingTmuxWork()
    let provider = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
    XCTAssertEqual(provider.clientIdentity?.paneID, "%7")
    XCTAssertEqual(provider.activePaneID, "%7")
    XCTAssertEqual(provider.activePaneCWD, "/repo")
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands.first?.commandName, "select-pane")
    XCTAssertEqual(commands.first?.target, "%7")
    XCTAssertEqual(commands.filter { $0.commandName == "display-message" }.last?.target, "%7")
  }

  func testPostPaneSwitchRefreshUsesSelectedClientTargetWhenPaneTTYChanges() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        extraActiveWindowPaneID: "%7",
        proofValuesByPaneID: ["%3": "/dev/ttys001", "%7": "/dev/ttys007"]
      )
    )
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(tabID: tabID, paneID: paneID, tmuxPaneID: "%3", observedAt: Date()),
        instanceID: "tmux-1"
      )
    )
    await runtime.refreshFocusedTmuxTerminalContext()
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).clientIdentity?.paneID,
      "%3")
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.tmux.select_pane",
        payload: ["tmux_pane_id": .string("%7"), "pane_id": .string(paneID.rawValue)]
      ),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "tool.tmux.select_pane")))
    await runtime.waitForPendingTmuxWork()
    let provider = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
    XCTAssertEqual(provider.status, .available)
    XCTAssertNil(provider.clientIdentity)
    XCTAssertEqual(provider.activeSessionID, "$1")
    XCTAssertEqual(provider.activeWindowID, "@2")
    XCTAssertEqual(provider.activePaneID, "%7")
    XCTAssertEqual(provider.activePaneCWD, "/repo")
    XCTAssertEqual(provider.selectableSessions, [])
    XCTAssertEqual(provider.tmuxCapabilities, [.selectWindow, .selectPane])
    XCTAssertEqual(provider.toolContext?.displayDetails, ["tmux_client_identity_unavailable"])
    XCTAssertEqual(
      runtime.currentActionContext().commandDeliveryTargetPane?.resolvedTerminalContext?.cwdSource,
      .tmuxActivePane
    )
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands.filter { $0.commandName == "display-message" }.last?.target, "%7")
  }

  func testPostSessionSwitchRefreshUsesPreviousClientTargetOnlyForDisplayWhenPaneTTYChanges()
    async throws
  {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default"))
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(tabID: tabID, paneID: paneID, tmuxPaneID: "%3", observedAt: Date()),
        instanceID: "tmux-1"
      )
    )
    await runtime.refreshFocusedTmuxTerminalContext()
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).clientIdentity?
        .clientTarget, "client-1")
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        clientSessionID: "$2",
        clientWindowID: "@9",
        clientPaneID: "%9",
        clientTarget: "client-1",
        helperPaneID: "%3",
        proofValuesByPaneID: ["%9": "/dev/ttys009"],
        activePaneCWD: "/switched",
        listedPaneCWD: "/switched"
      )
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.tmux.select_session",
        payload: ["tmux_session_id": .string("$2"), "pane_id": .string(paneID.rawValue)]
      ),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "tool.tmux.select_session")))
    await runtime.waitForPendingTmuxWork()
    let provider = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
    XCTAssertEqual(provider.status, .available)
    XCTAssertEqual(provider.activeSessionID, "$2")
    XCTAssertEqual(provider.activeWindowID, "@9")
    XCTAssertEqual(provider.activePaneID, "%9")
    XCTAssertEqual(provider.activePaneCWD, "/switched")
    XCTAssertNil(provider.clientIdentity)
    XCTAssertEqual(provider.selectableSessions, [])
    XCTAssertEqual(provider.tmuxCapabilities, [.selectWindow, .selectPane])
    XCTAssertEqual(provider.toolContext?.displayDetails, ["tmux_client_identity_unavailable"])
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands.filter { $0.commandName == "display-message" }.last?.target, "%9")
    XCTAssertFalse(commands.contains { $0.commandName == "list-sessions" })
  }

  func testRuntimeRefusesStaleSelectionWithoutMutatingTmux() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default"))
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(tabID: tabID, paneID: paneID, observedAt: Date()),
        instanceID: "tmux-1"
      )
    )
    await runtime.refreshFocusedTmuxTerminalContext()
    let capturedContext = runtime.currentActionContext()
    var expired = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
    expired.lastSeenAt = Date(timeIntervalSince1970: 1)
    expired.staleAfter = Date(timeIntervalSince1970: 2).timeIntervalSince1970
    runtime.recordTmuxTerminalContextProvider(expired, for: paneID)
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.tmux.select_window",
        payload: ["tmux_window_id": .string("@5"), "pane_id": .string(paneID.rawValue)]
      ),
      context: capturedContext
    )

    guard case .failed(let failure) = result else {
      return XCTFail("Expected stale tmux selection to fail")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "tmux_stale_context")
    let commands = await runner.commandSnapshot()
    XCTAssertFalse(commands.contains {
      ["switch-client", "select-window", "select-pane"].contains($0.commandName ?? "")
    })
  }

  func testRuntimeRefusesDestroyedPaneBeforeRunningTmux() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default"))
    let (runtime, surface) = try RuntimeLaunchBootstrapTests.runtimeWithSplitSurface(
      tmuxCommandRunner: runner
    )
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(tabID: tabID, paneID: paneID, observedAt: Date()),
        instanceID: "tmux-1"
      )
    )
    await runtime.refreshFocusedTmuxTerminalContext()
    let capturedContext = runtime.currentActionContext()

    XCTAssertEqual(surface.performClose(paneContentID: paneID), .succeeded)
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.tmux.select_window",
        payload: ["tmux_window_id": .string("@5"), "pane_id": .string(paneID.rawValue)]
      ),
      context: capturedContext
    )

    XCTAssertEqual(result.failureDiagnosticCode, "tmux_unsupported_pane_kind")
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands, [])
  }

  func testRuntimeRefusesMissingSocketIdentityBeforeRunningTmux() async throws {
    let runner = RecordingTmuxCommandRunner()
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    runtime.recordTmuxTerminalContextProvider(Self.availableProvider(socketPath: nil), for: paneID)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.tmux.select_window",
        payload: ["tmux_window_id": .string("@5"), "pane_id": .string(paneID.rawValue)]
      ),
      context: runtime.currentActionContext()
    )

    guard case .failed(let failure) = result else {
      return XCTFail("Expected missing socket identity to fail")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "tmux_identity_unavailable")
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands, [])
  }

  func testRuntimeRefusesOutOfScopeTargetsAndMalformedPayloadsBeforeRunningTmux() async throws {
    let runner = RecordingTmuxCommandRunner()
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    runtime.recordTmuxTerminalContextProvider(Self.availableProvider(), for: paneID)
    let context = runtime.currentActionContext()

    let outOfScopeWindow = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.tmux.select_window",
        payload: ["tmux_window_id": .string("@9"), "pane_id": .string(paneID.rawValue)]
      ),
      context: context
    )
    let outOfScopePane = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.tmux.select_pane",
        payload: ["tmux_pane_id": .string("%8"), "pane_id": .string(paneID.rawValue)]
      ),
      context: context
    )
    let malformed = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.tmux.select_window",
        payload: ["tmux_window_id": .number(5), "pane_id": .string(paneID.rawValue)]
      ),
      context: context
    )

    XCTAssertEqual(outOfScopeWindow.failureDiagnosticCode, "tmux_target_missing")
    XCTAssertEqual(outOfScopePane.failureDiagnosticCode, "tmux_target_missing")
    XCTAssertEqual(malformed.failureDiagnosticCode, "invalid_payload")
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands, [])
  }

  func testAsyncTmuxSuccessRefreshesProviderAndClosedPaneDoesNotReviveProvider() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default"))
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(tabID: tabID, paneID: paneID, observedAt: Date()),
        instanceID: "tmux-1"
      )
    )
    await runtime.refreshFocusedTmuxTerminalContext()
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.tmux.select_window",
        payload: ["tmux_window_id": .string("@5"), "pane_id": .string(paneID.rawValue)]
      ),
      context: runtime.currentActionContext()
    )

    await runtime.waitForPendingTmuxWork()
    let firstCommands = await runner.commandSnapshot()
    XCTAssertTrue(firstCommands.contains { $0.commandName == "select-window" })
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activeWindowID, "@5")

    await runner.resetCommands()
    await runner.suspendNextCommand(named: "select-window")
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.tmux.select_window",
        payload: ["tmux_window_id": .string("@2"), "pane_id": .string(paneID.rawValue)]
      ),
      context: runtime.currentActionContext()
    )
    try await runner.waitForCommandEntry(named: "select-window")
    runtime.removeTerminalContextProviders(for: paneID)
    await runner.releaseCommand(named: "select-window")
    await runtime.waitForPendingTmuxWork()
    let secondCommands = await runner.commandSnapshot()
    XCTAssertTrue(secondCommands.contains { $0.commandName == "select-window" })
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status, .notRegistered)
  }

  func testAsyncTmuxFailureReopensPalette() async throws {
    let clock = TmuxTestClock(now: Date())
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default"))
    let runtime = try RuntimeLaunchBootstrapTests.runtime(
      tmuxCommandRunner: runner,
      tmuxNow: clock.now
    )
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(tabID: tabID, paneID: paneID, observedAt: clock.now()),
        instanceID: "tmux-1"
      )
    )
    await runtime.refreshFocusedTmuxTerminalContext()
    var provider = Self.availableProvider()
    provider.lastSeenAt = clock.now()
    provider.staleAfter = clock.now().addingTimeInterval(30).timeIntervalSince1970
    runtime.recordTmuxTerminalContextProvider(provider, for: paneID)
    runtime.commandPaletteController.open(context: runtime.currentActionContext())
    runtime.commandPaletteController.updateQuery("logs")
    await runtime.waitForPendingTmuxWork()
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    let targetRowID = "tmux-window:@5:\(paneID.rawValue)"
    let rows = runtime.commandPaletteController.results.sections.flatMap(\.rows)
    let targetIndex = try XCTUnwrap(rows.firstIndex { $0.id == targetRowID })
    runtime.commandPaletteController.moveSelection(
      targetIndex - runtime.commandPaletteController.selectedIndex
    )
    XCTAssertEqual(Self.selectedPaletteRowID(runtime), targetRowID)
    await runner.resetCommands()
    await runner.setError(.serverMissing)

    runtime.commandPaletteController.runSelected()

    await runtime.waitForPendingTmuxWork()
    XCTAssertTrue(runtime.commandPaletteController.isOpen)
  }

  func testAsyncTmuxFailureAfterProviderCleanupDoesNotReopenCapturedPaletteRows() async throws {
    let clock = TmuxTestClock(now: Date())
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default"))
    let runtime = try RuntimeLaunchBootstrapTests.runtime(
      tmuxCommandRunner: runner,
      tmuxNow: clock.now
    )
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(tabID: tabID, paneID: paneID, observedAt: clock.now()),
        instanceID: "tmux-1"
      )
    )
    await runtime.refreshFocusedTmuxTerminalContext()
    var provider = Self.availableProvider()
    provider.lastSeenAt = clock.now()
    provider.staleAfter = clock.now().addingTimeInterval(30).timeIntervalSince1970
    runtime.recordTmuxTerminalContextProvider(provider, for: paneID)
    runtime.commandPaletteController.open(context: runtime.currentActionContext())
    runtime.commandPaletteController.updateQuery("logs")
    await runtime.waitForPendingTmuxWork()
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    let targetRowID = "tmux-window:@5:\(paneID.rawValue)"
    let rows = runtime.commandPaletteController.results.sections.flatMap(\.rows)
    let targetIndex = try XCTUnwrap(rows.firstIndex { $0.id == targetRowID })
    runtime.commandPaletteController.moveSelection(
      targetIndex - runtime.commandPaletteController.selectedIndex
    )
    XCTAssertEqual(Self.selectedPaletteRowID(runtime), targetRowID)
    await runner.resetCommands()
    await runner.setError(.serverMissing)
    await runner.suspendNextCommand(named: "select-window")

    runtime.commandPaletteController.runSelected()
    try await runner.waitForCommandEntry(named: "select-window")
    runtime.removeTerminalContextProviders(for: paneID)
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status, .notRegistered)

    await runner.releaseCommand(named: "select-window")
    await runtime.waitForPendingTmuxWork()
    XCTAssertFalse(runtime.commandPaletteController.isOpen)
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status, .notRegistered)
  }

  func testCommandPaletteComposesTmuxRowsFromCapturedContext() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default"))
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(tabID: tabID, paneID: paneID, observedAt: Date()),
        instanceID: "tmux-1"
      )
    )
    await runtime.refreshFocusedTmuxTerminalContext()

    runtime.commandPaletteController.open(context: runtime.currentActionContext())
    runtime.commandPaletteController.updateQuery("main")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    XCTAssertTrue(Self.paletteRowIDs(runtime).contains("tmux-session:$1:\(paneID.rawValue)"))

    runtime.commandPaletteController.updateQuery("logs")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    XCTAssertTrue(Self.paletteRowIDs(runtime).contains("tmux-window:@5:\(paneID.rawValue)"))

    runtime.commandPaletteController.updateQuery("%3")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    XCTAssertTrue(Self.paletteRowIDs(runtime).contains("tmux-pane:%3:\(paneID.rawValue)"))
  }

  func testCommandPaletteTmuxSelectionsRefreshStaleOpenedContextBeforeDispatch()
    async throws
  {
    let cases = [
      TmuxPaletteDispatchCase(
        query: "$2",
        rowID: { paneID in "tmux-session:$2:\(paneID.rawValue)" },
        commandName: "switch-client",
        target: "$2"
      ),
      TmuxPaletteDispatchCase(
        query: "logs",
        rowID: { paneID in "tmux-window:@5:\(paneID.rawValue)" },
        commandName: "select-window",
        target: "@5"
      ),
      TmuxPaletteDispatchCase(
        query: "%8",
        rowID: { paneID in "tmux-pane:%8:\(paneID.rawValue)" },
        commandName: "select-pane",
        target: "%8",
        extraActiveWindowPaneID: "%8"
      ),
    ]

    for testCase in cases {
      let clock = TmuxTestClock(now: Date())
      let runner = RecordingTmuxCommandRunner()
      await runner.setOutputs(
        .available(
          socketPath: "/private/tmp/tmux-501/default",
          extraActiveWindowPaneID: testCase.extraActiveWindowPaneID
        )
      )
      let runtime = try RuntimeLaunchBootstrapTests.runtime(
        tmuxCommandRunner: runner,
        tmuxNow: clock.now
      )
      let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
      let paneID = try XCTUnwrap(
        runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
      XCTAssertTrue(
        runtime.recordTmuxIdentityHint(
          Self.identityHint(tabID: tabID, paneID: paneID, observedAt: clock.now()),
          instanceID: "tmux-1"
        ),
        testCase.commandName
      )
      await runtime.waitForPendingTmuxWork()
      var provider = Self.availableProvider()
      provider.lastSeenAt = clock.now()
      provider.staleAfter = clock.now().addingTimeInterval(5).timeIntervalSince1970
      if let extraPaneID = testCase.extraActiveWindowPaneID {
        provider.selectablePanes.append(
          TmuxPaneSnapshot(
            sessionID: "$1",
            windowID: "@2",
            id: extraPaneID,
            index: 1,
            isActive: false
          )
        )
      }
      runtime.recordTmuxTerminalContextProvider(provider, for: paneID)
      runtime.commandPaletteController.open(context: runtime.currentActionContext())
      runtime.commandPaletteController.updateQuery(testCase.query)
      await runtime.commandPaletteController.waitForPendingSearchForTesting()
      XCTAssertEqual(
        Self.selectedPaletteRowID(runtime), testCase.rowID(paneID), testCase.commandName)
      clock.advance(by: 6)
      XCTAssertTrue(
        runtime.terminalToolRuntimeCoordinator.terminalContextProviders.refreshTmuxIdentity(
          instanceID: "tmux-1",
          observedAt: clock.now(),
          for: paneID
        ),
        testCase.commandName
      )
      await runtime.waitForPendingTmuxWork()
      await runner.resetCommands()

      runtime.commandPaletteController.runSelected()

      try await runner.waitForCommandEntry(named: testCase.commandName)
      let commands = await runner.commandSnapshot()
      XCTAssertTrue(
        Self.containsTmuxRefreshCommandSequence(commands.map(\.commandName)),
        testCase.commandName
      )
      let selectionCommand = try XCTUnwrap(
        commands.first { $0.commandName == testCase.commandName },
        testCase.commandName
      )
      XCTAssertEqual(selectionCommand.target, testCase.target, testCase.commandName)
      XCTAssertNil(runtime.commandPaletteController.feedback, testCase.commandName)
      await runtime.waitForPendingTmuxWork()
    }
  }

  func testCommandPaletteTmuxSelectionDoesNotRefreshMismatchedIdentity()
    async throws
  {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default"))
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(tabID: tabID, paneID: paneID, observedAt: Date()),
        instanceID: "tmux-1"
      )
    )
    runtime.recordTmuxTerminalContextProvider(Self.availableProvider(), for: paneID)
    runtime.commandPaletteController.open(context: runtime.currentActionContext())
    runtime.commandPaletteController.updateQuery("logs")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    XCTAssertEqual(Self.selectedPaletteRowID(runtime), "tmux-window:@5:\(paneID.rawValue)")

    XCTAssertTrue(
      runtime.updateTmuxIdentityHint(
        Self.identityHint(
          tabID: tabID,
          paneID: paneID,
          socketPath: "/private/tmp/tmux-501/other",
          tmuxPaneID: "%9",
          focusedTerminalProofValue: "/dev/ttys009",
          observedAt: Date()
        ),
        instanceID: "tmux-other"
      )
    )
    await runtime.waitForPendingTmuxWork()
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    await runner.resetCommands()
    XCTAssertFalse(Self.paletteRowIDs(runtime).contains("tmux-window:@5:\(paneID.rawValue)"))

    runtime.commandPaletteController.runSelected()

    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands, [])
  }

  func testCommandPaletteTmuxSelectionFailsWhenRefreshedTargetIsMissing()
    async throws
  {
    let clock = TmuxTestClock(now: Date())
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        clientSessionID: "$2",
        clientWindowID: "@9",
        clientPaneID: "%9"
      )
    )
    let runtime = try RuntimeLaunchBootstrapTests.runtime(
      tmuxCommandRunner: runner,
      tmuxNow: clock.now
    )
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(tabID: tabID, paneID: paneID, observedAt: clock.now()),
        instanceID: "tmux-1"
      )
    )
    await runtime.waitForPendingTmuxWork()
    var provider = Self.availableProvider()
    provider.lastSeenAt = clock.now()
    provider.staleAfter = clock.now().addingTimeInterval(5).timeIntervalSince1970
    runtime.recordTmuxTerminalContextProvider(provider, for: paneID)
    runtime.commandPaletteController.open(context: runtime.currentActionContext())
    runtime.commandPaletteController.updateQuery("logs")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    XCTAssertEqual(Self.selectedPaletteRowID(runtime), "tmux-window:@5:\(paneID.rawValue)")
    clock.advance(by: 6)
    XCTAssertTrue(
      runtime.terminalToolRuntimeCoordinator.terminalContextProviders.refreshTmuxIdentity(
        instanceID: "tmux-1",
        observedAt: clock.now(),
        for: paneID
      )
    )
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    let feedbackChanged = expectation(description: "tmux target failure published")
    withObservationTracking {
      _ = runtime.commandPaletteController.feedback
    } onChange: {
      feedbackChanged.fulfill()
    }

    runtime.commandPaletteController.runSelected()
    await fulfillment(of: [feedbackChanged], timeout: 10)
    await runtime.waitForPendingTmuxWork()

    XCTAssertEqual(runtime.commandPaletteController.feedback, "Tmux target is unavailable.")
    let commands = await runner.commandSnapshot()
    XCTAssertFalse(commands.contains { $0.commandName == "select-window" })
  }

  private static func selectedPaletteRowID(_ runtime: IbudoRuntime) -> String? {
    let rows = runtime.commandPaletteController.results.sections.flatMap(\.rows)
    let index = runtime.commandPaletteController.selectedIndex
    guard rows.indices.contains(index) else {
      return nil
    }
    return rows[index].id
  }
}
private struct TmuxPaletteDispatchCase {
  var query: String
  var rowID: (PaneContentID) -> String
  var commandName: String
  var target: String
  var extraActiveWindowPaneID: String?

  init(
    query: String,
    rowID: @escaping (PaneContentID) -> String,
    commandName: String,
    target: String,
    extraActiveWindowPaneID: String? = nil
  ) {
    self.query = query
    self.rowID = rowID
    self.commandName = commandName
    self.target = target
    self.extraActiveWindowPaneID = extraActiveWindowPaneID
  }
}

private final class TmuxTestClock: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Date

  init(now: Date) {
    value = now
  }

  func now() -> Date {
    lock.lock()
    defer { lock.unlock() }
    return value
  }

  func advance(by interval: TimeInterval) {
    lock.lock()
    value = value.addingTimeInterval(interval)
    lock.unlock()
  }
}

extension RuntimeLaunchBootstrapTests {
  fileprivate static func runtime(
    tmuxCommandRunner: any TmuxCommandRunning,
    tmuxNow: @escaping @MainActor @Sendable () -> Date
  ) throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: migratedDatabase(),
      runtimeTraceRecorder: testTraceRecorder(),
      copyToPasteboard: { _ in },
      tmuxCommandRunner: tmuxCommandRunner,
      tmuxNow: tmuxNow
    )
  }
}
