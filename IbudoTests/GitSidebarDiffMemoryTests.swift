import IbudoCore
import XCTest

@testable import IbudoAppShell

/// What the Git panel shows again after it was closed or showed something else.
@MainActor
final class GitSidebarDiffMemoryTests: XCTestCase {
  func testEachTabAndRepositoryKeepsItsOwnDiffs() {
    let memory = GitSidebarDiffMemory()
    let first = memory.diffs(for: context())

    XCTAssertFalse(memory.diffs(for: context(root: "/other")) === first)
    XCTAssertFalse(memory.diffs(for: context(tab: "tab-b")) === first)
    XCTAssertTrue(memory.diffs(for: context(generation: 9)) === first)

    memory.forgetTabs(except: ["tab-b"])
    XCTAssertFalse(memory.diffs(for: context()) === first)
  }

  func testOnlyTheRepositoriesShownLastAreKept() {
    let memory = GitSidebarDiffMemory()
    let oldest = memory.diffs(for: context(root: "/0"))
    let second = memory.diffs(for: context(root: "/1"))
    for index in 2..<GitSidebarDiffMemory.repositoryLimit { _ = memory.diffs(for: context(root: "/\(index)")) }
    XCTAssertTrue(memory.diffs(for: context(root: "/0")) === oldest, "Showing it again makes it recent")

    _ = memory.diffs(for: context(root: "/new"))

    XCTAssertTrue(memory.diffs(for: context(root: "/0")) === oldest)
    XCTAssertFalse(memory.diffs(for: context(root: "/1")) === second)
  }

  func testANewPanelShowsKeptDiffsAndMarksWhileItReadsThemAgain() async throws {
    let state = GitSidebarDiffState()
    let first = UUID()
    let paths = ["same", "changed"]
    var provider = GitSidebarDiffProvider(
      statistics: { _ in ["same": DiffStats(additions: 4, deletions: 2)] },
      file: { _, path, _ in self.file(path.value, "old") })
    await state.reload(context: context(paths), provider: provider, viewer: first)
    for path in paths { state.toggle(path, fileCount: 2, provider: provider) }
    try await eventually { paths.allSatisfy(state.canMarkReviewed) }
    paths.forEach(state.toggleReviewed)
    state.leave(first)

    var held: [CheckedContinuation<Void, Never>] = []
    provider.file = { _, path, _ in
      await withCheckedContinuation { held.append($0) }
      return self.file(path.value, path.value == "same" ? "old" : "new")
    }
    await state.reload(context: context(paths), provider: provider, viewer: UUID())
    try await eventually { held.count == 2 }
    XCTAssertEqual(state.files["changed"], [file("changed", "old")])
    XCTAssertEqual(state.expanded, Set(paths))
    XCTAssertEqual(state.reviewedPaths, Set(paths))
    XCTAssertEqual(state.availableStatistics["same"]?.additions, 4)

    held.forEach { $0.resume() }
    try await eventually { state.files["changed"] == [self.file("changed", "new")] }
    XCTAssertEqual(state.reviewedPaths, ["same"], "A file that changed meanwhile has to be viewed again")
  }

  /// SwiftUI can remove the old panel after the new one appeared.
  func testAPanelThatLeavesLateDoesNotStopTheNextOnesReads() async throws {
    let state = GitSidebarDiffState()
    let first = UUID()
    var provider = GitSidebarDiffProvider(
      statistics: { _ in [:] }, file: { _, path, _ in self.file(path.value, "old") })
    await state.reload(context: context(["same"]), provider: provider, viewer: first)
    state.toggle("same", fileCount: 1, provider: provider)
    try await eventually { state.files["same"] != nil }

    var held: CheckedContinuation<Void, Never>?
    provider.file = { _, path, _ in
      await withCheckedContinuation { held = $0 }
      return self.file(path.value, "new")
    }
    await state.reload(context: context(["same"]), provider: provider, viewer: UUID())
    try await eventually { held != nil }
    state.leave(first)
    held?.resume()

    try await eventually { state.files["same"] == [self.file("same", "new")] }
  }

