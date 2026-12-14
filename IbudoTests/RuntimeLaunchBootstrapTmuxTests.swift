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
final class RuntimeLaunchBootstrapTmuxTests: XCTestCase {
  func testFocusedLocalTerminalRefreshRecordsTmuxProviderFromScopedIdentity() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default"))
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let observedAt = Date(timeIntervalSinceReferenceDate: 1_000)
    let refreshedAt = Date(timeIntervalSinceReferenceDate: 1_001)

    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(tabID: tabID, paneID: paneID, observedAt: observedAt),
        instanceID: "tmux-1"
      )
    )

    await runtime.refreshFocusedTmuxTerminalContext(now: refreshedAt)

    let provider = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
    XCTAssertEqual(provider.status, .available)
    XCTAssertEqual(provider.socketPath, "/private/tmp/tmux-501/default")
    XCTAssertEqual(provider.activeSessionID, "$1")
    XCTAssertEqual(provider.activeWindowID, "@2")
    XCTAssertEqual(provider.activePaneID, "%3")
    XCTAssertEqual(provider.activePaneCWD, "/repo")
    XCTAssertEqual(provider.clientIdentity?.clientTarget, "client-1")
    XCTAssertEqual(provider.clientIdentity?.proofSource, "pane_tty")
    XCTAssertEqual(provider.clientIdentity?.proofValue, "/dev/ttys001")
    XCTAssertEqual(provider.selectableSessions.map(\.id), ["$1", "$2"])
    XCTAssertEqual(provider.selectableWindows.map(\.sessionID), ["$1", "$1"])
    XCTAssertEqual(provider.selectablePanes.map(\.windowID), ["@2"])
    XCTAssertGreaterThan(runtime.terminalContextProviderSnapshot().generation, 0)
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(
      commands.map(\.selector),
      [
        .socketPath("/private/tmp/tmux-501/default"), .socketPath("/private/tmp/tmux-501/default"),
        .socketPath("/private/tmp/tmux-501/default"), .socketPath("/private/tmp/tmux-501/default"),
        .socketPath("/private/tmp/tmux-501/default"),
      ]
    )
    XCTAssertEqual(
      commands.map(\.commandName),
      ["list-clients", "display-message", "list-sessions", "list-windows", "list-panes"]
    )
    XCTAssertFalse(commands.flatMap(\.argv).contains { $0.contains("#{pane_left}") })
    XCTAssertTrue(
      commands.first { $0.commandName == "list-clients" }?.argv.contains(
        "#{==:#{client_control_mode},0}") ?? false)
    XCTAssertTrue(
      commands.first { $0.commandName == "list-clients" }?.argv.contains {
        $0.contains("#{pane_tty}")
      } ?? false)
    XCTAssertEqual(commands.first { $0.commandName == "display-message" }?.target, "%3")
    // The chained refresh targets the display pane; tmux resolves its session and window.
    XCTAssertEqual(commands.first { $0.commandName == "list-windows" }?.target, "%3")
    XCTAssertFalse(commands.first { $0.commandName == "list-windows" }?.argv.contains("-a") ?? true)
    XCTAssertEqual(commands.first { $0.commandName == "list-panes" }?.target, "%3")
    XCTAssertFalse(commands.first { $0.commandName == "list-panes" }?.argv.contains("-a") ?? true)
  }

  func testTTYProvenClientDifferentFromHelperPaneRefreshesCurrentActivePane() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        clientPaneID: "%5",
        helperPaneID: "%3"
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
          tmuxPaneID: "%3",
          observedAt: Date(timeIntervalSinceReferenceDate: 1_000)
        ),
        instanceID: "tmux-1"
      )
    )

    await runtime.refreshFocusedTmuxTerminalContext(
      now: Date(timeIntervalSinceReferenceDate: 1_001))

    let provider = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
    XCTAssertEqual(provider.status, .available)
    XCTAssertEqual(provider.clientIdentity?.paneID, "%5")
    XCTAssertEqual(provider.activePaneID, "%5")
    XCTAssertEqual(provider.activePaneCWD, "/repo")
    XCTAssertEqual(provider.selectableSessions.map(\.id), ["$1", "$2"])
    XCTAssertEqual(provider.tmuxCapabilities, [.selectSession, .selectWindow, .selectPane])
    XCTAssertEqual(provider.toolContext?.displayDetails, [])
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(
      commands.map(\.commandName),
      ["list-clients", "display-message", "list-sessions", "list-windows", "list-panes"])
    XCTAssertEqual(commands.first { $0.commandName == "display-message" }?.target, "%5")
  }

  func testCurrentActionContextSchedulesExpiredAvailableTmuxProviderRefreshWithUsableIdentity()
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
    var expired = Self.availableProvider()
    expired.lastSeenAt = Date(timeIntervalSince1970: 1)
    expired.staleAfter = Date(timeIntervalSince1970: 2).timeIntervalSince1970
    runtime.recordTmuxTerminalContextProvider(expired, for: paneID)
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    _ = runtime.currentActionContext()

    await runtime.waitForPendingTmuxWork()
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status,
      .available
    )
  }

  func testCwdSensitiveContextRefreshesStaleTmuxCWDBeforeReturning() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        activePaneCWD: "/fresh",
        listedPaneCWD: "/fresh"
      )
    )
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
    stale.lastSeenAt = Date(timeIntervalSince1970: 1)
    stale.staleAfter = Date(timeIntervalSince1970: 2).timeIntervalSince1970
    runtime.recordTmuxTerminalContextProvider(stale, for: paneID)
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    let context = await runtime.contextForCwdSensitiveAction()

    XCTAssertNil(context.keyboardOwnerPane)
    XCTAssertEqual(context.commandDeliveryTargetPane?.resolvedTerminalContext?.localCWD, "/fresh")
    XCTAssertEqual(
      context.commandDeliveryTargetPane?.resolvedTerminalContext?.cwdSource, .tmuxActivePane)
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands.map(\.commandName), Self.tmuxRefreshCommandNames)
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneCWD,
      "/fresh"
    )
  }

  func testCwdSensitiveContextUsesLastTerminalTmuxPaneWhenFilePreviewIsFocused()
    async throws
  {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("preview.txt")
    try "Preview".write(to: fileURL, atomically: true, encoding: .utf8)
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        activePaneCWD: "/terminal",
        listedPaneCWD: "/terminal"
      )
    )
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let terminalPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let openResult = try await runtime.dispatchPreviewOpen(
      ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)]),
      context: runtime.currentActionContext()
    )
    XCTAssertEqual(openResult, .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(tabID: tabID, paneID: terminalPaneID, observedAt: Date()),
        instanceID: "tmux-1"
      )
    )
    var stale = Self.availableProvider()
    stale.activePaneCWD = "/old"
    stale.lastSeenAt = Date(timeIntervalSince1970: 1)
    stale.staleAfter = Date(timeIntervalSince1970: 2).timeIntervalSince1970
    runtime.recordTmuxTerminalContextProvider(stale, for: terminalPaneID)
    let focusedPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let focusedKind = runtime.workspaceTabStore.selectedTab?.paneContents.first {
      $0.id == focusedPaneID
    }?.kind
    XCTAssertEqual(focusedKind, .filePreview)
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    let context = await runtime.contextForCwdSensitiveAction()

    XCTAssertNil(context.keyboardOwnerPane)
    XCTAssertEqual(context.commandDeliveryTargetPane?.kind, .filePreview)
    XCTAssertEqual(context.lastTerminalLikePane?.id, terminalPaneID)
    XCTAssertEqual(context.lastTerminalLikePane?.resolvedTerminalContext?.localCWD, "/terminal")
    XCTAssertEqual(
      context.lastTerminalLikePane?.resolvedTerminalContext?.cwdSource, .tmuxActivePane)
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands.map(\.commandName), Self.tmuxRefreshCommandNames)
  }

  func testCwdSensitiveContextRefreshesChangedFocusTargetBeforeReturning()
    async throws
  {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        activePaneCWD: "/focused-fresh",
        listedPaneCWD: "/focused-fresh"
      )
    )
    await runner.suspendNextCommand(named: "list-clients")
    let (runtime, surface) = try RuntimeLaunchBootstrapTests.runtimeWithSplitSurface(
      tmuxCommandRunner: runner
    )
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let initialPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let focusedPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id != initialPaneID }?.id
    )
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(tabID: tabID, paneID: initialPaneID, observedAt: Date()),
        instanceID: "tmux-initial"
      )
    )
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(tabID: tabID, paneID: focusedPaneID, observedAt: Date()),
        instanceID: "tmux-focused"
      )
    )
    var initialProvider = Self.availableProvider()
    initialProvider.activePaneCWD = "/initial-old"
    initialProvider.lastSeenAt = Date(timeIntervalSince1970: 1)
    initialProvider.staleAfter = Date(timeIntervalSince1970: 2).timeIntervalSince1970
    runtime.recordTmuxTerminalContextProvider(initialProvider, for: initialPaneID)
    var focusedProvider = Self.availableProvider()
    focusedProvider.activePaneCWD = "/focused-old"
    focusedProvider.lastSeenAt = Date(timeIntervalSince1970: 1)
    focusedProvider.staleAfter = Date(timeIntervalSince1970: 2).timeIntervalSince1970
    runtime.recordTmuxTerminalContextProvider(focusedProvider, for: focusedPaneID)
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    let task = Task { @MainActor in
      await runtime.contextForCwdSensitiveAction()
    }
    try await runner.waitForCommandEntry(named: "list-clients")
    XCTAssertNotNil(surface.paneID(for: focusedPaneID))
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "pane.focus",
          payload: [
            "workspace_tab_id": .string(tabID.rawValue),
            "pane_id": .string(focusedPaneID.rawValue),
          ]
        ),
        context: runtime.actionContext(tabID: tabID) ?? runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
    )
    await runner.releaseCommand(named: "list-clients")

    let context = await task.value

    XCTAssertNil(context.keyboardOwnerPane)
    XCTAssertEqual(context.commandDeliveryTargetPane?.id, focusedPaneID)
    XCTAssertEqual(
      context.commandDeliveryTargetPane?.resolvedTerminalContext?.localCWD, "/focused-fresh")
    XCTAssertEqual(
      context.commandDeliveryTargetPane?.resolvedTerminalContext?.cwdSource, .tmuxActivePane)
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(
      commands.map(\.commandName),
      Self.tmuxRefreshCommandNames + Self.tmuxRefreshCommandNames
    )
  }

  func testCwdSensitiveContextRefreshesAddressedNonFocusedPaneBeforeReturning()
    async throws
  {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        activePaneCWD: "/addressed-fresh",
        listedPaneCWD: "/addressed-fresh"
      )
    )
    let (runtime, _) = try RuntimeLaunchBootstrapTests.runtimeWithSplitSurface(
      tmuxCommandRunner: runner
    )
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let selectedPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let addressedPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id != selectedPaneID }
    )
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(tabID: tabID, paneID: addressedPane.id, observedAt: Date()),
        instanceID: "tmux-addressed"
      )
    )
    var staleProvider = Self.availableProvider()
    staleProvider.activePaneCWD = "/addressed-old"
    staleProvider.lastSeenAt = Date(timeIntervalSince1970: 1)
    staleProvider.staleAfter = Date(timeIntervalSince1970: 2).timeIntervalSince1970
    runtime.recordTmuxTerminalContextProvider(staleProvider, for: addressedPane.id)
    let baseContext = runtime.currentActionContext()
    let workspaceID = try XCTUnwrap(baseContext.workspace?.id)
    let staleResolved = TerminalContextResolver.resolve(
      pane: addressedPane,
      workspaceID: workspaceID,
      workspaceTabID: tabID,
      providers: runtime.terminalContextProviderSnapshot(),
      now: Date(timeIntervalSince1970: 3)
    )
    var addressedContext = baseContext
    addressedContext.deliveryTargetPane = PaneActionContext(
      id: addressedPane.id,
      index: addressedPane.displayIndex,
      kind: addressedPane.kind,
      title: addressedPane.effectiveTitle,
      localCWD: staleResolved.localCWD,
      remoteCWD: staleResolved.remoteCWD?.path,
      resolvedTerminalContext: staleResolved
    )
    addressedContext.lastTerminalLikePane = TerminalLikeActionContext(
      id: addressedPane.id,
      localCWD: staleResolved.localCWD,
      remoteCWD: staleResolved.remoteCWD?.path,
      resolvedTerminalContext: staleResolved
    )
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    let context = await runtime.contextForCwdSensitiveAction(from: addressedContext)

    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID,
      selectedPaneID
    )
    XCTAssertNil(context.keyboardOwnerPane)
    XCTAssertEqual(context.commandDeliveryTargetPane?.id, addressedPane.id)
    XCTAssertEqual(
      context.commandDeliveryTargetPane?.resolvedTerminalContext?.localCWD, "/addressed-fresh")
    XCTAssertEqual(
      context.commandDeliveryTargetPane?.resolvedTerminalContext?.cwdSource, .tmuxActivePane)
    XCTAssertEqual(context.lastTerminalLikePane?.id, addressedPane.id)
    XCTAssertEqual(
      context.lastTerminalLikePane?.resolvedTerminalContext?.localCWD,
      "/addressed-fresh"
    )
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands.map(\.commandName), Self.tmuxRefreshCommandNames)
  }

  func testTmuxTimestampOnlyUpdatesAndSameServerPaneChangesPreserveSnapshotWithoutFlicker()
    async throws
  {
    let runtime = try RuntimeLaunchBootstrapTests.runtime()
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let baseTime = Date(timeIntervalSince1970: 1_700_000_000)
    let initialHint = TmuxTerminalIdentityHint(
      workspaceTabID: tabID,
      paneContentID: paneID,
      socketPath: "/private/tmp/tmux-501/default",
      socketName: "default",
      tmuxPaneID: "%12",
      serverPID: 4242,
      focusedTerminalProofSource: "pane_tty",
      focusedTerminalProofValue: "/dev/ttys004",
      observedAt: baseTime
    )
    XCTAssertTrue(runtime.recordTmuxIdentityHint(initialHint, instanceID: "tmux-1"))
    var provider = Self.availableProvider()
    provider.lastSeenAt = Date()
    provider.staleAfter = Date().addingTimeInterval(60).timeIntervalSince1970
    runtime.recordTmuxTerminalContextProvider(provider, for: paneID)
    let initialGeneration = runtime.terminalContextProviderSnapshot().generation

    var timestampOnlyHint = initialHint
    timestampOnlyHint.observedAt = baseTime.addingTimeInterval(2)
    XCTAssertTrue(runtime.updateTmuxIdentityHint(timestampOnlyHint, instanceID: "tmux-1"))
    XCTAssertEqual(runtime.terminalContextProviderSnapshot().generation, initialGeneration)
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status, .available)

    var fresherProvider = provider
    fresherProvider.lastSeenAt = Date().addingTimeInterval(1)
    fresherProvider.staleAfter = Date().addingTimeInterval(61).timeIntervalSince1970
    runtime.recordTmuxTerminalContextProvider(fresherProvider, for: paneID)
    XCTAssertEqual(runtime.terminalContextProviderSnapshot().generation, initialGeneration)

    var sameServerPaneChange = initialHint
    sameServerPaneChange.tmuxPaneID = "%13"
    sameServerPaneChange.observedAt = baseTime.addingTimeInterval(4)
    XCTAssertTrue(runtime.updateTmuxIdentityHint(sameServerPaneChange, instanceID: "tmux-1"))
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status, .available)
  }
}
