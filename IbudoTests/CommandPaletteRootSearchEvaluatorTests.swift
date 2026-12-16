@testable import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices
import IbudoStorage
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
          usage: [:], fileRoot: root, fileMirror: FileSearchMirror(records: [record])
        ))
      XCTAssertEqual(evaluation.sections, expected)
    }
    let unscoped = try await CommandPaletteRootSearchEvaluator().evaluate(
      CommandPaletteRootSearchSnapshot(
        query: "Needle", context: context, nonFileRows: [action],
        usage: [:], fileRoot: root, fileMirror: FileSearchMirror(records: [record])
      ))
    XCTAssertTrue(unscoped.sections.isEmpty)
    let typed = try await CommandPaletteRootSearchEvaluator().evaluate(
      CommandPaletteRootSearchSnapshot(
        query: "Needle", context: context, nonFileRows: [action],
        usage: [:], fileRoot: root, fileMirror: FileSearchMirror(records: [record]),
        scope: PaletteScopes.scope(id: "files")
      ))
    XCTAssertEqual(typed.sections.flatMap(\.rows).map(\.kind), [.file])
  }
  func testPreviouslyUsedFileBeyondCandidateLimitRanksFirstAndAppearsWithoutQuery() async throws {
    let root = try FileSearchRootIdentity(
      workspaceID: "w", workspaceTabID: "t", rootPath: "/repo",
      sourcePaneContentID: "p")
    let records = try (0...250).map {
      try FileSearchRecord(rootPath: "/repo", absolutePath: "/repo/Needle-\($0).swift", kind: .file)
    }
    let used = try FileSearchRecord(
      rootPath: "/repo", absolutePath: "/repo/Needle-Zulu.swift", kind: .file)
    let missing = try FileSearchRecord(
      rootPath: "/repo", absolutePath: "/repo/Deleted.swift", kind: .file)
    let usage = [
      FileSearchRootSearchSource.usageID(for: used): 120,
      FileSearchRootSearchSource.usageID(for: missing): 200,
    ]
    for query in ["Needle", ""] {
      let result = try await CommandPaletteRootSearchEvaluator().evaluate(
        CommandPaletteRootSearchSnapshot(
          query: RootSearchQuery(query), context: .empty, nonFileRows: [],
          usage: usage, fileRoot: root, fileMirror: FileSearchMirror(records: records + [used]),
          scope: PaletteScopes.scope(id: "files")))
      XCTAssertEqual(result.sections.first?.rows.first?.title, "Needle-Zulu.swift")
      XCTAssertFalse(result.sections.flatMap(\.rows).contains { $0.title == "Deleted.swift" })
      if query.isEmpty { XCTAssertEqual(result.sections.first?.title, "Recent") }
    }
  }

  func testUsedFilesAreLookedUpUnderTheSearchOwnersUsage() async throws {
    let root = try FileSearchRootIdentity(
      workspaceID: "w", workspaceTabID: "t", rootPath: "/repo", sourcePaneContentID: "p")
    let onServer = try FileSearchRecord(rootPath: "/repo", absolutePath: "/repo/server.swift", kind: .file)
    let onThisMac = try FileSearchRecord(rootPath: "/repo", absolutePath: "/repo/local.swift", kind: .file)
    let usage = [
      RootSearchRow.scopedUsageID(
        FileSearchRootSearchSource.usageID(for: onServer), toOwner: "server-a"): 100,
      FileSearchRootSearchSource.usageID(for: onThisMac): 100,
    ]
    let mirror = FileSearchMirror(records: [onServer, onThisMac])
    for (owner, expected) in [(nil, ["local.swift"]), ("server-a", ["server.swift"]), ("server-b", [])]
      as [(String?, [String])]
    {
      let rows = try await CommandPaletteRootSearchEvaluator().fileRows(
        CommandPaletteRootSearchSnapshot(
          query: "", context: .empty, nonFileRows: [], usage: usage, fileRoot: root,
          fileMirror: mirror, scope: PaletteScopes.scope(id: "files"), usageOwner: owner))
      XCTAssertEqual(rows.map(\.title), expected, "owner: \(owner ?? "local")")
    }
  }

}

