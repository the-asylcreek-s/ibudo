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
        .socketPath("/private/tmp/tmux-501/default"),
      ]
    )
    XCTAssertEqual(
      commands.map(\.commandName),
      [
        "list-clients", "display-message", "list-sessions", "list-windows", "list-panes",
        "list-panes",
      ]
    )
    XCTAssertTrue(
      commands.first { $0.commandName == "list-clients" }?.argv.contains {
        $0.contains("#{pane_tty}")
      } ?? false)
    XCTAssertEqual(commands.first { $0.commandName == "display-message" }?.target, "%3")
    XCTAssertEqual(commands.first { $0.commandName == "list-windows" }?.target, "$1")
    XCTAssertFalse(commands.first { $0.commandName == "list-windows" }?.argv.contains("-a") ?? true)
    XCTAssertEqual(commands.first { $0.commandName == "list-panes" }?.target, "@2")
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
      [
        "list-clients",
        "display-message",
        "list-sessions",
        "list-windows",
        "list-panes",
        "list-panes",
      ])
    XCTAssertEqual(commands.first { $0.commandName == "display-message" }?.target, "%5")
  }

  func testFocusedLocalTerminalRefreshPublishesActiveWindowPaneGeometry() async throws {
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
        Self.identityHint(tabID: tabID, paneID: paneID, observedAt: Date()),
        instanceID: "tmux-1"
      )
    )

    await runtime.refreshFocusedTmuxTerminalContext()

    let provider = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
    XCTAssertEqual(provider.activeWindowPanes.map(\.id), ["%3", "%7"])
    XCTAssertEqual(provider.activeWindowPanes.first?.windowID, "@2")
    XCTAssertEqual(provider.activeWindowPanes.first?.left, 0)
    XCTAssertEqual(provider.activeWindowPanes.first?.top, 0)
    XCTAssertEqual(provider.activeWindowPanes.first?.width, 80)
    XCTAssertEqual(provider.activeWindowPanes.first?.height, 24)
    XCTAssertEqual(provider.activeWindowPanes.first?.isActive, true)
    XCTAssertEqual(provider.activeWindowPanes.first?.isZoomed, false)
  }

  func testTmuxPaneMovementSelectsExactAdjacentPaneID() async throws {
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
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    let result = await runtime.moveTmuxPane(
      paneID: paneID,
      direction: .right,
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .handledMovement)
    let commands = await runner.commandSnapshot()
    let selectPaneCommand = commands.first { $0.commandName == "select-pane" }
    XCTAssertEqual(selectPaneCommand?.argv.suffix(3), ["select-pane", "-t", "%7"])
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneID, "%7")
  }

  func testZoomedTmuxPaneMovementReportsEdgeWithoutSelectingPane() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        extraActiveWindowPaneID: "%7",
        isZoomed: true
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
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    let result = await runtime.moveTmuxPane(
      paneID: paneID,
      direction: .right,
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .toolEdge)
    let commands = await runner.commandSnapshot()
    XCTAssertFalse(commands.contains { $0.commandName == "select-pane" })
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneID, "%3")
  }

  func testNoProvenClientTmuxPaneMovementUsesActiveWindowGeometry() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        clients: [],
        extraActiveWindowPaneID: "%7",
        staleDisplayPaneAfterMove: true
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
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    let result = await runtime.moveTmuxPane(
      paneID: paneID,
      direction: .right,
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .handledMovement)
    let commands = await runner.commandSnapshot()
    let selectPaneCommand = commands.first { $0.commandName == "select-pane" }
    XCTAssertEqual(selectPaneCommand?.argv.suffix(3), ["select-pane", "-t", "%7"])
    let provider = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
    XCTAssertNil(provider.clientIdentity)
    XCTAssertEqual(provider.activeWindowPanes.filter(\.isActive).map(\.id), ["%7"])
    XCTAssertEqual(provider.activePaneID, "%7")
  }

  func testTmuxPaneMovementReturnsEdgeWithoutSelectingWhenNoAdjacentPaneExists() async throws {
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
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    let result = await runtime.moveTmuxPane(
      paneID: paneID,
      direction: .left,
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .toolEdge)
    let commands = await runner.commandSnapshot()
    XCTAssertFalse(commands.contains { $0.commandName == "select-pane" })
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneID, "%3")
  }

  func testTmuxPaneMovementReturnsFailedWhenExactSelectionFails() async throws {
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
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()
    await runner.setSelectPaneError(.commandFailed(1))

    let result = await runtime.moveTmuxPane(
      paneID: paneID,
      direction: .right,
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .failedToolAction)
    let commands = await runner.commandSnapshot()
    let selectPaneCommand = commands.first { $0.commandName == "select-pane" }
    XCTAssertEqual(selectPaneCommand?.argv.suffix(3), ["select-pane", "-t", "%7"])
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneID, "%3")
  }

  func testTmuxPaneMovementPreflightsBeforeSelectingAdjacentPane() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        clientPaneID: "%7",
        helperPaneID: "%3",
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
    runtime.recordTmuxTerminalContextProvider(Self.availableProvider(), for: paneID)
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    let result = await runtime.moveTmuxPane(
      paneID: paneID,
      direction: .right,
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .toolEdge)
    let commands = await runner.commandSnapshot()
    XCTAssertFalse(commands.contains { $0.commandName == "select-pane" })
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneID, "%7")
  }

  func testStaleTmuxPaneMovementRefreshesUsableIdentityBeforeNavigation() async throws {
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
    var stale = Self.availableProvider()
    stale.lastSeenAt = Date(timeIntervalSince1970: 1)
    stale.staleAfter = Date(timeIntervalSince1970: 2).timeIntervalSince1970
    runtime.recordTmuxTerminalContextProvider(stale, for: paneID)
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    let result = await runtime.moveTmuxPane(
      paneID: paneID,
      direction: .right,
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .handledMovement)
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands.first?.commandName, "list-clients")
    let selectPaneCommand = commands.first { $0.commandName == "select-pane" }
    XCTAssertEqual(selectPaneCommand?.argv.suffix(3), ["select-pane", "-t", "%7"])
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneID, "%7")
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
    let openResult = runtime.actionDispatcher.dispatch(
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
      sshTerminalContext: SSHTerminalPaneContext(hostIntent: SSHHostIntent(rawHost: "prod")),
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
    XCTAssertTrue(Self.paletteRowIDs(runtime).contains("tmux-window:@5:\(paneID.rawValue)"))
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneCWD,
      "/repo"
    )
    let commands = await runner.commandSnapshot()
    XCTAssertTrue(Self.containsTmuxRefreshCommandSequence(commands.map(\.commandName)))
  }

  func testCopyActionContextRefreshesTmuxContextBeforeFormatting() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        activePaneCWD: "/fresh-copy",
        listedPaneCWD: "/fresh-copy"
      )
    )
    let copiedText = CopiedTextRecorder()
    let runtime = try RuntimeLaunchBootstrapTests.runtime(
      copyToPasteboard: { copiedText.record($0) },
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
    var stale = Self.availableProvider()
    stale.activePaneCWD = "/old-copy"
    stale.lastSeenAt = Date(timeIntervalSince1970: 1)
    stale.staleAfter = Date(timeIntervalSince1970: 2).timeIntervalSince1970
    runtime.recordTmuxTerminalContextProvider(stale, for: paneID)
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "diagnostics.copy_action_context"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(
      result, .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context")))
    let value = try await copiedText.waitForValue()
    XCTAssertTrue(value.contains("current_path=/fresh-copy"))
    XCTAssertFalse(value.contains("current_path=/old-copy"))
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
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status,
      .available
    )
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
      runtime.terminalContextProviderSnapshot().nvimProvider(for: paneID).instanceID, "nvim-1")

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
      ["list-clients", "display-message", "list-windows", "list-panes", "list-panes"])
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
      now: Date(timeIntervalSinceReferenceDate: 1_020))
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

  func testRuntimeRefusesStaleProviderBeforeRunningTmux() async throws {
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
    XCTAssertEqual(commands, [])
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
    runtime.commandPaletteController.updateQuery("logs")
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()
    await runner.setError(.serverMissing)

    runtime.commandPaletteController.runSelected()

    await runtime.waitForPendingTmuxWork()
    XCTAssertTrue(runtime.commandPaletteController.isOpen)
  }

  func testAsyncTmuxFailureAfterProviderCleanupDoesNotReopenCapturedPaletteRows() async throws {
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
    runtime.commandPaletteController.updateQuery("logs")
    await runtime.waitForPendingTmuxWork()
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
    XCTAssertTrue(Self.paletteRowIDs(runtime).contains("tmux-session:$1:\(paneID.rawValue)"))

    runtime.commandPaletteController.updateQuery("logs")
    XCTAssertTrue(Self.paletteRowIDs(runtime).contains("tmux-window:@5:\(paneID.rawValue)"))

    runtime.commandPaletteController.updateQuery("%3")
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
      provider.staleAfter = clock.now().addingTimeInterval(0.05).timeIntervalSince1970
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
      XCTAssertEqual(
        Self.selectedPaletteRowID(runtime), testCase.rowID(paneID), testCase.commandName)
      clock.advance(by: 1)
      XCTAssertTrue(
        runtime.refreshTmuxIdentityHint(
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
    provider.staleAfter = clock.now().addingTimeInterval(0.05).timeIntervalSince1970
    runtime.recordTmuxTerminalContextProvider(provider, for: paneID)
    runtime.commandPaletteController.open(context: runtime.currentActionContext())
    runtime.commandPaletteController.updateQuery("logs")
    XCTAssertEqual(Self.selectedPaletteRowID(runtime), "tmux-window:@5:\(paneID.rawValue)")
    clock.advance(by: 1)
    XCTAssertTrue(
      runtime.refreshTmuxIdentityHint(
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

  func testSSHPanesAreSkipped() async throws {
    let runner = RecordingTmuxCommandRunner()
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let sshPane = PaneContentRecord(
      id: paneID,
      displayIndex: 1,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(hostIntent: SSHHostIntent(rawHost: "prod")),
      fallbackTitle: "ssh prod"
    )
    _ = runtime.workspaceTabStore.replacePaneContent(paneID, with: sshPane, in: tabID)

    await runtime.refreshFocusedTmuxTerminalContext(
      now: Date(timeIntervalSinceReferenceDate: 1_001))

    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status, .notApplicable)
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands, [])
  }

  func testWorkspaceTabCloseRemovesTmuxStateForClosedTabPane() throws {
    let runtime = try RuntimeLaunchBootstrapTests.tmuxRuntime()
    let initialTabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let createResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext()
    )
    XCTAssertEqual(
      createResult, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    let closingTab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let closingTabID = closingTab.id
    XCTAssertNotEqual(closingTabID, initialTabID)
    let terminalPaneIDs = closingTab.paneContents
      .filter(\.kind.isTerminalLike)
      .map(\.id)
    XCTAssertEqual(terminalPaneIDs.count, 1)

    for (offset, terminalPaneID) in terminalPaneIDs.enumerated() {
      XCTAssertTrue(
        runtime.recordTmuxIdentityHint(
          Self.identityHint(
            tabID: closingTabID,
            paneID: terminalPaneID,
            tmuxPaneID: "%\(offset + 3)",
            observedAt: Date(timeIntervalSinceReferenceDate: 1_000 + TimeInterval(offset))
          ),
          instanceID: "tmux-close-\(offset)"
        )
      )
      runtime.recordTmuxTerminalContextProvider(Self.availableProvider(), for: terminalPaneID)
      XCTAssertNotNil(runtime.tmuxIdentityHint(for: terminalPaneID))
      XCTAssertEqual(
        runtime.terminalContextProviderSnapshot().tmuxProvider(for: terminalPaneID).status,
        .available
      )
    }

    let closeResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace_tab.close",
        payload: ["workspace_tab_id": .string(closingTabID.rawValue)]
      ),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(closeResult, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close")))
    XCTAssertFalse(runtime.workspaceTabStore.tabs.contains { $0.id == closingTabID })
    for terminalPaneID in terminalPaneIDs {
      XCTAssertNil(runtime.tmuxIdentityHint(for: terminalPaneID))
      XCTAssertEqual(
        runtime.terminalContextProviderSnapshot().tmuxProvider(for: terminalPaneID).status,
        .notRegistered
      )
    }
  }

  func testFocusedPaneCloseWithoutPayloadRemovesTmuxStateForClosedPane() throws {
    let runtime = try RuntimeLaunchBootstrapTests.tmuxRuntime()
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let initialPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: initialPaneID), .succeeded)
    let focusedPaneID = try XCTUnwrap(runtime.currentActionContext().commandDeliveryTargetPane?.id)
    let survivorPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id != focusedPaneID }?.id
    )

    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(
          tabID: tabID,
          paneID: focusedPaneID,
          tmuxPaneID: "%3",
          observedAt: Date(timeIntervalSinceReferenceDate: 1_000)
        ),
        instanceID: "tmux-focused-close"
      )
    )
    runtime.recordTmuxTerminalContextProvider(Self.availableProvider(), for: focusedPaneID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(
          tabID: tabID,
          paneID: survivorPaneID,
          tmuxPaneID: "%4",
          observedAt: Date(timeIntervalSinceReferenceDate: 1_001)
        ),
        instanceID: "tmux-survivor"
      )
    )
    runtime.recordTmuxTerminalContextProvider(Self.availableProvider(), for: survivorPaneID)

    let closeResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.close"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(closeResult, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
    XCTAssertNil(runtime.tmuxIdentityHint(for: focusedPaneID))
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: focusedPaneID).status,
      .notRegistered
    )
    XCTAssertNotNil(runtime.tmuxIdentityHint(for: survivorPaneID))
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: survivorPaneID).status,
      .available
    )
  }

  func testProcessExitClosePaneRemovesTmuxStateForExitedPane() throws {
    let runtime = try RuntimeLaunchBootstrapTests.tmuxRuntime()
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let initialPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: initialPaneID), .succeeded)
    let exitedPaneID = try XCTUnwrap(runtime.currentActionContext().commandDeliveryTargetPane?.id)
    let survivorPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id != exitedPaneID }?.id
    )
    Self.recordAvailableTmuxState(
      runtime,
      tabID: tabID,
      paneID: exitedPaneID,
      tmuxPaneID: "%3",
      instanceID: "tmux-exited-pane"
    )
    Self.recordAvailableTmuxState(
      runtime,
      tabID: tabID,
      paneID: survivorPaneID,
      tmuxPaneID: "%4",
      instanceID: "tmux-survivor-pane"
    )

    runtime.terminalProcessDidExit(exitedPaneID, status: .exited(code: 0))

    XCTAssertNil(runtime.tmuxIdentityHint(for: exitedPaneID))
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: exitedPaneID).status,
      .notRegistered
    )
    XCTAssertNotNil(runtime.tmuxIdentityHint(for: survivorPaneID))
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: survivorPaneID).status,
      .available
    )
  }

  func testProcessExitCloseTabRemovesTmuxStateForClosedTabPanes() throws {
    let runtime = try RuntimeLaunchBootstrapTests.runtime(lastPaneExitPolicy: .closeWorkspaceTab)
    let initialTabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let createResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext()
    )
    XCTAssertEqual(
      createResult, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    let closingTab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let closingTabID = closingTab.id
    XCTAssertNotEqual(closingTabID, initialTabID)
    let terminalPaneIDs = closingTab.paneContents
      .filter(\.kind.isTerminalLike)
      .map(\.id)
    XCTAssertEqual(terminalPaneIDs.count, 1)
    for (offset, terminalPaneID) in terminalPaneIDs.enumerated() {
      Self.recordAvailableTmuxState(
        runtime,
        tabID: closingTabID,
        paneID: terminalPaneID,
        tmuxPaneID: "%\(offset + 3)",
        instanceID: "tmux-process-exit-tab-\(offset)"
      )
    }

    runtime.terminalProcessDidExit(terminalPaneIDs[0], status: .exited(code: 0))

    XCTAssertFalse(runtime.workspaceTabStore.tabs.contains { $0.id == closingTabID })
    for terminalPaneID in terminalPaneIDs {
      XCTAssertNil(runtime.tmuxIdentityHint(for: terminalPaneID))
      XCTAssertEqual(
        runtime.terminalContextProviderSnapshot().tmuxProvider(for: terminalPaneID).status,
        .notRegistered
      )
    }
  }

  func testProcessExitReplaceTerminalRemovesTmuxStateForOldPane() throws {
    let runtime = try RuntimeLaunchBootstrapTests.tmuxRuntime()
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let exitedPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    Self.recordAvailableTmuxState(
      runtime,
      tabID: tabID,
      paneID: exitedPaneID,
      tmuxPaneID: "%3",
      instanceID: "tmux-replaced-pane"
    )

    runtime.terminalProcessDidExit(exitedPaneID, status: .exited(code: 0))

    let replacementPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertNotEqual(replacementPaneID, exitedPaneID)
    XCTAssertNil(runtime.tmuxIdentityHint(for: exitedPaneID))
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: exitedPaneID).status,
      .notRegistered
    )
  }

  func testRuntimeRecordsAndRemovesTmuxIdentityHintsWithoutRecordingActivePaneCWD() throws {
    let runtime = try RuntimeLaunchBootstrapTests.tmuxRuntime()
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let observedAt = Date(timeIntervalSinceReferenceDate: 1_000)

    let hint = TmuxTerminalIdentityHint(
      workspaceTabID: tabID,
      paneContentID: paneID,
      socketPath: "/private/tmp/tmux-501/default",
      socketName: "default",
      tmuxPaneID: "%3",
      serverPID: 12345,
      focusedTerminalProofSource: "pane_tty",
      focusedTerminalProofValue: "/dev/ttys001",
      observedAt: observedAt
    )

    XCTAssertTrue(runtime.recordTmuxIdentityHint(hint, instanceID: "tmux-1"))
    XCTAssertEqual(runtime.tmuxIdentityHint(for: paneID), hint)
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status,
      .notRegistered
    )

    XCTAssertTrue(
      runtime.refreshTmuxIdentityHint(instanceID: "tmux-1", observedAt: observedAt, for: paneID))
    XCTAssertFalse(
      runtime.refreshTmuxIdentityHint(instanceID: "other-tmux", observedAt: observedAt, for: paneID)
    )
    XCTAssertTrue(runtime.unregisterTmuxIdentityHint(instanceID: "tmux-1", for: paneID))
    XCTAssertNil(runtime.tmuxIdentityHint(for: paneID))
  }

  private static func identityHint(
    tabID: WorkspaceTabID,
    paneID: PaneContentID,
    socketPath: String? = "/private/tmp/tmux-501/default",
    socketName: String? = nil,
    tmuxPaneID: String? = "%3",
    focusedTerminalProofSource: String? = "pane_tty",
    focusedTerminalProofValue: String? = "/dev/ttys001",
    observedAt: Date
  ) -> TmuxTerminalIdentityHint {
    TmuxTerminalIdentityHint(
      workspaceTabID: tabID,
      paneContentID: paneID,
      socketPath: socketPath,
      socketName: socketName,
      tmuxPaneID: tmuxPaneID,
      serverPID: 12345,
      focusedTerminalProofSource: focusedTerminalProofSource,
      focusedTerminalProofValue: focusedTerminalProofValue,
      observedAt: observedAt
    )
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

  private static func paletteRowIDs(_ runtime: IbudoRuntime) -> [String] {
    runtime.commandPaletteController.results.sections.flatMap(\.rows).map(\.id)
  }

  private static func selectedPaletteRowID(_ runtime: IbudoRuntime) -> String? {
    let rows = runtime.commandPaletteController.results.sections.flatMap(\.rows)
    let index = runtime.commandPaletteController.selectedIndex
    guard rows.indices.contains(index) else {
      return nil
    }
    return rows[index].id
  }

  private static let tmuxRefreshCommandNames: [String?] = [
    "list-clients",
    "display-message",
    "list-sessions",
    "list-windows",
    "list-panes",
    "list-panes",
  ]

  private static func containsTmuxRefreshCommandSequence(_ commandNames: [String?]) -> Bool {
    guard commandNames.count >= tmuxRefreshCommandNames.count else {
      return false
    }
    return commandNames.indices.contains { start in
      let end = start + tmuxRefreshCommandNames.count
      guard end <= commandNames.endIndex else {
        return false
      }
      return Array(commandNames[start..<end]) == tmuxRefreshCommandNames
    }
  }

  private static func availableProvider(
    socketPath: String? = "/private/tmp/tmux-501/default"
  ) -> TmuxTerminalContextProviderSnapshot {
    TmuxTerminalContextProviderSnapshot(
      status: .available,
      socketPath: socketPath,
      activeSessionID: "$1",
      activeWindowID: "@2",
      activePaneID: "%3",
      selectableSessions: [
        TmuxSessionSnapshot(id: "$1", name: "main", isActive: true),
        TmuxSessionSnapshot(id: "$2", name: "other", isActive: false),
      ],
      selectableWindows: [
        TmuxWindowSnapshot(sessionID: "$1", id: "@2", index: 0, name: "editor", isActive: true),
        TmuxWindowSnapshot(sessionID: "$1", id: "@5", index: 1, name: "logs", isActive: false),
        TmuxWindowSnapshot(sessionID: "$2", id: "@9", index: 0, name: "other", isActive: true),
      ],
      selectablePanes: [
        TmuxPaneSnapshot(sessionID: "$1", windowID: "@2", id: "%3", index: 0, isActive: true),
        TmuxPaneSnapshot(sessionID: "$1", windowID: "@4", id: "%8", index: 1, isActive: false),
      ],
      clientIdentity: TmuxClientSnapshot(
        socketPath: socketPath,
        clientTarget: "client-1",
        sessionID: "$1",
        windowID: "@2",
        paneID: "%3",
        proofSource: "pane_tty",
        proofValue: "/dev/ttys001"
      ),
      lastSeenAt: Date(),
      staleAfter: Date().addingTimeInterval(30).timeIntervalSince1970,
      tmuxCapabilities: [.selectSession, .selectWindow, .selectPane],
      capabilities: [.reportActivePane, .reportLocalCWD]
    )
  }

  private static func recordAvailableTmuxState(
    _ runtime: IbudoRuntime,
    tabID: WorkspaceTabID,
    paneID: PaneContentID,
    tmuxPaneID: String,
    instanceID: String
  ) {
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(
          tabID: tabID,
          paneID: paneID,
          tmuxPaneID: tmuxPaneID,
          observedAt: Date(timeIntervalSinceReferenceDate: 1_000)
        ),
        instanceID: instanceID
      )
    )
    runtime.recordTmuxTerminalContextProvider(Self.availableProvider(), for: paneID)
    XCTAssertNotNil(runtime.tmuxIdentityHint(for: paneID))
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status,
      .available
    )
  }
}