  func testABranchStaysOnScreenWhileItIsReadAgainOnReturn() async throws {
    let state = GitSidebarCapturedDiffState()
    let branch = CapturedDiffSource.branch(GitBranchScopeRefs())
    var provider = GitSidebarDiffProvider(
      statistics: { _ in [:] }, file: { _, path, _ in self.file(path.value, "old") })
    provider.capturedDocument = { _, _, _ in
      self.document([self.file("same", "old"), self.file("changed", "old"), self.file("gone", "old")])
    }
    await state.load(context: context(), source: branch, provider: provider)
    state.toggleAllReviewed()
    state.toggle("same")
    state.leave()

    struct Unreachable: Error {}
    provider.capturedDocument = { _, _, _ in throw Unreachable() }
    await state.load(context: context(), source: branch, provider: provider)
    XCTAssertNil(state.failure)
    XCTAssertEqual(state.paths.count, 3, "A failed read keeps the diff already shown")

    var held: CheckedContinuation<Void, Never>?
    provider.capturedDocument = { _, _, _ in
      await withCheckedContinuation { held = $0 }
      return self.document([self.file("same", "old"), self.file("changed", "new")])
    }
    let read = Task { await state.load(context: context(), source: branch, provider: provider) }
    try await eventually { held != nil }
    XCTAssertEqual(state.paths.count, 3)
    held?.resume()
    await read.value

    XCTAssertEqual(state.files(at: "changed"), [file("changed", "new")])
    XCTAssertEqual(state.reviewedPaths, ["same"])
    XCTAssertEqual(state.expanded, ["same"])
  }

  /// A large branch lists its files and reads each one when it is shown. Marked ones are read
  /// without being shown.
  func testAListedFilesMarkIsCheckedWithoutShowingTheFile() async {
    let state = GitSidebarCapturedDiffState()
    let branch = CapturedDiffSource.branch(GitBranchScopeRefs())
    let listed = ["failing", "same", "changed"].map { file($0, nil) }
    struct Unreachable: Error {}
    var content = "old"
    var provider = GitSidebarDiffProvider(
      statistics: { _ in [:] }, file: { _, path, _ in self.file(path.value, "old") })
    provider.capturedDocument = { _, _, _ in self.document(listed) }
    provider.capturedFile = { _, _, _, file in
      if file.displayPath == "failing", content == "new" { throw Unreachable() }
      return self.file(file.displayPath, file.displayPath == "changed" ? content : "old")
    }
    await state.load(context: context(), source: branch, provider: provider)
    for file in listed { await state.loadFile(file, context: context(), provider: provider) }
    state.toggleAllReviewed()
    state.leave()

    content = "new"
    await state.load(context: context(), source: branch, provider: provider)
    XCTAssertEqual(state.reviewedPaths, ["failing", "same", "changed"])
    // The view loads again because the token moved.
    await state.load(context: context(), source: branch, provider: provider)

    XCTAssertEqual(state.reviewedPaths, ["failing", "same"], "A failed read says nothing about the content")
  }

  func testRefreshChecksAListedFilesMarkWithoutShowingTheFile() async {
    let state = GitSidebarCapturedDiffState()
    let branch = CapturedDiffSource.branch(GitBranchScopeRefs())
    let listed = ["same", "changed"].map { file($0, nil) }
    var content = "old"
    var provider = GitSidebarDiffProvider(
      statistics: { _ in [:] }, file: { _, path, _ in self.file(path.value, "old") })
    provider.capturedDocument = { _, _, _ in self.document(listed) }
    provider.capturedFile = { _, _, _, file in
      self.file(file.displayPath, file.displayPath == "changed" ? content : "old")
    }
    await state.load(context: context(), source: branch, provider: provider)
    for file in listed { await state.loadFile(file, context: context(), provider: provider) }
    state.toggleAllReviewed()

    content = "new"
    state.reload()
    let token = state.reloadToken
    await state.load(context: context(), source: branch, provider: provider)
    XCTAssertNotEqual(state.reloadToken, token, "The view only loads again when the token moves")
    await state.load(context: context(), source: branch, provider: provider)

    XCTAssertEqual(state.reviewedPaths, ["same"])
  }

