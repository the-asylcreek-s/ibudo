import Foundation
import IbudoCore
import IbudoDiagnostics
import XCTest

@MainActor
extension RuntimeLaunchBootstrapTmuxTests {
  func testForwardedCWDReturningToOriginalDuringQueryRefreshesAgain() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let changed = root.appendingPathComponent("changed")
    try FileManager.default.createDirectory(at: changed, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let originalPath = root.resolvingSymlinksInPath().path
    let changedPath = changed.resolvingSymlinksInPath().path
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(
      socketPath: "/private/tmp/tmux-501/default",
      activePaneCWD: originalPath, listedPaneCWD: originalPath))
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    runtime.terminalMetadataCoordinator.applyServerMetadata(.init(terminal: [
      paneID.rawValue: .init(cwd: originalPath),
    ]))
    XCTAssertTrue(runtime.recordTmuxIdentityHint(
      Self.identityHint(tabID: tabID, paneID: paneID, observedAt: Date()), instanceID: "tmux-1"))
    await runtime.refreshFocusedTmuxTerminalContext()
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()
    await runner.setOutputs(.available(
      socketPath: "/private/tmp/tmux-501/default",
      activePaneCWD: changedPath, listedPaneCWD: changedPath))
    await runner.suspendNextCommand(named: "list-windows")
    runtime.terminalMetadataCoordinator.applyServerMetadata(.init(terminal: [
      paneID.rawValue: .init(cwd: changedPath),
    ]))
    try await runner.waitForCommandEntry(named: "list-windows")
    await runner.setOutputs(.available(
      socketPath: "/private/tmp/tmux-501/default",
      activePaneCWD: originalPath, listedPaneCWD: originalPath))

    runtime.terminalMetadataCoordinator.applyServerMetadata(.init(terminal: [
      paneID.rawValue: .init(cwd: originalPath),
    ]))
    await runner.releaseCommand(named: "list-windows")
    await runtime.waitForPendingTmuxWork()

    XCTAssertEqual(runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneCWD,
      originalPath)
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands.filter { $0.commandName == "list-clients" }.count, 2)
  }

  func testCWDChangeHeartbeatsDuringQueryCoalesceIntoOneFollowUpRefresh() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default"))
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(runtime.recordTmuxIdentityHint(
      Self.identityHint(tabID: tabID, paneID: paneID, observedAt: Date()), instanceID: "tmux-1"))
    await runtime.refreshFocusedTmuxTerminalContext()
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()
    await runner.suspendNextCommand(named: "list-windows")
    XCTAssertTrue(runtime.refreshTmuxIdentityHint(
      instanceID: "tmux-1", observedAt: Date(), for: paneID))
    try await runner.waitForCommandEntry(named: "list-windows")
    await runner.setOutputs(.available(
      socketPath: "/private/tmp/tmux-501/default",
      activePaneCWD: "/changed-during-query", listedPaneCWD: "/changed-during-query"))

    for _ in 0..<3 {
      XCTAssertTrue(runtime.refreshTmuxIdentityHint(
        instanceID: "tmux-1", observedAt: Date(), for: paneID))
    }
    await runner.releaseCommand(named: "list-windows")
    await runtime.waitForPendingTmuxWork()

    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands.filter { $0.commandName == "list-clients" }.count, 2)
    XCTAssertEqual(runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneCWD,
      "/changed-during-query")
  }

  func testForwardedCWDRefreshesFreshTmuxContextAndIgnoresDuplicateReports() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let changed = root.appendingPathComponent("changed")
    try FileManager.default.createDirectory(at: changed, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let originalPath = root.resolvingSymlinksInPath().path
    let changedPath = changed.resolvingSymlinksInPath().path
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(
      socketPath: "/private/tmp/tmux-501/default",
      activePaneCWD: originalPath, listedPaneCWD: originalPath))
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(runtime.recordTmuxIdentityHint(
      Self.identityHint(tabID: tabID, paneID: paneID, observedAt: Date()), instanceID: "tmux-1"))
    await runtime.refreshFocusedTmuxTerminalContext()
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()
    await runner.setOutputs(.available(
      socketPath: "/private/tmp/tmux-501/default",
      activePaneCWD: changedPath, listedPaneCWD: changedPath))

    runtime.terminalMetadataCoordinator.applyServerMetadata(.init(terminal: [
      paneID.rawValue: .init(cwd: changedPath),
    ]))
    await runtime.waitForPendingTmuxWork()
    await runtime.reconcileFileTreeRuntimes()

    XCTAssertEqual(runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneCWD,
      changedPath)
    XCTAssertEqual(runtime.fileTreeRuntimeStore.model(for: tabID)?.state.rootContext?.rootPath,
      changedPath)
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands.filter { $0.commandName == "list-clients" }.count, 1)
    await runner.resetCommands()

    runtime.terminalMetadataCoordinator.applyServerMetadata(.init(terminal: [
      paneID.rawValue: .init(cwd: changedPath),
    ]))
    await runtime.waitForPendingTmuxWork()

    let duplicateCommands = await runner.commandSnapshot()
    XCTAssertTrue(duplicateCommands.isEmpty)
  }

  func testTmuxHeartbeatRefreshesCWDWithoutAnotherUserAction() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(socketPath: "/private/tmp/tmux-501/default"))
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(runtime.recordTmuxIdentityHint(
      Self.identityHint(tabID: tabID, paneID: paneID, observedAt: Date()), instanceID: "tmux-1"))
    await runtime.refreshFocusedTmuxTerminalContext()
    await runtime.waitForPendingTmuxWork()
    XCTAssertEqual(runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneCWD, "/repo")
    await runner.setOutputs(.available(
      socketPath: "/private/tmp/tmux-501/default",
      activePaneCWD: "/changed-by-shell", listedPaneCWD: "/changed-by-shell"))

    XCTAssertTrue(runtime.refreshTmuxIdentityHint(
      instanceID: "tmux-1", observedAt: Date(), for: paneID))
    await runtime.waitForPendingTmuxWork()

    XCTAssertEqual(runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneCWD,
      "/changed-by-shell")
  }


}