extension ActionDispatchResult {
  fileprivate var failureDiagnosticCode: String? {
    guard case .failed(let failure) = self else {
      return nil
    }
    return failure.diagnostic.diagnosticCode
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

extension RuntimeLaunchBootstrapTests {
  fileprivate static func tmuxRuntime() throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: migratedDatabase(),
      runtimeTraceRecorder: testTraceRecorder(),
      copyToPasteboard: { _ in }
    )
  }

  fileprivate static func runtime(lastPaneExitPolicy: TerminalLastPaneExitPolicy) throws
    -> IbudoRuntime
  {
    var config = IbudoConfig.defaults
    config.terminal.whenLastPaneExits = lastPaneExitPolicy
    return try RuntimeLaunchBootstrap.runtime(
      configuration: ConfigurationBootstrapResult(
        config: config,
        keymap: .defaults,
        paths: ConfigurationPaths(
          configURL: URL(fileURLWithPath: "/tmp/ibudo-runtime-tmux-config/config.toml"),
          keymapURL: URL(fileURLWithPath: "/tmp/ibudo-runtime-tmux-config/keymap.toml")
        ),
        createdFiles: [],
        configState: .loaded,
        keymapState: .loaded,
        diagnostics: []
      ),
      database: migratedDatabase(),
      runtimeTraceRecorder: testTraceRecorder(),
      copyToPasteboard: { _ in }
    )
  }

