import Foundation
import IbudoCore
import XCTest
@testable import IbudoAppShell

@MainActor
final class GitSidebarConflictTests: XCTestCase {
  func testResolvedContentHasNoConflictSections() throws {
    let original = try snapshot("before\n<<<<<<< current\nours\n=======\ntheirs\n>>>>>>> incoming\nafter\n")
    let originalSections = GitSidebarConflictSection.sections(snapshot: original)
    XCTAssertEqual(originalSections.compactMap(\.region).count, 1)
    let data = try original.document.replacing(regionID: original.document.regions[0].id, with: .both)
    let resolved = try snapshot(String(decoding: data, as: UTF8.self))
    let sections = GitSidebarConflictSection.sections(snapshot: resolved)
    XCTAssertTrue(sections.allSatisfy { $0.region == nil })
    XCTAssertEqual(sections.flatMap(\.hunks).flatMap(\.lines).map(\.content), ["before", "ours", "theirs", "after"])
  }

  func testConflictSectionsPreserveMarkersBaseAndWorkingFileLineNumbers() throws {
    let text = "before\n<<<<<<< feature\nours\n||||||| base\noriginal\n=======\ntheirs\n>>>>>>> main\nafter\n"
    let file = try snapshot(text)
    let sections = GitSidebarConflictSection.sections(snapshot: file)
    let conflict = try XCTUnwrap(sections.first { $0.region != nil })
    let lines = conflict.hunks.flatMap(\.lines)
    XCTAssertEqual(lines.map(\.content), ["<<<<<<< feature", "ours", "||||||| base", "original", "=======", "theirs", ">>>>>>> main"])
    XCTAssertEqual(lines.compactMap(\.newLineNumber), Array(2...8))
    XCTAssertTrue(lines.allSatisfy { $0.kind == .context && $0.oldLineNumber == nil })
    XCTAssertEqual(sections.flatMap(\.hunks).flatMap(\.lines).map(\.content),
      text.split(separator: "\n").map(String.init))
  }

  func testConflictCheckboxRequiresMarkerFreeUnblockedContent() throws {
    let unresolved = try snapshot("<<<<<<< current\na\n=======\nb\n>>>>>>> incoming\n")
    XCTAssertFalse(GitSidebarConflictPresentation(snapshot: unresolved, canUndo: true).canStage)
    let resolved = try snapshot("a\n")
    XCTAssertTrue(GitSidebarConflictPresentation(snapshot: resolved, canUndo: true).canStage)
    XCTAssertFalse(GitSidebarConflictPresentation(snapshot: resolved, canUndo: false, isBlocked: true).canStage)
  }

  func testStagingKeepsPreviewUntilRefreshedStatusRemovesRow() async throws {
    let state = GitSidebarDiffState()
    let resolved = try snapshot("resolved content\n")
    var provider = provider(resolved)
    let staged = expectation(description: "file staged")
    provider.conflictAction = { _, _, action in
      guard case .stage = action else { throw GitConflictServiceError.staleSnapshot }
      staged.fulfill()
      return nil
    }
    await state.reload(context: context(), provider: provider)
    await state.prepare(paths: ["file.txt"], provider: provider)
    state.performConflict(.stage, path: "file.txt", provider: provider)
    await fulfillment(of: [staged], timeout: 2)
    for _ in 0..<100 where !state.conflictBusy.isEmpty { await Task.yield() }
    XCTAssertTrue(state.conflictBusy.isEmpty)
    XCTAssertNil(state.conflicts["file.txt"])
    XCTAssertEqual(state.files["file.txt"], resolved.diff)

    await state.reload(context: context(conflicted: false), provider: provider)
    XCTAssertNil(state.files["file.txt"])
    XCTAssertFalse(state.expanded.contains("file.txt"))
  }

  func testStagingCompletionDoesNotRestorePreviewRemovedByRefresh() async throws {
    let state = GitSidebarDiffState()
    let resolved = try snapshot("resolved content\n")
    var provider = provider(resolved)
    let started = expectation(description: "staging started")
    var release: CheckedContinuation<GitSidebarConflictPresentation?, Never>?
    provider.conflictAction = { _, _, _ in
      await withCheckedContinuation { release = $0; started.fulfill() }
    }
    await state.reload(context: context(), provider: provider)
    await state.prepare(paths: ["file.txt"], provider: provider)
    state.performConflict(.stage, path: "file.txt", provider: provider)
    await fulfillment(of: [started], timeout: 2)
    await state.reload(context: context(conflicted: false), provider: provider)
    XCTAssertNil(state.files["file.txt"])
    release?.resume(returning: nil)
    for _ in 0..<100 where !state.conflictBusy.isEmpty { await Task.yield() }
    XCTAssertTrue(state.conflictBusy.isEmpty)
    XCTAssertNil(state.files["file.txt"])
    XCTAssertNil(state.conflicts["file.txt"])
  }

