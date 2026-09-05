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
    runtime.terminalMetadataCoordinator.handle(.workingDirectory(originalPath), for: paneID)
    XCTAssertTrue(runtime.recordTmuxIdentityHint(
      Self.identityHint(tabID: tabID, paneID: paneID, observedAt: Date()), instanceID: "tmux-1"))
    await runtime.refreshFocusedTmuxTerminalContext()
    await runtime.waitForPendingTmuxWork()
    await runner.resetCommands()
    await runner.setOutputs(.available(
      socketPath: "/private/tmp/tmux-501/default",
      activePaneCWD: changedPath, listedPaneCWD: changedPath))
    await runner.suspendNextCommand(named: "list-windows")
    runtime.terminalMetadataCoordinator.handle(.workingDirectory(changedPath), for: paneID)
    try await runner.waitForCommandEntry(named: "list-windows")
    await runner.setOutputs(.available(
      socketPath: "/private/tmp/tmux-501/default",
      activePaneCWD: originalPath, listedPaneCWD: originalPath))

    runtime.terminalMetadataCoordinator.handle(.workingDirectory(originalPath), for: paneID)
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

    runtime.terminalMetadataCoordinator.handle(.workingDirectory(changedPath), for: paneID)
    await runtime.waitForPendingTmuxWork()
    await runtime.reconcileFileTreeRuntimes()

    XCTAssertEqual(runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneCWD,
      changedPath)
    XCTAssertEqual(runtime.fileTreeRuntimeStore.model(for: tabID)?.state.rootContext?.rootPath,
      changedPath)
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands.filter { $0.commandName == "list-clients" }.count, 1)
    await runner.resetCommands()

    runtime.terminalMetadataCoordinator.handle(.workingDirectory(changedPath), for: paneID)
    await runtime.waitForPendingTmuxWork()

    let duplicateCommands = await runner.commandSnapshot()
    XCTAssertTrue(duplicateCommands.isEmpty)
  }

  func testRepeatedForwardedCWDRefreshesWhileTmuxProcessDirectoryStillDisagrees() async throws {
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
    runtime.terminalMetadataCoordinator.handle(.workingDirectory(changedPath), for: paneID)
    await runtime.waitForPendingTmuxWork()
    XCTAssertEqual(runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneCWD,
      originalPath)
    await runner.setOutputs(.available(
      socketPath: "/private/tmp/tmux-501/default",
      activePaneCWD: changedPath, listedPaneCWD: changedPath))

    runtime.terminalMetadataCoordinator.handle(.workingDirectory(changedPath), for: paneID)
    await runtime.waitForPendingTmuxWork()
    await runtime.reconcileFileTreeRuntimes()

    XCTAssertEqual(runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneCWD,
      changedPath)
    XCTAssertEqual(runtime.fileTreeRuntimeStore.model(for: tabID)?.state.rootContext?.rootPath,
      changedPath)
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands.filter { $0.commandName == "list-clients" }.count, 2)
    await runner.resetCommands()

    runtime.terminalMetadataCoordinator.handle(.workingDirectory(changedPath), for: paneID)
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

  func testUnchangedTmuxHeartbeatDoesNotRetargetFilesOrGit() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = root.resolvingSymlinksInPath().path
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(
      socketPath: "/private/tmp/tmux-501/default", activePaneCWD: path, listedPaneCWD: path))
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: RuntimeLaunchBootstrapTests.migratedDatabase(),
      runtimeTraceRecorder: RuntimeLaunchBootstrapTests.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in }, tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(runtime.recordTmuxIdentityHint(
      Self.identityHint(tabID: tabID, paneID: paneID, observedAt: Date()), instanceID: "tmux-1"))
    await runtime.refreshFocusedTmuxTerminalContext()
    await runtime.waitForPendingTmuxWork()
    await runtime.reconcileFileTreeRuntimes()
    await runtime.reconcileGitFocusedRepoRuntime()
    let fileModel = try XCTUnwrap(runtime.fileTreeRuntimeStore.model(for: tabID))
    XCTAssertEqual(fileModel.state.rootContext?.rootPath, path)
    let fileGeneration = fileModel.state.requestGeneration
    let providerGeneration = runtime.terminalContextProviderSnapshot().generation
    let baseline = lines.lines.count

    XCTAssertTrue(runtime.refreshTmuxIdentityHint(
      instanceID: "tmux-1", observedAt: Date(), for: paneID))
    await runtime.waitForPendingTmuxWork()
    await runtime.reconcileFileTreeRuntimes()
    await runtime.reconcileGitFocusedRepoRuntime()

    XCTAssertEqual(runtime.terminalContextProviderSnapshot().generation, providerGeneration)
    XCTAssertEqual(fileModel.state.requestGeneration, fileGeneration)
    let events = try lines.lines.dropFirst(baseline).map { line in
      try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
    }
    XCTAssertFalse(events.contains { $0["name"] as? String == "git.focused_repo.resolving" })
    XCTAssertFalse(events.contains { $0["name"] as? String == "file.tree.root_retargeted" })
  }

  func testPanelsDoNotLoadOuterShellRootWhileRefreshingExpiredTmuxContext() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = root.resolvingSymlinksInPath().path
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(.available(
      socketPath: "/private/tmp/tmux-501/default", activePaneCWD: path, listedPaneCWD: path))
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let now = Date()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: RuntimeLaunchBootstrapTests.migratedDatabase(),
      runtimeTraceRecorder: RuntimeLaunchBootstrapTests.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in }, tmuxCommandRunner: runner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(runtime.recordTmuxIdentityHint(
      Self.identityHint(tabID: tabID, paneID: paneID, observedAt: now), instanceID: "tmux-1"))
    await runtime.refreshFocusedTmuxTerminalContext()
    await runtime.waitForPendingTmuxWork()
    await runtime.reconcileFileTreeRuntimes()
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(runtime.fileTreeRuntimeStore.model(for: tabID)?.state.rootContext?.rootPath, path)
    let baseline = lines.lines.count
    XCTAssertTrue(runtime.terminalToolRuntimeCoordinator.terminalContextProviders.refreshTmuxIdentity(
      instanceID: "tmux-1", observedAt: Date().addingTimeInterval(-11), for: paneID))
    var expired = runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID)
    expired.lastSeenAt = Date().addingTimeInterval(-11)
    expired.staleAfter = Date().addingTimeInterval(-1).timeIntervalSince1970
    runtime.terminalToolRuntimeCoordinator.terminalContextProviders.recordTmuxProvider(expired, for: paneID)

    await runtime.reconcileFileTreeRuntimes()
    await runtime.reconcileGitFocusedRepoRuntime()
    await runtime.waitForPendingTmuxWork()

    let events = try lines.lines.dropFirst(baseline).map { line in
      try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
    }
    for event in events {
      let name = event["name"] as? String
      let attributes = event["attributes"] as? [String: Any] ?? [:]
      if name == "git.focused_repo.resolving" {
        XCTAssertEqual(attributes["cwd.path"] as? String, path)
      }
      if name == "file.tree.root_retargeted" || name == "file.tree.root_resolved" {
        XCTAssertEqual(attributes["root.path"] as? String, path)
      }
    }
    XCTAssertEqual(runtime.fileTreeRuntimeStore.model(for: tabID)?.state.rootContext?.rootPath, path)
  }
}
