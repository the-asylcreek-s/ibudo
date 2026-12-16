import Foundation
import IbudoCore
import XCTest

#if !IBUDO_COMPONENT_TESTS
@testable import Ibudo
#endif

/// The SSH palette searches the folder the terminal context prefers: nvim, tmux active pane,
/// then the shell-reported cwd.
final class SSHPaletteFileSourceTargetTests: XCTestCase {
  private let paneID = PaneContentID("pane-a")
  private let sessionID = "session-a"

  private var session: RemoteToolSessionAddress {
    RemoteToolSessionAddress(
      remoteCapabilitySessionID: sessionID, paneContentID: paneID.rawValue,
      connectionGeneration: "generation")
  }

  private func context(shellCWD: String? = nil) -> ResolvedTerminalContextSnapshot {
    ResolvedTerminalContextSnapshot(
      workspaceID: WorkspaceID("workspace"), workspaceTabID: WorkspaceTabID("tab"),
      paneContentID: paneID, paneKind: .sshTerminal, resolvedAt: Date(),
      remoteConnectionGeneration: SSHCapabilityConnectionGeneration(),
      remoteCapabilitySessionID: sessionID,
      ssh: .init(
        remoteCWD: shellCWD.map { RemoteLocation(authority: "host", path: $0, trust: .reported) }))
  }

  private func registration(
    _ kind: RemoteToolKind, cwd: String?, pane: String? = nil
  ) -> SSHPaletteFileSource.ToolRegistration {
    let address = RemoteToolSessionAddress(
      remoteCapabilitySessionID: sessionID, paneContentID: pane ?? paneID.rawValue,
      connectionGeneration: "generation")
    let registration = RemoteToolRegistration(
      address: .init(session: address, toolKind: kind, toolInstanceID: "\(kind)", toolGeneration: 1),
      registrationID: "reg-\(kind)", registrationGeneration: 1, capabilityID: "cap", cwd: cwd,
      capabilities: kind == .nvim ? ["nvim.open"] : [])
    let snapshot = RemoteToolProviderSnapshot(
      address: address, revision: 1, registrations: [registration], receivedAt: Date(),
      expiresAt: .now + .seconds(60))
    return (snapshot, registration)
  }

  func testTmuxCWDIsUsedWhenNoNvim() throws {
    let tmux = registration(.tmux, cwd: "/srv/tmux")
    let target = try XCTUnwrap(
      SSHPaletteFileSource.target(from: context(shellCWD: "/srv/shell"), nvim: nil, tmux: tmux))
    XCTAssertEqual(target.path, "/srv/tmux")
    XCTAssertEqual(target.cwdSource, .tmuxActivePane)
    XCTAssertEqual(target.remoteTool, tmux.registration.address)
  }

  func testNvimWinsOverTmux() throws {
    let nvim = registration(.nvim, cwd: "/srv/nvim")
    let target = try XCTUnwrap(
      SSHPaletteFileSource.target(
        from: context(), nvim: nvim, tmux: registration(.tmux, cwd: "/srv/tmux")))
    XCTAssertEqual(target.path, "/srv/nvim")
    XCTAssertEqual(target.cwdSource, .nvimPlugin)
    XCTAssertEqual(target.remoteTool, nvim.registration.address)
  }

  func testInvalidNvimCWDFallsThroughToTmux() throws {
    let target = try XCTUnwrap(
      SSHPaletteFileSource.target(
        from: context(), nvim: registration(.nvim, cwd: "relative"),
        tmux: registration(.tmux, cwd: "/srv/tmux")))
    XCTAssertEqual(target.path, "/srv/tmux")
    XCTAssertEqual(target.cwdSource, .tmuxActivePane)
  }

  func testTmuxOfAnotherPaneFallsBackToShellCWD() throws {
    let target = try XCTUnwrap(
      SSHPaletteFileSource.target(
        from: context(shellCWD: "/srv/shell"), nvim: nil,
        tmux: registration(.tmux, cwd: "/srv/tmux", pane: "pane-b")))
    XCTAssertEqual(target.path, "/srv/shell")
    XCTAssertEqual(target.cwdSource, .sshRemote)
    XCTAssertNil(target.remoteTool)
  }

  func testNoToolAndNoShellCWDHasNoTarget() {
    XCTAssertNil(SSHPaletteFileSource.target(from: context(), nvim: nil, tmux: nil))
  }

  // Viewer link resolution orders folders the same way.
  func testViewerLinkCWDPrefersTmuxOverShell() {
    let tmux = registration(.tmux, cwd: "/srv/tmux")
    XCTAssertEqual(
      ForwardedWorkspaceGraph.linkCWD(tools: tmux.snapshot, paneID: paneID, shell: "/srv/shell"),
      "/srv/tmux")
  }

  func testViewerLinkCWDFallsBackToShellForOtherPaneOrNoTools() {
    let other = registration(.tmux, cwd: "/srv/tmux", pane: "pane-b")
    XCTAssertEqual(
      ForwardedWorkspaceGraph.linkCWD(tools: other.snapshot, paneID: paneID, shell: "/srv/shell"),
      "/srv/shell")
    XCTAssertEqual(
      ForwardedWorkspaceGraph.linkCWD(tools: nil, paneID: paneID, shell: "/srv/shell"), "/srv/shell")
  }
}
