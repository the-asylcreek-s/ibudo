import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  /// The owner's open sends one command and leaves the pane and layout to the server's row.
  func testOpeningADiffSendsOneCommandAndCreatesNothingLocally() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let device = DiffOpenDevice()
    device.reply = .success(DiffOpenResult(paneID: "N1", slotID: "s1", reused: false))
    runtime.diffPaneOpenerOverride = device.opener()
    let panesBefore = runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id)
    let source = runtime.currentActionContext().selectedPane?.id

    dispatch("git.open_diff_pane", in: runtime)
    try await eventually { device.requests.count == 1 }
    try await Task.sleep(for: .milliseconds(400))

    XCTAssertEqual(device.steps, ["guard", "send"])
    let request = try XCTUnwrap(device.requests.first)
    XCTAssertEqual(request.sourcePaneID, source)
    XCTAssertEqual(request.context.capturedSource, .uncommitted)
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), panesBefore)
    XCTAssertTrue(device.focused.isEmpty)
  }
}