  func testRepositorySwitchLoadsSamePathWhileOldActionIsPending() async throws {
    let state = GitSidebarDiffState()
    let first = try snapshot("<<<<<<< current\na\n=======\nb\n>>>>>>> incoming\n<<<<<<< current\nc\n=======\nd\n>>>>>>> incoming\n")
    let second = try snapshot("other repository\n", root: "/other")
    var provider = provider(first)
    let started = expectation(description: "action started")
    var continuation: CheckedContinuation<GitSidebarConflictPresentation?, Never>?
    provider.conflictAction = { _, _, _ in
      await withCheckedContinuation { continuation = $0; started.fulfill() }
    }
    await state.reload(context: context(), provider: provider)
    await state.prepare(paths: ["file.txt"], provider: provider)
    state.performConflict(.accept(regionID: 0, choice: .current), path: "file.txt", provider: provider)
    await fulfillment(of: [started], timeout: 2)
    state.performConflict(.accept(regionID: first.document.regions[1].id, choice: .incoming), path: "file.txt", provider: provider)
    XCTAssertEqual(state.conflictQueue.entries.count, 2)
    let otherProvider = self.provider(second)
    await state.reload(context: context(root: "/other"), provider: otherProvider)
    await state.prepare(paths: ["file.txt"], provider: otherProvider)
    XCTAssertEqual(state.conflicts["file.txt"]?.snapshot, second)
    continuation?.resume(returning: GitSidebarConflictPresentation(snapshot: first, canUndo: true))
    for _ in 0..<100 { await Task.yield() }
    XCTAssertEqual(state.conflicts["file.txt"]?.snapshot, second)
    XCTAssertFalse(state.conflictBusy.contains("file.txt"))
    XCTAssertTrue(state.conflictQueue.entries.isEmpty)
  }

  func testSameDirectoryPaneSwitchDropsQueuedConflictActionsAndLateResults() async throws {
    let state = GitSidebarDiffState()
    let first = try snapshot("<<<<<<< current\na\n=======\nb\n>>>>>>> incoming\n")
    let second = try snapshot("resolved externally\n")
    var oldProvider = provider(first)
    let started = expectation(description: "old pane action started")
    var pending: CheckedContinuation<GitSidebarConflictPresentation?, Never>?
    oldProvider.conflictAction = { _, _, _ in
      await withCheckedContinuation { pending = $0; started.fulfill() }
    }
    await state.reload(context: context(), provider: oldProvider)
    await state.prepare(paths: ["file.txt"], provider: oldProvider)
    state.performConflict(.accept(regionID: 0, choice: .current), path: "file.txt", provider: oldProvider)
    await fulfillment(of: [started], timeout: 2)
    let newProvider = provider(second)
    await state.reload(context: context(pane: "other-pane", generation: 2), provider: newProvider)
    XCTAssertTrue(state.conflictQueue.entries.isEmpty)
    XCTAssertTrue(state.conflictBusy.isEmpty)
    await state.prepare(paths: ["file.txt"], provider: newProvider)
    XCTAssertEqual(state.conflicts["file.txt"]?.snapshot, second)
    pending?.resume(returning: GitSidebarConflictPresentation(snapshot: first, canUndo: true))
    for _ in 0..<100 { await Task.yield() }
    XCTAssertEqual(state.conflicts["file.txt"]?.snapshot, second)
    XCTAssertTrue(state.conflictBusy.isEmpty)
  }

