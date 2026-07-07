import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitOperationQueueSwiftPMTests")
struct GitOperationQueueSwiftPMTests {
  @Test
  func sameRepoMutationsRunInFIFOOrder() async throws {
    let queue = GitOperationQueue(clock: TestClock(Date(timeIntervalSince1970: 10)).now)
    let gate = AsyncGate()
    let recorder = OperationRecorder()

    async let first = queue.enqueue(Self.request(id: "first", repoRoot: "/repo")) { context in
      await recorder.record("start-\(context.request.operationID.rawValue)")
      await gate.wait()
      await recorder.record("finish-\(context.request.operationID.rawValue)")
      return GitOperationCompletion()
    }
    await recorder.waitForCount(1)

    async let second = queue.enqueue(Self.request(id: "second", repoRoot: "/repo")) { context in
      await recorder.record("start-\(context.request.operationID.rawValue)")
      await recorder.record("finish-\(context.request.operationID.rawValue)")
      return GitOperationCompletion()
    }

    await Task.yield()
    #expect(await recorder.events == ["start-first"])

    await gate.open()
    _ = try await [first, second]

    #expect(await recorder.events == ["start-first", "finish-first", "start-second", "finish-second"])
  }

  @Test
  func sameRepoMutationsRunInFIFOOrderWithStoreAttached() async throws {
    let store = GitRepositoryStore(clock: TestClock(Date(timeIntervalSince1970: 15)).now)
    let queue = GitOperationQueue(repositoryStore: store, clock: TestClock(Date(timeIntervalSince1970: 15)).now)
    let gate = AsyncGate()
    let recorder = OperationRecorder()

    async let first = queue.enqueue(Self.request(id: "store-first", repoRoot: "/repo")) { context in
      await recorder.record("start-\(context.request.operationID.rawValue)")
      await gate.wait()
      await recorder.record("finish-\(context.request.operationID.rawValue)")
      return GitOperationCompletion()
    }
    await recorder.waitForCount(1)

    async let second = queue.enqueue(Self.request(id: "store-second", repoRoot: "/repo")) { context in
      await recorder.record("start-\(context.request.operationID.rawValue)")
      await recorder.record("finish-\(context.request.operationID.rawValue)")
      return GitOperationCompletion()
    }

    await Task.yield()
    #expect(await recorder.events == ["start-store-first"])

    await gate.open()
    _ = try await [first, second]

    #expect(
      await recorder.events == [
        "start-store-first",
        "finish-store-first",
        "start-store-second",
        "finish-store-second",
      ]
    )
    #expect(await store.model(for: "/repo")?.pendingOperations.isEmpty == true)
  }

  @Test
  func symlinkedRepoRootsUseTheSameQueueSerializationKey() async throws {
    let paths = try TemporarySymlinkedRepositoryRoot()
    defer { try? paths.remove() }
    let queue = GitOperationQueue(clock: TestClock(Date(timeIntervalSince1970: 16)).now)
    let gate = AsyncGate()
    let recorder = OperationRecorder()

    async let first = queue.enqueue(Self.request(id: "real", repoRoot: paths.real.path)) { context in
      #expect(context.request.repoRoot == paths.canonicalRoot)
      await recorder.record("start-real")
      await gate.wait()
      await recorder.record("finish-real")
      return GitOperationCompletion()
    }
    await recorder.waitForCount(1)

    async let second = queue.enqueue(Self.request(id: "symlink", repoRoot: paths.symlink.path)) { context in
      #expect(context.request.repoRoot == paths.canonicalRoot)
      await recorder.record("start-symlink")
      await recorder.record("finish-symlink")
      return GitOperationCompletion()
    }

    try await Task.sleep(nanoseconds: 50_000_000)
    #expect(await recorder.events == ["start-real"])
    #expect(await queue.pendingOperations(repoRoot: paths.symlink.path).map(\.repoRoot) == [paths.canonicalRoot, paths.canonicalRoot])

    await gate.open()
    _ = try await [first, second]

    #expect(await recorder.events == ["start-real", "finish-real", "start-symlink", "finish-symlink"])
  }

  @Test
  func differentRepoMutationsCanOverlap() async throws {
    let queue = GitOperationQueue(clock: TestClock(Date(timeIntervalSince1970: 20)).now)
    let gate = AsyncGate()
    let recorder = OperationRecorder()

    async let first = queue.enqueue(Self.request(id: "one", repoRoot: "/repo-one")) { context in
      await recorder.record("start-\(context.request.repoRoot)")
      await gate.wait()
      await recorder.record("finish-\(context.request.repoRoot)")
      return GitOperationCompletion()
    }
    async let second = queue.enqueue(Self.request(id: "two", repoRoot: "/repo-two")) { context in
      await recorder.record("start-\(context.request.repoRoot)")
      await gate.wait()
      await recorder.record("finish-\(context.request.repoRoot)")
      return GitOperationCompletion()
    }

    await recorder.waitForCount(2)
    let started = await recorder.events
    #expect(started.contains("start-/repo-one"))
    #expect(started.contains("start-/repo-two"))

    await gate.open()
    _ = try await [first, second]
  }

  @Test
  func pendingOperationAppearsBeforeCompletionAndClearsAfterSuccess() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 30))
    let queue = GitOperationQueue(clock: clock.now)
    let gate = AsyncGate()
    let request = Self.request(id: "pending", repoRoot: "/repo", requestID: "request")

    async let result = queue.enqueue(request) { _ in
      await gate.wait()
      return GitOperationCompletion()
    }

    let pending = try await queue.waitForPendingOperation(id: request.operationID)
    #expect(pending.id == request.operationID)
    #expect(pending.family == .commit)
    #expect(pending.repoRoot == "/repo")
    #expect(pending.requestID == GitRequestID("request"))
    #expect(pending.startedAt == Date(timeIntervalSince1970: 30))
    #expect(pending.retrySuitability == .notRetryable)

    await gate.open()
    _ = try await result

    #expect(await queue.pendingOperations(repoRoot: "/repo").isEmpty)
  }

  @Test
  func pendingOperationClearsAfterFailure() async throws {
    let queue = GitOperationQueue(clock: TestClock(Date(timeIntervalSince1970: 40)).now)
    let failure = GitErrorClassifier.commandFailed(
      repoRoot: "/repo",
      operationFamily: .commit,
      message: "commit failed",
      redactedCommandSummary: "git -C /repo commit"
    )
    let request = Self.request(id: "failure", repoRoot: "/repo")

    await #expect(throws: GitContractError.self) {
      try await queue.enqueue(request) { _ in
        throw failure
      }
    }

    #expect(await queue.pendingOperations(repoRoot: "/repo").isEmpty)
  }

  @Test
  func duplicateActiveOperationIDFailsBeforeReplacingPendingState() async throws {
    let store = GitRepositoryStore(clock: TestClock(Date(timeIntervalSince1970: 45)).now)
    let queue = GitOperationQueue(repositoryStore: store, clock: TestClock(Date(timeIntervalSince1970: 45)).now)
    let gate = AsyncGate()
    let firstRequest = Self.request(id: "duplicate", repoRoot: "/repo-one", requestID: "first")
    let secondRequest = Self.request(id: "duplicate", repoRoot: "/repo-two", requestID: "second")

    async let first = queue.enqueue(firstRequest) { _ in
      await gate.wait()
      return GitOperationCompletion()
    }

    _ = try await queue.waitForPendingOperation(id: firstRequest.operationID)

    do {
      _ = try await queue.enqueue(secondRequest) { _ in
        Issue.record("Duplicate operation should not execute")
        return GitOperationCompletion()
      }
      Issue.record("Expected duplicate operation ID to fail")
    } catch let error as GitContractError {
      #expect(error.code == .operationBusy)
      #expect(error.repoRoot == "/repo-two")
      #expect(error.operationFamily == .commit)
      #expect(error.diagnosticCode == "git_operation_busy")
      #expect(error.retrySuitability == .retryAfterUserAction)
    }

    let pending = await queue.pendingOperations()
    #expect(pending.count == 1)
    #expect(pending.first?.id == firstRequest.operationID)
    #expect(pending.first?.repoRoot == "/repo-one")
    #expect(pending.first?.requestID == GitRequestID("first"))

    let storePending = await store.model(for: "/repo-one")?.pendingOperations
    #expect(storePending?.count == 1)
    #expect(storePending?.first?.id == firstRequest.operationID)
    #expect(storePending?.first?.repoRoot == "/repo-one")
    #expect(storePending?.first?.requestID == GitRequestID("first"))
    #expect(await store.model(for: "/repo-two") == nil)

    await gate.open()
    _ = try await first

    #expect(await queue.pendingOperations().isEmpty)
    #expect(await store.model(for: "/repo-one")?.pendingOperations.isEmpty == true)
  }

  @Test
  func storeClearDoesNotRemoveNewerSameIDPendingOperation() async {
    let oldPending = Self.pending(id: "retry", repoRoot: "/repo", requestID: "old")
    let newPending = Self.pending(id: "retry", repoRoot: "/repo", requestID: "new")
    let store = GitRepositoryStore(clock: TestClock(Date(timeIntervalSince1970: 46)).now)

    await store.recordPendingOperation(oldPending)
    await store.recordPendingOperation(newPending)
    await store.clearPendingOperation(oldPending)

    let pending = await store.model(for: "/repo")?.pendingOperations
    #expect(pending == [newPending])
  }

  @Test
  func sameRepoFIFOStillWorksAcrossCompletedTailPruning() async throws {
    let queue = GitOperationQueue(clock: TestClock(Date(timeIntervalSince1970: 47)).now)
    let firstGate = AsyncGate()
    let secondGate = AsyncGate()
    let recorder = OperationRecorder()

    async let first = queue.enqueue(Self.request(id: "tail-first", repoRoot: "/repo")) { _ in
      await recorder.record("start-first")
      await firstGate.wait()
      await recorder.record("finish-first")
      return GitOperationCompletion()
    }

    _ = try await queue.waitForPendingOperation(id: GitOperationID("tail-first"))

    async let second = queue.enqueue(Self.request(id: "tail-second", repoRoot: "/repo")) { _ in
      await recorder.record("start-second")
      await secondGate.wait()
      await recorder.record("finish-second")
      return GitOperationCompletion()
    }

    await recorder.waitForCount(1)
    #expect(await recorder.events == ["start-first"])

    await firstGate.open()
    _ = try await first

    await recorder.waitForCount(3)
    #expect(await recorder.events == ["start-first", "finish-first", "start-second"])

    await secondGate.open()
    _ = try await second

    _ = try await queue.enqueue(Self.request(id: "tail-third", repoRoot: "/repo")) { _ in
      await recorder.record("start-third")
      await recorder.record("finish-third")
      return GitOperationCompletion()
    }

    #expect(
      await recorder.events == [
        "start-first",
        "finish-first",
        "start-second",
        "finish-second",
        "start-third",
        "finish-third",
      ]
    )
  }

  @Test
  func completionCanRequestTargetedRefreshDomains() async throws {
    let queue = GitOperationQueue(clock: TestClock(Date(timeIntervalSince1970: 50)).now)

    let completion = try await queue.enqueue(Self.request(id: "refresh", repoRoot: "/repo")) { _ in
      GitOperationCompletion(refreshDomains: [.branch, .status, .history, .stash, .cache])
    }

    #expect(completion.refreshDomains == [.branch, .status, .history, .stash, .cache])
    #expect(GitOperationRefreshDomain.branch.rawValue == "branch")
    #expect(GitOperationRefreshDomain.status.rawValue == "status")
    #expect(GitOperationRefreshDomain.history.rawValue == "history")
    #expect(GitOperationRefreshDomain.stash.rawValue == "stash")
    #expect(GitOperationRefreshDomain.cache.rawValue == "cache")
  }

  @Test
  func failureDoesNotAutoRetryAndPreservesStructuredScope() async throws {
    let queue = GitOperationQueue(clock: TestClock(Date(timeIntervalSince1970: 60)).now)
    let attempts = AttemptCounter()
    let failure = GitErrorClassifier.commandFailed(
      repoRoot: "/repo",
      operationFamily: .commit,
      message: "commit failed",
      redactedCommandSummary: "git -C /repo commit"
    )

    do {
      _ = try await queue.enqueue(Self.request(id: "no-retry", repoRoot: "/repo")) { _ in
        await attempts.increment()
        throw failure
      }
      Issue.record("Expected operation to fail")
    } catch let error as GitContractError {
      #expect(await attempts.value == 1)
      #expect(error.code == .commandFailed)
      #expect(error.operationFamily == .commit)
      #expect(error.repoRoot == "/repo")
      #expect(error.redactedCommandSummary == "git commit repo=repo")
      #expect(error.retrySuitability == .retryable)
    }
  }

  @Test
  func rawOperationFailureBecomesStructuredGitErrorAndClearsPendingState() async throws {
    let queue = GitOperationQueue(clock: TestClock(Date(timeIntervalSince1970: 70)).now)
    let request = GitOperationRequest(
      operationID: GitOperationID("raw-failure"),
      family: .stash,
      repoRoot: "/repo",
      requestID: GitRequestID("raw-request"),
      retrySuitability: .retryAfterUserAction
    )

    do {
      _ = try await queue.enqueue(request) { _ in
        throw QueueTestFailure(description: String(repeating: "x", count: 400))
      }
      Issue.record("Expected operation to fail")
    } catch let error as GitContractError {
      #expect(error.code == .commandFailed)
      #expect(error.operationFamily == .stash)
      #expect(error.repoRoot == "/repo")
      #expect(error.originalPath == nil)
      #expect(error.diagnosticCode == "git_operation_failed")
      #expect(error.retrySuitability == .retryAfterUserAction)
      #expect(error.message.count == GitContractError.maxMessageLength)
      #expect(error.redactedCommandSummary == "git operation stash raw-failure raw-request")
    }

    #expect(await queue.pendingOperations(repoRoot: "/repo").isEmpty)
  }

  @Test
  func rawCancellationBecomesStructuredGitErrorAndClearsPendingState() async throws {
    let queue = GitOperationQueue(clock: TestClock(Date(timeIntervalSince1970: 80)).now)
    let request = Self.request(id: "cancelled", repoRoot: "/repo")

    do {
      _ = try await queue.enqueue(request) { _ in
        throw CancellationError()
      }
      Issue.record("Expected operation to fail")
    } catch let error as GitContractError {
      #expect(error.code == .cancelled)
      #expect(error.operationFamily == .commit)
      #expect(error.repoRoot == "/repo")
      #expect(error.diagnosticCode == "git_operation_cancelled")
      #expect(error.retrySuitability == .notRetryable)
      #expect(error.message == "Git operation was cancelled.")
      #expect(error.redactedCommandSummary == "git operation commit cancelled")
    }

    #expect(await queue.pendingOperations(repoRoot: "/repo").isEmpty)
  }

  private static func request(
    id: String,
    repoRoot: String,
    requestID: String? = nil
  ) -> GitOperationRequest {
    GitOperationRequest(
      operationID: GitOperationID(id),
      family: .commit,
      repoRoot: repoRoot,
      requestID: requestID.map(GitRequestID.init),
      retrySuitability: .notRetryable
    )
  }

  private static func pending(id: String, repoRoot: String, requestID: String) -> GitPendingOperation {
    GitPendingOperation(
      id: GitOperationID(id),
      family: .commit,
      requestID: GitRequestID(requestID),
      repoRoot: repoRoot,
      startedAt: Date(timeIntervalSince1970: 1),
      retrySuitability: .notRetryable
    )
  }
}