@MainActor
extension CommandPaletteRootSearchEvaluatorTests {
  func testUsageCacheSerializesWritesAndMatchesPersistedScoresAfterReload() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = CommandUsageStore(database: database)
    let recent = RootSearchRow.itemUsageID("snippet:zulu")
    try store.recordUse(actionID: "settings.open")
    let cache = CommandUsageScoreCache(
      loadScores: { try store.frecencyScores() },
      recordUse: { try store.recordUse(actionID: $0) })
    cache.warmIfNeeded()
    cache.record(recent)
    cache.record(recent)
    await cache.waitForPendingLoad()
    await cache.waitForPendingWrites()
    XCTAssertEqual(cache.scores, try store.frecencyScores())
    XCTAssertGreaterThan(cache.scores[recent] ?? 0, cache.scores["settings.open"] ?? 0)
    let reopened = CommandUsageScoreCache(
      loadScores: { try store.frecencyScores() },
      recordUse: { try store.recordUse(actionID: $0) })
    reopened.warmIfNeeded()
    await reopened.waitForPendingLoad()
    XCTAssertEqual(reopened.scores, cache.scores)
  }

  func testFilesPublishWhileGitIsBlocked() async {
    let gate = PaletteSourceGate<GitBranchSearchSnapshot?>()
    let published = expectation(description: "Files published before Git")
    let row = RootSearchRowFixture.action(actionID: "test.file")
    var phases: [String] = []
    var finished = false
    let task = Task {
      await CommandPaletteSearchSources.enrich(
        git: { try await gate.wait() }, files: { .init(rows: [row]) }
      ) { completion in
        phases.append(completion.phase)
        if case .files(let result, _) = completion {
          XCTAssertEqual(result.rows, [row])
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
    let gate = PaletteSourceGate<CommandPaletteFileSearchResult>()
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
        case .files(let result, _): sources.files = result.rows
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
    let gate = PaletteSourceGate<CommandPaletteFileSearchResult>()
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
    await gate.resolve(.success(.init()))
    await task.value
    XCTAssertTrue(cancelled)
  }

  func testColdUsageScoresPublishRecentWhileBothEnrichmentSourcesRemainBlocked() async {
    let loadStarted = expectation(description: "Usage load started")
    let gitStarted = expectation(description: "Git started")
    let filesStarted = expectation(description: "Files started")
    let releaseScores = DispatchSemaphore(value: 0)
    let git = PaletteSourceGate<GitBranchSearchSnapshot?>(onStarted: { gitStarted.fulfill() })
    let files = PaletteSourceGate<CommandPaletteFileSearchResult>(onStarted: { filesStarted.fulfill() })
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
    await files.resolve(.success(.init()))
  }

  func testQueryRefinementRetainsOnlyMatchingCachedCandidatesWhileEnrichmentIsBlocked() async throws
  {
    let sources = CommandPaletteSearchSources()
    let context = ActionContextSnapshot(
      repo: RepoActionContext(root: "/repo", contextGeneration: 1))
    let identity = CommandPaletteSourceIdentity(
      owner: nil, focusedPane: nil, repository: GitRepositoryID(root: "/repo"), fileRootPath: "/repo", filePane: "pane")
    let entries = try ["branch-topic", "brandy", "release-topic"].map {
      GitBranchEntry(
        fullRefName: "refs/heads/\($0)", displayName: $0, kind: .local,
        objectID: try GitObjectID(String(repeating: "a", count: 40)))
    }
    let status = GitBranchSnapshot(currentName: "main")
    let snapshot = try GitBranchSearchSnapshot(
      repositoryID: GitRepositoryID(root: "/repo"), branches: entries, status: status)
    let action = RootSearchRowFixture.action(actionID: "test.file").primaryAction
    let file = RootSearchRow(
      id: "file", kind: .file, title: "branch.swift", subtitle: nil, category: "Files",
      typeLabel: "File", actionID: nil,
      primaryAction: action, secondaryActions: [])
    _ = sources.begin(identity: identity)
    let branchInput = CommandPaletteGitBranchInput(
      repositoryID: snapshot.repositoryID, branches: entries, status: status, acceptedAt: nil)
    sources.setBranches(snapshot, input: branchInput)
    sources.files = [file]
    sources.publishedSlowRows = [file]
    let gate = PaletteSourceGate<CommandPaletteFileSearchResult>()
    let cases: [(String, Set<String>)] = [
      ("bran", ["branch-topic", "branch.swift", "brandy", "release-topic"]),
      ("branc", ["branch-topic", "branch.swift", "brandy", "release-topic"]),
      ("branch", ["branch-topic", "branch.swift", "brandy", "release-topic"]),
      ("br", ["branch-topic", "branch.swift", "brandy", "release-topic"]),
      ("release", ["release-topic"]),
      ("release-t", ["release-topic"]),
      ("unmatchedxyz", []),
    ]
    let started = cases.map { expectation(description: "\($0.0) started") }
    var request = 0
    let controller = CommandPaletteController(
      searchRows: { query in
        let sections = RootSearchEngine().search(
          query,
          rows: sources.retainedCandidates(identity: identity)
            + sources.branchCandidates(for: branchInput, owner: nil),
          usage: [:], context: .empty, limit: 50
        ).sections
        return CommandPaletteGitBranchCache.materialize(
          sections, snapshot: sources.branches, context: context,
          availability: { _, _ in .available })
      },
      searchRowsAsync: { _, _, _ in
        _ = sources.begin(identity: identity)
        started[request].fulfill()
        request += 1
        _ = try? await gate.wait()
      }, dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      recordUsage: { _ in })
    controller.open(context: context)
    for (index, entry) in cases.enumerated() {
      controller.updateQuery(entry.0)
      await fulfillment(of: [started[index]], timeout: 2)
      XCTAssertEqual(Set(controller.flatRows.map(\.title)), entry.1)
      XCTAssertEqual(controller.results.sections.map(\.title), ["Results"])
      XCTAssertNotNil(sources.branches)
      XCTAssertEqual(sources.files, [file])
    }
    controller.close()
    await gate.resolve(.success(.init()))
  }

  func testRetainedSlowRowsAreScopedToRepositoryAndEndpoint() throws {
    let sources = CommandPaletteSearchSources()
    let identity = CommandPaletteSourceIdentity(
      owner: nil, focusedPane: nil, repository: GitRepositoryID(root: "/repo"), fileRootPath: "/repo", filePane: "pane")
    let rows = [RootSearchRowFixture.action(actionID: "test.retained")]
    _ = sources.begin(identity: identity)
    sources.publishedSlowRows = rows
    XCTAssertEqual(sources.retainedCandidates(identity: identity), rows)
    let other = CommandPaletteSourceIdentity(
      owner: nil, focusedPane: nil, repository: GitRepositoryID(root: "/elsewhere"), fileRootPath: "/repo", filePane: "pane")
    XCTAssertTrue(sources.retainedCandidates(identity: other).isEmpty)
    let profile = try SSHProfile(
      id: UUID(), profileRevision: 1, displayName: "Test", address: "example.com",
      username: "test", createdAt: Date(), updatedAt: Date())
    let remote = CommandPaletteSourceIdentity(
      owner: nil, focusedPane: nil, repository: GitRepositoryID(
        root: "/repo", endpoint: .ssh(try SSHPaneLaunchIdentity(profile: profile))),
      fileRootPath: "/repo", filePane: "pane")
    XCTAssertTrue(sources.retainedCandidates(identity: remote).isEmpty)
    let otherFileRoot = CommandPaletteSourceIdentity(
      owner: nil, focusedPane: nil, repository: identity.repository, fileRootPath: "/other", filePane: "pane")
    XCTAssertTrue(
      sources.retainedCandidates(identity: otherFileRoot).isEmpty)
    _ = sources.begin(identity: other)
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
