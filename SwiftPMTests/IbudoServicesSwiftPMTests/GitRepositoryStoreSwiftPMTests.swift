import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import Testing

@Suite("GitRepositoryStoreSwiftPMTests")
struct GitRepositoryStoreSwiftPMTests {
  @Test
  func invalidationIsRepositoryKeyedAndAcceptedRefreshClearsOnlyItsSlice() async throws {
    let store = GitRepositoryStore(
      requestIDGenerator: TestRequestIDs(["history", "working-tree"]).next
    )

    await store.invalidate(slices: [.history, .stash], repoRoot: "/repo")
    await store.invalidate(slices: [.history], repoRoot: "/other")
    let history = await store.beginRefresh(repoRoot: "/repo", slices: [.history])
    _ = await store.completeRefresh(
      request: history,
      result: .success(Self.snapshot(root: "/repo", branch: "ignored")),
      slices: [.history]
    )

    #expect(await store.model(for: "/repo")?.invalidatedSlices == [.stash])
    #expect(await store.model(for: "/other")?.invalidatedSlices == [.history])
  }

  @Test
  func failedAndStaleRefreshesPreserveSliceInvalidation() async throws {
    let store = GitRepositoryStore(
      requestIDGenerator: TestRequestIDs(["failed", "stale", "new"]).next
    )
    await store.invalidate(slices: [.history, .stash], repoRoot: "/repo")
    let failed = await store.beginRefresh(repoRoot: "/repo", slices: [.history])
    _ = await store.completeRefresh(
      request: failed,
      result: .failure(
        GitErrorClassifier.commandFailed(
          repoRoot: "/repo", operationFamily: .history, message: "failed")),
      slices: [.history]
    )
    let stale = await store.beginRefresh(repoRoot: "/repo", slices: [.stash])
    _ = await store.beginRefresh(repoRoot: "/repo", slices: [.stash])
    _ = await store.completeRefresh(
      request: stale,
      result: .success(Self.snapshot(root: "/repo", branch: "ignored")),
      slices: [.stash]
    )

    #expect(await store.model(for: "/repo")?.invalidatedSlices == [.history, .stash])
  }

  @Test
  func emptySuccessfulSliceIsMaterialized() async throws {
    let store = GitRepositoryStore(requestIDGenerator: TestRequestIDs(["history"]).next)
    let history = await store.beginRefresh(repoRoot: "/repo", slices: [.history])
    _ = await store.completeRefresh(
      request: history,
      result: .success(Self.snapshot(root: "/repo", branch: "ignored")),
      slices: [.history]
    )

    #expect(await store.materializedSlices(for: "/repo") == [.history])
  }

  @Test
  func branchSliceHasIndependentLifecycleAndMaterializesEmptySuccess() async throws {
    let store = GitRepositoryStore(
      requestIDGenerator: TestRequestIDs(["working-tree", "branch"]).next
    )
    let workingTree = await store.beginRefresh(repoRoot: "/repo", slices: [.workingTree])
    _ = await store.completeRefresh(
      request: workingTree,
      result: .success(Self.snapshot(root: "/repo", branch: "main")),
      slices: [.workingTree]
    )
    let branch = await store.beginRefresh(repoRoot: "/repo", slices: [.branch])

    #expect(await store.model(for: "/repo")?.refreshState(for: .branch).state == .loading)

    _ = await store.completeRefresh(
      request: branch,
      result: .success(Self.snapshot(root: "/repo", branch: "ignored")),
      slices: [.branch]
    )

    let model = try #require(await store.model(for: "/repo"))
    #expect(model.refreshState(for: .branch).state == .idle)
    #expect(model.refreshState(for: .branch).hasSuccessfulValue)
    #expect(model.currentSnapshot.branch.currentName == "ignored")
    #expect(await store.materializedSlices(for: "/repo").contains(.branch))
  }

