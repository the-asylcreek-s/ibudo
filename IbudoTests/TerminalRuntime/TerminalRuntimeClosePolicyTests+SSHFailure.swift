import AppKit
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
extension TerminalRuntimeClosePolicyTests {
  func testSavedSSHFailureRetainsRendererAndEndedPaneForEveryLayoutPolicy() throws {
    for policy: TerminalLastPaneExitPolicy in [.newTerminal, .closeWorkspaceTab] {
      for split in [false, true] {
        let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
        let runtime = try Self.runtime(adapter: adapter, lastPaneExitPolicy: policy)
        let surface = try Self.selectedSurface(runtime)
        if split {
          XCTAssertNotNil(
            runtime.workspaceTabStore.splitTestPane(
              from: "pane-1", surface: surface,
              prepare: { runtime.terminalRuntimeBootstrap.prepare($0, in: $1) }))
        }
        try Self.prepareSavedSSHPane(in: runtime)
        adapter.emitSSHExecSucceeded("pane-1")
        let registry = runtime.terminalRuntimeRegistry
        let host = registry.hostView(for: "pane-1")
        let destroyedBeforeExit = adapter.destroyedPaneContentIDs
        let paneIDs = runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id)
        let report = TerminalProcessExitReport.ghosttyChildExited(
          code: 255, runtimeMilliseconds: 79000)

        adapter.emitProcessExit("pane-1", report: report)
        adapter.emitProcessExit("pane-1", report: report)
        adapter.emitProcessExit(
          "pane-1", report: .unknown(source: .ghosttyCloseWithoutExitMetadata))

        XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), paneIDs)
        XCTAssertEqual(adapter.destroyedPaneContentIDs, destroyedBeforeExit)
        XCTAssertTrue(registry.hostView(for: "pane-1") === host)
        XCTAssertEqual(registry.sshProcessSnapshot(for: "pane-1")?.state, .exited)
        XCTAssertEqual(registry.debugSnapshot(for: "pane-1")?.lastProcessExitStatus, report.status)
        let pane = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first)
        XCTAssertEqual(pane.sshTerminalContext?.processState, .exited)
        XCTAssertNil(pane.sshTerminalContext?.reportedRemoteCWD)
        try Self.assertRenderable("pane-1", in: surface)
      }
    }
  }

  private static func prepareSavedSSHPane(in runtime: IbudoRuntime) throws {
    let profile = try SSHProfile(
      displayName: "Saved SSH", address: "example.com", createdAt: Date(), updatedAt: Date())
    let pane = PaneContentRecord(
      id: "pane-1", displayIndex: 1, kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        launchIdentity: try SSHPaneLaunchIdentity(profile: profile)),
      fallbackTitle: "Saved SSH")
    runtime.terminalRuntimeRegistry.destroy("pane-1")
    _ = runtime.workspaceTabStore.replacePaneContent("pane-1", with: pane, in: "tab-1")
    runtime.terminalRuntimeBootstrap.prepare(pane, in: "tab-1")
  }
}
