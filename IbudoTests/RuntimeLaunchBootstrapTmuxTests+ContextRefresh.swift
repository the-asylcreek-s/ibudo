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
  func testTmuxIdentityLivenessOutlastsSnapshotFreshness() async {
    let observedAt = Date(timeIntervalSince1970: 1_000)
    for age in [TimeInterval(11), 30, 31] {
      let runner = RecordingTmuxCommandRunner()
      await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default"))
      let provider = TmuxContextProvider(runner: runner)
      let refreshedAt = observedAt.addingTimeInterval(age)
      var previous = Self.availableProvider()
      previous.lastSeenAt = observedAt
      previous.staleAfter = observedAt.addingTimeInterval(10).timeIntervalSince1970

      let result = await provider.refresh(TmuxContextRefreshRequest(
        workspaceTabID: "tab-1", paneID: "pane-1", paneKind: .terminal,
        hint: Self.identityHint(tabID: "tab-1", paneID: "pane-1", observedAt: observedAt),
        previousProvider: previous, now: refreshedAt
      ))

      let commands = await runner.commandSnapshot()
      if age <= 30 {
        XCTAssertEqual(result.status, .available)
        XCTAssertEqual(result.activePaneCWD, "/repo")
        XCTAssertEqual(result.lastSeenAt, refreshedAt)
        XCTAssertEqual(result.staleAfter, refreshedAt.addingTimeInterval(10).timeIntervalSince1970)
        XCTAssertEqual(commands.map(\.commandName), Self.tmuxRefreshCommandNames)
      } else {
        XCTAssertEqual(result.status, .unavailable)
        XCTAssertEqual(result.toolContext?.displayDetails, ["tmux_stale_context"])
        XCTAssertTrue(commands.isEmpty)
      }
    }
  }

  func testCwdSensitiveContextDoesNotRunTmuxWithoutIdentity() async throws {
    let runner = RecordingTmuxCommandRunner()
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)

    _ = await runtime.contextForCwdSensitiveAction()

    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands, [])
  }

  func testCwdSensitiveContextDoesNotRunTmuxForSSHPane() async throws {
    let runner = RecordingTmuxCommandRunner()
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let sshPane = PaneContentRecord(
      id: paneID,
      displayIndex: 1,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod")),
      fallbackTitle: "ssh prod"
    )
    _ = runtime.workspaceTabStore.replacePaneContent(paneID, with: sshPane, in: tabID)

    let context = await runtime.contextForCwdSensitiveAction()

    XCTAssertNil(context.keyboardOwnerPane)
    XCTAssertEqual(context.commandDeliveryTargetPane?.kind, .sshTerminal)
    XCTAssertEqual(
      context.commandDeliveryTargetPane?.resolvedTerminalContext?.tmux.status, .notApplicable)
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands, [])
  }

  func testCwdSensitiveContextFallsBackAndRecordsDegradedProviderWhenRefreshFails()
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
    await runtime.refreshFocusedTmuxTerminalContext()
    await runner.setError(.timeout)

    let context = await runtime.contextForCwdSensitiveAction()

    XCTAssertNil(context.keyboardOwnerPane)
    let resolved = try XCTUnwrap(context.commandDeliveryTargetPane?.resolvedTerminalContext)
    XCTAssertNotEqual(resolved.cwdSource, .tmuxActivePane)
    XCTAssertEqual(
      resolved.localCWD,
      resolved.shell.reportedCWD ?? resolved.requestedCWD.requestedCWD
    )
    let provider = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
    XCTAssertEqual(provider.status, .stale)
    XCTAssertEqual(provider.serverPID, 12_345)
    XCTAssertEqual(provider.activePaneCWD, nil)
    XCTAssertEqual(provider.toolContext?.displayDetails, ["tmux_timeout"])
  }

  func testCommandPaletteOpenActionRefreshesTmuxContextBeforeComposingRows()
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
    var stale = Self.availableProvider()
    stale.activePaneCWD = "/old"
    stale.selectableWindows = [
      TmuxWindowSnapshot(sessionID: "$1", id: "@2", index: 0, name: "editor", isActive: true)
    ]
    stale.lastSeenAt = Date(timeIntervalSince1970: 1)
    stale.staleAfter = Date(timeIntervalSince1970: 2).timeIntervalSince1970
    runtime.recordTmuxTerminalContextProvider(stale, for: paneID)
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "command_palette.open"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "command_palette.open")))
    await runtime.waitForPendingTmuxWork()
    XCTAssertTrue(runtime.commandPaletteController.isOpen)
    runtime.commandPaletteController.updateQuery("logs")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    XCTAssertTrue(Self.paletteRowIDs(runtime).contains("tmux-window:@5:\(paneID.rawValue)"))
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneCWD,
      "/repo"
    )
    let commands = await runner.commandSnapshot()
    XCTAssertTrue(Self.containsTmuxRefreshCommandSequence(commands.map(\.commandName)))
  }

  func testCurrentActionContextReturnsBeforeSuspendedTmuxRunnerCompletes()
    async throws
  {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        activePaneCWD: "/after-release",
        listedPaneCWD: "/after-release"
      )
    )
    await runner.suspendNextCommand(named: "list-clients")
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
    var stale = Self.availableProvider()
    stale.activePaneCWD = "/before-release"
    stale.lastSeenAt = Date(timeIntervalSince1970: 1)
    stale.staleAfter = Date(timeIntervalSince1970: 2).timeIntervalSince1970
    runtime.recordTmuxTerminalContextProvider(stale, for: paneID)

    _ = runtime.currentActionContext()

    try await runner.waitForCommandEntry(named: "list-clients")
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneCWD,
      "/before-release"
    )
    await runner.releaseCommand(named: "list-clients")
    await runtime.waitForPendingTmuxWork()
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneCWD,
      "/after-release"
    )
  }

  func testTmuxRegistrationSchedulesProviderRefreshForRegisteredPane() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default"))
    var tmuxLifecycle = LocalControlTmuxIdentityLifecycle()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: RuntimeLaunchBootstrapTests.migratedDatabase(),
      runtimeTraceRecorder: RuntimeLaunchBootstrapTests.testTraceRecorder(),
      copyToPasteboard: { _ in },
      tmuxCommandRunner: runner,
      localControlEndpointFactory: { _, _, _, _, _, _, _, lifecycle in
        tmuxLifecycle = lifecycle
        return nil
      }
    )
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)

    XCTAssertTrue(
      tmuxLifecycle.register(
        Self.identityHint(tabID: tabID, paneID: paneID, observedAt: Date()),
        "tmux-1"
      ).isAccepted
    )

    await runtime.waitForPendingTmuxWork()
    let provider = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
    XCTAssertEqual(provider.status, .available)
    XCTAssertEqual(provider.serverPID, 12_345)
  }

  func testCurrentActionContextDoesNotRefreshFreshAvailableTmuxProvider() async throws {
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
    var fresh = Self.availableProvider()
    fresh.lastSeenAt = Date()
    fresh.staleAfter = Date().addingTimeInterval(30).timeIntervalSince1970
    runtime.recordTmuxTerminalContextProvider(fresh, for: paneID)
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    _ = runtime.currentActionContext()
    await runtime.waitForPendingTmuxWork()

    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands, [])
  }

  func testChangedTmuxIdentityInvalidatesOldProviderButKeepsNvimProvider() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default"))
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let initialHint = Self.identityHint(
      tabID: tabID,
      paneID: paneID,
      observedAt: Date()
    )
    let initialHelperInstanceID =
      "tmux-1421909ec6a782a755e522265332fbf6c1c6fc56b27ae0d123dac4ff149de196"
    let changedHelperInstanceID =
      "tmux-3d6493578dd6db69cc528597b57e10da7dad792526b1eb8259ed92b796e09739"
    XCTAssertTrue(runtime.recordTmuxIdentityHint(initialHint, instanceID: initialHelperInstanceID))
    await runtime.refreshFocusedTmuxTerminalContext()
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/repo",
        instanceID: "nvim-1"
      ),
      for: paneID
    )
    let capturedContext = runtime.currentActionContext()
    let generationBeforeUnchangedUpdate = runtime.terminalContextProviderSnapshot().generation

    XCTAssertTrue(runtime.updateTmuxIdentityHint(initialHint, instanceID: initialHelperInstanceID))
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().generation, generationBeforeUnchangedUpdate)
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status, .available)

    let changedHint = Self.identityHint(
      tabID: tabID,
      paneID: paneID,
      socketPath: "/private/tmp/tmux-501/other",
      tmuxPaneID: "%9",
      focusedTerminalProofValue: "/dev/ttys009",
      observedAt: Date()
    )
    XCTAssertTrue(runtime.updateTmuxIdentityHint(changedHint, instanceID: changedHelperInstanceID))
    XCTAssertEqual(runtime.tmuxIdentityHint(for: paneID), changedHint)
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status, .notRegistered)
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().nvimProvider(for: paneID).status, .notRegistered)
    XCTAssertEqual(
      runtime.nvimProvider(surfaceIdentity: .local, for: paneID).instanceID, "nvim-1")

    await runtime.waitForPendingTmuxWork()

    await runner.resetCommands()
    let staleAction = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.tmux.select_window",
        payload: ["tmux_window_id": .string("@5"), "pane_id": .string(paneID.rawValue)]
      ),
      context: capturedContext
    )

    XCTAssertEqual(staleAction.failureDiagnosticCode, "tmux_invalid_context")
    let staleCommands = await runner.commandSnapshot()
    XCTAssertEqual(staleCommands, [])

    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/other",
        clients: ["pane_tty\u{1F}/dev/ttys009"],
        helperPaneID: "%9"
      )
    )
    await runtime.refreshFocusedTmuxTerminalContext()
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    let refreshedAction = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.tmux.select_window",
        payload: ["tmux_window_id": .string("@5"), "pane_id": .string(paneID.rawValue)]
      ),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(
      refreshedAction, .succeeded(ActionDispatchReceipt(actionID: "tool.tmux.select_window")))
    await runtime.waitForPendingTmuxWork()
    let refreshedCommands = await runner.commandSnapshot()
    XCTAssertEqual(refreshedCommands.first?.selector, .socketPath("/private/tmp/tmux-501/other"))
  }

  func testUnregisterTmuxIdentityRemovesFreshProviderImmediately() async throws {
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
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status, .available)
    XCTAssertEqual(
      runtime.currentActionContext().commandDeliveryTargetPane?.resolvedTerminalContext?.cwdSource,
      .tmuxActivePane
    )

    XCTAssertTrue(runtime.unregisterTmuxIdentityHint(instanceID: "tmux-1", for: paneID))

    XCTAssertNil(runtime.tmuxIdentityHint(for: paneID))
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status,
      .notRegistered
    )
    XCTAssertNotEqual(
      runtime.currentActionContext().commandDeliveryTargetPane?.resolvedTerminalContext?.cwdSource,
      .tmuxActivePane
    )
  }

  func testCurrentActionContextDoesNotRefreshExpiredAvailableTmuxProviderWithoutIdentity()
    async throws
  {
    let runner = RecordingTmuxCommandRunner()
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    var expired = Self.availableProvider()
    expired.lastSeenAt = Date(timeIntervalSince1970: 1)
    expired.staleAfter = Date(timeIntervalSince1970: 2).timeIntervalSince1970
    runtime.recordTmuxTerminalContextProvider(expired, for: paneID)
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    _ = runtime.currentActionContext()
    await runtime.waitForPendingTmuxWork()

    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands, [])
  }

  func testMissingSocketIdentityRecordsUnavailableWithoutDefaultServerQuery() async throws {
    let runner = RecordingTmuxCommandRunner()
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)

    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(
          tabID: tabID,
          paneID: paneID,
          socketPath: nil,
          socketName: nil,
          observedAt: Date(timeIntervalSinceReferenceDate: 1_000)
        ),
        instanceID: "tmux-1"
      )
    )

    await runtime.refreshFocusedTmuxTerminalContext(
      now: Date(timeIntervalSinceReferenceDate: 1_001))

    let provider = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
    XCTAssertEqual(provider.status, .unavailable)
    XCTAssertEqual(provider.serverPID, 12_345)
    XCTAssertEqual(provider.toolContext?.displayDetails, ["tmux_identity_unavailable"])
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands, [])
  }

  func testInvalidOrMissingTmuxPaneIDRecordsUnavailableWithoutQueryingTmux() async throws {
    let cases: [String?] = [nil, "", "3", "%abc", "%3x"]

    for tmuxPaneID in cases {
      let runner = RecordingTmuxCommandRunner()
      let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
      let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
      let paneID = try XCTUnwrap(
        runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)

      XCTAssertTrue(
        runtime.recordTmuxIdentityHint(
          Self.identityHint(
            tabID: tabID,
            paneID: paneID,
            tmuxPaneID: tmuxPaneID,
            observedAt: Date(timeIntervalSinceReferenceDate: 1_000)
          ),
          instanceID: "tmux-1"
        )
      )

      await runtime.refreshFocusedTmuxTerminalContext(
        now: Date(timeIntervalSinceReferenceDate: 1_001))

      let provider = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
      XCTAssertEqual(provider.status, .unavailable)
      XCTAssertEqual(provider.toolContext?.displayDetails, ["tmux_identity_unavailable"])
      let commands = await runner.commandSnapshot()
      XCTAssertEqual(commands, [])
    }
  }

  func testUnprovenCurrentClientProofRemovesSessionSwitchingDespitePreviousClient() async throws {
    let runner = RecordingTmuxCommandRunner()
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

    let unsafeProofCases: [(String, RecordingTmuxOutputs)] = [
      (
        "missing",
        .available(socketPath: "/private/tmp/tmux-501/default", clients: ["pane_tty\u{1F}"])
      ),
      (
        "mismatched",
        .available(
          socketPath: "/private/tmp/tmux-501/default", clients: ["pane_tty\u{1F}/dev/ttys009"])
      ),
      (
        "ambiguous",
        .available(
          socketPath: "/private/tmp/tmux-501/default",
          clientRows: [
            Self.clientRow(
              socketPath: "/private/tmp/tmux-501/default",
              clientTarget: "client-1",
              paneID: "%3",
              proofValue: "/dev/ttys001"
            ),
            Self.clientRow(
              socketPath: "/private/tmp/tmux-501/default",
              clientTarget: "client-2",
              paneID: "%4",
              proofValue: "/dev/ttys001"
            ),
          ]
        )
      ),
    ]

    for (index, proofCase) in unsafeProofCases.enumerated() {
      let provenAt = Date().addingTimeInterval(TimeInterval(index * 2))
      await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default"))
      await runtime.refreshFocusedTmuxTerminalContext(now: provenAt)
      XCTAssertEqual(
        runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).clientIdentity?
          .clientTarget,
        "client-1",
        proofCase.0
      )

      await runner.setOutputs(proofCase.1)
      await runtime.refreshFocusedTmuxTerminalContext(now: provenAt.addingTimeInterval(1))

      let provider = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
      XCTAssertEqual(provider.status, .available, proofCase.0)
      XCTAssertNil(provider.clientIdentity, proofCase.0)
      XCTAssertNil(provider.activePaneCWD, proofCase.0)
      XCTAssertEqual(provider.selectableSessions, [], proofCase.0)
      XCTAssertEqual(provider.tmuxCapabilities, [.selectWindow, .selectPane], proofCase.0)
      XCTAssertEqual(
        provider.toolContext?.displayDetails, ["tmux_client_identity_unavailable"], proofCase.0)
      XCTAssertNotEqual(
        runtime.currentActionContext().commandDeliveryTargetPane?.resolvedTerminalContext?
          .cwdSource,
        .tmuxActivePane,
        proofCase.0
      )

      await runtime.waitForPendingTmuxWork()

      await runner.resetCommands()
      let result = runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "tool.tmux.select_session",
          payload: ["tmux_session_id": .string("$2"), "pane_id": .string(paneID.rawValue)]
        ),
        context: runtime.currentActionContext()
      )

      XCTAssertEqual(result.failureDiagnosticCode, "tmux_invalid_context", proofCase.0)
      let commands = await runner.commandSnapshot()
      XCTAssertEqual(commands, [], proofCase.0)
    }
  }

  func testMissingClientProofStillRecordsPaneBoundProviderWithoutSessionRows() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default", clients: []))
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)

    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(
          tabID: tabID, paneID: paneID, observedAt: Date(timeIntervalSinceReferenceDate: 1_000)),
        instanceID: "tmux-1"
      )
    )

    await runtime.refreshFocusedTmuxTerminalContext(
      now: Date(timeIntervalSinceReferenceDate: 1_001))

    let provider = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
    XCTAssertEqual(provider.status, .available)
    XCTAssertEqual(provider.activeSessionID, "$1")
    XCTAssertEqual(provider.activeWindowID, "@2")
    XCTAssertEqual(provider.activePaneID, "%3")
    XCTAssertNil(provider.activePaneCWD)
    XCTAssertNil(provider.clientIdentity)
    XCTAssertEqual(provider.selectableSessions, [])
    XCTAssertEqual(provider.tmuxCapabilities, [.selectWindow, .selectPane])
    XCTAssertEqual(provider.toolContext?.displayDetails, ["tmux_client_identity_unavailable"])
    XCTAssertNotEqual(
      runtime.currentActionContext().commandDeliveryTargetPane?.resolvedTerminalContext?.cwdSource,
      .tmuxActivePane)
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(
      commands.map(\.commandName),
      ["list-clients", "display-message", "list-windows", "list-panes"])
  }

  func testAmbiguousClientProofStillRecordsPaneBoundProviderWithoutSessionRows() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        clients: ["pane_tty\u{1F}/dev/ttys001", "pane_tty\u{1F}/dev/ttys001"]
      )
    )
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)

    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(
          tabID: tabID, paneID: paneID, observedAt: Date(timeIntervalSinceReferenceDate: 1_000)),
        instanceID: "tmux-1"
      )
    )

    await runtime.refreshFocusedTmuxTerminalContext(
      now: Date(timeIntervalSinceReferenceDate: 1_002))

    let ambiguousProvider = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
    XCTAssertEqual(ambiguousProvider.status, .available)
    XCTAssertEqual(ambiguousProvider.clientIdentity, nil)
    XCTAssertNil(ambiguousProvider.activePaneCWD)
    XCTAssertEqual(ambiguousProvider.selectableSessions, [])
    XCTAssertEqual(ambiguousProvider.tmuxCapabilities, [.selectWindow, .selectPane])
    XCTAssertEqual(
      ambiguousProvider.toolContext?.displayDetails, ["tmux_client_identity_unavailable"])
    XCTAssertNotEqual(
      runtime.currentActionContext().commandDeliveryTargetPane?.resolvedTerminalContext?.cwdSource,
      .tmuxActivePane)
  }

  func testPaneIDProofDoesNotRecordClientIdentity() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        clients: ["pane_id\u{1F}%3"]
      )
    )
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)

    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(
          tabID: tabID,
          paneID: paneID,
          focusedTerminalProofSource: "pane_id",
          focusedTerminalProofValue: "%3",
          observedAt: Date(timeIntervalSinceReferenceDate: 1_000)
        ),
        instanceID: "tmux-1"
      )
    )

    await runtime.refreshFocusedTmuxTerminalContext(
      now: Date(timeIntervalSinceReferenceDate: 1_001))

    let provider = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
    XCTAssertEqual(provider.status, .available)
    XCTAssertNil(provider.clientIdentity)
    XCTAssertNil(provider.activePaneCWD)
    XCTAssertEqual(provider.selectableSessions, [])
    XCTAssertEqual(provider.tmuxCapabilities, [.selectWindow, .selectPane])
    XCTAssertEqual(provider.toolContext?.displayDetails, ["tmux_client_identity_unavailable"])
    XCTAssertNotEqual(
      runtime.currentActionContext().commandDeliveryTargetPane?.resolvedTerminalContext?.cwdSource,
      .tmuxActivePane)
  }

  func testMismatchedTmuxIdentityHintRefusesBeforeRunnerExecution() async throws {
    let runner = RecordingTmuxCommandRunner()
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)

    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(
          tabID: "other-tab",
          paneID: paneID,
          observedAt: Date(timeIntervalSinceReferenceDate: 1_000)
        ),
        instanceID: "tmux-1"
      )
    )

    await runtime.refreshFocusedTmuxTerminalContext(
      now: Date(timeIntervalSinceReferenceDate: 1_001))

    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).toolContext?
        .displayDetails,
      ["tmux_identity_unavailable"]
    )
    let commandsAfterTabMismatch = await runner.commandSnapshot()
    XCTAssertEqual(commandsAfterTabMismatch, [])

    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(
          tabID: tabID,
          paneID: "other-pane",
          observedAt: Date(timeIntervalSinceReferenceDate: 1_002)
        ),
        instanceID: "tmux-2"
      )
    )

    await runtime.refreshFocusedTmuxTerminalContext(
      now: Date(timeIntervalSinceReferenceDate: 1_003))

    let commandsAfterPaneMismatch = await runner.commandSnapshot()
    XCTAssertEqual(commandsAfterPaneMismatch, [])
  }

  func testHelperTmuxPaneFallbackDoesNotPublishActivePaneCWDWhenClientProofIsUnproven() async throws
  {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        clientPaneID: "%3",
        helperPaneID: "%7"
      )
    )
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)

    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(
          tabID: tabID,
          paneID: paneID,
          tmuxPaneID: "%7",
          focusedTerminalProofSource: nil,
          focusedTerminalProofValue: nil,
          observedAt: Date(timeIntervalSinceReferenceDate: 1_000)
        ),
        instanceID: "tmux-1"
      )
    )

    await runtime.refreshFocusedTmuxTerminalContext(
      now: Date(timeIntervalSinceReferenceDate: 1_001))

    let provider = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
    XCTAssertEqual(provider.status, .available)
    XCTAssertNil(provider.clientIdentity)
    XCTAssertEqual(provider.activePaneID, "%7")
    XCTAssertNil(provider.activePaneCWD)
    XCTAssertNotEqual(
      runtime.currentActionContext().commandDeliveryTargetPane?.resolvedTerminalContext?.cwdSource,
      .tmuxActivePane)
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands.first { $0.commandName == "display-message" }?.target, "%7")
  }

  func testTmuxRefreshClassifiesQueryFailuresAndStaleHints() async throws {
    let cases: [(TmuxCommandExecutionError, TmuxTerminalContextDiagnosticCode)] = [
      (.missingExecutable, .missing),
      (.serverMissing, .serverMissing),
      (.targetMissing, .targetMissing),
      (.timeout, .timeout),
      (.commandFailed(1), .commandFailed),
    ]

    for (error, code) in cases {
      let runner = RecordingTmuxCommandRunner()
      await runner.setError(error)
      let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
      let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
      let paneID = try XCTUnwrap(
        runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
      XCTAssertTrue(
        runtime.recordTmuxIdentityHint(
          Self.identityHint(
            tabID: tabID, paneID: paneID, observedAt: Date(timeIntervalSinceReferenceDate: 1_000)),
          instanceID: "tmux-1"
        )
      )

      await runtime.refreshFocusedTmuxTerminalContext(
        now: Date(timeIntervalSinceReferenceDate: 1_001))

      XCTAssertEqual(
        runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).toolContext?
          .displayDetails,
        [code.rawValue]
      )
    }

    let parseRunner = RecordingTmuxCommandRunner()
    await parseRunner.setOutputs(.parseFailure(socketPath: "/private/tmp/tmux-501/default"))
    let parseRuntime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: parseRunner)
    let parseTabID = try XCTUnwrap(parseRuntime.workspaceTabStore.selectedTabID)
    let parsePaneID = try XCTUnwrap(
      parseRuntime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      parseRuntime.recordTmuxIdentityHint(
        Self.identityHint(
          tabID: parseTabID, paneID: parsePaneID,
          observedAt: Date(timeIntervalSinceReferenceDate: 1_000)),
        instanceID: "tmux-1"
      )
    )
    await parseRuntime.refreshFocusedTmuxTerminalContext(
      now: Date(timeIntervalSinceReferenceDate: 1_001))
    XCTAssertEqual(
      parseRuntime.terminalContextProviderSnapshot().tmuxProvider(for: parsePaneID).toolContext?
        .displayDetails,
      [TmuxTerminalContextDiagnosticCode.parseFailed.rawValue]
    )

    let staleRunner = RecordingTmuxCommandRunner()
    let staleRuntime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: staleRunner)
    let staleTabID = try XCTUnwrap(staleRuntime.workspaceTabStore.selectedTabID)
    let stalePaneID = try XCTUnwrap(
      staleRuntime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      staleRuntime.recordTmuxIdentityHint(
        Self.identityHint(
          tabID: staleTabID, paneID: stalePaneID,
          observedAt: Date(timeIntervalSinceReferenceDate: 1_000)),
        instanceID: "tmux-1"
      )
    )
    await staleRuntime.refreshFocusedTmuxTerminalContext(
      now: Date(timeIntervalSinceReferenceDate: 1_031))
    XCTAssertEqual(
      staleRuntime.terminalContextProviderSnapshot().tmuxProvider(for: stalePaneID).toolContext?
        .displayDetails,
      [TmuxTerminalContextDiagnosticCode.staleContext.rawValue]
    )
    let staleCommands = await staleRunner.commandSnapshot()
    XCTAssertEqual(staleCommands, [])
  }

  func testTmuxCommandFailureErrorDoesNotCarryRawStderr() {
    let error = TmuxCommandExecutionError.commandFailed(9)

    XCTAssertFalse(String(describing: error).contains("token-secret raw stderr"))
  }

  func testQueryFailureRecordsStaleDiagnosticWithoutActivePaneCWD() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default"))
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let hint = Self.identityHint(
      tabID: tabID,
      paneID: paneID,
      observedAt: Date(timeIntervalSinceReferenceDate: 1_000)
    )
    XCTAssertTrue(runtime.recordTmuxIdentityHint(hint, instanceID: "tmux-1"))
    await runtime.refreshFocusedTmuxTerminalContext(
      now: Date(timeIntervalSinceReferenceDate: 1_001))

    await runner.setError(.timeout)
    await runtime.refreshFocusedTmuxTerminalContext(
      now: Date(timeIntervalSinceReferenceDate: 1_002))

    let provider = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
    XCTAssertEqual(provider.status, .stale)
    XCTAssertEqual(provider.activePaneID, "%3")
    XCTAssertEqual(provider.activePaneCWD, nil)
    XCTAssertEqual(provider.toolContext?.displayDetails, ["tmux_timeout"])
    XCTAssertNotEqual(
      runtime.currentActionContext().commandDeliveryTargetPane?.resolvedTerminalContext?.cwdSource,
      .tmuxActivePane
    )
  }

  func testInvalidTmuxPaneCWDDoesNotFailProviderRefresh() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        activePaneCWD: "relative/path",
        listedPaneCWD: ""
      )
    )
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(
          tabID: tabID, paneID: paneID, observedAt: Date(timeIntervalSinceReferenceDate: 1_000)),
        instanceID: "tmux-1"
      )
    )

    await runtime.refreshFocusedTmuxTerminalContext(
      now: Date(timeIntervalSinceReferenceDate: 1_001))

    let provider = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
    XCTAssertEqual(provider.status, .available)
    XCTAssertEqual(provider.activeSessionID, "$1")
    XCTAssertEqual(provider.activeWindowID, "@2")
    XCTAssertEqual(provider.activePaneID, "%3")
    XCTAssertNil(provider.activePaneCWD)
    XCTAssertEqual(provider.activePaneCurrentCommand, "zsh")
    XCTAssertEqual(provider.selectableSessions.map(\.id), ["$1", "$2"])
    XCTAssertEqual(provider.selectableWindows.map(\.id), ["@2", "@5"])
    XCTAssertEqual(provider.selectablePanes.first?.id, "%3")
    XCTAssertNil(provider.selectablePanes.first?.cwd)
    XCTAssertNotEqual(
      runtime.currentActionContext().commandDeliveryTargetPane?.resolvedTerminalContext?.cwdSource,
      .tmuxActivePane)
  }

  private static func clientRow(
    socketPath: String,
    clientTarget: String,
    sessionID: String = "$1",
    windowID: String = "@2",
    paneID: String,
    proofSource: String = "pane_tty",
    proofValue: String
  ) -> String {
    "\(socketPath)\u{1F}default\u{1F}\(clientTarget)\u{1F}\(sessionID)\u{1F}\(windowID)\u{1F}\(paneID)\u{1F}\(proofSource)\u{1F}\(proofValue)"
  }
}