  fileprivate static func runtime(tmuxCommandRunner: any TmuxCommandRunning) throws -> IbudoRuntime
  {
    try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: migratedDatabase(),
      runtimeTraceRecorder: testTraceRecorder(),
      copyToPasteboard: { _ in },
      tmuxCommandRunner: tmuxCommandRunner
    )
  }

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

  fileprivate static func runtime(
    copyToPasteboard: @escaping @Sendable (String) -> Void,
    tmuxCommandRunner: any TmuxCommandRunning
  ) throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: migratedDatabase(),
      runtimeTraceRecorder: testTraceRecorder(),
      copyToPasteboard: copyToPasteboard,
      tmuxCommandRunner: tmuxCommandRunner
    )
  }

  fileprivate static func runtimeWithSplitSurface(
    tmuxCommandRunner: any TmuxCommandRunning
  ) throws -> (runtime: IbudoRuntime, surface: BonsplitWorkspaceTabSurface) {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: migratedDatabase(),
      runtimeTraceRecorder: testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      tmuxCommandRunner: tmuxCommandRunner
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      onPaneContentClosed: { paneID in
        runtime.removeTerminalContextProviders(for: paneID)
      }
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let rootPaneID = try XCTUnwrap(surface.controller.focusedPaneId)
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    surface.controller.focusPane(rootPaneID)
    return (runtime, surface)
  }
}

