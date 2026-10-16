import Foundation
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitSidebarDiffStateTests: XCTestCase {
  func testIgnoredFilesDoNotChangeTheTwentyFileExpansionRule() async {
    let state = GitSidebarDiffState()
    let files = (1...20).map { GitChangedFile(path: "file-\($0)") }
    await state.reload(context: context(files), provider: .unavailable)
    state.toggle("file-1", fileCount: 20, provider: .unavailable)
    state.toggle("file-2", fileCount: 20, provider: .unavailable)
    await state.reload(context: context(files + [
      GitChangedFile(path: "ignored", status: .ignored, unstagedState: .ignored, bucket: .ignored)
    ]), provider: .unavailable)
    XCTAssertEqual(state.expanded, ["file-1", "file-2"])

    await state.reload(context: context(files + [GitChangedFile(path: "file-21")]),
      provider: .unavailable, selectedPath: "file-2")
    XCTAssertEqual(state.expanded, ["file-2"])
    await state.reload(context: context([GitChangedFile(path: "file-1")]), provider: .unavailable)
    XCTAssertTrue(state.expanded.isEmpty)
  }

  func testLateResultCannotReplaceReopenedFile() async {
    let state = GitSidebarDiffState()
    let started = expectation(description: "both requests started")
    started.expectedFulfillmentCount = 2
    var requests: [CheckedContinuation<DiffFile, Never>] = []
    let provider = GitSidebarDiffProvider(statistics: { _, _ in [:] }, file: { _, _, _ in
      await withCheckedContinuation { continuation in
        requests.append(continuation)
        started.fulfill()
      }
    })
    await state.reload(context: context([GitChangedFile(path: "same")]), provider: provider)
    state.toggle("same", fileCount: 1, provider: provider)
    await Task.yield()
    state.toggle("same", fileCount: 1, provider: provider)
    state.toggle("same", fileCount: 1, provider: provider)
    await fulfillment(of: [started], timeout: 2)
    requests[1].resume(returning: file("new"))
    for _ in 0..<20 where state.files["same"] == nil { await Task.yield() }
    XCTAssertEqual(state.files["same"]?.fileID, "new")
    requests[0].resume(returning: file("old"))
    for _ in 0..<20 { await Task.yield() }
    XCTAssertEqual(state.files["same"]?.fileID, "new")
    state.toggle("same", fileCount: 1, provider: provider)
    XCTAssertTrue(state.files.isEmpty)
  }

  func testRepositorySwitchRejectsOldPreview() async {
    let state = GitSidebarDiffState()
    let started = expectation(description: "old preview started")
    var pending: CheckedContinuation<DiffFile, Never>?
    let provider = GitSidebarDiffProvider(statistics: { _, _ in [:] }, file: { _, _, _ in
      await withCheckedContinuation { continuation in
        pending = continuation
        started.fulfill()
      }
    })
    await state.reload(context: context([GitChangedFile(path: "same")]), provider: provider)
    state.select("same", provider: provider)
    await fulfillment(of: [started], timeout: 2)
    await state.reload(context: context([GitChangedFile(path: "same")], root: "/other"), provider: provider)
    pending?.resume(returning: file("old"))
    for _ in 0..<20 { await Task.yield() }
    XCTAssertTrue(state.expanded.isEmpty)
    XCTAssertTrue(state.files.isEmpty)
    XCTAssertTrue(state.statistics.isEmpty)
  }

  func testLateStatisticsCannotOverwriteNewerRefresh() async {
    let state = GitSidebarDiffState()
    let started = expectation(description: "statistics started")
    started.expectedFulfillmentCount = 2
    var pending: [CheckedContinuation<[String: DiffStats], Never>] = []
    let provider = GitSidebarDiffProvider(statistics: { _, _ in
      await withCheckedContinuation { continuation in
        pending.append(continuation)
        started.fulfill()
      }
    }, file: { _, _, _ in throw CancellationError() })
    let context = context([GitChangedFile(path: "same")])
    let old = Task { await state.reload(context: context, provider: provider) }
    while pending.isEmpty { await Task.yield() }
    let new = Task { await state.reload(context: context, provider: provider) }
    await fulfillment(of: [started], timeout: 2)
    let latest = ["same": DiffStats(additions: 2, deletions: 1)]
    pending[1].resume(returning: latest)
    await new.value
    pending[0].resume(returning: ["same": DiffStats(additions: 99, deletions: 0)])
    await old.value
    XCTAssertEqual(state.statistics, latest)
  }

  func testRefreshKeepsMountedPreviewUntilReplacementArrives() async {
    let state = GitSidebarDiffState()
    let started = expectation(description: "replacement requested")
    var pending: CheckedContinuation<DiffFile, Never>?
    let original = file("original")
    let immediate = GitSidebarDiffProvider(statistics: { _, _ in [:] }, file: { _, _, _ in original })
    let context = context([GitChangedFile(path: "same")])
    await state.reload(context: context, provider: immediate)
    state.select("same", provider: immediate)
    for _ in 0..<20 where state.files["same"] == nil { await Task.yield() }
    XCTAssertEqual(state.files["same"], original)
    let refreshing = GitSidebarDiffProvider(statistics: { _, _ in [:] }, file: { _, _, _ in
      await withCheckedContinuation { continuation in
        pending = continuation
        started.fulfill()
      }
    })
    await state.reload(context: context, provider: refreshing)
    await fulfillment(of: [started], timeout: 2)
    XCTAssertEqual(state.files["same"], original, "Refresh must not replace an existing preview with a loading view")
    pending?.resume(returning: file("updated"))
    for _ in 0..<20 where state.files["same"]?.fileID != "updated" { await Task.yield() }
    XCTAssertEqual(state.files["same"]?.fileID, "updated")
    await state.reload(context: self.context([]), provider: immediate)
    XCTAssertTrue(state.files.isEmpty, "A removed file must release its preview")
  }

  func testToggleAllClosesAnyExpandedFileThenExpandsDisplayedFiles() async {
    let state = GitSidebarDiffState()
    let paths = (1...20).map { "file-\($0)" }
    await state.reload(context: context(paths.map { GitChangedFile(path: $0) }), provider: .unavailable)
    state.toggle("file-3", fileCount: 20, provider: .unavailable)
    state.toggleAll(paths: paths, provider: .unavailable)
    XCTAssertTrue(state.expanded.isEmpty)
    state.toggleAll(paths: paths, provider: .unavailable)
    XCTAssertEqual(state.expanded, Set(paths))
    state.toggleAll(paths: paths, provider: .unavailable)
    await state.reload(context: context((paths + ["file-21"]).map { GitChangedFile(path: $0) }),
      provider: .unavailable)
    state.toggleAll(paths: ["file-21"], provider: .unavailable)
    XCTAssertEqual(state.expanded, ["file-21"])
    state.toggleAll(paths: ["file-21"], provider: .unavailable)
    await state.reload(context: context((paths + ["file-21"]).map { GitChangedFile(path: $0) }),
      provider: .unavailable, selectedPath: "file-21")
    XCTAssertTrue(state.expanded.isEmpty, "Refresh must preserve Collapse All in selected-file mode")
    state.stop()
  }

  func testModeSwitchClearsPreviewAndRejectsOldResult() async {
    let state = GitSidebarDiffState()
    let started = expectation(description: "unstaged preview started")
    var pending: CheckedContinuation<DiffFile, Never>?
    let provider = GitSidebarDiffProvider(statistics: { _, _ in [:] }, file: { _, _, mode in
      XCTAssertEqual(mode, .unstaged)
      return await withCheckedContinuation { pending = $0; started.fulfill() }
    })
    let context = context([GitChangedFile(path: "same", stagedState: .modified, unstagedState: .modified)])
    await state.reload(context: context, provider: provider)
    state.select("same", provider: provider)
    await fulfillment(of: [started], timeout: 2)
    await state.reload(context: context, provider: provider, mode: .staged)
    pending?.resume(returning: file("old"))
    for _ in 0..<20 { await Task.yield() }
    XCTAssertEqual(state.mode, .staged)
    XCTAssertTrue(state.expanded.isEmpty)
    XCTAssertTrue(state.files.isEmpty)
    XCTAssertFalse(GitSidebarDiffState.includes(GitChangedFile(path: "unstaged"), mode: .staged))
    XCTAssertTrue(GitSidebarDiffState.includes(GitChangedFile(path: "mixed", stagedState: .modified), mode: .staged))
  }

  private func file(_ id: String) -> DiffFile {
    DiffFile(fileID: id, displayPath: "same", oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 0, deletions: 0), language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: [], fallback: nil)
  }

  private func context(_ files: [GitChangedFile], root: String = "/test") -> GitFocusedRepoContext {
    let repositoryID = GitRepositoryID(root: root)
    let snapshot = GitRepositorySnapshot(repositoryID: repositoryID, displayName: "test",
      branch: GitBranchSnapshot(currentName: "main"),
      workingTree: GitWorkingTreeSnapshot(changedFiles: files), recentHistory: [], stashes: [],
      availability: GitRepositoryAvailability(state: .available))
    return GitFocusedRepoContext(workspaceID: "workspace", workspaceTabID: "tab",
      sourcePaneContentID: "pane", sourcePaneTitle: "Terminal", sourcePaneIndex: 0,
      localCWD: root, cwdSource: .shellReported, terminalProviderGeneration: 1,
      repositoryID: repositoryID, repoRoot: root, pathKind: .directory, snapshot: snapshot,
      resolvedAt: Date(timeIntervalSince1970: 1), requestID: GitRequestID("request"), contextGeneration: 1)
  }
}
