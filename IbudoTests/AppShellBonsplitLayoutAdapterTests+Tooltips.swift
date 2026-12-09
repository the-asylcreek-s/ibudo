import AppKit
import SwiftUI
import Bonsplit
import Foundation
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

extension AppShellBonsplitLayoutAdapterTests {
  func testHostedTabTooltipUpdatesNativeHelpOwner() throws {
    let controller = BonsplitController(configuration: BonsplitWorkspaceTabSurface.makeConfiguration())
    let tabID = try XCTUnwrap(controller.createTab(title: "shell", tooltip: "mini\n/home/project"))
    let host = NSHostingView(rootView: BonsplitView(controller: controller) { _, _ in Color.clear })
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 200),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    func tooltipTexts() -> [String] {
      for _ in 0..<5 {
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
      }
      func texts(in view: NSView) -> [String] {
        let own = (view as? NSViewToolTipOwner).map { owner in
          [owner.view(view, stringForToolTip: 0, point: .zero, userData: nil)]
        } ?? []
        return own + view.subviews.flatMap { texts(in: $0) }
      }
      return texts(in: host)
    }
    XCTAssertTrue(tooltipTexts().contains("mini\n/home/project"))
    controller.updateTab(tabID, tooltip: "mini\n/home/next")
    let updated = tooltipTexts()
    XCTAssertTrue(updated.contains("mini\n/home/next"))
    XCTAssertFalse(updated.contains("mini\n/home/project"))
    controller.updateTab(tabID, tooltip: .some(nil))
    XCTAssertFalse(tooltipTexts().contains("mini\n/home/next"))
  }

  func testTerminalTooltipTracksWorkingDirectoryWithoutTitleChange() throws {
    let surface = BonsplitSurfaceHarness().makeSurface()
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)
    var content = PaneContentRecord(
      id: "pane-1", displayIndex: 1, kind: .terminal,
      terminalContext: .init(requestedCWD: "/projects"), fallbackTitle: "shell")
    surface.updatePaneContent(content)
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.tooltip, "/projects")
    content.terminalContext?.reportedCWD = "/projects/ibudo"
    surface.updatePaneContent(content)
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.tooltip, "/projects/ibudo")
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.title, "shell")
  }

  func testSSHTooltipUsesConnectionNameAndTrustedWorkingDirectory() {
    var content = PaneContentRecord(
      id: "ssh", displayIndex: 1, kind: .sshTerminal,
      sshTerminalContext: .init(
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "192.0.2.10"),
        resolvedDisplayLabel: "mini",
        requestedRemoteCWD: .init(authority: "192.0.2.10", path: "/home", trust: .requested)),
      fallbackTitle: "shell")
    XCTAssertEqual(BonsplitWorkspaceTabSurface.tabTooltip(for: content), "mini\n/home")
    content.sshTerminalContext?.reportedRemoteCWD = .init(
      authority: "192.0.2.10", path: "/home/project", trust: .reported)
    XCTAssertEqual(BonsplitWorkspaceTabSurface.tabTooltip(for: content), "mini\n/home/project")
    content.sshTerminalContext?.resolvedDisplayLabel = "Build server"
    XCTAssertEqual(BonsplitWorkspaceTabSurface.tabTooltip(for: content), "Build server\n/home/project")
  }

  func testPreviewTooltipClearsConnectionWhenReplacedWithLocalFile() throws {
    let surface = BonsplitSurfaceHarness().makeSurface()
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)
    var content = PaneContentRecord(
      id: "pane-1", displayIndex: 1, kind: .filePreview,
      filePreviewContext: .init(location: .remote(try RemoteFileLocation(
        sourcePaneContentID: "ssh", launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "192.0.2.10"),
        rootPath: "/project", path: "/project/README.md", sourceName: "mini"))),
      fallbackTitle: "README.md")
    surface.updatePaneContent(content)
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.tooltip, "mini\n/project/README.md")
    content.filePreviewContext = .init(location: try LocalFileLocation(path: "/local/README.md"))
    surface.updatePaneContent(content)
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.tooltip, "/local/README.md")
  }

  func testBrowserTooltipTracksNavigationAndFallsBackToCommittedURL() throws {
    let surface = BonsplitSurfaceHarness().makeSurface()
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)
    var content = PaneContentRecord(
      id: "pane-1", displayIndex: 1, kind: .browser,
      browserContext: .init(currentURL: URL(string: "https://example.com/one"), title: "Example"),
      fallbackTitle: "Browser")
    surface.updatePaneContent(content)
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.tooltip, "Example\nhttps://example.com/one")
    content.browserContext?.currentURL = URL(string: "https://example.com/two")
    surface.updatePaneContent(content)
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.tooltip, "Example\nhttps://example.com/two")
    let committedURL = content.browserContext?.currentURL
    content.browserContext?.lastCommittedURL = committedURL
    content.browserContext?.currentURL = nil
    XCTAssertEqual(BonsplitWorkspaceTabSurface.tabTooltip(for: content), "Example\nhttps://example.com/two")
  }

  func testChangesTooltipIsExcludedAndMissingContextFallsBackToTitle() {
    for kind in PaneKind.allCases {
      let content = PaneContentRecord(id: "pane", displayIndex: 1, kind: kind, fallbackTitle: "Pane title")
      XCTAssertEqual(BonsplitWorkspaceTabSurface.tabTooltip(for: content), kind == .diff ? nil : "Pane title")
    }
  }
}