private final class CopiedTextRecorder: @unchecked Sendable {
  private struct Waiter {
    let continuation: CheckedContinuation<String, any Error>
    let timeoutTask: Task<Void, Never>
  }

  private let lock = NSLock()
  private var recordedValue: String?
  private var waiters: [UUID: Waiter] = [:]
  private var cancelledWaiterIDs: Set<UUID> = []
  private var timedOutWaiterIDs: Set<UUID> = []

  var value: String? {
    lock.lock()
    defer { lock.unlock() }
    return recordedValue
  }

  func record(_ text: String) {
    lock.lock()
    recordedValue = text
    let currentWaiters = Array(waiters.values)
    waiters.removeAll()
    lock.unlock()
    for waiter in currentWaiters {
      waiter.timeoutTask.cancel()
      waiter.continuation.resume(returning: text)
    }
  }

  func waitForValue(timeout: TimeInterval = 1) async throws -> String {
    let waiterID = UUID()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<String, any Error>) in
        let timeoutTask = Task.detached { [weak self] in
          try? await Task.sleep(for: .seconds(timeout))
          guard !Task.isCancelled else {
            return
          }
          self?.timeoutWaiter(waiterID)
        }
        lock.lock()
        if let recordedValue {
          lock.unlock()
          timeoutTask.cancel()
          continuation.resume(returning: recordedValue)
        } else if cancelledWaiterIDs.remove(waiterID) != nil {
          lock.unlock()
          timeoutTask.cancel()
          continuation.resume(throwing: CancellationError())
        } else if timedOutWaiterIDs.remove(waiterID) != nil {
          lock.unlock()
          timeoutTask.cancel()
          continuation.resume(
            throwing: DeterministicTmuxTestWaitError.timedOut("copied action context"))
        } else {
          waiters[waiterID] = Waiter(
            continuation: continuation,
            timeoutTask: timeoutTask
          )
          lock.unlock()
        }
      }
    } onCancel: {
      self.cancelWaiter(waiterID)
    }
  }

  private func timeoutWaiter(_ waiterID: UUID) {
    lock.lock()
    guard let waiter = waiters.removeValue(forKey: waiterID) else {
      timedOutWaiterIDs.insert(waiterID)
      lock.unlock()
      return
    }
    lock.unlock()
    waiter.continuation.resume(
      throwing: DeterministicTmuxTestWaitError.timedOut("copied action context"))
  }

  private func cancelWaiter(_ waiterID: UUID) {
    lock.lock()
    guard let waiter = waiters.removeValue(forKey: waiterID) else {
      cancelledWaiterIDs.insert(waiterID)
      lock.unlock()
      return
    }
    lock.unlock()
    waiter.timeoutTask.cancel()
    waiter.continuation.resume(throwing: CancellationError())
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

actor RecordingTmuxCommandRunner: TmuxCommandRunning {
  private struct Waiter {
    let continuation: CheckedContinuation<Void, any Error>
    let timeoutTask: Task<Void, Never>
  }

  var outputs = RecordingTmuxOutputs.available(socketPath: "/private/tmp/tmux-501/default")
  var error: TmuxCommandExecutionError?
  var selectPaneError: TmuxCommandExecutionError?
  private(set) var commands: [RecordingTmuxCommand] = []
  private var suspendAllCommands = false
  private var suspendedCommandNames: Set<String> = []
  private var releasedCommandNames: Set<String> = []
  private var enteredCommandNames: Set<String> = []
  private var commandEntryWaiters: [String: [UUID: Waiter]] = [:]
  private var commandReleaseWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

  func setOutputs(_ outputs: RecordingTmuxOutputs) {
    self.outputs = outputs
  }

  func setError(_ error: TmuxCommandExecutionError?) {
    self.error = error
  }

  func setSelectPaneError(_ error: TmuxCommandExecutionError?) {
    selectPaneError = error
  }

  func suspendNextCommand(named commandName: String) {
    releasedCommandNames.remove(commandName)
    suspendedCommandNames.insert(commandName)
  }

  func setCommandDelay(nanoseconds: UInt64) {
    suspendAllCommands = nanoseconds > 0
    guard !suspendAllCommands else {
      return
    }
    let waiters = commandReleaseWaiters.values.flatMap { $0 }
    commandReleaseWaiters.removeAll()
    for waiter in waiters {
      waiter.resume()
    }
  }

  func commandSnapshot() -> [RecordingTmuxCommand] {
    commands
  }

  func resetCommands() {
    commands = []
    enteredCommandNames = []
  }

  func waitForCommandEntry(named commandName: String, timeout: TimeInterval = 10) async throws {
    if enteredCommandNames.contains(commandName) {
      return
    }
    let waiterID = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        let timeoutTask = commandWaitTimeoutTask(
          commandName: commandName,
          waiterID: waiterID,
          timeout: timeout
        )
        commandEntryWaiters[commandName, default: [:]][waiterID] = Waiter(
          continuation: continuation,
          timeoutTask: timeoutTask
        )
      }
    } onCancel: {
      Task {
        await self.cancelCommandWait(
          commandName: commandName,
          waiterID: waiterID
        )
      }
    }
  }

  func waitForCommand(named commandName: String) async throws {
    try await waitForCommandEntry(named: commandName)
  }

  func releaseCommand(named commandName: String) {
    let wasArmed = suspendedCommandNames.remove(commandName) != nil
    let waiters = commandReleaseWaiters.removeValue(forKey: commandName) ?? []
    if waiters.isEmpty, !wasArmed {
      releasedCommandNames.insert(commandName)
    }
    for waiter in waiters {
      waiter.resume()
    }
  }

  func run(_ request: TmuxCommandRequest) async -> TmuxCommandResult {
    let command = RecordingTmuxCommand(request: request)
    commands.append(command)
    if let commandName = command.commandName {
      enteredCommandNames.insert(commandName)
      let entryWaiters =
        commandEntryWaiters.removeValue(forKey: commandName).map { Array($0.values) } ?? []
      for waiter in entryWaiters {
        waiter.timeoutTask.cancel()
        waiter.continuation.resume()
      }
      if suspendedCommandNames.remove(commandName) != nil || suspendAllCommands {
        await withCheckedContinuation { continuation in
          if releasedCommandNames.remove(commandName) != nil {
            continuation.resume()
          } else {
            commandReleaseWaiters[commandName, default: []].append(continuation)
          }
        }
      }
    }
    if let error {
      return .failure(error)
    }
    if request.argv.contains("select-pane"), let selectPaneError {
      return .failure(selectPaneError)
    }
    if request.argv.contains("select-window"), let target = target(in: request.argv) {
      outputs.clientWindowID = target
    }
    if request.argv.contains("select-pane") {
      let directionFlag = directionFlag(in: request.argv)
      if let directionFlag {
        outputs.movePane(from: target(in: request.argv), directionFlag: directionFlag)
      } else if let target = target(in: request.argv) {
        outputs.clientPaneID = target
      }
    }
    return .success(outputs.output(for: request.argv))
  }

  private func commandWaitTimeoutTask(
    commandName: String,
    waiterID: UUID,
    timeout: TimeInterval
  ) -> Task<Void, Never> {
    Task.detached { [weak self] in
      try? await Task.sleep(for: .seconds(timeout))
      guard !Task.isCancelled else {
        return
      }
      await self?.timeoutCommandWait(
        commandName: commandName,
        waiterID: waiterID
      )
    }
  }

  private func timeoutCommandWait(
    commandName: String,
    waiterID: UUID
  ) {
    let waiter = removeCommandWaiter(commandName: commandName, waiterID: waiterID)
    guard let waiter else {
      return
    }
    releaseCommand(named: commandName)
    waiter.continuation.resume(
      throwing: DeterministicTmuxTestWaitError.timedOut(
        "tmux command entry: \(commandName)"
      ))
  }

  private func cancelCommandWait(
    commandName: String,
    waiterID: UUID
  ) {
    let waiter = removeCommandWaiter(commandName: commandName, waiterID: waiterID)
    guard let waiter else {
      return
    }
    waiter.timeoutTask.cancel()
    releaseCommand(named: commandName)
    waiter.continuation.resume(throwing: CancellationError())
  }

  private func removeCommandWaiter(
    commandName: String,
    waiterID: UUID
  ) -> Waiter? {
    commandEntryWaiters[commandName]?.removeValue(forKey: waiterID)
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

private enum DeterministicTmuxTestWaitError: Error {
  case timedOut(String)
  case missingResult(String)
}

struct RecordingTmuxCommand: Equatable {
  var argv: [String]
  var selector: RecordingTmuxSelector?
  var commandName: String?
  var target: String?
  var clientTarget: String?

  init(request: TmuxCommandRequest) {
    argv = request.argv
    if let index = argv.firstIndex(of: "-S"), argv.indices.contains(index + 1) {
      selector = .socketPath(argv[index + 1])
    } else if let index = argv.firstIndex(of: "-L"), argv.indices.contains(index + 1) {
      selector = .socketName(argv[index + 1])
    }
    commandName =
      ["display-message", "list-sessions", "list-windows", "list-panes", "list-clients"]
      .first { argv.contains($0) }
      ?? ["switch-client", "select-window", "select-pane"].first { argv.contains($0) }
    if let index = argv.firstIndex(of: "-t"), argv.indices.contains(index + 1) {
      target = argv[index + 1]
    }
    if let index = argv.firstIndex(of: "-c"), argv.indices.contains(index + 1) {
      clientTarget = argv[index + 1]
    }
  }
}

enum RecordingTmuxSelector: Equatable {
  case socketPath(String)
  case socketName(String)
}

struct RecordingTmuxOutputs {
  var socketPath: String
  var clients: [String]
  var clientRows: [String]?
  var clientSessionID = "$1"
  var clientWindowID = "@2"
  var clientPaneID = "%3"
  var clientTarget = "client-1"
  var helperPaneID = "%3"
  var extraActiveWindowPaneID: String?
  var proofValuesByPaneID: [String: String]?
  var activePaneCWD = "/repo"
  var listedPaneCWD = "/repo"
  var staleDisplayPaneAfterMove = false
  var isZoomed = false
  var parseFailure = false

  static func available(
    socketPath: String,
    clients: [String] = ["pane_tty\u{1F}/dev/ttys001"],
    clientRows: [String]? = nil,
    clientSessionID: String = "$1",
    clientWindowID: String = "@2",
    clientPaneID: String = "%3",
    clientTarget: String = "client-1",
    helperPaneID: String = "%3",
    extraActiveWindowPaneID: String? = nil,
    proofValuesByPaneID: [String: String]? = nil,
    activePaneCWD: String = "/repo",
    listedPaneCWD: String = "/repo",
    staleDisplayPaneAfterMove: Bool = false,
    isZoomed: Bool = false
  ) -> RecordingTmuxOutputs {
    RecordingTmuxOutputs(
      socketPath: socketPath,
      clients: clients,
      clientRows: clientRows,
      clientSessionID: clientSessionID,
      clientWindowID: clientWindowID,
      clientPaneID: clientPaneID,
      clientTarget: clientTarget,
      helperPaneID: helperPaneID,
      extraActiveWindowPaneID: extraActiveWindowPaneID,
      proofValuesByPaneID: proofValuesByPaneID,
      activePaneCWD: activePaneCWD,
      listedPaneCWD: listedPaneCWD,
      staleDisplayPaneAfterMove: staleDisplayPaneAfterMove,
      isZoomed: isZoomed
    )
  }

  private var displayPaneID: String {
    staleDisplayPaneAfterMove ? "%3" : clientPaneID
  }

  static func parseFailure(socketPath: String) -> RecordingTmuxOutputs {
    RecordingTmuxOutputs(socketPath: socketPath, clients: [], parseFailure: true)
  }

  func output(for argv: [String]) -> String {
    if parseFailure {
      return "malformed\n"
    }
    if argv.contains("display-message") {
      let target = target(in: argv)
      if !staleDisplayPaneAfterMove, target == helperPaneID, helperPaneID != clientPaneID {
        return paneRow(
          sessionID: "$9", windowID: "@9", paneID: helperPaneID, cwd: "/helper", isActive: true)
      }
      return paneRow(
        sessionID: clientSessionID,
        windowID: clientWindowID,
        paneID: displayPaneID,
        cwd: activePaneCWD,
        isActive: true
      )
    }
    if argv.contains("list-sessions") {
      return "$1\u{1F}main\u{1F}1\u{1F}1\n$2\u{1F}other\u{1F}0\u{1F}0\n"
    }
    if argv.contains("list-windows") {
      return
        "$1\u{1F}@2\u{1F}0\u{1F}editor\u{1F}1\n$1\u{1F}@5\u{1F}1\u{1F}logs\u{1F}0\n$2\u{1F}@9\u{1F}0\u{1F}other\u{1F}1\n"
    }
    if argv.contains("list-panes") {
      if argv.contains(where: { $0.contains("#{pane_left}") }) {
        var rows = [
          activeWindowPaneRow(
            windowID: clientWindowID,
            paneID: "%3",
            left: 0,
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
              windowID: clientWindowID,
              paneID: extraActiveWindowPaneID,
              left: 80,
              top: 0,
              width: 80,
              height: 24,
              isActive: clientPaneID == extraActiveWindowPaneID,
              isZoomed: isZoomed
            )
          )
        }
        return rows.joined(separator: "\n") + "\n"
      }
      var rows = [
        paneRow(
          sessionID: "$1",
          windowID: clientWindowID,
          paneID: clientPaneID,
          cwd: listedPaneCWD,
          isActive: true
        )
      ]
      if let extraActiveWindowPaneID, extraActiveWindowPaneID != clientPaneID {
        rows.append(
          paneRow(
            sessionID: "$1",
            windowID: clientWindowID,
            paneID: extraActiveWindowPaneID,
            cwd: "/repo/extra",
            isActive: false
          )
        )
      }
      rows.append(
        contentsOf: [
          paneRow(
            sessionID: "$1", windowID: "@4", paneID: "%8", cwd: "/repo/other", isActive: false),
          paneRow(sessionID: "$2", windowID: "@9", paneID: "%9", cwd: "/elsewhere", isActive: true),
        ]
      )
      return rows.joined(separator: "\n") + "\n"
    }
    if argv.contains("list-clients") {
      if let clientRows {
        return clientRows.joined(separator: "\n") + (clientRows.isEmpty ? "" : "\n")
      }
      let renderedClients =
        proofValuesByPaneID.map {
          ["pane_tty\u{1F}\($0[clientPaneID] ?? "")"]
        } ?? clients
      return renderedClients.map { client in
        let parts = client.components(separatedBy: "\u{1F}")
        return
          "\(socketPath)\u{1F}default\u{1F}\(clientTarget)\u{1F}\(clientSessionID)\u{1F}\(clientWindowID)\u{1F}\(clientPaneID)\u{1F}\(parts[0])\u{1F}\(parts[1])"
      }.joined(separator: "\n") + (renderedClients.isEmpty ? "" : "\n")
    }
    return ""
  }

  mutating func movePane(from target: String?, directionFlag: String) {
    guard let extraActiveWindowPaneID else {
      return
    }
    let sourcePaneID = target ?? clientPaneID
    switch directionFlag {
    case "-R" where sourcePaneID == helperPaneID:
      clientPaneID = extraActiveWindowPaneID
    case "-D" where sourcePaneID == helperPaneID:
      clientPaneID = extraActiveWindowPaneID
    case "-L" where sourcePaneID == extraActiveWindowPaneID:
      clientPaneID = helperPaneID
    case "-U" where sourcePaneID == extraActiveWindowPaneID:
      clientPaneID = helperPaneID
    default:
      break
    }
  }

  private func target(in argv: [String]) -> String? {
    guard let index = argv.firstIndex(of: "-t"), argv.indices.contains(index + 1) else {
      return nil
    }
    return argv[index + 1]
  }

  private func paneRow(
    sessionID: String,
    windowID: String,
    paneID: String,
    cwd: String,
    isActive: Bool
  ) -> String {
    "\(sessionID)\u{1F}\(windowID)\u{1F}\(paneID)\u{1F}0\u{1F}\(isActive ? "1" : "0")\u{1F}\(cwd)\u{1F}zsh\u{1F}4321\u{1F}editor"
  }

  private func activeWindowPaneRow(
    windowID: String,
    paneID: String,
    left: Int,
    top: Int,
    width: Int,
    height: Int,
    isActive: Bool,
    isZoomed: Bool
  ) -> String {
    "\(windowID)\u{1F}\(paneID)\u{1F}\(left)\u{1F}\(top)\u{1F}\(width)\u{1F}\(height)\u{1F}\(isActive ? "1" : "0")\u{1F}\(isZoomed ? "1" : "0")"
  }
}
