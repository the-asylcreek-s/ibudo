import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitPanelNativeDiffListExpansionTests: XCTestCase {
  private final class InteractionRecorder {
    var interactions: [GitPanelInteraction] = []
    var reloads: [String] = []
    var fileReadVersions: [Int?] = []
    var expansions: [Set<String>] {
      interactions.compactMap { if case .setExpandedNodeIDs(let ids) = $0 { ids } else { nil } }
    }
  }

  private let recorder = InteractionRecorder()
  private lazy var provider: GitSidebarDiffProvider = {
    let recorder = recorder
    var provider = GitSidebarDiffProvider(
      statistics: { _ in [:] },
      file: { context, path, _ in
        recorder.fileReadVersions.append(context.contentChanges?.version)
        return DiffFile(fileID: path.value, displayPath: path.value, oldDisplayPath: nil, status: .modified,
          stats: DiffStats(additions: 0, deletions: 0), language: nil, isBinary: false, isGenerated: false,
          sizeClass: .renderable, sizeReasons: [], hunks: [], fallback: nil)
      })
    // Statistics are the last step of `reload`, so this marks a finished reload.
    provider.diagnose = { context, event in
      if event.operation == .statistics { recorder.reloads.append("\(context.repoRoot)|\(context.localCWD)") }
    }
    return provider
  }()
  private var window: NSWindow?

  override func tearDown() {
    window?.contentView = nil
    window = nil
    super.tearDown()
  }

  func testExpansionSurvivesRemountThroughStoredPaths() async throws {
    let first = GitSidebarDiffState()
    let host = mount(view(first, root: "/repo", stored: nil))
    try await waitUntil { self.recorder.reloads.last == "/repo|/repo" }
    first.toggle("a", fileCount: 2, provider: provider)
    try await waitUntil { self.recorder.expansions.last == ["a"] }

    window?.contentView = nil
    _ = host
    recorder.reloads.removeAll()
    let second = GitSidebarDiffState()
    mount(view(second, root: "/repo", stored: ["a"]))
    try await waitUntil { self.recorder.reloads.last == "/repo|/repo" }
    try await waitUntil { second.expanded == ["a"] && second.files["a"]?.first != nil }
  }

  func testExpansionSurvivesFocusRoundTripToOtherRepository() async throws {
    let state = GitSidebarDiffState()
    let host = mount(view(state, root: "/repo", stored: nil))
    try await waitUntil { self.recorder.reloads.last == "/repo|/repo" }
    state.toggle("a", fileCount: 2, provider: provider)
    try await waitUntil { self.recorder.expansions.last == ["a"] }

    host.rootView = view(state, root: "/other", stored: nil)
    try await waitUntil { self.recorder.reloads.last == "/other|/other" }
    XCTAssertTrue(state.expanded.isEmpty)

    host.rootView = view(state, root: "/repo", stored: ["a"])
    try await waitUntil { self.recorder.reloads.last == "/repo|/repo" && state.expanded == ["a"] }

    let written = recorder.expansions.count
    host.rootView = view(state, root: "/repo", stored: ["a"], refreshFailed: true)
    try await waitUntil { state.expanded.isEmpty }
    host.rootView = view(state, root: "/repo", stored: ["a"])
    try await waitUntil { state.expanded == ["a"] }
    XCTAssertFalse(recorder.expansions.dropFirst(written).contains([]),
      "A failed refresh must not overwrite the stored expansion with an empty set")
  }

  /// Another Mac's repository resolves before its file list arrives.
  func testExpansionIsRestoredOnceTheFileListArrives() async throws {
    let state = GitSidebarDiffState()
    let host = mount(view(state, root: "/other", stored: nil))
    try await waitUntil { self.recorder.reloads.last == "/other|/other" }
    state.toggle("b", fileCount: 2, provider: provider)
    try await waitUntil { self.recorder.expansions.last == ["b"] }
    let written = recorder.expansions.count

    host.rootView = view(state, root: "/repo", stored: ["a"], hasFileList: false)
    try await waitUntil { state.expanded.isEmpty }
    host.rootView = view(state, root: "/repo", stored: ["a"])
    try await waitUntil { state.expanded == ["a"] }
    XCTAssertFalse(recorder.expansions.dropFirst(written).contains([]),
      "Waiting for the file list must not overwrite the stored expansion")
  }

  /// A refresh keeps the context generation; only the content change log tells the list to re-read.
  func testSameGenerationRefreshWithBumpedLogReadsTheExpandedFileAgain() async throws {
    let state = GitSidebarDiffState()
    let host = mount(view(state, root: "/repo", stored: nil, log: GitContentChangeLog()))
    try await waitUntil { self.recorder.reloads.last == "/repo|/repo" }
    state.toggle("a", fileCount: 2, provider: provider)
    try await waitUntil { self.recorder.fileReadVersions.contains(0) }

    var log = GitContentChangeLog()
    log.record(.paths(["a"]))
    host.rootView = view(state, root: "/repo", stored: ["a"], log: log)
    try await waitUntil { self.recorder.fileReadVersions.contains(1) }
  }

  // MARK: - Hosting

  @discardableResult
  private func mount(_ view: GitPanelNativeDiffList) -> NSHostingView<GitPanelNativeDiffList> {
    let host = NSHostingView(rootView: view)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    self.window = window
    return host
  }

  /// Each repository has its own state, so showing another one swaps the state under the same list.
  func testAnotherRepositorysStateIsNotStoredAsThisOnesExpansion() async throws {
    let first = GitSidebarDiffState()
    let second = GitSidebarDiffState()
    let host = mount(view(first, root: "/repo", stored: nil))
    try await waitUntil { self.recorder.reloads.last == "/repo|/repo" }
    first.toggle("a", fileCount: 2, provider: provider)
    try await waitUntil { self.recorder.expansions.last == ["a"] }
    let written = recorder.expansions.count

    host.rootView = view(second, root: "/other", stored: nil)
    try await waitUntil { self.recorder.reloads.last == "/other|/other" }
    host.rootView = view(first, root: "/repo", stored: ["a"])
    try await waitUntil { self.recorder.reloads.last == "/repo|/repo" }

    XCTAssertEqual(first.expanded, ["a"])
    XCTAssertEqual(recorder.expansions.count, written)
  }

  private func view(_ state: GitSidebarDiffState, root: String, stored: Set<String>?,
    refreshFailed: Bool = false, hasFileList: Bool = true, log: GitContentChangeLog? = nil) -> GitPanelNativeDiffList {
    var context = context(root: root, hasFileList: hasFileList)
    context.contentChanges = log
    let model = GitPanelModel(
      state: refreshFailed ? .refreshFailed(context: context, reason: .refreshFailed) : .resolved(context),
      transient: GitPanelTransientState(selectedTab: .diff, expandedNodeIDs: stored))
    let recorder = recorder
    return GitPanelNativeDiffList(model: model, preview: state, captured: GitSidebarCapturedDiffState(),
      showsFileTree: .constant(false),
      context: refreshFailed ? nil : context, provider: provider,
      dispatch: { .succeeded(ActionDispatchReceipt(actionID: $0.id)) },
      updateInteraction: { recorder.interactions.append($0) })
  }

  private func context(root: String, hasFileList: Bool) -> GitFocusedRepoContext {
    let repositoryID = GitRepositoryID(root: root)
    let files = ["a", "b"].map {
      GitChangedFile(path: $0, status: .modified, unstagedState: .modified, bucket: .unstaged)
    }
    let snapshot = GitRepositorySnapshot(repositoryID: repositoryID, displayName: "test",
      branch: GitBranchSnapshot(currentName: "main"),
      workingTree: GitWorkingTreeSnapshot(statusBuckets: [.unstaged], changedFiles: files),
      availability: GitRepositoryAvailability(state: .available))
    return GitFocusedRepoContext(workspaceID: "workspace", workspaceTabID: "tab",
      sourcePaneContentID: "pane", sourcePaneTitle: "Terminal", sourcePaneIndex: 0, localCWD: root,
      cwdSource: .shellReported, repositoryID: repositoryID, repoRoot: root, pathKind: .directory,
      snapshot: hasFileList ? snapshot : nil, resolvedAt: Date(timeIntervalSince1970: 1), requestID: GitRequestID("request"),
      contextGeneration: 1)
  }

  private func waitUntil(_ condition: @MainActor () -> Bool, file: StaticString = #filePath,
    line: UInt = #line) async throws {
    for _ in 0..<1000 {
      if condition() { return }
      window?.contentView?.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(3))
    }
    XCTFail("Timed out waiting for condition", file: file, line: line)
  }
}