  func testUncertainActionRereadsCurrentContentWithoutUndo() async throws {
    let state = GitSidebarDiffState()
    let original = try snapshot("<<<<<<< current\na\n=======\nb\n>>>>>>> incoming\n<<<<<<< current\nc\n=======\nd\n>>>>>>> incoming\n")
    let current = try snapshot("content observed after interruption\n")
    var provider = provider(original)
    var interrupted = false
    var writes = 0
    let reread = expectation(description: "authoritative reread")
    provider.conflictFile = { _, _ in
      if interrupted {
        reread.fulfill()
        return GitSidebarConflictPresentation(snapshot: current, canUndo: false,
          notice: "Review externally", isBlocked: true)
      }
      return GitSidebarConflictPresentation(snapshot: original, canUndo: false)
    }
    provider.conflictAction = { _, _, _ in
      writes += 1
      interrupted = true
      throw GitConflictServiceError.outcomeUncertain
    }
    await state.reload(context: context(), provider: provider)
    await state.prepare(paths: ["file.txt"], provider: provider)
    state.performConflict(.accept(regionID: 0, choice: .current), path: "file.txt", provider: provider)
    state.performConflict(.accept(regionID: original.document.regions[1].id, choice: .incoming), path: "file.txt", provider: provider)
    await fulfillment(of: [reread], timeout: 2)
    for _ in 0..<100 where state.conflicts["file.txt"]?.snapshot != current { await Task.yield() }
    XCTAssertEqual(state.conflicts["file.txt"]?.snapshot, current)
    XCTAssertEqual(state.conflicts["file.txt"]?.canUndo, false)
    XCTAssertEqual(state.conflicts["file.txt"]?.isBlocked, true)
    XCTAssertEqual(writes, 1)
    XCTAssertTrue(state.conflictQueue.entries.isEmpty)
  }

  func testQueuedChoicesRebaseIdenticalBlocksAndRejectDuplicateClicks() throws {
    let block = "<<<<<<< current\nsame ours\n=======\nsame theirs\n>>>>>>> incoming\n"
    let original = try snapshot(block + block + block + block)
    var queue = GitSidebarConflictActionQueue()
    let regions = original.document.regions
    XCTAssertTrue(queue.enqueue(snapshot: original, action: .accept(regionID: regions[0].id, choice: .both)))
    XCTAssertTrue(queue.enqueue(snapshot: original, action: .accept(regionID: regions[2].id, choice: .incoming)))
    XCTAssertTrue(queue.enqueue(snapshot: original, action: .accept(regionID: regions[3].id, choice: .current)))
    XCTAssertFalse(queue.enqueue(snapshot: original, action: .accept(regionID: regions[0].id, choice: .incoming)))
    XCTAssertFalse(queue.regionIDs(for: "file.txt").contains(regions[1].id))
    XCTAssertFalse(queue.enqueue(snapshot: original, action: .undo))
    var contents = original
    while let entry = queue.entries.first {
      XCTAssertEqual(entry.snapshot.capture, contents.capture)
      guard case .accept(let regionID, let choice) = entry.action else { return XCTFail("Expected choice") }
      contents = try snapshot(String(decoding: contents.document.replacing(regionID: regionID, with: choice), as: UTF8.self))
      try queue.completeFirst(result: GitSidebarConflictPresentation(snapshot: contents, canUndo: true))
    }
    XCTAssertEqual(String(decoding: contents.document.data, as: UTF8.self),
      "same ours\nsame theirs\n" + block + "same theirs\nsame ours\n")
    XCTAssertTrue(queue.paths.isEmpty)
  }

  func testChoicesAcrossFilesStaySerialAndUseUpdatedSnapshotsAfterRefresh() async throws {
    let block = "<<<<<<< current\na\n=======\nb\n>>>>>>> incoming\n"
    let first = try snapshot(block + block + block)
    let second = try snapshot(block, path: "second.txt")
    let state = GitSidebarDiffState()
    var provider = provider(first)
    provider.conflictFile = { _, path in
      GitSidebarConflictPresentation(snapshot: path == "second.txt" ? second : first, canUndo: false)
    }
    let started = expectation(description: "first write started")
    let completed = expectation(description: "all requested writes finished")
    completed.expectedFulfillmentCount = 3
    var release: CheckedContinuation<Void, Never>?
    var writes: [String] = []
    var active = 0
    provider.conflictAction = { [self] _, file, action in
      active += 1
      XCTAssertEqual(active, 1)
      writes.append(file.path)
      if writes.count == 1 {
        await withCheckedContinuation { release = $0; started.fulfill() }
      }
      guard case .accept(let regionID, let choice) = action else { throw GitConflictServiceError.staleSnapshot }
      let updated = try snapshot(String(decoding: file.document.replacing(regionID: regionID, with: choice),
        as: UTF8.self), path: file.path)
      active -= 1
      completed.fulfill()
      return GitSidebarConflictPresentation(snapshot: updated, canUndo: true)
    }
    let context = context(paths: ["file.txt", "second.txt"])
    await state.reload(context: context, provider: provider)
    await state.prepare(paths: ["file.txt", "second.txt"], provider: provider)
    state.performConflict(.accept(regionID: first.document.regions[0].id, choice: .both), path: "file.txt", provider: provider)
    await fulfillment(of: [started], timeout: 2)
    state.performConflict(.accept(regionID: second.document.regions[0].id, choice: .incoming), path: "second.txt", provider: provider)
    state.performConflict(.accept(regionID: first.document.regions[2].id, choice: .current), path: "file.txt", provider: provider)
    XCTAssertEqual(writes, ["file.txt"])
    XCTAssertEqual(state.conflictQueue.regionIDs(for: "file.txt"),
      [first.document.regions[0].id, first.document.regions[2].id])
    await state.reload(context: context, provider: provider)
    XCTAssertEqual(state.conflictQueue.entries.count, 3)
    release?.resume()
    await fulfillment(of: [completed], timeout: 2)
    for _ in 0..<100 where !state.conflictBusy.isEmpty { await Task.yield() }
    XCTAssertEqual(writes, ["file.txt", "second.txt", "file.txt"])
    XCTAssertEqual(state.conflicts["file.txt"]?.snapshot.document.regions.count, 1)
    XCTAssertEqual(String(decoding: try XCTUnwrap(state.conflicts["file.txt"]).snapshot.document.data, as: UTF8.self),
      "a\nb\n" + block + "a\n")
    XCTAssertTrue(state.conflictBusy.isEmpty)
  }

