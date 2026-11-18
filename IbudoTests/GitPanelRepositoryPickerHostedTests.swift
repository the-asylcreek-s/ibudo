import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitPanelRepositoryPickerHostedTests: XCTestCase {
  func testEmptyRepositoryPanelHasNoBottomRepositoryControls() async throws {
    let host = NSHostingView(rootView: GitPanelView(
      model: GitPanelModel(state: .unavailable(.init(reason: .notARepository))),
      dispatch: { .succeeded(ActionDispatchReceipt(actionID: $0.id)) }))
    let window = makeWindow(host: host, width: 400, height: 700)
    defer { window.close() }
    try await settle()
    XCTAssertNil(branchButton(in: host))
    let nodes = accessibilityNodes(in: host)
    XCTAssertFalse(nodes.contains { $0.identifier == "git.repository.choose" })
    XCTAssertFalse(nodes.contains { $0.label == "Branches" })
    XCTAssertTrue(nodes.contains { $0.label == "No repository" || $0.value == "No repository" })
  }

  func testRepositoryControlsFollowDirectoryContextForLocalAndRemoteRepositories() async throws {
    let profile = try SSHProfileEditableDraft(displayName: "test", address: "host.invalid")
      .makeProfile(id: UUID(), createdAt: .distantPast, updatedAt: .distantPast)
    let endpoints: [GitRepositoryEndpoint] = [.local, .ssh(try SSHPaneLaunchIdentity(profile: profile))]
    for endpoint in endpoints {
      for (cwd, count, showsRepository, refreshFailed) in [
        ("/workspace/alpha", 1, false, false), ("/workspace/alpha/src", 1, false, false),
        ("/workspace", 1, true, false), ("/workspace", 2, true, false),
        ("/workspace/alpha", 1, false, true), ("/workspace", 1, true, true),
      ] {
        let model = try layoutModel(
          tab: .changes, longNames: false, endpoint: endpoint, cwd: cwd,
          candidateCount: count, refreshFailed: refreshFailed)
        let host = NSHostingView(rootView: GitPanelView(
          model: model, dispatch: { .succeeded(ActionDispatchReceipt(actionID: $0.id)) }))
        let window = makeWindow(host: host, width: 400, height: 700)
        defer { window.close() }
        try await waitUntil { self.branchButton(in: host) != nil }
        try await settle()
        let nodes = accessibilityNodes(in: host)
        XCTAssertEqual(nodes.contains { $0.identifier == "git.repository.choose" }, showsRepository)
        XCTAssertEqual(branchButton(in: host)?.title, "main")
        XCTAssertNotNil(networkButton(in: host))
        XCTAssertTrue(nodes.contains { $0.label == "Commit message" })
        XCTAssertEqual(model.repositoryPicker.isEnabled, showsRepository)
      }
    }
  }

  func testPickerStatusUpdatesKeepIndependentSelectedCheck() async throws {
    let alpha = GitRepositoryID(root: "/workspace/alpha")
    let beta = GitRepositoryID(root: "/workspace/beta")
    var model = pickerModel(candidates: [alpha, beta])
    model.statuses = [alpha: .added, beta: .clean]
    let host = NSHostingView(rootView: GitPanelRepositoryPicker(
      model: model, context: context(), select: { _ in }, close: {}))
    let window = makeWindow(host: host, width: 300, height: 200)
    defer { window.close() }
    try await settle()
    var nodes = accessibilityNodes(in: host)
    XCTAssertTrue(nodes.contains { $0.label == "alpha" && $0.value == "Added files" })
    XCTAssertTrue(nodes.contains { $0.label == "beta" && $0.value == "Clean" })
    model.statuses = [alpha: .clean, beta: .modified]
    host.rootView = GitPanelRepositoryPicker(model: model, context: context(), select: { _ in }, close: {})
    try await settle()
    nodes = accessibilityNodes(in: host)
    XCTAssertTrue(nodes.contains { $0.label == "alpha" && $0.value == "Clean" })
    XCTAssertTrue(nodes.contains { $0.label == "beta" && $0.value == "Modified files" })
    XCTAssertEqual(model.identity?.repositoryID, alpha)
  }

  func testSearchKeyboardSelectionAndEscape() async throws {
    let alpha = GitRepositoryID(root: "/workspace/alpha")
    let beta = GitRepositoryID(root: "/workspace/beta")
    var selections: [(GitRepositoryID, ActionContextSnapshot)] = []
    let capturedContext = context()
    let model = pickerModel(candidates: [alpha, beta])
    let host = NSHostingView(rootView: GitPanelRepositoryControl(
      model: model, title: "alpha", currentActionContext: { capturedContext },
      select: { selections.append(($0, $1)) }))
    let window = makeWindow(host: host, width: 300, height: 40)
    defer { window.close() }
    try await settle()
    postPointerClick(host, in: window)
    let searchWindow = try await pickerWindow()
    let editor = try XCTUnwrap(searchWindow.firstResponder as? NSTextView)
    editor.insertText("BETA", replacementRange: NSRange(location: NSNotFound, length: 0))
    try await settle()
    XCTAssertEqual(editor.string, "BETA")
    searchWindow.sendEvent(key("\r", code: 36, window: searchWindow))
    try await settle()
    try await waitUntil { selections.count == 1 && !searchWindow.isVisible }
    XCTAssertEqual(selections.first?.0, beta)
    XCTAssertEqual(selections.first?.1, capturedContext)

    postPointerClick(host, in: window)
    let navigationWindow = try await pickerWindow()
    navigationWindow.sendEvent(key("\u{f701}", code: 125, window: navigationWindow))
    navigationWindow.sendEvent(key("\r", code: 36, window: navigationWindow))
    try await waitUntil { selections.count == 2 && !navigationWindow.isVisible }
    XCTAssertEqual(selections.last?.0, beta)

    postPointerClick(host, in: window)
    let dismissalWindow = try await pickerWindow()
    dismissalWindow.sendEvent(key("\u{f701}", code: 125, window: dismissalWindow))
    dismissalWindow.sendEvent(key("\u{1b}", code: 53, window: dismissalWindow))
    try await waitUntil { !dismissalWindow.isVisible }
    XCTAssertEqual(selections.count, 2)
  }

  func testStaleCapturedContextCannotSelectRepository() {
    let repository = GitRepositoryID(root: "/workspace/alpha")
    let model = pickerModel(candidates: [repository], generation: 2)
    XCTAssertFalse(model.accepts(repository, context: context(generation: 1)))
    XCTAssertTrue(model.accepts(repository, context: context(generation: 2)))
    XCTAssertFalse(model.accepts(GitRepositoryID(root: "/workspace/unknown"), context: context(generation: 2)))
  }

  func testRetargetingDisablesSelectionEvenWithRetainedCandidates() {
    let repository = GitRepositoryID(root: "/workspace/alpha")
    let model = pickerModel(candidates: [repository], isRetargeting: true)
    XCTAssertFalse(model.isEnabled)
    XCTAssertFalse(model.accepts(repository, context: context()))
    XCTAssertEqual(model.candidates, [repository])
  }

  func testPanelOrderAndAdjacentIdentityAtTallShortAndNarrowSizes() async throws {
    for tab in GitPanelTab.allCases {
      for longNames in [false, true] {
        let model = try layoutModel(tab: tab, longNames: longNames)
        for (width, height) in [(400.0, 400.0), (400.0, 1269.0), (300.0, 1269.0), (920.0, 1269.0)] {
          let host = NSHostingView(rootView: GitPanelView(
            model: model, dispatch: { .succeeded(ActionDispatchReceipt(actionID: $0.id)) }))
          let window = makeWindow(host: host, width: width, height: height)
          defer { window.close() }
          try await waitUntil { self.branchButton(in: host) != nil }
          try await settle()
          host.layoutSubtreeIfNeeded()
          let branch = try XCTUnwrap(branchButton(in: host))
          let nodes = accessibilityNodes(in: host)
          let repository = try XCTUnwrap(nodes.first { $0.identifier == "git.repository.choose" })
          let tabs = try XCTUnwrap(nodes.first { $0.label == "Changes" })
          let contentLabel = tab == .changes ? "Refresh diffs" : "Recent History"
          let contentHeader = try XCTUnwrap(
            nodes.first {
              $0.label?.caseInsensitiveCompare(contentLabel) == .orderedSame
                || $0.value?.caseInsensitiveCompare(contentLabel) == .orderedSame
            },
            "Missing \(contentLabel) at \(width) × \(height)")
          let message = try XCTUnwrap(nodes.first { $0.label == "Commit message" })
          let commit = try XCTUnwrap(nodes.first { $0.label == "Commit" })
          let branchFrame = window.convertToScreen(branch.convert(branch.bounds, to: nil))
          let fetch = try XCTUnwrap(networkButton(in: host))
          let fetchFrame = window.convertToScreen(fetch.convert(fetch.bounds, to: nil))
          let panelFrame = window.convertToScreen(host.convert(host.bounds, to: nil))
          XCTAssertLessThanOrEqual(panelFrame.maxY - tabs.frame.maxY, 34)
          XCTAssertGreaterThanOrEqual(tabs.frame.minY, contentHeader.frame.maxY)
          XCTAssertGreaterThan(contentHeader.frame.minY, branchFrame.maxY + 80)
          XCTAssertGreaterThanOrEqual(branchFrame.minY, message.frame.maxY)
          XCTAssertGreaterThanOrEqual(message.frame.minY, commit.frame.maxY)
          XCTAssertGreaterThanOrEqual(commit.frame.minY, panelFrame.minY)
          // The latest-commit line (or its placeholder) sits beneath the commit box.
          XCTAssertLessThanOrEqual(commit.frame.minY - panelFrame.minY, 40)
          XCTAssertLessThanOrEqual(branchFrame.height, AppChromeStyle.controlHeight)
          XCTAssertGreaterThan(repository.frame.width, 20)
          XCTAssertGreaterThanOrEqual(branchFrame.width, 30)
          XCTAssertEqual(repository.frame.midY, branchFrame.midY, accuracy: 3)
          XCTAssertGreaterThan(branchFrame.minX, repository.frame.maxX)
          XCTAssertLessThanOrEqual(branchFrame.minX - repository.frame.maxX, 20)
          XCTAssertLessThanOrEqual(repository.frame.minX - panelFrame.minX, 40)
          XCTAssertLessThanOrEqual(branchFrame.maxX, fetchFrame.minX)
          XCTAssertLessThanOrEqual(fetchFrame.maxX, panelFrame.maxX)
          XCTAssertNil(branch.image)
          XCTAssertEqual(branch.alignment, .left)
          XCTAssertEqual(branch.accessibilityValue() as? String, model.branchTitle)
          let identity = try XCTUnwrap(model.repositoryPicker.identity)
          XCTAssertEqual(repository.value, model.repositoryPicker.title(for: identity.repositoryID))
          XCTAssertFalse(nodes.contains { $0.label == "Repository details" })
        }
      }
    }
  }

  private func layoutModel(
    tab: GitPanelTab, longNames: Bool, endpoint: GitRepositoryEndpoint = .local,
    cwd: String = "/workspace", candidateCount: Int = 1, refreshFailed: Bool = false
  ) throws -> GitPanelModel {
    let name = longNames ? "zzzz-long-repository-name-for-control-width-acceptance" : "alpha"
    let branchName = longNames ? "acceptance/a-very-long-branch-name-for-compact-git-controls" : "main"
    let repository = GitRepositoryID(root: "/workspace/\(name)", endpoint: endpoint)
    let remote = try GitRemoteName("origin")
    let context = GitFocusedRepoContext(
      workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "pane",
      sourcePaneTitle: "Terminal", sourcePaneIndex: 0, localCWD: cwd,
      cwdSource: .shellReported, repositoryID: repository, repoRoot: repository.root,
      pathKind: .directory,
      snapshot: GitRepositorySnapshot(
        repositoryID: repository, displayName: "alpha",
        branch: GitBranchSnapshot(currentName: branchName),
        configuredRemoteNames: [remote],
        availability: GitRepositoryAvailability(state: .available)),
      resolvedAt: .distantPast, requestID: GitRequestID("request"), contextGeneration: 1)
    return GitPanelModel(
      state: refreshFailed ? .refreshFailed(context: context, reason: .refreshFailed) : .resolved(context),
      transient: GitPanelTransientState(
        repositoryCandidates: candidateCount == 1
          ? [repository] : [repository, GitRepositoryID(root: "/workspace/beta", endpoint: endpoint)],
        repositoryDiscoveryPath: cwd, selectedTab: tab,
        remoteSyncAvailability: GitRemoteSyncActionAvailability(
          fetch: .available(.fetch(remote)), pull: .unavailable(.noUpstream),
          push: .unavailable(.noUpstream), publish: .available(.publish(remote))),
        remoteSyncHasTrackingAuthority: false))
  }

  private struct AccessibilityNode {
    let label: String?
    let identifier: String?
    let value: String?
    let frame: NSRect
  }

  private func accessibilityNodes(in element: Any, depth: Int = 0) -> [AccessibilityNode] {
    guard depth < 20 else { return [] }
    let object = element as AnyObject
    let value: Any? = object.accessibilityValue?()
    let children = (object.accessibilityChildren?() ?? []) + ((element as? NSView)?.subviews ?? [])
    let node = AccessibilityNode(
      label: object.accessibilityLabel?(), identifier: object.accessibilityIdentifier?(),
      value: value as? String, frame: object.accessibilityFrame?() ?? .zero)
    return [node] + children.flatMap { accessibilityNodes(in: $0, depth: depth + 1) }
  }

  private func pickerModel(
    candidates: [GitRepositoryID], generation: Int = 1, isRetargeting: Bool = false
  ) -> GitPanelRepositoryPickerModel {
    GitPanelRepositoryPickerModel(
      identity: GitBranchPickerIdentity(
        repositoryID: GitRepositoryID(root: "/workspace/alpha"), workspaceID: "workspace",
        workspaceTabID: "tab", sourcePaneContentID: "pane", contextGeneration: generation),
      candidates: candidates, isRetargeting: isRetargeting)
  }

  private func context(generation: Int = 1) -> ActionContextSnapshot {
    ActionContextSnapshot(
      workspace: WorkspaceActionContext(id: "workspace", index: 0, name: "Workspace"),
      workspaceTab: WorkspaceTabContext(id: "tab", index: 0, title: "Tab"),
      lastTerminalLikePane: TerminalLikeActionContext(
        id: "pane", sourcePaneTitle: "Terminal", sourcePaneIndex: 0, localCWD: "/workspace"),
      repo: RepoActionContext(root: "/workspace/alpha", contextGeneration: generation))
  }

  private func makeWindow(host: NSView, width: CGFloat, height: CGFloat) -> NSWindow {
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: width, height: height),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    host.layoutSubtreeIfNeeded()
    return window
  }

  private func postPointerClick(_ view: NSView, in window: NSWindow) {
    let location = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    let down = NSEvent.mouseEvent(
      with: .leftMouseDown, location: location, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    let up = NSEvent.mouseEvent(
      with: .leftMouseUp, location: location, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime + 0.01, windowNumber: window.windowNumber,
      context: nil, eventNumber: 2, clickCount: 1, pressure: 1)!
    NSApp.postEvent(up, atStart: false)
    window.sendEvent(down)
  }

  private func branchButton(in view: NSView) -> GitBranchButtonView? {
    if let button = view as? GitBranchButtonView { return button }
    return view.subviews.lazy.compactMap { self.branchButton(in: $0) }.first
  }

  private func networkButton(in view: NSView) -> NSButton? {
    if let button = view as? NSButton, button.accessibilityIdentifier() == "git.remote.fetch" { return button }
    return view.subviews.lazy.compactMap { self.networkButton(in: $0) }.first
  }

  private func searchField(in view: NSView) -> NSTextField? {
    if let field = view as? NSTextField, field.placeholderString == "Search repositories" { return field }
    return view.subviews.lazy.compactMap { self.searchField(in: $0) }.first
  }

  private func pickerWindow() async throws -> NSWindow {
    func candidate() -> NSWindow? {
      NSApp.windows.first {
        $0.isVisible && $0.firstResponder is NSTextView
          && $0.contentView.flatMap { self.searchField(in: $0) } != nil
      }
    }
    try await waitUntil { candidate() != nil }
    return try XCTUnwrap(candidate())
  }

  private func key(_ characters: String, code: UInt16, window: NSWindow) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, characters: characters,
      charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
  }

  private func settle() async throws {
    for _ in 0..<10 {
      await Task.yield()
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  private func waitUntil(
    file: StaticString = #filePath, line: UInt = #line, _ predicate: () -> Bool
  ) async throws {
    for _ in 0..<100 {
      if predicate() { return }
      await Task.yield()
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Timed out waiting for repository picker", file: file, line: line)
    throw CancellationError()
  }
}
