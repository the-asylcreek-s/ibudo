import Foundation
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitSidebarScopedReadTests: XCTestCase {
  private final class Reads: @unchecked Sendable {
    var paths: [String] = []
    var hold: Set<String> = []
    var held: [CheckedContinuation<Void, Never>] = []
  }

  private let rows = [GitChangedFile(path: "a"), GitChangedFile(path: "b")]

  private func provider(_ reads: Reads) -> GitSidebarDiffProvider {
    GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, path, _ in
      reads.paths.append(path.rawValue)
      if reads.hold.contains(path.rawValue) {
        await withCheckedContinuation { reads.held.append($0) }
      }
      return Self.file(path.rawValue)
    })
  }

  /// A state with both rows expanded and read once under an empty change log.
  private func expandedState(_ reads: Reads) async -> GitSidebarDiffState {
    let state = GitSidebarDiffState()
    await state.reload(context: context(log: GitContentChangeLog()), provider: provider(reads))
    for path in ["a", "b"] { state.toggle(path, fileCount: 2, provider: provider(reads)) }
    await state.prepare(paths: ["a", "b"], provider: provider(reads))
    XCTAssertEqual(Set(reads.paths), ["a", "b"])
    reads.paths.removeAll()
    return state
  }

  private func reload(
    _ state: GitSidebarDiffState, _ reads: Reads, context: GitFocusedRepoContext
  ) async {
    await state.reload(context: context, provider: provider(reads))
    await state.prepare(paths: ["a", "b"], provider: provider(reads))
  }

  func testRefreshReadsOnlyThePathTheLogNames() async {
    let reads = Reads()
    let state = await expandedState(reads)
    var log = GitContentChangeLog()
    log.record(.paths(["a"]))
    await reload(state, reads, context: context(log: log))
    XCTAssertEqual(reads.paths, ["a"])
  }

  func testACancelledReloadDoesNotLoseThePathItWasReading() async {
    let reads = Reads()
    let state = await expandedState(reads)
    var log = GitContentChangeLog()
    log.record(.paths(["a"]))
    reads.hold = ["a"]
    await state.reload(context: context(log: log), provider: provider(reads))
    for _ in 0..<200 where reads.held.isEmpty { await Task.yield() }
    XCTAssertEqual(reads.held.count, 1, "the first reload's read of a is in flight")

    reads.hold = []
    reads.paths.removeAll()
    log.record(.paths(["b"]))
    await reload(state, reads, context: context(log: log))
    XCTAssertEqual(Set(reads.paths), ["a", "b"])
    reads.held.forEach { $0.resume() }
  }

  func testWithoutALogEveryExpandedPathIsRead() async {
    let reads = Reads()
    let state = await expandedState(reads)
    await reload(state, reads, context: context(log: nil))
    XCTAssertEqual(Set(reads.paths), ["a", "b"])
  }

  func testANewOwnerReadsEveryExpandedPath() async {
    let reads = Reads()
    let state = await expandedState(reads)
    await reload(state, reads, context: context(log: GitContentChangeLog(), generation: 2))
    XCTAssertEqual(Set(reads.paths), ["a", "b"])
  }

  func testAFailedReadIsTriedAgainEvenWhenTheLogNamesNothing() async {
    let reads = Reads()
    let state = GitSidebarDiffState()
    var failing = true
    let flaky = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, path, _ in
      reads.paths.append(path.rawValue)
      if failing { throw CancellationError() }
      return Self.file(path.rawValue)
    })
    await state.reload(context: context(log: GitContentChangeLog()), provider: flaky)
    state.toggle("a", fileCount: 2, provider: flaky)
    await state.prepare(paths: ["a"], provider: flaky)
    XCTAssertNil(state.files["a"])
    failing = false
    reads.paths.removeAll()
    await state.reload(context: context(log: GitContentChangeLog()), provider: flaky)
    await state.prepare(paths: ["a"], provider: flaky)
    XCTAssertEqual(reads.paths, ["a"])
    XCTAssertNotNil(state.files["a"])
  }

  private static func file(_ path: String) -> DiffFile {
    DiffFile(fileID: path, displayPath: path, oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 0, deletions: 0), language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: [], fallback: nil)
  }

  private func context(log: GitContentChangeLog?, generation: Int = 1) -> GitFocusedRepoContext {
    let repositoryID = GitRepositoryID(root: "/test")
    let snapshot = GitRepositorySnapshot(repositoryID: repositoryID, displayName: "test",
      branch: GitBranchSnapshot(currentName: "main"),
      workingTree: GitWorkingTreeSnapshot(changedFiles: rows), recentHistory: [], stashes: [],
      availability: GitRepositoryAvailability(state: .available))
    return GitFocusedRepoContext(workspaceID: "workspace", workspaceTabID: "tab",
      sourcePaneContentID: "pane", sourcePaneTitle: "Terminal", sourcePaneIndex: 0,
      localCWD: "/test", cwdSource: .shellReported, terminalProviderGeneration: 1,
      repositoryID: repositoryID, repoRoot: "/test", pathKind: .directory, snapshot: snapshot,
      resolvedAt: Date(timeIntervalSince1970: 1), requestID: GitRequestID("request"),
      contextGeneration: generation, contentChanges: log)
  }
}