private actor AsyncGate {
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    if isOpen { return }
    await withCheckedContinuation { continuation in
      waiters.append(continuation)
    }
  }

  func open() {
    isOpen = true
    let continuations = waiters
    waiters.removeAll()
    continuations.forEach { $0.resume() }
  }
}

private actor OperationRecorder {
  private(set) var events: [String] = []
  private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

  func record(_ event: String) {
    events.append(event)
    resumeReadyWaiters()
  }

  func waitForCount(_ count: Int) async {
    if events.count >= count { return }
    await withCheckedContinuation { continuation in
      waiters.append((count, continuation))
    }
  }

  private func resumeReadyWaiters() {
    let ready = waiters.filter { events.count >= $0.0 }
    waiters.removeAll { events.count >= $0.0 }
    ready.forEach { $0.1.resume() }
  }
}

private actor AttemptCounter {
  private(set) var value = 0

  func increment() {
    value += 1
  }
}

private final class TestClock: @unchecked Sendable {
  private let date: Date

  init(_ date: Date) {
    self.date = date
  }

  func now() -> Date {
    date
  }
}

private struct QueueTestFailure: Error, CustomStringConvertible {
  let description: String
}

private struct TemporarySymlinkedRepositoryRoot {
  let base: URL
  let real: URL
  let symlink: URL
  let canonicalRoot: String

  init() throws {
    base = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-git-queue-\(UUID().uuidString)", isDirectory: true)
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

private extension GitOperationQueue {
  func waitForPendingOperation(id: GitOperationID) async throws -> GitPendingOperation {
    for _ in 0..<100 {
      if let pending = pendingOperations().first(where: { $0.id == id }) {
        return pending
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw GitErrorClassifier.operationBusy(repoRoot: nil, operationFamily: .commit, message: "Pending operation not observed.")
  }
}
