@testable import IbudoAppShell
import IbudoCommands
import IbudoCore
import XCTest

final class CommandPaletteRootSearchEvaluatorTests: XCTestCase {
  func testEmptyAndWhitespaceQueriesPreserveNonFileInitialSections() async throws {
    let root = try FileSearchRootIdentity(
      workspaceID: "workspace", workspaceTabID: "tab", rootPath: "/repo",
      sourcePaneContentID: "pane"
    )
    let record = try FileSearchRecord(
      rootPath: "/repo", absolutePath: "/repo/Needle.swift", kind: .file
    )
    let context = RootSearchContext.empty
    let action = RootSearchRowFixture.action(actionID: "test.action")
    let expected = RootSearchEngine().search(
      "", rows: [action], usage: [:], context: context, limit: 50
    ).sections
    for rawQuery in ["", " \n "] {
      let evaluation = try await CommandPaletteRootSearchEvaluator().evaluate(
        CommandPaletteRootSearchSnapshot(
          query: RootSearchQuery(rawQuery), context: context, nonFileRows: [action],
          usage: [:], fileRoot: root, fileRecords: [record]
        ))
      XCTAssertEqual(evaluation.sections, expected)
    }
    let typed = try await CommandPaletteRootSearchEvaluator().evaluate(
      CommandPaletteRootSearchSnapshot(
        query: "Needle", context: context, nonFileRows: [action],
        usage: [:], fileRoot: root, fileRecords: [record]
      ))
    XCTAssertEqual(typed.sections.flatMap(\.rows).map(\.kind), [.file])
  }
}

@MainActor
extension CommandPaletteRootSearchEvaluatorTests {
  func testFilesPublishWhileGitIsBlocked() async {
    let gate = PaletteSourceGate<GitBranchSearchSnapshot?>()
    let published = expectation(description: "Files published before Git")
    let row = RootSearchRowFixture.action(actionID: "test.file")
    var phases: [String] = []
    var finished = false
    let task = Task {
      await CommandPaletteSearchSources.enrich(
        git: { try await gate.wait() }, files: { [row] }
      ) { completion in
        phases.append(completion.phase)
        if case .files(let rows, _) = completion {
          XCTAssertEqual(rows, [row])
          published.fulfill()
        }
        return true
      }
      finished = true
    }
    await fulfillment(of: [published], timeout: 2)
    XCTAssertEqual(phases, ["files"])
    XCTAssertFalse(finished)
    await gate.resolve(.success(nil))
    await task.value
    XCTAssertEqual(phases, ["files", "git"])
  }

  func testGitPublishesWhileFilesAreBlockedAndFileFailureDoesNotReplaceRows() async {
    let gate = PaletteSourceGate<[RootSearchRow]>()
    let published = expectation(description: "Git published before files")
    var phases: [String] = []
    let sources = CommandPaletteSearchSources()
    let retained = RootSearchRowFixture.action(actionID: "test.retained")
    sources.files = [retained]
    let task = Task {
      await CommandPaletteSearchSources.enrich(
        git: { nil }, files: { try await gate.wait() }
      ) { completion in
        phases.append(completion.phase)
        switch completion {
        case .git: published.fulfill()
        case .files(let rows, _): sources.files = rows
        case .failed(let phase): XCTAssertEqual(phase, "files")
        case .cancelled: XCTFail("Expected a source failure")
        }
        return true
      }
    }
    await fulfillment(of: [published], timeout: 2)
    XCTAssertEqual(phases, ["git"])
    await gate.resolve(.failure(PaletteSourceTestFailure.unavailable))
    await task.value
    XCTAssertEqual(sources.files, [retained])
    XCTAssertEqual(phases, ["git", "files"])
  }

  func testCancelledSourceCompletionCannotBecomeAuthoritativeEmpty() async {
    let gate = PaletteSourceGate<[RootSearchRow]>()
    let published = expectation(description: "Git completed")
    var cancelled = false
    let task = Task {
      await CommandPaletteSearchSources.enrich(
        git: { nil }, files: { try await gate.wait() }
      ) { completion in
        switch completion {
        case .git: published.fulfill()
        case .cancelled(let phase): cancelled = phase == "files"
        case .files: XCTFail("Cancellation must not publish empty success")
        case .failed: XCTFail("Expected cancellation")
        }
        return true
      }
    }
    await fulfillment(of: [published], timeout: 2)
    task.cancel()
    await gate.resolve(.success([]))
    await task.value
    XCTAssertTrue(cancelled)
  }