  /// Listed files are numbered, so the same ID can be another file after the branch moved.
  func testAFileReadForTheOldBranchDiffIsNotShownInTheNewOne() async throws {
    let state = GitSidebarCapturedDiffState()
    let branch = CapturedDiffSource.branch(GitBranchScopeRefs())
    var provider = GitSidebarDiffProvider(
      statistics: { _ in [:] }, file: { _, path, _ in self.file(path.value, "old") })
    provider.capturedDocument = { _, _, _ in self.document([self.file("first", nil, id: "0")]) }
    var held: CheckedContinuation<Void, Never>?
    provider.capturedFile = { _, _, _, file in
      await withCheckedContinuation { held = $0 }
      return self.file(file.displayPath, "old", id: file.fileID)
    }
    await state.load(context: context(), source: branch, provider: provider)
    let late = Task {
      await state.loadFile(self.file("first", nil, id: "0"), context: self.context(), provider: provider)
    }
    try await eventually { held != nil }
    state.leave()
    provider.capturedDocument = { _, _, _ in self.document([self.file("second", nil, id: "0")]) }
    await state.load(context: context(), source: branch, provider: provider)
    held?.resume()
    await late.value

    XCTAssertEqual(state.files(at: "second"), [file("second", nil, id: "0")])
  }

  func testAFailedSecondReadKeepsTheFileThatWasRead() async throws {
    let state = GitSidebarCapturedDiffState()
    struct Unreachable: Error {}
    var provider = GitSidebarDiffProvider(
      statistics: { _ in [:] }, file: { _, path, _ in self.file(path.value, "old") })
    provider.capturedDocument = { _, _, _ in self.document([self.file("open", nil)]) }
    var held: CheckedContinuation<Void, Never>?
    provider.capturedFile = { _, _, _, _ in
      await withCheckedContinuation { held = $0 }
      throw Unreachable()
    }
    await state.load(context: context(), source: .branch(GitBranchScopeRefs()), provider: provider)
    let late = Task { [provider] in
      await state.loadFile(self.file("open", nil), context: self.context(), provider: provider)
    }
    try await eventually { held != nil }
    provider.capturedFile = { _, _, _, file in self.file(file.displayPath, "old") }
    await state.loadFile(file("open", nil), context: context(), provider: provider)
    held?.resume()
    await late.value

    XCTAssertEqual(state.files(at: "open"), [file("open", "old")])
  }

  private func eventually(
    _ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    for _ in 0..<1000 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTFail("Timed out waiting for condition", file: file, line: line)
  }

  private func document(_ files: [DiffFile]) -> GitSidebarCapturedRead {
    GitSidebarCapturedRead(document: DiffDocument(documentID: "captured", sourceKey: "captured", generation: 1,
      files: files, summary: DiffDocumentSummary(filesChanged: files.count, additions: 1, deletions: 0),
      renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 0), capabilities: .disabled))
  }

  /// Nil content is a file that is listed but not read.
  private func file(_ path: String, _ content: String?, id: String? = nil) -> DiffFile {
    let hunks = content.map {
      [DiffHunk(hunkID: "h", header: "@@ -0,0 +1 @@",
        oldRange: DiffRange(start: 0, count: 0), newRange: DiffRange(start: 1, count: 1),
        lines: [DiffLine(lineID: "l", kind: .addition, oldLineNumber: nil, newLineNumber: 1, content: $0)])]
    }
    return DiffFile(fileID: id ?? path, displayPath: path, oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 1, deletions: 0), language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: hunks, fallback: nil, lane: .unstaged,
      loadState: content == nil ? .unloaded : nil)
  }

  private func context(
    _ paths: [String] = [], root: String = "/repo", tab: WorkspaceTabID = "tab-a", generation: Int = 1
  ) -> GitFocusedRepoContext {
    let repositoryID = GitRepositoryID(root: root)
    let files = paths.map {
      GitChangedFile(path: $0, status: .modified, unstagedState: .modified, bucket: .unstaged)
    }
    let snapshot = GitRepositorySnapshot(repositoryID: repositoryID, displayName: "test",
      branch: GitBranchSnapshot(currentName: "main"),
      workingTree: GitWorkingTreeSnapshot(statusBuckets: [.unstaged], changedFiles: files),
      availability: GitRepositoryAvailability(state: .available))
    return GitFocusedRepoContext(workspaceID: "workspace", workspaceTabID: tab,
      sourcePaneContentID: "pane", sourcePaneTitle: "Terminal", sourcePaneIndex: 0, localCWD: root,
      cwdSource: .shellReported, repositoryID: repositoryID, repoRoot: root, pathKind: .directory,
      snapshot: snapshot, resolvedAt: Date(timeIntervalSince1970: 1), requestID: GitRequestID("request"),
      contextGeneration: generation)
  }
}