  @Test
  func branchFailureRetainsRowsWithoutChangingAcceptedWorkingTreeTruth() async throws {
    let store = GitRepositoryStore(
      requestIDGenerator: TestRequestIDs(["working-tree", "branch", "failure"]).next
    )
    let workingTree = await store.beginRefresh(repoRoot: "/repo", slices: [.workingTree])
    _ = await store.completeRefresh(
      request: workingTree,
      result: .success(Self.snapshot(root: "/repo", branch: "main")),
      slices: [.workingTree]
    )
    let branch = await store.beginRefresh(repoRoot: "/repo", slices: [.branch])
    _ = await store.completeRefresh(
      request: branch,
      result: .success(
        Self.snapshot(root: "/repo", branch: "ignored", branches: [Self.branchEntry()])),
      slices: [.branch]
    )
    let failure = await store.beginRefresh(repoRoot: "/repo", slices: [.branch])

    _ = await store.completeRefresh(
      request: failure,
      result: .failure(
        GitErrorClassifier.parseFailure(
          repoRoot: "/repo",
          operationFamily: .branch,
          diagnosticCode: "git_branch_parse_failed",
          message: "failed"
        )
      ),
      slices: [.branch]
    )

    let model = try #require(await store.model(for: "/repo"))
    #expect(model.currentSnapshot.branches == [Self.branchEntry()])
    #expect(model.currentSnapshot.branch.currentName == "ignored")
    #expect(model.refreshState(for: .branch).state == .failed)
    #expect(model.refreshState(for: .branch).refreshGeneration == 2)
    #expect(model.workingTreeRefresh.state == .idle)
  }