  func testColdUsageScoresPublishRecentWhileBothEnrichmentSourcesRemainBlocked() async {
    let loadStarted = expectation(description: "Usage load started")
    let gitStarted = expectation(description: "Git started")
    let filesStarted = expectation(description: "Files started")
    let releaseScores = DispatchSemaphore(value: 0)
    let git = PaletteSourceGate<GitBranchSearchSnapshot?>(onStarted: { gitStarted.fulfill() })
    let files = PaletteSourceGate<[RootSearchRow]>(onStarted: { filesStarted.fulfill() })
    let row = RootSearchRowFixture.action(actionID: "test.recent")
    let cache = CommandUsageScoreCache(
      loadScores: {
        loadStarted.fulfill()
        releaseScores.wait()
        return ["test.recent": 80]
      }, recordUse: { _ in })
    let controller = CommandPaletteController(
      searchRows: { query in
        RootSearchEngine().search(
          query, rows: [row], usage: cache.scores,
          context: .empty, limit: 50
        ).sections
      },
      searchRowsAsync: { _, _, _ in
        await CommandPaletteSearchSources.enrich(
          git: { try await git.wait() }, files: { try await files.wait() }
        ) { _ in true }
      },
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      recordUsage: { _ in })
    cache.onScoresChanged = { [weak controller] in controller?.refreshResultsIfOpen() }
    cache.warmIfNeeded()
    controller.open(context: ActionContextSnapshot())
    XCTAssertEqual(controller.selectedRow?.id, row.id)
    XCTAssertNotEqual(controller.results.sections.first?.title, "Recent")
    await fulfillment(of: [loadStarted, gitStarted, filesStarted], timeout: 2)
    releaseScores.signal()
    await cache.waitForPendingLoad()
    XCTAssertEqual(controller.results.sections.first?.title, "Recent")
    XCTAssertEqual(controller.selectedRow?.id, row.id)
    controller.close()
    await git.resolve(.success(nil))
    await files.resolve(.success([]))
  }

  func testRetainedSlowRowsAreScopedToNormalizedQueryContextRepositoryAndEndpoint() throws {
    let sources = CommandPaletteSearchSources()
    let context = ActionContextSnapshot()
    let identity = CommandPaletteSourceIdentity(
      repository: GitRepositoryID(root: "/repo"), fileRootPath: "/repo", filePane: "pane")
    let rows = [RootSearchRowFixture.action(actionID: "test.retained")]
    _ = sources.begin(query: "same", context: context, identity: identity)
    sources.publishedSlowRows = rows
    XCTAssertEqual(sources.retainedRows(query: "same ", context: context, identity: identity), rows)
    XCTAssertTrue(
      sources.retainedRows(query: "other", context: context, identity: identity).isEmpty)
    XCTAssertTrue(
      sources.retainedRows(
        query: "same",
        context: ActionContextSnapshot(focusedWindowID: "other"), identity: identity
      ).isEmpty)
    let other = CommandPaletteSourceIdentity(
      repository: GitRepositoryID(root: "/elsewhere"), fileRootPath: "/repo", filePane: "pane")
    XCTAssertTrue(sources.retainedRows(query: "same", context: context, identity: other).isEmpty)
    let profile = try SSHProfile(
      id: UUID(), profileRevision: 1, displayName: "Test", address: "example.com",
      username: "test", createdAt: Date(), updatedAt: Date())
    let remote = CommandPaletteSourceIdentity(
      repository: GitRepositoryID(
        root: "/repo", endpoint: .ssh(try SSHPaneLaunchIdentity(profile: profile))),
      fileRootPath: "/repo", filePane: "pane")
    XCTAssertTrue(sources.retainedRows(query: "same", context: context, identity: remote).isEmpty)
    let otherFileRoot = CommandPaletteSourceIdentity(
      repository: identity.repository, fileRootPath: "/other", filePane: "pane")
    XCTAssertTrue(
      sources.retainedRows(query: "same", context: context, identity: otherFileRoot).isEmpty)
    _ = sources.begin(query: "same", context: context, identity: other)
    XCTAssertTrue(sources.publishedSlowRows.isEmpty)
  }
}

private enum PaletteSourceTestFailure: Error { case unavailable }

private actor PaletteSourceGate<Value: Sendable> {
  private var continuations: [CheckedContinuation<Value, Error>] = []
  private var result: Result<Value, Error>?
  private var hasStarted = false
  private let onStarted: @Sendable () -> Void

  init(onStarted: @escaping @Sendable () -> Void = {}) { self.onStarted = onStarted }

  func wait() async throws -> Value {
    if !hasStarted {
      hasStarted = true
      onStarted()
    }
    if let result { return try result.get() }
    return try await withCheckedThrowingContinuation { continuations.append($0) }
  }

  func resolve(_ result: Result<Value, Error>) {
    self.result = result
    for continuation in continuations { continuation.resume(with: result) }
    continuations = []
  }
}
