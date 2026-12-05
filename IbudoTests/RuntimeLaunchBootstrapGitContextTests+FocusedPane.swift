import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  func testFocusingADiffOfTheSameFolderKeepsTheGitTarget() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(
      workspaceTabIDGenerator: .deterministic(prefix: "tab"), defaultTerminalCWD: repo.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let terminal = try resolvedContext(in: runtime)

    dispatch("git.open_diff_pane", in: runtime)
    let diffID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .diff }?.id)
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(runtime.currentActionContext().selectedPane?.id, diffID)

    let onDiff = try resolvedContext(in: runtime)
    XCTAssertEqual(onDiff.sourcePaneContentID, diffID)
    XCTAssertEqual(onDiff.requestID, terminal.requestID)
    XCTAssertEqual(onDiff.contextGeneration, terminal.contextGeneration)
    XCTAssertEqual(runtime.currentActionContext().repo?.sourcePaneContentID, diffID)

    try refocusLastTerminal(in: runtime)
    await runtime.reconcileGitFocusedRepoRuntime()
    let back = try resolvedContext(in: runtime)
    XCTAssertEqual(back.sourcePaneContentID, terminal.sourcePaneContentID)
    XCTAssertEqual(back.requestID, terminal.requestID)
    XCTAssertEqual(back.contextGeneration, terminal.contextGeneration)
    XCTAssertEqual(
      runtime.currentActionContext().repo?.sourcePaneContentID, terminal.sourcePaneContentID)
  }
}
