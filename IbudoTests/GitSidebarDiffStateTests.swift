import Foundation
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitSidebarDiffStateTests: XCTestCase {
  func testPresentationIsNotReusedAcrossTabOrEndpointChanges() async {
    let rows = [GitChangedFile(path: "same")]
    let remote = GitRepositoryEndpoint.ssh(SSHPaneLaunchIdentity.testProfile(address: "other-host"))
    for next in [context(rows, tab: "other-tab"), context(rows, endpoint: remote)] {
      let state = GitSidebarDiffState()
      let original = file("original")
      let provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in original })
      await state.reload(context: context(rows), provider: provider)
      await state.prepare(paths: ["same"], provider: provider)
      await state.reload(context: next, provider: .unavailable)
      XCTAssertTrue(state.files.isEmpty)
      XCTAssertTrue(state.expanded.isEmpty)
    }
  }

  func testFolderChangeInsideTheRepositoryKeepsOpenDiffsAndViewedMarks() async {
    let state = GitSidebarDiffState()
    let original = reviewFile("before")
    let provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in original })
    let rows = [GitChangedFile(path: "same")]
    await state.reload(context: context(rows), provider: provider)
    state.select("same", provider: provider)
    for _ in 0..<100 where !state.canMarkReviewed("same") { await Task.yield() }
    state.toggleReviewed("same")

    await state.reload(
      context: context(rows, generation: 2, cwd: "/test/subdirectory"), provider: .unavailable)

    XCTAssertEqual(state.expanded, ["same"])
    XCTAssertEqual(state.files["same"], [original])
    XCTAssertEqual(state.reviewedPaths, ["same"])
  }

  func testSameDirectoryPaneSwitchRetainsPreviewsAndRejectsOldReads() async {
    for pane: PaneContentID in ["pane", "other-pane"] {
      let state = GitSidebarDiffState()
      let rows = [GitChangedFile(path: "same")]
      let original = file("original")
      let immediate = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in original })
      await state.reload(context: context(rows), provider: immediate)
      await state.prepare(paths: ["same"], provider: immediate)
      let syntax = state.syntaxState(for: "same")
      let started = expectation(description: "old read started")
      var pending: CheckedContinuation<DiffFile, Never>?
      let deferred = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in
        await withCheckedContinuation { pending = $0; started.fulfill() }
      })
      state.toggle("same", fileCount: 1, provider: deferred)
      await fulfillment(of: [started], timeout: 2)

      var receivedPane: PaneContentID?
      let replacement = file("replacement")
      let next = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { context, _, _ in
        receivedPane = context.sourcePaneContentID
        return replacement
      })
      await state.reload(context: context(rows, pane: pane, generation: 2), provider: next)
      XCTAssertEqual(state.expanded, ["same"])
      XCTAssertNotNil(state.files["same"]?.first, "Switching context must not blank the loaded diff")
      XCTAssertTrue(state.syntaxState(for: "same") === syntax)
      await state.prepare(paths: ["same"], provider: next)
      XCTAssertEqual(receivedPane, pane)
      XCTAssertEqual(state.files["same"]?.first, replacement)
      pending?.resume(returning: file("stale"))
      for _ in 0..<20 { await Task.yield() }
      XCTAssertEqual(state.files["same"]?.first, replacement)
    }
  }

  func testTabSuspensionRetainsCompletedPreviewAndSyntaxUntilOwnerChanges() async {
    let state = GitSidebarDiffState()
    let diff = file("same")
    var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in diff })
    var events: [GitSidebarDiagnostic] = []
    provider.diagnose = { _, event in events.append(event) }
    let owner = context([GitChangedFile(path: "same")])
    await state.reload(context: owner, provider: provider)
    await state.prepare(paths: ["same"], provider: provider)
    let syntax = state.syntaxState(for: "same")
    state.toggle("same", fileCount: 1, provider: provider)
    state.suspend()
    XCTAssertEqual(state.files["same"]?.first, diff)
    XCTAssertEqual(state.expanded, ["same"])
    XCTAssertTrue(state.syntaxState(for: "same") === syntax)
    await state.reload(context: owner, provider: provider)
    for _ in 0..<100 where !events.contains(where: { $0.operation == .load && $0.cacheHit }) { await Task.yield() }
    XCTAssertTrue(events.contains { $0.operation == .load && $0.cacheHit })
    XCTAssertTrue(state.syntaxState(for: "same") === syntax)
    await state.reload(context: context([], root: "/other"), provider: provider)
    XCTAssertTrue(state.files.isEmpty)
    XCTAssertTrue(state.expanded.isEmpty)
    XCTAssertFalse(state.syntaxState(for: "same") === syntax)
  }

  func testLoadDiagnosticsDistinguishColdLoadRevalidationAndFailure() async {
    let state = GitSidebarDiffState()
    var events: [GitSidebarDiagnostic] = []
    let diff = file("same")
    var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in diff })
    provider.diagnose = { _, event in events.append(event) }
    let owner = context([GitChangedFile(path: "same")])
    await state.reload(context: owner, provider: provider)
    await state.prepare(paths: ["same"], provider: provider)
    XCTAssertEqual(events.last?.operation, .load)
    XCTAssertEqual(events.last?.outcome, .succeeded)
    XCTAssertFalse(events.last!.cacheHit)
    state.select("same", provider: provider)
    for _ in 0..<100 where events.filter({ $0.operation == .load }).count < 2 { await Task.yield() }
    XCTAssertTrue(events.last!.cacheHit)
    XCTAssertTrue(events.last!.retainedStaleData)
    provider.file = { _, _, _ in throw CocoaError(.fileReadUnknown) }
    await state.reload(context: owner, provider: provider)
    for _ in 0..<100 where !events.contains(where: { $0.operation == .load && $0.outcome == .failed }) { await Task.yield() }
    let failure = events.last { $0.operation == .load && $0.outcome == .failed }
    XCTAssertTrue(failure?.retainedStaleData == true)
    XCTAssertTrue(failure?.needsAttention == true)
    XCTAssertNotNil(state.files["same"]?.first)
  }

  func testIgnoredFilesDoNotChangeTheThirtyFiveFileExpansionRule() async {
    let state = GitSidebarDiffState()
    let files = (1...35).map { GitChangedFile(path: "file-\($0)") }
    await state.reload(context: context(files), provider: .unavailable)
    state.toggle("file-1", fileCount: 35, provider: .unavailable)
    state.toggle("file-2", fileCount: 35, provider: .unavailable)
    await state.reload(context: context(files + [
      GitChangedFile(path: "ignored", status: .ignored, unstagedState: .ignored, bucket: .ignored)
    ]), provider: .unavailable)
    XCTAssertEqual(state.expanded, ["file-1", "file-2"])

    await state.reload(context: context(files + [GitChangedFile(path: "file-36")]),
      provider: .unavailable)
    XCTAssertEqual(state.expanded, ["file-2"])
    state.toggle("file-3", fileCount: 36, provider: .unavailable)
    XCTAssertEqual(state.expanded, ["file-3"])
    await state.reload(context: context([GitChangedFile(path: "file-1")]), provider: .unavailable)
    XCTAssertTrue(state.expanded.isEmpty)
  }

  func testPresentationChangeRestoresStoredExpansionWithinChangedPaths() async {
    let state = GitSidebarDiffState()
    let rows = [GitChangedFile(path: "a"), GitChangedFile(path: "b")]
    await state.reload(context: context(rows), provider: .unavailable)
    await state.reload(context: context(rows, root: "/other"), provider: .unavailable)
    XCTAssertTrue(state.expanded.isEmpty)
    await state.reload(context: context(rows), provider: .unavailable, restoredExpansion: ["a", "gone"])
    XCTAssertEqual(state.expanded, ["a"])

    let many = (1...35).map { GitChangedFile(path: "file-\($0)") } + [GitChangedFile(path: "sel")]
    await state.reload(context: context(many, root: "/many"), provider: .unavailable,
      selectedPath: "sel", restoredExpansion: ["file-1"])
    XCTAssertEqual(state.expanded, ["sel"])
  }

  func testLateResultCannotReplaceReopenedFile() async {
    let state = GitSidebarDiffState()
    let started = expectation(description: "both requests started")
    started.expectedFulfillmentCount = 2
    var requests: [CheckedContinuation<DiffFile, Never>] = []
    let provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in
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
    for _ in 0..<20 where state.files["same"]?.first == nil { await Task.yield() }
    XCTAssertEqual(state.files["same"]?.first?.fileID, "new")
    requests[0].resume(returning: file("old"))
    for _ in 0..<20 { await Task.yield() }
    XCTAssertEqual(state.files["same"]?.first?.fileID, "new")
    state.toggle("same", fileCount: 1, provider: provider)
    XCTAssertEqual(state.files["same"]?.first?.fileID, "new", "Collapse should retain a reusable preview")
  }

  func testRepositorySwitchRejectsOldPreview() async {
    let state = GitSidebarDiffState()
    let started = expectation(description: "old preview started")
    var pending: CheckedContinuation<DiffFile, Never>?
    let provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in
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
    let provider = GitSidebarDiffProvider(statistics: { _ in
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
    let immediate = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in original })
    let context = context([GitChangedFile(path: "same")])
    await state.reload(context: context, provider: immediate)
    state.select("same", provider: immediate)
    for _ in 0..<20 where state.files["same"]?.first == nil { await Task.yield() }
    XCTAssertEqual(state.files["same"]?.first, original)
    let refreshing = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in
      await withCheckedContinuation { continuation in
        pending = continuation
        started.fulfill()
      }
    })
    await state.reload(context: context, provider: refreshing)
    await fulfillment(of: [started], timeout: 2)
    XCTAssertEqual(state.files["same"]?.first, original, "Refresh must not replace an existing preview with a loading view")
    pending?.resume(returning: file("updated"))
    for _ in 0..<20 where state.files["same"]?.first?.fileID != "updated" { await Task.yield() }
    XCTAssertEqual(state.files["same"]?.first?.fileID, "updated")
    await state.reload(context: self.context([]), provider: immediate)
    XCTAssertTrue(state.files.isEmpty, "A removed file must release its preview")
  }

  func testToggleAllClosesAnyExpandedFileThenExpandsDisplayedFiles() async {
    let state = GitSidebarDiffState()
    let paths = (1...35).map { "file-\($0)" }
    await state.reload(context: context(paths.map { GitChangedFile(path: $0) }), provider: .unavailable)
    state.toggle("file-3", fileCount: 35, provider: .unavailable)
    state.toggleAll(paths: paths, provider: .unavailable)
    XCTAssertTrue(state.expanded.isEmpty)
    state.toggleAll(paths: paths, provider: .unavailable)
    XCTAssertEqual(state.expanded, Set(paths))
    state.toggleAll(paths: paths, provider: .unavailable)
    await state.reload(context: context((paths + ["file-36"]).map { GitChangedFile(path: $0) }),
      provider: .unavailable)
    state.toggleAll(paths: ["file-36"], provider: .unavailable)
    XCTAssertEqual(state.expanded, ["file-36"])
    state.toggleAll(paths: ["file-36"], provider: .unavailable)
    await state.reload(context: context((paths + ["file-36"]).map { GitChangedFile(path: $0) }),
      provider: .unavailable, selectedPath: "file-36")
    XCTAssertTrue(state.expanded.isEmpty, "Refresh must preserve Collapse All in selected-file mode")
    state.stop()
  }

  func testPartiallyStagedPathLoadsStagedLaneBeforeUnstagedLane() async {
    let state = GitSidebarDiffState()
    let provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, lane in
      DiffFile(fileID: lane.rawValue, displayPath: "same", oldDisplayPath: nil, status: .modified,
        stats: DiffStats(additions: 0, deletions: 0), language: nil, isBinary: false, isGenerated: false,
        sizeClass: .renderable, sizeReasons: [], hunks: [], fallback: nil, lane: lane)
    })
    let context = context([GitChangedFile(path: "same", stagedState: .modified, unstagedState: .modified)])
    await state.reload(context: context, provider: provider)
    state.select("same", provider: provider)
    for _ in 0..<100 where state.files["same"] == nil { await Task.yield() }
    XCTAssertEqual(state.files["same"]?.map(\.lane), [.staged, .unstaged])
    XCTAssertTrue(GitSidebarDiffState.includes(GitChangedFile(path: "unstaged")))
    XCTAssertTrue(GitSidebarDiffState.includes(GitChangedFile(path: "staged", stagedState: .modified, unstagedState: .none)))
    XCTAssertFalse(GitSidebarDiffState.includes(GitChangedFile(path: "ignored", status: .ignored,
      stagedState: .ignored, unstagedState: .ignored, bucket: .ignored)))
  }

  func testCollapsedFileThatGetsStagedDropsItsStaleUnstagedPreview() async {
    let state = GitSidebarDiffState()
    let provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, lane in
      DiffFile(fileID: lane.rawValue, displayPath: "same", oldDisplayPath: nil, status: .modified,
        stats: DiffStats(additions: 1, deletions: 0), language: nil, isBinary: false, isGenerated: false,
        sizeClass: .renderable, sizeReasons: [], hunks: [], fallback: nil, lane: lane)
    })
    await state.reload(context: context([GitChangedFile(path: "same")]), provider: provider)
    state.select("same", provider: provider)
    for _ in 0..<100 where state.files["same"] == nil { await Task.yield() }
    XCTAssertEqual(state.files["same"]?.map(\.lane), [.unstaged])
    state.toggle("same", fileCount: 1, provider: provider)
    XCTAssertFalse(state.expanded.contains("same"))

    let staged = context([GitChangedFile(path: "same", stagedState: .modified, unstagedState: .none)], generation: 2)
    await state.reload(context: staged, provider: provider)
    XCTAssertNil(state.files["same"], "The unstaged preview no longer matches the staged-only status")
    await state.prepare(paths: ["same"], provider: provider)
    XCTAssertEqual(state.files["same"]?.map(\.lane), [.staged])
  }

  func testExpandedFileKeepsItsPreviewWhileStagingChangesLanes() async {
    let state = GitSidebarDiffState()
    func laneFile(_ lane: DiffLaneIdentity) -> DiffFile {
      DiffFile(fileID: lane.rawValue, displayPath: "same", oldDisplayPath: nil, status: .modified,
        stats: DiffStats(additions: 1, deletions: 0), language: nil, isBinary: false, isGenerated: false,
        sizeClass: .renderable, sizeReasons: [], hunks: [], fallback: nil, lane: lane)
    }
    let immediate = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, lane in laneFile(lane) })
    await state.reload(context: context([GitChangedFile(path: "same")]), provider: immediate)
    state.select("same", provider: immediate)
    for _ in 0..<100 where state.files["same"] == nil { await Task.yield() }
    XCTAssertEqual(state.files["same"]?.map(\.lane), [.unstaged])
    XCTAssertTrue(state.expanded.contains("same"))

    let started = expectation(description: "staged read requested")
    var pending: CheckedContinuation<DiffFile, Never>?
    let deferred = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, lane in
      await withCheckedContinuation { continuation in
        pending = continuation
        started.fulfill()
      }
    })
    let staged = context([GitChangedFile(path: "same", stagedState: .modified, unstagedState: .none)], generation: 2)
    await state.reload(context: staged, provider: deferred)
    await fulfillment(of: [started], timeout: 2)
    XCTAssertEqual(state.files["same"]?.map(\.lane), [.unstaged],
      "An expanded diff must stay on screen while the staged read is pending")
    pending?.resume(returning: laneFile(.staged))
    for _ in 0..<100 where state.files["same"]?.map(\.lane) != [.staged] { await Task.yield() }
    XCTAssertEqual(state.files["same"]?.map(\.lane), [.staged])
  }

  func testCancelledStatisticsDoNotReportFailure() async {
    let state = GitSidebarDiffState()
    var diagnostics: [GitSidebarDiagnostic] = []
    var provider = GitSidebarDiffProvider.unavailable
    provider.diagnose = { _, event in diagnostics.append(event) }
    await state.reload(context: context([GitChangedFile(path: "same")]), provider: provider)
    XCTAssertFalse(state.statisticsFailed)
    XCTAssertEqual(diagnostics.last?.outcome, .cancelled)
    XCTAssertFalse(diagnostics.last?.needsAttention ?? true)
  }

  func testStatisticsRemainVisibleDuringRefreshAndFailure() async {
    let state = GitSidebarDiffState()
    let counts = ["same": DiffStats(additions: 3, deletions: 2)]
    let context = context([GitChangedFile(path: "same")])
    await state.reload(context: context, provider: GitSidebarDiffProvider(
      statistics: { _ in counts }, file: { _, _, _ in throw CancellationError() }))
    var pending: CheckedContinuation<[String: DiffStats], Error>?
    let refresh = Task {
      await state.reload(context: context, provider: GitSidebarDiffProvider(
        statistics: { _ in try await withCheckedThrowingContinuation { pending = $0 } },
        file: { _, _, _ in throw CancellationError() }))
    }
    while pending == nil { await Task.yield() }
    XCTAssertEqual(state.statistics, counts, "Refreshing must not remove visible counts")
    pending?.resume(throwing: CocoaError(.fileReadUnknown))
    await refresh.value
    XCTAssertEqual(state.statistics, counts, "A failed refresh should retain stale counts")
    XCTAssertTrue(state.statisticsFailed)
    XCTAssertFalse(state.showsStatisticsFailure)
  }

  func testPrefetchIsSequentialAndExpansionJoinsItsRequest() async {
    let state = GitSidebarDiffState()
    var requests: [String] = []
    var pending: CheckedContinuation<DiffFile, Never>?
    let original = file("original")
    let provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, path, _ in
      requests.append(path.rawValue)
      if path.rawValue == "first" {
        return await withCheckedContinuation { pending = $0 }
      }
      return original
    })
    await state.reload(context: context([GitChangedFile(path: "first"), GitChangedFile(path: "second")]), provider: provider)
    let warming = Task { await state.prepare(paths: ["first", "second"], provider: provider) }
    while pending == nil { await Task.yield() }
    state.toggle("first", fileCount: 2, provider: provider)
    for _ in 0..<20 { await Task.yield() }
    XCTAssertEqual(requests, ["first"], "Expanding must join prefetch, not duplicate it")
    pending?.resume(returning: original)
    await warming.value
    XCTAssertEqual(requests, ["first", "second"])
    XCTAssertEqual(state.files.count, 2)
    state.toggle("first", fileCount: 2, provider: provider)
    XCTAssertEqual(state.files["first"]?.first, original)
    state.stop()
    XCTAssertTrue(state.files.isEmpty)
  }

  func testLargeDiffLoadsOnlyVisitedFilesAndEvictsLeastRecentlyUsed() async {
    let state = GitSidebarDiffState()
    var requests: [String] = []
    var events: [GitSidebarDiagnostic] = []
    let original = file("original")
    var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, path, _ in
      requests.append(path.rawValue)
      return original
    })
    provider.diagnose = { _, event in events.append(event) }
    let paths = (1...36).map { "file-\($0)" }
    await state.reload(context: context(paths.map { GitChangedFile(path: $0) }), provider: provider)
    await state.prepare(paths: paths, provider: provider)
    XCTAssertTrue(requests.isEmpty, "Large diffs must not preload unvisited files")
    for path in paths.prefix(35) {
      state.select(path, provider: provider)
      for _ in 0..<100 where state.files[path]?.first == nil { await Task.yield() }
      XCTAssertNotNil(state.files[path]?.first)
    }
    XCTAssertEqual(requests, Array(paths.prefix(35)))
    XCTAssertEqual(state.files.count, 35)
    let firstSyntax = state.syntaxState(for: "file-1")
    let secondSyntax = state.syntaxState(for: "file-2")
    state.select("file-1", provider: provider)
    XCTAssertNotNil(state.files["file-1"]?.first, "Revisiting must immediately expose the cached diff")
    state.select("file-36", provider: provider)
    for _ in 0..<100 where state.files["file-36"]?.first == nil { await Task.yield() }
    XCTAssertEqual(state.files.count, 35)
    XCTAssertNotNil(state.files["file-1"]?.first, "The recently revisited file must survive eviction")
    XCTAssertNil(state.files["file-2"]?.first, "Evict the least recently used completed preview")
    XCTAssertEqual(state.expanded, ["file-36"])
    XCTAssertTrue(state.syntaxState(for: "file-1") === firstSyntax)
    XCTAssertFalse(state.syntaxState(for: "file-2") === secondSyntax, "Syntax entries must follow diff eviction")
    XCTAssertEqual(events.filter { $0.operation == .cacheEviction }.map(\.path), ["file-2"])
    state.stop()
    XCTAssertTrue(state.files.isEmpty)
  }

  func testRevisitedLargeDiffShowsStaleContentUntilRevalidationCompletes() async {
    let state = GitSidebarDiffState()
    let original = file("original")
    let immediate = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in original })
    let context = context((1...21).map { GitChangedFile(path: "file-\($0)") })
    await state.reload(context: context, provider: immediate, selectedPath: "file-1")
    for _ in 0..<100 where state.files["file-1"]?.first == nil { await Task.yield() }
    state.select("file-2", provider: immediate)
    for _ in 0..<100 where state.files["file-2"]?.first == nil { await Task.yield() }
    await state.reload(context: context, provider: immediate, selectedPath: "file-2")
    XCTAssertEqual(state.files["file-1"]?.first, original, "Refreshing another file must preserve the cache")
    let started = expectation(description: "revisited file revalidation")
    var pending: CheckedContinuation<DiffFile, Never>?
    let refreshing = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, path, _ in
      XCTAssertEqual(path.rawValue, "file-1")
      return await withCheckedContinuation { pending = $0; started.fulfill() }
    })
    state.select("file-1", provider: refreshing)
    XCTAssertEqual(state.files["file-1"]?.first, original)
    await fulfillment(of: [started], timeout: 2)
    XCTAssertEqual(state.files["file-1"]?.first, original)
    pending?.resume(returning: file("edited-while-away"))
    for _ in 0..<100 where state.files["file-1"]?.first?.fileID != "edited-while-away" { await Task.yield() }
    XCTAssertEqual(state.files["file-1"]?.first?.fileID, "edited-while-away")
    state.select("file-2", provider: immediate)
    state.select("file-1", provider: .unavailable)
    for _ in 0..<100 where state.failures["file-1"] == nil { await Task.yield() }
    XCTAssertNotNil(state.failures["file-1"])
    XCTAssertEqual(state.files["file-1"]?.first?.fileID, "edited-while-away", "Failed revalidation must retain the last good preview")
    state.stop()
  }

  func testFailedRevalidationKeepsCachedContentAndRetryClearsFailure() async {
    let state = GitSidebarDiffState()
    let original = file("original")
    let good = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in original })
    await state.reload(context: context([GitChangedFile(path: "same")]), provider: good)
    await state.prepare(paths: ["same"], provider: good)
    state.toggle("same", fileCount: 1, provider: .unavailable)
    for _ in 0..<20 where state.failures["same"] == nil { await Task.yield() }
    XCTAssertNotNil(state.failures["same"])
    XCTAssertEqual(state.files["same"]?.first, original)
    state.toggle("same", fileCount: 1, provider: good)
    state.toggle("same", fileCount: 1, provider: good)
    for _ in 0..<20 { await Task.yield() }
    XCTAssertNil(state.failures["same"])
    XCTAssertEqual(state.files["same"]?.first, original)
  }

  func testReopeningCachedDiffKeepsViewedActionAvailableDuringRevalidation() async {
    let state = GitSidebarDiffState()
    let original = reviewFile("before")
    var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in original })
    await state.reload(context: context([GitChangedFile(path: "same")]), provider: provider)
    await state.prepare(paths: ["same"], provider: provider)
    XCTAssertTrue(state.canMarkReviewed("same"))
    let started = expectation(description: "revalidation started")
    var pending: CheckedContinuation<DiffFile, Never>?
    provider.file = { _, _, _ in
      await withCheckedContinuation { pending = $0; started.fulfill() }
    }
    state.toggle("same", fileCount: 1, provider: provider)
    await fulfillment(of: [started], timeout: 2)
    XCTAssertTrue(state.canMarkReviewed("same"), "A cached diff must not dim its eye while refreshing")
    state.toggleReviewed("same")
    XCTAssertEqual(state.reviewedPaths, ["same"])
    pending?.resume(returning: reviewFile("changed"))
    for _ in 0..<100 where state.files["same"]?.first == original { await Task.yield() }
    XCTAssertTrue(state.reviewedPaths.isEmpty, "A mark made on stale content still clears when content changes")
    XCTAssertTrue(state.canMarkReviewed("same"))
  }

  func testViewedMarkSurvivesRefreshButClearsOnSameCountEdit() async {
    let state = GitSidebarDiffState()
    let original = reviewFile("before")
    var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in original })
    let context = context([GitChangedFile(path: "same")])
    await state.reload(context: context, provider: provider)
    state.select("same", provider: provider)
    for _ in 0..<100 where !state.canMarkReviewed("same") { await Task.yield() }
    state.toggleReviewed("same")
    XCTAssertEqual(state.reviewedPaths, ["same"])
    await state.reload(context: context, provider: provider)
    for _ in 0..<100 where !state.canMarkReviewed("same") { await Task.yield() }
    XCTAssertEqual(state.reviewedPaths, ["same"])
    let changed = reviewFile("edited")
    provider.file = { _, _, _ in changed }
    await state.reload(context: context, provider: provider)
    for _ in 0..<100 where state.reviewedPaths.contains("same") { await Task.yield() }
    XCTAssertTrue(state.reviewedPaths.isEmpty, "Counts and line IDs stayed the same, but content changed")
  }

  func testBulkViewedMarksSurviveEvictionAndRevalidateOffscreen() async {
    let state = GitSidebarDiffState()
    let paths = (1...21).map { "file-\($0)" }
    let context = context(paths.map { GitChangedFile(path: $0) })
    let original = reviewFile("original")
    let changed = reviewFile("changed")
    var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in original })
    await state.reload(context: context, provider: provider, selectedPath: "file-21")
    for _ in 0..<100 where !state.canMarkReviewed("file-21") { await Task.yield() }
    state.markAllReviewed(provider: provider)
    for _ in 0..<500 where state.isMarkingAllReviewed { await Task.yield() }
    XCTAssertEqual(state.reviewedPaths, Set(paths))
    XCTAssertEqual(Set(state.files.keys), ["file-21"], "Bulk marking must not populate the preview cache")
    state.toggleReviewed("file-21")
    XCTAssertFalse(state.reviewedPaths.contains("file-21"))
    provider.file = { _, path, _ in path.rawValue == "file-1" ? changed : original }
    await state.reload(context: context, provider: provider, selectedPath: "file-21")
    for _ in 0..<500 where state.reviewedPaths.contains("file-1") { await Task.yield() }
    XCTAssertFalse(state.reviewedPaths.contains("file-1"))
    XCTAssertTrue(state.reviewedPaths.contains("file-2"))
    XCTAssertEqual(Set(state.files.keys), ["file-21"])
  }

  func testViewedMarksAreRepositorySpecificAndRejectUnsupportedFiles() async {
    let state = GitSidebarDiffState()
    let original = reviewFile("original")
    let provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in original })
    let files = [GitChangedFile(path: "same", stagedState: .modified, unstagedState: .modified)]
    await state.reload(context: context(files), provider: provider)
    state.markAllReviewed(provider: provider)
    for _ in 0..<100 where state.isMarkingAllReviewed { await Task.yield() }
    XCTAssertEqual(state.reviewedPaths, ["same"])
    await state.reload(context: context(files), provider: provider)
    XCTAssertEqual(state.reviewedPaths, ["same"])
    await state.reload(context: context(files, root: "/other"), provider: provider)
    XCTAssertTrue(state.reviewedPaths.isEmpty)
    let unsupported = file("metadata-only")
    let metadata = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in unsupported })
    state.markAllReviewed(provider: metadata)
    for _ in 0..<100 where state.isMarkingAllReviewed { await Task.yield() }
    XCTAssertTrue(state.reviewedPaths.isEmpty)
    state.toggleReviewed("not-loaded")
    XCTAssertTrue(state.reviewedPaths.isEmpty)
  }

  func testBulkViewedToggleClearsPartialSelection() async {
    let state = GitSidebarDiffState()
    let original = reviewFile("original")
    let provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in original })
    let context = context(["one", "two"].map {
      GitChangedFile(path: $0, stagedState: .modified, unstagedState: .modified)
    })
    await state.reload(context: context, provider: provider)
    state.toggleAllReviewed(provider: provider)
    for _ in 0..<100 where state.isMarkingAllReviewed { await Task.yield() }
    XCTAssertEqual(state.reviewedPaths, ["one", "two"])
    state.toggleReviewed("two")
    XCTAssertEqual(state.reviewedPaths, ["one"])
    state.toggleAllReviewed(provider: provider)
    XCTAssertTrue(state.reviewedPaths.isEmpty, "Any viewed file makes the bulk action clear all")
    XCTAssertFalse(state.isMarkingAllReviewed)
  }

  func testLateBulkReviewCannotMarkAnotherRepository() async {
    let state = GitSidebarDiffState()
    let started = expectation(description: "bulk review started")
    var pending: CheckedContinuation<DiffFile, Never>?
    let provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in
      await withCheckedContinuation { pending = $0; started.fulfill() }
    })
    await state.reload(context: context([GitChangedFile(path: "same")]), provider: provider)
    state.markAllReviewed(provider: provider)
    await fulfillment(of: [started], timeout: 2)
    await state.reload(context: context([GitChangedFile(path: "same")], root: "/other"), provider: .unavailable)
    pending?.resume(returning: reviewFile("old repository"))
    for _ in 0..<100 { await Task.yield() }
    XCTAssertTrue(state.reviewedPaths.isEmpty)
    XCTAssertFalse(state.isMarkingAllReviewed)
  }

  func testFailedCachedRevalidationPreservesViewedMarkUntilSuccessfulContentChange() async {
    let state = GitSidebarDiffState()
    let original = reviewFile("before")
    let context = context([GitChangedFile(path: "same")])
    var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in original })
    await state.reload(context: context, provider: provider)
    await state.prepare(paths: ["same"], provider: provider)
    state.toggleReviewed("same")
    var pending: CheckedContinuation<DiffFile, Error>?
    let started = expectation(description: "cached revalidation started")
    provider.file = { _, _, _ in
      try await withCheckedThrowingContinuation { pending = $0; started.fulfill() }
    }
    state.select("same", provider: provider)
    await fulfillment(of: [started], timeout: 2)
    XCTAssertEqual(state.reviewedPaths, ["same"])
    XCTAssertEqual(state.files["same"]?.first, original)
    pending?.resume(throwing: URLError(.networkConnectionLost))
    for _ in 0..<100 where state.failures["same"] == nil { await Task.yield() }
    XCTAssertNotNil(state.failures["same"])
    XCTAssertEqual(state.reviewedPaths, ["same"], "A failed read does not prove reviewed content changed")
    XCTAssertEqual(state.files["same"]?.first, original)
    XCTAssertTrue(state.canMarkReviewed("same"))
    state.toggleReviewed("same")
    XCTAssertTrue(state.reviewedPaths.isEmpty)
    state.toggleReviewed("same")
    XCTAssertEqual(state.reviewedPaths, ["same"], "Cached content remains reviewable after a refresh failure")
    let changed = reviewFile("after")
    provider.file = { _, _, _ in changed }
    await state.reload(context: context, provider: provider)
    for _ in 0..<100 where state.files["same"]?.first != changed { await Task.yield() }
    XCTAssertEqual(state.files["same"]?.first, changed)
    XCTAssertTrue(state.reviewedPaths.isEmpty)
    state.stop()
  }

  func testOffscreenViewedMarkSurvivesFailedAndCancelledRevalidation() async {
    let state = GitSidebarDiffState()
    let context = context([GitChangedFile(path: "same")])
    let original = reviewFile("before")
    var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in original })
    await state.reload(context: context, provider: provider)
    state.markAllReviewed(provider: provider)
    for _ in 0..<100 where state.isMarkingAllReviewed { await Task.yield() }
    XCTAssertEqual(state.reviewedPaths, ["same"])
    XCTAssertTrue(state.files.isEmpty, "Offscreen review does not populate the preview cache")
    let failures: [Error] = [URLError(.networkConnectionLost), CancellationError()]
    for failure in failures {
      var pending: CheckedContinuation<DiffFile, Error>?
      let started = expectation(description: "offscreen revalidation started")
      provider.file = { _, _, _ in
        try await withCheckedThrowingContinuation { pending = $0; started.fulfill() }
      }
      await state.reload(context: context, provider: provider)
      await fulfillment(of: [started], timeout: 2)
      XCTAssertEqual(state.reviewedPaths, ["same"])
      pending?.resume(throwing: failure)
      for _ in 0..<100 { await Task.yield() }
      XCTAssertEqual(state.reviewedPaths, ["same"])
    }
    let changed = reviewFile("after")
    provider.file = { _, _, _ in changed }
    await state.reload(context: context, provider: provider)
    for _ in 0..<100 where !state.reviewedPaths.isEmpty { await Task.yield() }
    XCTAssertTrue(state.reviewedPaths.isEmpty)
    state.stop()
  }

  func testStatisticsWarningRequiresRealFailureAndMissingCachedCounts() async {
    let state = GitSidebarDiffState()
    let context = context([GitChangedFile(path: "same")])
    let original = reviewFile("before")
    var provider = GitSidebarDiffProvider(statistics: { _ in throw CancellationError() },
      file: { _, _, _ in original })
    await state.reload(context: context, provider: provider)
    XCTAssertFalse(state.statisticsFailed)
    XCTAssertFalse(state.showsStatisticsFailure)
    provider.statistics = { _ in throw URLError(.networkConnectionLost) }
    await state.reload(context: context, provider: provider)
    XCTAssertTrue(state.statisticsFailed)
    XCTAssertTrue(state.showsStatisticsFailure)
    await state.prepare(paths: ["same"], provider: provider)
    XCTAssertEqual(state.availableStatistics["same"], original.stats)
    XCTAssertFalse(state.showsStatisticsFailure, "A cached full diff supplies counts when aggregate reading fails")
    let aggregate = DiffStats(additions: 3, deletions: 2)
    provider.statistics = { _ in ["same": aggregate] }
    await state.reload(context: context, provider: provider)
    XCTAssertEqual(state.availableStatistics["same"], aggregate)
    provider.statistics = { _ in throw URLError(.networkConnectionLost) }
    await state.reload(context: context, provider: provider)
    XCTAssertTrue(state.statisticsFailed)
    XCTAssertEqual(state.availableStatistics["same"], aggregate)
    XCTAssertFalse(state.showsStatisticsFailure, "Retained aggregate counts also suppress the warning")
    await state.reload(context: self.context([GitChangedFile(path: "same"), GitChangedFile(path: "missing")]), provider: provider)
    XCTAssertTrue(state.showsStatisticsFailure, "A newly discovered file still lacks counts")
    state.stop()
  }

  func testBinaryDiffCanBeViewedUntilItsBlobChanges() async {
    let state = GitSidebarDiffState()
    var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in self.binaryFile(blob: "aaa") })
    let context = context([GitChangedFile(path: "same")])
    await state.reload(context: context, provider: provider)
    state.select("same", provider: provider)
    for _ in 0..<100 where !state.canMarkReviewed("same") { await Task.yield() }
    state.toggleReviewed("same")
    XCTAssertEqual(state.reviewedPaths, ["same"])
    await state.reload(context: context, provider: provider)
    XCTAssertEqual(state.reviewedPaths, ["same"])
    provider.file = { _, _, _ in self.binaryFile(blob: "bbb") }
    await state.reload(context: context, provider: provider)
    for _ in 0..<100 where state.reviewedPaths.contains("same") { await Task.yield() }
    XCTAssertTrue(state.reviewedPaths.isEmpty, "A new blob ID means the image changed")
    state.stop()
  }

  func testRemarkingCollapsedFileAfterChangeUsesCurrentContent() async {
    let state = GitSidebarDiffState()
    var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in self.binaryFile(blob: "aaa") })
    let context = context([GitChangedFile(path: "same")])
    await state.reload(context: context, provider: provider)
    state.select("same", provider: provider)
    for _ in 0..<100 where !state.canMarkReviewed("same") { await Task.yield() }
    state.toggle("same", fileCount: 1, provider: provider)
    state.toggleReviewed("same")
    provider.file = { _, _, _ in self.binaryFile(blob: "bbb") }
    await state.reload(context: context, provider: provider)
    for _ in 0..<100 where state.reviewedPaths.contains("same") { await Task.yield() }
    XCTAssertTrue(state.reviewedPaths.isEmpty)
    state.toggleReviewed("same")
    await state.reload(context: context, provider: provider)
    for _ in 0..<100 { await Task.yield() }
    XCTAssertEqual(state.reviewedPaths, ["same"], "The re-mark must cover the content revalidation saw")
    state.stop()
  }

  func testCapturedScopeKeepsViewedMarksPerSourceAndResets() async throws {
    let first = CapturedDiffSource.commit(objectID: try GitObjectID(String(repeating: "a", count: 40)))
    let second = CapturedDiffSource.commit(objectID: try GitObjectID(String(repeating: "b", count: 40)))
    var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in self.reviewFile("x") })
    provider.capturedDocument = { _, _, _ in
      GitSidebarCapturedRead(document: DiffDocument(documentID: "captured", sourceKey: "captured", generation: 1,
        files: [self.reviewFile("x")], summary: DiffDocumentSummary(filesChanged: 1, additions: 1, deletions: 0),
        renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 0), capabilities: .disabled))
    }
    let state = GitSidebarCapturedDiffState()
    let context = context([])

    await state.load(context: context, source: first, provider: provider)
    state.toggleReviewed("same")
    state.toggle("same")
    XCTAssertEqual(state.reviewedPaths, ["same"])

    await state.load(context: context, source: second, provider: provider)
    XCTAssertTrue(state.reviewedPaths.isEmpty)
    XCTAssertTrue(state.expanded.isEmpty)
    XCTAssertNotNil(state.document)

    state.toggleReviewed("same")
    state.reset()
    XCTAssertNil(state.document)
    XCTAssertTrue(state.reviewedPaths.isEmpty)
  }

  /// A diff over the read bound lists files; showing one reads it through the scope, once.
  func testCapturedScopeLoadsAListedFileOnDemand() async throws {
    let source = CapturedDiffSource.commit(objectID: try GitObjectID(String(repeating: "a", count: 40)))
    let listed = DiffFile(fileID: "same", displayPath: "same", oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 1, deletions: 0), language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: nil, fallback: nil, lane: .unstaged, loadState: .unloaded)
    var reads: [(CapturedDiffSource, String)] = []
    var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in self.reviewFile("x") })
    provider.capturedDocument = { _, _, _ in
      GitSidebarCapturedRead(document: DiffDocument(documentID: "captured", sourceKey: "captured", generation: 1,
        files: [listed], summary: DiffDocumentSummary(filesChanged: 1, additions: 1, deletions: 0),
        renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 0), capabilities: .disabled))
    }
    provider.capturedFile = { _, source, _, visible in
      reads.append((source, visible.fileID))
      return self.reviewFile("x")
    }
    let state = GitSidebarCapturedDiffState()
    let context = context([])
    await state.load(context: context, source: source, provider: provider)
    XCTAssertFalse(state.canMarkReviewed("same"))

    await state.loadFile(listed, context: context, provider: provider)
    await state.loadFile(listed, context: context, provider: provider)

    XCTAssertEqual(reads.map(\.0), [source])
    XCTAssertEqual(reads.map(\.1), ["same"])
    XCTAssertEqual(state.files(at: "same"), [reviewFile("x")])
    XCTAssertTrue(state.canMarkReviewed("same"))
    state.reload()
    XCTAssertTrue(state.files(at: "same").isEmpty)
  }

  /// A commit's read-only provider reads the file again with full context, so it gets syntax colours.
  func testCapturedCommitScopeHighlightsThroughTheScopeContextRead() async throws {
    let source = CapturedDiffSource.commit(objectID: try GitObjectID(String(repeating: "a", count: 40)))
    let document = capturedDocument().document
    var reads: [(CapturedDiffSource, Bool, String, Int)] = []
    var base = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in self.reviewFile("x") })
    base.capturedContextFile = { _, source, direct, visible, lines in
      reads.append((source, direct, visible.displayPath, lines))
      return self.reviewFile("x")
    }
    base.syntaxHighlight = { text, _ in [NativeSyntaxToken(offset: 0, length: text.utf16.count, color: "keyword")] }
    let provider = base.readOnly(source: source, direct: false, document: document)
    let syntax = GitSidebarSyntaxState()

    await syntax.load(file: try XCTUnwrap(document.files.first), context: context([]), provider: provider)

    XCTAssertEqual(reads.map(\.0), [source])
    XCTAssertEqual(reads.map(\.2), ["same"])
    XCTAssertEqual(reads.map(\.3), [10_000])
    let tokens = try XCTUnwrap(syntax.highlights).tokens(for: document.files.first?.hunks ?? [])
    XCTAssertEqual(tokens["l"]?.first?.length, 1)
  }

  /// Compare directly re-reads with the flag; picking other refs is a new source and drops it.
  func testBranchScopeComparesDirectlyUntilTheRefsChange() async {
    let automatic = CapturedDiffSource.branch(GitBranchScopeRefs())
    let picked = CapturedDiffSource.branch(GitBranchScopeRefs(against: "refs/heads/main"))
    var reads: [(CapturedDiffSource, Bool)] = []
    var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in self.reviewFile("x") })
    provider.capturedDocument = { _, source, direct in
      reads.append((source, direct))
      return GitSidebarCapturedRead(
        document: DiffDocument(documentID: "captured", sourceKey: "captured", generation: 1, files: [],
          summary: DiffDocumentSummary(filesChanged: 0, additions: 0, deletions: 0),
          renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 0), capabilities: .disabled),
        branch: GitBranchDiffResolution(against: "main", outcome: direct ? .compared : .noCommonHistory,
          includesWorkingTree: false))
    }
    let state = GitSidebarCapturedDiffState()
    let context = context([])

    await state.load(context: context, source: automatic, provider: provider)
    XCTAssertEqual(state.branchResolution?.outcome, .noCommonHistory)
    state.compareDirectly()
    XCTAssertNil(state.document, "Compare directly drops the document so the view reads again")
    await state.load(context: context, source: automatic, provider: provider)
    XCTAssertEqual(state.branchResolution?.outcome, .compared)
    await state.load(context: context, source: picked, provider: provider)
    XCTAssertEqual(reads.map(\.1), [false, true, false])
    XCTAssertFalse(state.comparesDirectly)
  }

  /// A listed file's read restarts when the same repository's context moves (a retarget or another pane),
  /// so a read cancelled by that move doesn't leave the file loading.
  func testCapturedListedFileReadRestartsAfterASameRepositoryContextChange() async throws {
    let source = CapturedDiffSource.commit(objectID: try GitObjectID(String(repeating: "a", count: 40)))
    func identity(_ context: GitFocusedRepoContext) -> GitSidebarCapturedDiffList.FileLoadIdentity {
      .init(fileID: "same", load: .init(context: context, source: source, isActive: true, reloadToken: 0))
    }
    let loaded = identity(context([]))
    XCTAssertEqual(identity(context([], resolvedAt: Date(timeIntervalSince1970: 6))), loaded)
    XCTAssertNotEqual(identity(context([], generation: 2)), loaded)
    XCTAssertNotEqual(identity(context([], pane: "other")), loaded)

    let listed = DiffFile(fileID: "same", displayPath: "same", oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 1, deletions: 0), language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: nil, fallback: nil, lane: .unstaged, loadState: .unloaded)
    var cancels = true
    var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in self.reviewFile("x") })
    provider.capturedDocument = { _, _, _ in
      GitSidebarCapturedRead(document: DiffDocument(documentID: "captured", sourceKey: "captured", generation: 1,
        files: [listed], summary: DiffDocumentSummary(filesChanged: 1, additions: 1, deletions: 0),
        renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 0), capabilities: .disabled))
    }
    provider.capturedFile = { _, _, _, _ in
      if cancels { throw CancellationError() }
      return self.reviewFile("x")
    }
    let state = GitSidebarCapturedDiffState()
    await state.load(context: context([]), source: source, provider: provider)
    await state.loadFile(listed, context: context([]), provider: provider)
    XCTAssertEqual(state.files(at: "same").first?.loadState, .unloaded)

    cancels = false
    await state.loadFile(listed, context: context([], generation: 2), provider: provider)
    XCTAssertEqual(state.files(at: "same"), [reviewFile("x")])
  }

  func testCapturedScopeNeverStaysLoadingAfterAnAbandonedRead() async throws {
    let source = CapturedDiffSource.commit(objectID: try GitObjectID(String(repeating: "a", count: 40)))
    var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in self.reviewFile("x") })
    var reads = 0
    provider.capturedDocument = { _, _, _ in
      reads += 1
      throw CancellationError()
    }
    let state = GitSidebarCapturedDiffState()

    await state.load(context: context([]), source: source, provider: provider)
    XCTAssertEqual(reads, 3)
    XCTAssertNotNil(state.failure, "A read the provider keeps giving up on surfaces instead of loading forever")

    // A read abandoned once (a brief retarget) is retried instead of failing.
    reads = 0
    provider.capturedDocument = { _, _, _ in
      reads += 1
      if reads == 1 { throw CancellationError() }
      return self.capturedDocument()
    }
    let retried = GitSidebarCapturedDiffState()
    await retried.load(context: context([]), source: source, provider: provider)
    XCTAssertNil(retried.failure)
    XCTAssertEqual(retried.paths, ["same"])

    // The list disappeared and reappeared mid-read: its reset must not discard the result.
    let started = expectation(description: "read started")
    var pending: CheckedContinuation<Void, Never>?
    provider.capturedDocument = { _, _, _ in
      await withCheckedContinuation { pending = $0; started.fulfill() }
      return self.capturedDocument()
    }
    let reset = GitSidebarCapturedDiffState()
    let load = Task { await reset.load(context: context([]), source: source, provider: provider) }
    await fulfillment(of: [started], timeout: 2)
    reset.reset()
    pending?.resume()
    await load.value
    XCTAssertEqual(reset.paths, ["same"])
  }

  private func capturedDocument() -> GitSidebarCapturedRead {
    GitSidebarCapturedRead(document: DiffDocument(documentID: "captured", sourceKey: "captured", generation: 1,
      files: [reviewFile("x")], summary: DiffDocumentSummary(filesChanged: 1, additions: 1, deletions: 0),
      renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 0), capabilities: .disabled))
  }

  private func binaryFile(blob: String) -> DiffFile {
    let patch = "diff --git a/same b/same\nindex 000..\(blob) 100644\nBinary files a/same and b/same differ\n"
    return DiffFile(fileID: "same", displayPath: "same", oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 0, deletions: 0), language: nil, isBinary: true, isGenerated: false,
      sizeClass: .unrenderable, sizeReasons: [.binary], hunks: nil,
      fallback: .boundedRawPatch(content: patch, availableBytes: patch.utf8.count,
        totalBytes: patch.utf8.count, isTruncated: false))
  }

  private func reviewFile(_ content: String) -> DiffFile {
    DiffFile(fileID: "same", displayPath: "same", oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 1, deletions: 0), language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: [DiffHunk(hunkID: "h", header: "@@ -0,0 +1 @@",
        oldRange: DiffRange(start: 0, count: 0), newRange: DiffRange(start: 1, count: 1),
        lines: [DiffLine(lineID: "l", kind: .addition, oldLineNumber: nil, newLineNumber: 1, content: content)])], fallback: nil)
  }

  private func file(_ id: String) -> DiffFile {
    DiffFile(fileID: id, displayPath: "same", oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 0, deletions: 0), language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: [], fallback: nil)
  }

  private func context(_ files: [GitChangedFile], root: String = "/test",
    pane: PaneContentID = "pane", generation: Int = 1, cwd: String? = nil,
    tab: WorkspaceTabID = "tab", endpoint: GitRepositoryEndpoint = .local,
    resolvedAt: Date = Date(timeIntervalSince1970: 1)) -> GitFocusedRepoContext {
    let repositoryID = GitRepositoryID(root: root, endpoint: endpoint)
    let snapshot = GitRepositorySnapshot(repositoryID: repositoryID, displayName: "test",
      branch: GitBranchSnapshot(currentName: "main"),
      workingTree: GitWorkingTreeSnapshot(changedFiles: files), recentHistory: [], stashes: [],
      availability: GitRepositoryAvailability(state: .available))
    return GitFocusedRepoContext(workspaceID: "workspace", workspaceTabID: tab,
      sourcePaneContentID: pane, sourcePaneTitle: "Terminal", sourcePaneIndex: 0,
      localCWD: cwd ?? root, cwdSource: .shellReported, terminalProviderGeneration: 1,
      repositoryID: repositoryID, repoRoot: root, pathKind: .directory, snapshot: snapshot,
      resolvedAt: resolvedAt, requestID: GitRequestID("request"), contextGeneration: generation)
  }
}