  func testQueueRejectsUnexpectedContentAndDropsOnlyAffectedFile() throws {
    let block = "<<<<<<< current\na\n=======\nb\n>>>>>>> incoming\n"
    let first = try snapshot(block + block)
    let second = try snapshot(block, path: "second.txt")
    var queue = GitSidebarConflictActionQueue()
    XCTAssertTrue(queue.enqueue(snapshot: first, action: .accept(regionID: first.document.regions[0].id, choice: .current)))
    XCTAssertTrue(queue.enqueue(snapshot: second, action: .accept(regionID: second.document.regions[0].id, choice: .incoming)))
    XCTAssertTrue(queue.enqueue(snapshot: first, action: .accept(regionID: first.document.regions[1].id, choice: .current)))
    XCTAssertThrowsError(try queue.completeFirst(result: GitSidebarConflictPresentation(
      snapshot: snapshot("external edit\n"), canUndo: false)))
    queue.remove(path: "file.txt")
    XCTAssertEqual(queue.entries.count, 1)
    XCTAssertEqual(queue.entries.first?.snapshot, second)
    var fileAction = GitSidebarConflictActionQueue()
    XCTAssertTrue(fileAction.enqueue(snapshot: second, action: .undo))
    XCTAssertFalse(fileAction.enqueue(snapshot: second, action: .accept(regionID: second.document.regions[0].id, choice: .current)))
  }

  func testStageAllRequiresEveryConflictPreviewToBeResolvedAndCurrent() async throws {
    let state = GitSidebarDiffState()
    defer { state.stop() }
    let current = context(paths: ["one.txt", "two.txt"])
    let resolved = try snapshot("resolved\n", path: "one.txt")
    let unresolved = try snapshot("<<<<<<< current\na\n=======\nb\n>>>>>>> incoming\n", path: "two.txt")
    let resolvedSecond = try snapshot("resolved too\n", path: "two.txt")
    var second = unresolved
    var provider = provider(resolved)
    provider.conflictFile = { _, path in
      GitSidebarConflictPresentation(snapshot: path == "one.txt" ? resolved : second, canUndo: false)
    }
    await state.reload(context: current, provider: provider)
    XCTAssertFalse(state.allConflictsResolved(in: current), "Unknown files cannot authorize Stage All")
    await state.prepare(paths: ["one.txt"], provider: provider)
    XCTAssertFalse(state.allConflictsResolved(in: current))
    await state.prepare(paths: ["two.txt"], provider: provider)
    XCTAssertFalse(state.allConflictsResolved(in: current), "An unrelated unresolved file still blocks Stage All")
    second = resolvedSecond
    await state.prepare(paths: ["two.txt"], provider: provider, revalidate: true)
    XCTAssertTrue(state.allConflictsResolved(in: current), "Resolved unmerged index entries may be staged together")
    await state.reload(context: current, provider: provider)
    XCTAssertFalse(state.allConflictsResolved(in: current), "Retained previews need a current read after refresh")
    await state.prepare(paths: ["one.txt", "two.txt"], provider: provider)
    XCTAssertTrue(state.allConflictsResolved(in: current))
    XCTAssertFalse(state.allConflictsResolved(in: context(root: "/other")))
  }