  @Test
  func sliceStateDistinguishesColdLoadFromRevalidationWithoutChangingOtherSlices() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 1))
    let store = GitRepositoryStore(
      clock: clock.now,
      requestIDGenerator: TestRequestIDs(["cold", "revalidate"]).next
    )

    let cold = await store.beginRefresh(repoRoot: "/repo", slices: [.workingTree])
    var model = try #require(await store.model(for: "/repo"))
    #expect(model.workingTreeRefresh.state == .loading)
    #expect(model.workingTreeRefresh.hasSuccessfulValue == false)
    #expect(model.historyRefresh.state == .idle)
    #expect(model.historyRefresh.hasSuccessfulValue == false)

    _ = await store.completeRefresh(
      request: cold,
      result: .success(Self.snapshot(root: "/repo", branch: "main")),
      slices: [.workingTree]
    )
    model = try #require(await store.model(for: "/repo"))
    #expect(model.workingTreeRefresh.state == .idle)
    #expect(model.workingTreeRefresh.hasSuccessfulValue)
    #expect(model.historyRefresh.hasSuccessfulValue == false)

    _ = await store.beginRefresh(repoRoot: "/repo", slices: [.workingTree])
    model = try #require(await store.model(for: "/repo"))
    #expect(model.workingTreeRefresh.state == .revalidating)
    #expect(model.historyRefresh.state == .idle)
  }

  @Test
  func differentSliceRefreshesDoNotInvalidateEachOther() async throws {
    let store = GitRepositoryStore(
      requestIDGenerator: TestRequestIDs(["working-tree", "history"]).next
    )
    let workingTree = await store.beginRefresh(repoRoot: "/repo", slices: [.workingTree])
    let history = await store.beginRefresh(repoRoot: "/repo", slices: [.history])

    let workingTreeOutcome = await store.completeRefresh(
      request: workingTree,
      result: .success(Self.snapshot(root: "/repo", branch: "main")),
      slices: [.workingTree]
    )
    let historyOutcome = await store.completeRefresh(
      request: history,
      result: .success(Self.snapshot(root: "/repo", branch: "ignored")),
      slices: [.history]
    )

    let model = try #require(await store.model(for: "/repo"))
    #expect(workingTreeOutcome.error == nil)
    #expect(historyOutcome.error == nil)
    #expect(model.currentSnapshot.branch.currentName == nil)
    #expect(model.workingTreeRefresh.hasSuccessfulValue)
    #expect(model.historyRefresh.hasSuccessfulValue)
  }

  @Test
  func refreshStartCreatesOneModelPerCanonicalRepoRootAndIncrementsGeneration() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 10))
    let store = GitRepositoryStore(
      clock: clock.now, requestIDGenerator: TestRequestIDs(["req-1", "req-2"]).next)

    let first = await store.beginRefresh(repoRoot: "/repo/project")
    let second = await store.beginRefresh(repoRoot: "/repo/project/")

    #expect(first.repoRoot == "/repo/project")
    #expect(second.repoRoot == "/repo/project")
    #expect(first.refreshGeneration == 1)
    #expect(second.refreshGeneration == 2)

    let models = await store.models()
    #expect(models.count == 1)
    #expect(models.first?.refreshGeneration == 2)
    #expect(
      models.first?.pendingRefreshes.map(\.requestID) == [
        GitRequestID("req-1"), GitRequestID("req-2"),
      ])
    #expect(models.first?.freshness.refreshStartedAt == clock.now())
  }

  @Test
  func symlinkedRepoRootsShareStoreModelSnapshotAndPendingOperationIdentity() async throws {
    let paths = try TemporarySymlinkedRepositoryRoot()
    defer { try? paths.remove() }
    let store = GitRepositoryStore(
      requestIDGenerator: TestRequestIDs(["real", "symlink"]).next
    )

    let realRequest = await store.beginRefresh(repoRoot: paths.real.path)
    let symlinkRequest = await store.beginRefresh(
      repoRoot: paths.symlink.path,
      operationID: GitOperationID("symlink-refresh")
    )
    _ = await store.completeRefresh(
      request: symlinkRequest,
      result: .success(Self.snapshot(root: paths.symlink.path, branch: "main"))
    )
    await store.recordPendingOperation(
      GitPendingOperation(
        id: GitOperationID("pending"),
        family: .status,
        repoRoot: paths.symlink.path
      )
    )

    let models = await store.models()
    let model = try #require(models.first)

    #expect(realRequest.repoRoot == paths.canonicalRoot)
    #expect(symlinkRequest.repoRoot == paths.canonicalRoot)
    #expect(models.count == 1)
    #expect(model.repoRoot == paths.canonicalRoot)
    #expect(model.currentSnapshot.repositoryID.root == paths.canonicalRoot)
    #expect(model.pendingRefreshes.map(\.requestID) == [realRequest.requestID])
    #expect(model.pendingOperations.map(\.repoRoot) == [paths.canonicalRoot])
    #expect(await store.model(for: paths.real.path)?.repoRoot == paths.canonicalRoot)
    #expect(await store.model(for: paths.symlink.path)?.repoRoot == paths.canonicalRoot)
  }

  @Test
  func staleResultByGenerationMismatchIsDiscardedAndTracedWithoutMutatingState() async throws {
    let sink = InMemoryTraceLineSink()
    let clock = TestClock(Date(timeIntervalSince1970: 20))
    let store = GitRepositoryStore(
      traceRecorder: AsyncServiceTraceRecorder(
        traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)),
      clock: clock.now,
      requestIDGenerator: TestRequestIDs(["old", "new"]).next
    )
    let oldRequest = await store.beginRefresh(repoRoot: "/repo")
    let newRequest = await store.beginRefresh(repoRoot: "/repo")
    let newSnapshot = Self.snapshot(root: "/repo", branch: "new")
    _ = await store.completeRefresh(request: newRequest, result: .success(newSnapshot))

    clock.advance(to: Date(timeIntervalSince1970: 30))
    let outcome = await store.completeRefresh(
      request: oldRequest, result: .success(Self.snapshot(root: "/repo", branch: "old")))

    #expect(outcome.error?.code == .staleResult)
    #expect(outcome.request == oldRequest)
    #expect(await store.model(for: "/repo")?.currentSnapshot.branch.currentName == "new")
    #expect(await store.model(for: "/repo")?.freshness.staleResultDiscardedAt == clock.now())
    #expect(try Self.traceEventNames(in: sink).contains("async_service.stale_result_discarded"))
    let line = try #require(sink.lines.first)
    let trace = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    let attributes = try #require(trace["attributes"] as? [String: Any])
    #expect(attributes["task.id"] as? String == oldRequest.requestID.rawValue)
  }

  @Test
  func staleResultByRepoMismatchIsDiscardedAndTracedWithoutMutatingModel() async throws {
    let sink = InMemoryTraceLineSink()
    let clock = TestClock(Date(timeIntervalSince1970: 40))
    let store = GitRepositoryStore(
      traceRecorder: AsyncServiceTraceRecorder(
        traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)),
      clock: clock.now,
      requestIDGenerator: TestRequestIDs(["initial", "mismatch"]).next
    )
    let initialRequest = await store.beginRefresh(repoRoot: "/repo-a")
    _ = await store.completeRefresh(
      request: initialRequest, result: .success(Self.snapshot(root: "/repo-a", branch: "main")))
    let mismatchRequest = await store.beginRefresh(
      repoRoot: "/repo-a",
      operationID: GitOperationID("refresh-mismatch")
    )

    let outcome = await store.completeRefresh(
      request: mismatchRequest,
      result: .success(Self.snapshot(root: "/repo-b", branch: "wrong"))
    )

    let model = try #require(await store.model(for: "/repo-a"))

    #expect(outcome.error?.code == .staleResult)
    #expect(model.currentSnapshot.repositoryID.root == "/repo-a")
    #expect(model.currentSnapshot.branch.currentName == "main")
    #expect(model.pendingRefreshes.contains { $0.requestID == mismatchRequest.requestID } == false)
    #expect(model.pendingOperations.contains { $0.requestID == mismatchRequest.requestID } == false)
    #expect(await store.model(for: "/repo-b") == nil)
    #expect(try Self.traceEventNames(in: sink).contains("async_service.stale_result_discarded"))
  }

  @Test
  func duplicateCompletionIsDiscardedAndTracedWithoutMutatingSuccessfulState() async throws {
    let sink = InMemoryTraceLineSink()
    let clock = TestClock(Date(timeIntervalSince1970: 45))
    let store = GitRepositoryStore(
      traceRecorder: AsyncServiceTraceRecorder(
        traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)),
      clock: clock.now,
      requestIDGenerator: TestRequestIDs(["request"]).next
    )
    let request = await store.beginRefresh(repoRoot: "/repo")
    _ = await store.completeRefresh(
      request: request, result: .success(Self.snapshot(root: "/repo", branch: "main")))

    clock.advance(to: Date(timeIntervalSince1970: 46))
    let outcome = await store.completeRefresh(
      request: request,
      result: .failure(GitErrorClassifier.pathMissing(originalPath: "/repo"))
    )

    let model = try #require(await store.model(for: "/repo"))
    #expect(outcome.error?.code == .staleResult)
    #expect(model.currentSnapshot.availability.state == .available)
    #expect(model.currentSnapshot.branch.currentName == "main")
    #expect(model.lastKnownGoodSnapshot?.branch.currentName == "main")
    #expect(model.freshness.refreshFailedAt == nil)
    #expect(try Self.traceEventNames(in: sink).contains("async_service.stale_result_discarded"))
  }

  @Test
  func commandFailurePreservesLastKnownGoodSnapshotAndRecordsFailureFreshness() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 50))
    let store = GitRepositoryStore(
      clock: clock.now, requestIDGenerator: TestRequestIDs(["good", "fail"]).next)
    let goodRequest = await store.beginRefresh(repoRoot: "/repo")
    let goodSnapshot = Self.snapshot(root: "/repo", branch: "main")
    _ = await store.completeRefresh(request: goodRequest, result: .success(goodSnapshot))

    clock.advance(to: Date(timeIntervalSince1970: 65))
    let failingRequest = await store.beginRefresh(repoRoot: "/repo")
    let failure = GitErrorClassifier.commandFailed(
      repoRoot: "/repo", operationFamily: .refresh, message: "status failed")
    let outcome = await store.completeRefresh(request: failingRequest, result: .failure(failure))

    let model = try #require(await store.model(for: "/repo"))
    let storedGoodSnapshot = try #require(model.lastKnownGoodSnapshot)
    #expect(outcome.error == failure)
    #expect(model.currentSnapshot == storedGoodSnapshot)
    #expect(storedGoodSnapshot.branch.currentName == goodSnapshot.branch.currentName)
    #expect(storedGoodSnapshot.cacheFreshness?.updatedAt == Date(timeIntervalSince1970: 50))
    #expect(model.lastError == failure)
    #expect(model.freshness.refreshFailedAt == clock.now())
    #expect(model.freshness.lastKnownGoodAge == 15)
  }

  @Test
  func confirmedUnavailableErrorReplacesCurrentSnapshotWithoutLosingLastKnownGood() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 80))
    let store = GitRepositoryStore(
      clock: clock.now, requestIDGenerator: TestRequestIDs(["good", "missing"]).next)
    let goodRequest = await store.beginRefresh(repoRoot: "/repo")
    let goodSnapshot = Self.snapshot(root: "/repo", branch: "main")
    _ = await store.completeRefresh(request: goodRequest, result: .success(goodSnapshot))

    clock.advance(to: Date(timeIntervalSince1970: 90))
    let missingRequest = await store.beginRefresh(repoRoot: "/repo")
    let missing = GitErrorClassifier.pathMissing(originalPath: "/repo")
    let outcome = await store.completeRefresh(request: missingRequest, result: .failure(missing))

    let model = try #require(await store.model(for: "/repo"))
    #expect(
      outcome.snapshot?.availability
        == GitRepositoryAvailability(state: .unavailable, reason: .pathMissing))
    #expect(
      model.currentSnapshot.availability
        == GitRepositoryAvailability(state: .unavailable, reason: .pathMissing))
    #expect(model.currentSnapshot.branch.currentName == "main")
    #expect(model.lastKnownGoodSnapshot?.branch.currentName == goodSnapshot.branch.currentName)
    #expect(
      model.lastKnownGoodSnapshot?.cacheFreshness?.updatedAt == Date(timeIntervalSince1970: 80))
    #expect(model.freshness.refreshFailedAt == clock.now())
  }

  @Test
  func confirmedUnavailableSnapshotKeepsRemainingPendingOperationsAlignedWithModel() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 95))
    let store = GitRepositoryStore(
      clock: clock.now, requestIDGenerator: TestRequestIDs(["good", "one", "two"]).next)
    let goodRequest = await store.beginRefresh(repoRoot: "/repo")
    _ = await store.completeRefresh(
      request: goodRequest, result: .success(Self.snapshot(root: "/repo", branch: "main")))
    let firstPending = await store.beginRefresh(
      repoRoot: "/repo", operationID: GitOperationID("operation-one"))
    let secondPending = await store.beginRefresh(
      repoRoot: "/repo", operationID: GitOperationID("operation-two"))

    _ = await store.completeRefresh(
      request: secondPending,
      result: .failure(GitErrorClassifier.pathMissing(originalPath: "/repo"))
    )

    let model = try #require(await store.model(for: "/repo"))
    #expect(model.pendingOperations.map(\.id) == [GitOperationID("operation-one")])
    #expect(model.currentSnapshot.pendingOperations == model.pendingOperations)
    #expect(model.currentSnapshot.pendingOperations.map(\.requestID) == [firstPending.requestID])
  }

  @Test
  func optionalRefreshIdentityFieldsSurviveRequestAndCompletionWithoutBeingRequired() async {
    let store = GitRepositoryStore(requestIDGenerator: TestRequestIDs(["identity", "plain"]).next)
    let identityRequest = await store.beginRefresh(
      repoRoot: "/repo",
      operationID: GitOperationID("operation"),
      workspaceID: WorkspaceID("workspace"),
      workspaceTabID: WorkspaceTabID("tab"),
      paneContentID: PaneContentID("pane"),
      panelMode: "git",
      diffSource: "worktree"
    )

    let identityOutcome = await store.completeRefresh(
      request: identityRequest,
      result: .success(Self.snapshot(root: "/repo", branch: "main"))
    )
    let plainRequest = await store.beginRefresh(repoRoot: "/repo")

    #expect(identityOutcome.request.operationID == GitOperationID("operation"))
    #expect(identityOutcome.request.workspaceID == WorkspaceID("workspace"))
    #expect(identityOutcome.request.workspaceTabID == WorkspaceTabID("tab"))
    #expect(identityOutcome.request.paneContentID == PaneContentID("pane"))
    #expect(identityOutcome.request.panelMode == "git")
    #expect(identityOutcome.request.diffSource == "worktree")
    #expect(plainRequest.workspaceID == nil)
    #expect(plainRequest.paneContentID == nil)
  }

  @Test
  func cacheFreshnessRecordsStartSuccessFailureStaleDiscardAndLastKnownGoodAge() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 100))
    let store = GitRepositoryStore(
      clock: clock.now, requestIDGenerator: TestRequestIDs(["success", "stale", "fail"]).next)

    let successRequest = await store.beginRefresh(repoRoot: "/repo")
    #expect(
      await store.model(for: "/repo")?.freshness.refreshStartedAt
        == Date(timeIntervalSince1970: 100))

    clock.advance(to: Date(timeIntervalSince1970: 105))
    _ = await store.completeRefresh(
      request: successRequest, result: .success(Self.snapshot(root: "/repo", branch: "main")))
    #expect(
      await store.model(for: "/repo")?.freshness.refreshSucceededAt
        == Date(timeIntervalSince1970: 105))
    #expect(
      await store.model(for: "/repo")?.lastKnownGoodSnapshot?.cacheFreshness?.updatedAt
        == Date(timeIntervalSince1970: 105))

    let staleRequest = await store.beginRefresh(repoRoot: "/repo")
    let laterRequest = await store.beginRefresh(repoRoot: "/repo")

    clock.advance(to: Date(timeIntervalSince1970: 112))
    _ = await store.completeRefresh(
      request: staleRequest, result: .success(Self.snapshot(root: "/repo", branch: "stale")))
    #expect(
      await store.model(for: "/repo")?.freshness.staleResultDiscardedAt
        == Date(timeIntervalSince1970: 112))

    clock.advance(to: Date(timeIntervalSince1970: 120))
    let failure = GitErrorClassifier.commandFailed(
      repoRoot: "/repo", operationFamily: .refresh, message: "failed")
    _ = await store.completeRefresh(request: laterRequest, result: .failure(failure))

    let freshness = try #require(await store.model(for: "/repo")?.freshness)
    #expect(freshness.refreshFailedAt == Date(timeIntervalSince1970: 120))
    #expect(freshness.lastKnownGoodUpdatedAt == Date(timeIntervalSince1970: 105))
    #expect(freshness.lastKnownGoodAge == 15)
  }

  private static func snapshot(
    root: String,
    branch: String,
    branches: [GitBranchEntry] = []
  ) -> GitRepositorySnapshot {
    GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: root),
      displayName: URL(fileURLWithPath: root).lastPathComponent,
      branch: GitBranchSnapshot(currentName: branch),
      branches: branches,
      availability: GitRepositoryAvailability(state: .available)
    )
  }

  private static func branchEntry() -> GitBranchEntry {
    GitBranchEntry(
      fullRefName: "refs/heads/main",
      displayName: "main",
      kind: .local,
      objectID: try! GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
      isCurrent: true
    )
  }

  private static func traceEventNames(in sink: InMemoryTraceLineSink) throws -> [String] {
    try sink.lines.flatMap { line -> [String] in
      let object = try #require(
        JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
      let events = try #require(object["events"] as? [[String: Any]])
      return events.compactMap { $0["name"] as? String }
    }
  }
}

private final class TestClock: @unchecked Sendable {
  private var date: Date

  init(_ date: Date) {
    self.date = date
  }

  func now() -> Date {
    date
  }

  func advance(to date: Date) {
    self.date = date
  }
}

private final class TestRequestIDs: @unchecked Sendable {
  private var values: [String]
  private var index = 0

  init(_ values: [String]) {
    self.values = values
  }

  func next() -> GitRequestID {
    defer { index += 1 }
    if index < values.count {
      return GitRequestID(values[index])
    }
    return GitRequestID("request-\(index + 1)")
  }
}

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}

private struct TemporarySymlinkedRepositoryRoot {
  let base: URL
  let real: URL
  let symlink: URL
  let canonicalRoot: String

  init() throws {
    base = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-git-store-\(UUID().uuidString)", isDirectory: true)
    real = base.appendingPathComponent("repo", isDirectory: true)
    symlink = base.appendingPathComponent("repo-link")
    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: real)
    canonicalRoot = real.resolvingSymlinksInPath().standardizedFileURL.path
  }

  func remove() throws {
    try FileManager.default.removeItem(at: base)
  }
}
