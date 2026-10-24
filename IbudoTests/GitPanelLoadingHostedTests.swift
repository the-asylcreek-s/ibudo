import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitPanelLoadingHostedTests: XCTestCase {
  func testRepositorySwitchHidesFooterUntilSnapshotAndRetainsItDuringRevalidation() async throws {
    let loaded = context(root: "/first", loaded: true)
    let host = NSHostingView(rootView: panel(.resolved(loaded)))
    host.frame = NSRect(x: 0, y: 0, width: 340, height: 800)
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 340, height: 800),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    defer { window.close() }
    await settle(host)
    capture(host, name: "Loaded repository")
    let initial = try XCTUnwrap(button("git.commit.menu", in: host))
    let initialFrame = initial.convert(initial.bounds, to: host)

    let states: [(state: GitFocusedRepoPanelState, retargeting: Bool, enabled: Bool)] = [
      (.resolved(loaded), true, false),
      (.resolving(target: GitFocusedRepoTarget(
        workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "pane",
        sourcePaneTitle: "SSH", sourcePaneIndex: 0, localCWD: "/second",
        cwdSource: .shellReported)), false, false),
      (.resolved(context(root: "/second", loaded: false)), false, false),
      (.resolved(context(root: "/second", loaded: true)), false, true),
    ]
    for (index, state) in states.enumerated() {
      host.rootView = panel(state.state, retargeting: state.retargeting)
      await settle(host)
      let menu = button("git.commit.menu", in: host)
      let branch = button("git.branch.choose", in: host)
      if case .resolved(let context) = state.state, context.snapshot != nil {
        let menu = try XCTUnwrap(menu)
        XCTAssertEqual(menu.convert(menu.bounds, to: host).minY, initialFrame.minY, accuracy: 1)
        XCTAssertEqual(menu.isEnabled, state.enabled)
        XCTAssertNotNil(branch)
        XCTAssertEqual(branch?.isEnabled, state.enabled)
      } else {
        XCTAssertNil(menu, "Commit controls appeared before metadata arrived")
        XCTAssertNil(branch, "Branch controls appeared before metadata arrived")
      }
      capture(host, name: "Repository transition \(index)")
    }
  }

  private func panel(_ state: GitFocusedRepoPanelState, retargeting: Bool = false) -> GitPanelView {
    let context: GitFocusedRepoContext?
    switch state {
    case .resolved(let value), .refreshFailed(let value, _): context = value
    case .resolving, .unavailable: context = nil
    }
    return GitPanelView(
      model: GitPanelModel(state: state, transient: GitPanelTransientState(isRetargeting: retargeting)),
      dispatch: { .succeeded(ActionDispatchReceipt(actionID: $0.id)) },
      diffContext: context,
      diffProvider: GitSidebarDiffProvider(
        statistics: { _, _ in [:] },
        file: { _, _, _ in throw CancellationError() }))
  }

  private func context(root: String, loaded: Bool) -> GitFocusedRepoContext {
    let repositoryID = GitRepositoryID(root: root)
    return GitFocusedRepoContext(
      workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "pane",
      sourcePaneTitle: "SSH", sourcePaneIndex: 0, localCWD: root,
      cwdSource: .shellReported, repositoryID: repositoryID, repoRoot: root,
      pathKind: .directory,
      snapshot: loaded ? GitRepositorySnapshot(
        repositoryID: repositoryID, displayName: root,
        branch: GitBranchSnapshot(currentName: "dev", latestCommit: GitHistoryEntry(
          objectID: try! GitObjectID(String(repeating: "a", count: 40)),
          authorName: "Author", subject: "Latest change")),
        availability: GitRepositoryAvailability(state: .available)) : nil,
      resolvedAt: .distantPast, requestID: GitRequestID(root), contextGeneration: 1)
  }

  private func settle(_ host: NSView) async {
    for _ in 0..<10 {
      host.layoutSubtreeIfNeeded()
      try? await Task.sleep(for: .milliseconds(20))
    }
  }

  private func button(_ id: String, in view: NSView) -> NSButton? {
    if let button = view as? NSButton, button.accessibilityIdentifier() == id { return button }
    return view.subviews.lazy.compactMap { self.button(id, in: $0) }.first
  }

  private func capture(_ host: NSView, name: String) {
    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let image = NSImage(size: host.bounds.size)
    image.addRepresentation(bitmap)
    let attachment = XCTAttachment(image: image)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