  func testLargeConflictListRechecksOffscreenResolutionWithoutLoadingOrdinaryDiffs() async throws {
    let state = GitSidebarDiffState()
    defer { state.stop() }
    let paths = (0...GitSidebarDiffState.multiFileLimit).map { "conflict-\($0).txt" }
    let current = context(paths: paths)
    let resolved = try Dictionary(uniqueKeysWithValues: paths.map { ($0, try snapshot("resolved\n", path: $0)) })
    let last = try XCTUnwrap(paths.last)
    let unresolved = try snapshot("<<<<<<< current\na\n=======\nb\n>>>>>>> incoming\n", path: last)
    var lastResolved = false
    var reads: Set<String> = []
    var ordinaryReads = 0
    var provider = GitSidebarDiffProvider(statistics: { _, _ in [:] }, file: { _, _, _ in
      ordinaryReads += 1
      return resolved[paths[0]]!.diff
    })
    provider.conflictFile = { _, path in
      reads.insert(path)
      return GitSidebarConflictPresentation(
        snapshot: path == last && !lastResolved ? unresolved : resolved[path]!, canUndo: false)
    }
    await state.reload(context: current, provider: provider, selectedPath: paths[0])
    await state.prepare(paths: [paths[0]], provider: provider)
    XCTAssertEqual(reads, Set(paths))
    XCTAssertFalse(state.allConflictsResolved(in: current))
    lastResolved = true
    reads.removeAll()
    await state.reload(context: current, provider: provider, selectedPath: last)
    await state.prepare(paths: [last], provider: provider)
    XCTAssertEqual(reads, Set(paths), "Earlier resolved paths must be checked again after a later resolution")
    XCTAssertTrue(state.allConflictsResolved(in: current))
    for path in paths {
      await state.prepare(paths: [path], provider: provider, revalidate: true)
    }
    XCTAssertLessThan(state.conflicts.count, paths.count, "Navigation must exercise conflict preview eviction")
    XCTAssertTrue(state.allConflictsResolved(in: current), "Eviction must preserve current resolution eligibility")
    XCTAssertEqual(ordinaryReads, 0)
    XCTAssertLessThanOrEqual(state.files.count, GitSidebarDiffState.multiFileLimit)
  }

  private func provider(_ snapshot: GitConflictFileSnapshot) -> GitSidebarDiffProvider {
    var provider = GitSidebarDiffProvider(statistics: { _, _ in [:] }, file: { _, _, _ in snapshot.diff })
    provider.conflictFile = { _, _ in GitSidebarConflictPresentation(snapshot: snapshot, canUndo: false) }
    return provider
  }

  private func snapshot(_ text: String, root: String = "/test", path: String = "file.txt") throws -> GitConflictFileSnapshot {
    let data = Data(text.utf8)
    let document = try GitConflictDocument.parse(data)
    let values = text.split(separator: "\n", omittingEmptySubsequences: false).dropLast()
    let lines = values.enumerated().map { index, value in
      DiffLine(lineID: "\(index)", kind: .context, oldLineNumber: index + 1, newLineNumber: index + 1, content: String(value))
    }
    let diff = DiffFile(fileID: path, displayPath: path, oldDisplayPath: nil, status: .unmerged,
      stats: DiffStats(additions: 0, deletions: 0), language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: [DiffHunk(hunkID: "h", header: "",
        oldRange: DiffRange(start: 1, count: lines.count), newRange: DiffRange(start: 1, count: lines.count), lines: lines)], fallback: nil)
    return GitConflictFileSnapshot(repositoryID: GitRepositoryID(root: root), path: path, document: document,
      markerWidth: 7, indexState: Data(), operationIdentity: Data(), fileIdentity: data,
      currentLabel: "current", incomingLabel: "incoming", diff: diff)
  }

  private func context(root: String = "/test", conflicted: Bool = true, paths: [String] = ["file.txt"],
    pane: PaneContentID = "pane", generation: Int = 1) -> GitFocusedRepoContext {
    let repositoryID = GitRepositoryID(root: root)
    let files = paths.map { GitChangedFile(path: $0, status: conflicted ? .conflicted : .modified,
      stagedState: conflicted ? .none : .modified, unstagedState: conflicted ? .modified : .none) }
    let snapshot = GitRepositorySnapshot(repositoryID: repositoryID, displayName: "test",
      branch: GitBranchSnapshot(currentName: "main"), workingTree: GitWorkingTreeSnapshot(changedFiles: files),
      recentHistory: [], stashes: [], availability: GitRepositoryAvailability(state: .available))
    return GitFocusedRepoContext(workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: pane,
      sourcePaneTitle: "Terminal", sourcePaneIndex: 0, localCWD: root, cwdSource: .shellReported,
      terminalProviderGeneration: 1, repositoryID: repositoryID, repoRoot: root, pathKind: .directory,
      snapshot: snapshot, resolvedAt: Date(), requestID: GitRequestID("request"), contextGeneration: generation)
  }
}
