import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class SSHRemoteCWDStatusBarTests: XCTestCase {
  private let helpText =
    "Configure Ibudo shell integration on the remote host to enable trusted cwd tracking."

  func testPresentationUsesOnlySelectedSSHTrustedProvider() {
    let path = "/srv/app/current"
    let available = SSHRemoteCWDStatusPresentation(
      context: actionContext(kind: .sshTerminal, title: "production", remotePath: path))
    let unavailable = SSHRemoteCWDStatusPresentation(
      context: actionContext(kind: .sshTerminal, title: path))
    let nonSSH = SSHRemoteCWDStatusPresentation(
      context: actionContext(kind: .terminal, title: "Terminal", remotePath: path))

    XCTAssertEqual(available?.text, path)
    XCTAssertNil(available?.helpText)
    XCTAssertEqual(available?.accessibilityLabel, path)
    XCTAssertEqual(available?.accessibilityHelp, "")
    XCTAssertEqual(unavailable?.text, "Remote cwd unavailable")
    XCTAssertEqual(unavailable?.helpText, helpText)
    XCTAssertEqual(unavailable?.accessibilityLabel, "Remote cwd unavailable")
    XCTAssertEqual(unavailable?.accessibilityHelp, helpText)
    XCTAssertNil(nonSSH)
  }

  func testPresentationIsIndependentOfPaneTitleAndRejectsRequestedTrust() {
    let first = SSHRemoteCWDStatusPresentation(
      context: actionContext(kind: .sshTerminal, title: "one", remotePath: "/srv/app"))
    let second = SSHRemoteCWDStatusPresentation(
      context: actionContext(kind: .sshTerminal, title: "two", remotePath: "/srv/app"))
    let requested = SSHRemoteCWDStatusPresentation(
      context: actionContext(
        kind: .sshTerminal,
        title: "requested",
        remotePath: "/requested",
        trust: .requested
      ))

    XCTAssertEqual(first, second)
    XCTAssertEqual(requested?.text, "Remote cwd unavailable")
    XCTAssertEqual(requested?.helpText, helpText)
  }

  func testPresentationNeverFallsBackFromSelectedPane() throws {
    let trustedSSH = actionContext(
      kind: .sshTerminal,
      title: "SSH",
      remotePath: "/srv/app"
    )
    let selectedLocal = actionContext(kind: .terminal, title: "Terminal")
    let sshPane = try XCTUnwrap(trustedSSH.selectedPane)
    let context = ActionContextSnapshot(
      keyboardOwnerPane: sshPane,
      selectedPane: selectedLocal.selectedPane,
      lastTerminalLikePane: TerminalLikeActionContext(
        id: sshPane.id,
        sourcePaneTitle: sshPane.title,
        sourcePaneIndex: sshPane.index,
        remoteCWD: sshPane.remoteCWD,
        resolvedTerminalContext: sshPane.resolvedTerminalContext
      )
    )

    XCTAssertNil(SSHRemoteCWDStatusPresentation(context: context))
  }

  func testHostedStatusBarKeepsLongPathAndSidebarControlsAccessible() throws {
    let path = "/" + String(repeating: "remote-directory/", count: 240)
    let presentation = try XCTUnwrap(
      SSHRemoteCWDStatusPresentation(
        context: actionContext(kind: .sshTerminal, title: "unrelated", remotePath: path)))
    var selectedMode: RightSidebarModeID?
    let host = NSHostingView(
      rootView: StatusBarView(
        sshRemoteCWD: presentation,
        modes: RightSidebarModeDescriptor.defaultModes,
        activeMode: nil,
        selectMode: { selectedMode = $0.id }
      ))
    host.frame = NSRect(x: 0, y: 0, width: 420, height: 28)
    host.layoutSubtreeIfNeeded()

    XCTAssertNotNil(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    XCTAssertEqual(host.rootView.sshRemoteCWD?.text, path)
    XCTAssertEqual(host.rootView.sshRemoteCWD?.accessibilityLabel, path)
    XCTAssertEqual(
      host.rootView.modes.map(\.label),
      ["Files", "Git", "Snippets", "Ports", "Activity", "SSH"]
    )
    host.rootView.selectMode(RightSidebarModeDescriptor.defaultMode)
    XCTAssertEqual(selectedMode, .files)
  }

  func testHostedUnavailableSegmentExposesExactLabelAndHelp() throws {
    let presentation = try XCTUnwrap(
      SSHRemoteCWDStatusPresentation(
        context: actionContext(kind: .sshTerminal, title: "production")))
    let host = NSHostingView(
      rootView: StatusBarView(
        sshRemoteCWD: presentation,
        modes: RightSidebarModeDescriptor.defaultModes,
        activeMode: nil,
        selectMode: { _ in }
      ))
    host.frame = NSRect(x: 0, y: 0, width: 720, height: 28)
    host.layoutSubtreeIfNeeded()

    XCTAssertNotNil(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    XCTAssertEqual(host.rootView.sshRemoteCWD?.text, "Remote cwd unavailable")
    XCTAssertEqual(
      host.rootView.sshRemoteCWD?.accessibilityLabel,
      "Remote cwd unavailable"
    )
    XCTAssertEqual(host.rootView.sshRemoteCWD?.accessibilityHelp, helpText)
  }

  private func actionContext(
    kind: PaneKind,
    title: String,
    remotePath: String? = nil,
    trust: RemoteLocationTrust = .reported
  ) -> ActionContextSnapshot {
    let remote = remotePath.map {
      RemoteLocation(authority: "server", path: $0, trust: trust)
    }
    let resolved = ResolvedTerminalContextSnapshot(
      workspaceID: "workspace",
      workspaceTabID: "tab",
      paneContentID: "pane",
      paneKind: kind,
      resolvedAt: Date(timeIntervalSince1970: 1),
      remoteCWD: remote,
      cwdSource: remote == nil ? .none : .sshRemote,
      ssh: SSHTerminalContextProviderSnapshot(
        status: remote == nil ? .unavailable : .available,
        remoteCWD: remote,
        capabilities: remote == nil ? [] : [.reportRemoteCWD, .describeRemoteLocation],
        unavailableReasons: remote == nil ? [.noRemoteCWD] : []
      )
    )
    return ActionContextSnapshot(
      selectedPane: PaneActionContext(
        id: "pane",
        index: 1,
        kind: kind,
        title: title,
        remoteCWD: remotePath,
        resolvedTerminalContext: resolved
      ))
  }

}
