import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitOperationQueueSwiftPMTests")
struct GitOperationQueueSwiftPMTests {
  @Test(arguments: fifoQueueCases)
  func sameRepoMutationsRunInFIFOOrder(testCase: FIFOQueueCase) async throws {
    let enqueueObserved = OperationReadiness()
    let queueClock = TestClock(
      Date(timeIntervalSince1970: testCase.attachStore ? 15 : 10),
      onRead: { Task { await enqueueObserved.signal() } }
    )
    let store =
      testCase.attachStore
      ? GitRepositoryStore(clock: TestClock(Date(timeIntervalSince1970: 15)).now)
      : nil
    let queue = GitOperationQueue(
      repositoryStore: store,
      clock: queueClock.now
    )
    let gate = AsyncGate()
    let recorder = OperationRecorder()
    let firstID = "\(testCase.operationPrefix)first"
    let secondID = "\(testCase.operationPrefix)second"

    async let first = queue.enqueue(Self.request(id: firstID, repoRoot: "/repo")) { context in
      await recorder.record("start-\(context.request.operationID.rawValue)")
      await gate.wait()
      await recorder.record("finish-\(context.request.operationID.rawValue)")
      return GitOperationCompletion()
    }
    var second: Task<GitOperationCompletion, any Error>?
    do {
      try await recorder.waitForCount(1)

      second = Task {
        try await queue.enqueue(Self.request(id: secondID, repoRoot: "/repo")) { context in
          await recorder.record("start-\(context.request.operationID.rawValue)")
          await recorder.record("finish-\(context.request.operationID.rawValue)")
          return GitOperationCompletion()
        }
      }

      try await enqueueObserved.waitForCount(2)
      #expect(await queue.pendingOperations(repoRoot: "/repo").count == 2)
      #expect(await recorder.events == ["start-\(firstID)"])

      await gate.open()
      _ = try await first
      let launchedSecond = try #require(second)
      _ = try await launchedSecond.value

      #expect(
        await recorder.events == [
          "start-\(firstID)",
          "finish-\(firstID)",
          "start-\(secondID)",
          "finish-\(secondID)",
        ]
      )
      if let store {
        #expect(await store.model(for: "/repo")?.pendingOperations.isEmpty == true)
      }
    } catch {
      await gate.open()
      second?.cancel()
      _ = try? await second?.value
      throw error
    }
  }

  @Test
  func symlinkedRepoRootsUseTheSameQueueSerializationKey() async throws {
    let paths = try TemporarySymlinkedRepositoryRoot()
    defer { try? paths.remove() }
    let enqueueObserved = OperationReadiness()
    let queueClock = TestClock(
      Date(timeIntervalSince1970: 16),
      onRead: { Task { await enqueueObserved.signal() } }
    )
    let queue = GitOperationQueue(clock: queueClock.now)
    let gate = AsyncGate()
    let recorder = OperationRecorder()

    async let first = queue.enqueue(Self.request(id: "real", repoRoot: paths.real.path)) {
      context in
      #expect(context.request.repoRoot == paths.canonicalRoot)
      await recorder.record("start-real")
      await gate.wait()
      await recorder.record("finish-real")
      return GitOperationCompletion()
    }
    var second: Task<GitOperationCompletion, any Error>?
    do {
      try await recorder.waitForCount(1)

      second = Task {
        try await queue.enqueue(Self.request(id: "symlink", repoRoot: paths.symlink.path)) {
          context in
          #expect(context.request.repoRoot == paths.canonicalRoot)
          await recorder.record("start-symlink")
          await recorder.record("finish-symlink")
          return GitOperationCompletion()
        }
      }

      try await enqueueObserved.waitForCount(2)
      #expect(await recorder.events == ["start-real"])
      #expect(
        await queue.pendingOperations(repoRoot: paths.symlink.path).map(\.repoRoot)
          == [paths.canonicalRoot, paths.canonicalRoot])

      await gate.open()
      _ = try await first
      let launchedSecond = try #require(second)
      _ = try await launchedSecond.value

      #expect(
        await recorder.events
          == ["start-real", "finish-real", "start-symlink", "finish-symlink"])
    } catch {
      await gate.open()
      second?.cancel()
      _ = try? await second?.value
      throw error
    }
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
    do {
      try await recorder.waitForCount(2)
      let started = await recorder.events
      #expect(started.contains("start-/repo-one"))
      #expect(started.contains("start-/repo-two"))

      await gate.open()
      _ = try await [first, second]
    } catch {
      await gate.open()
      throw error
    }
  }

  @Test
  func cancellingCallerWhileQueuedNeverInvokesOperationAndReleasesOwnership() async throws {
    let enqueueObserved = OperationReadiness()
    let queue = GitOperationQueue(
      clock: TestClock(
        Date(timeIntervalSince1970: 25),
        onRead: { Task { await enqueueObserved.signal() } }
      ).now
    )
    let gate = AsyncGate()
    let readiness = OperationReadiness()
    let attempts = AttemptCounter()

    async let first = queue.enqueue(Self.request(id: "cancel-blocker", repoRoot: "/repo")) { _ in
      await readiness.signal()
      await gate.wait()
      return GitOperationCompletion()
    }
    try await readiness.waitForCount(1)
    let queued = Task {
      try await queue.enqueue(Self.request(id: "cancel-queued", repoRoot: "/repo")) { _ in
        await attempts.increment()
        return GitOperationCompletion()
      }
    }
    try await enqueueObserved.waitForCount(2)
    queued.cancel()
    await gate.open()
    _ = try await first

    do {
      _ = try await queued.value
      Issue.record("Expected queued cancellation")
    } catch let error as GitContractError {
      #expect(error.code == .cancelled)
    }
    #expect(await attempts.value == 0)
    #expect(await queue.pendingOperations(repoRoot: "/repo").isEmpty)
  }

  @Test
  func droppedConnectionIsNamedToWhatHadNotReachedGitAndKeepsTheQueueOpen() async throws {
    let enqueueObserved = OperationReadiness()
    let queue = GitOperationQueue(
      clock: TestClock(
        Date(timeIntervalSince1970: 26),
        onRead: { Task { await enqueueObserved.signal() } }
      ).now
    )
    let gate = AsyncGate()
    let readiness = OperationReadiness()
    let attempts = AttemptCounter()
    let checking = Task {
      try await queue.enqueue(Self.request(id: "drop-checking", repoRoot: "/repo")) { _ in
        await readiness.signal()
        await gate.wait()
        try Task.checkCancellation()
        return GitOperationCompletion()
      }
    }
    try await readiness.waitForCount(1)
    let queued = Task {
      try await queue.enqueue(Self.request(id: "drop-queued", repoRoot: "/repo")) { _ in
        await attempts.increment()
        return GitOperationCompletion()
      }
    }
    try await enqueueObserved.waitForCount(2)

    await queue.dropConnection()
    await gate.open()

    for operation in [checking, queued] {
      let error = await #expect(throws: GitContractError.self) { try await operation.value }
      #expect(error?.diagnosticCode == "git_connection_dropped")
      #expect(error?.localizedDescription == error?.message)
    }
    #expect(await attempts.value == 0)

    _ = try await queue.enqueue(Self.request(id: "drop-after", repoRoot: "/repo")) { _ in
      await attempts.increment()
      return GitOperationCompletion()
    }
    #expect(await attempts.value == 1)
  }

  @Test
  func pendingOperationAppearsBeforeCompletionAndClearsAfterSuccess() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 30))
    let queue = GitOperationQueue(clock: clock.now)
    let gate = AsyncGate()
    let readiness = OperationReadiness()
    let request = Self.request(id: "pending", repoRoot: "/repo", requestID: "request")

    async let result = queue.enqueue(request) { _ in
      await readiness.signal()
      await gate.wait()
      return GitOperationCompletion()
    }
    do {
      try await readiness.waitForCount(1)
      let pending = try #require(
        await queue.pendingOperations().first { $0.id == request.operationID })
      #expect(pending.id == request.operationID)
      #expect(pending.family == .commit)
      #expect(pending.repoRoot == "/repo")
      #expect(pending.requestID == GitRequestID("request"))
      #expect(pending.startedAt == Date(timeIntervalSince1970: 30))
      #expect(pending.retrySuitability == .notRetryable)

      await gate.open()
      _ = try await result

      #expect(await queue.pendingOperations(repoRoot: "/repo").isEmpty)
    } catch {
      await gate.open()
      throw error
    }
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
    let queue = GitOperationQueue(
      repositoryStore: store, clock: TestClock(Date(timeIntervalSince1970: 45)).now)
    let gate = AsyncGate()
    let readiness = OperationReadiness()
    let firstRequest = Self.request(id: "duplicate", repoRoot: "/repo-one", requestID: "first")
    let secondRequest = Self.request(id: "duplicate", repoRoot: "/repo-two", requestID: "second")

    async let first = queue.enqueue(firstRequest) { _ in
      await readiness.signal()
      await gate.wait()
      return GitOperationCompletion()
    }
    do {
      try await readiness.waitForCount(1)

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
    } catch {
      await gate.open()
      throw error
    }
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
    let enqueueObserved = OperationReadiness()
    let queueClock = TestClock(
      Date(timeIntervalSince1970: 47),
      onRead: { Task { await enqueueObserved.signal() } }
    )
    let queue = GitOperationQueue(clock: queueClock.now)
    let firstGate = AsyncGate()
    let secondGate = AsyncGate()
    let recorder = OperationRecorder()

    async let first = queue.enqueue(Self.request(id: "tail-first", repoRoot: "/repo")) { _ in
      await recorder.record("start-first")
      await firstGate.wait()
      await recorder.record("finish-first")
      return GitOperationCompletion()
    }
    var second: Task<GitOperationCompletion, any Error>?
    do {
      try await recorder.waitForCount(1)

      second = Task {
        try await queue.enqueue(Self.request(id: "tail-second", repoRoot: "/repo")) { _ in
          await recorder.record("start-second")
          await secondGate.wait()
          await recorder.record("finish-second")
          return GitOperationCompletion()
        }
      }

      try await enqueueObserved.waitForCount(2)
      #expect(await recorder.events == ["start-first"])

      await firstGate.open()
      _ = try await first

      try await recorder.waitForCount(3)
      #expect(await recorder.events == ["start-first", "finish-first", "start-second"])

      await secondGate.open()
      let launchedSecond = try #require(second)
      _ = try await launchedSecond.value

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
    } catch {
      await firstGate.open()
      await secondGate.open()
      second?.cancel()
      _ = try? await second?.value
      throw error
    }
  }

  @Test
  func commandStartedFailureCanCompleteWithRefreshObligationsAndReleaseOwnership() async throws {
    let queue = GitOperationQueue()
    let error = GitErrorClassifier.commandFailed(
      repoRoot: "/repo",
      operationFamily: .stash,
      message: "stash conflicted",
      redactedCommandSummary: "git stash pop repo=repo"
    )

    let completion = try await queue.enqueue(
      GitOperationRequest(
        operationID: GitOperationID("stash-conflict"),
        family: .stash,
        repoRoot: "/repo"
      )
    ) { _ in
      GitOperationCompletion(
        refreshDomains: [.branch, .status, .stash],
        commandStartedDisposition: .failed(error)
      )
    }

    #expect(completion.commandStartedDisposition == .failed(error))
    #expect(completion.refreshDomains == [.branch, .status, .stash])
    #expect(await queue.pendingOperations(repoRoot: "/repo").isEmpty)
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
  func preCancelledEnqueueDoesNotCreatePendingStateOrStartOperation() async throws {
    let queue = GitOperationQueue(clock: TestClock(Date(timeIntervalSince1970: 75)).now)
    let callGate = AsyncGate()
    let attempts = AttemptCounter()
    let request = Self.request(id: "pre-cancelled", repoRoot: "/repo")
    let task = Task {
      await callGate.wait()
      return try await queue.enqueue(request) { _ in
        await attempts.increment()
        return GitOperationCompletion(refreshDomains: [.status])
      }
    }

    task.cancel()
    await callGate.open()

    do {
      _ = try await task.value
      Issue.record("Expected operation to be cancelled")
    } catch let error as GitContractError {
      #expect(error.code == .cancelled)
      #expect(error.operationFamily == .commit)
      #expect(error.repoRoot == "/repo")
    }

    #expect(await attempts.value == 0)
    #expect(await queue.pendingOperations(repoRoot: "/repo").isEmpty)
  }

  @Test
  func cancellationWhileOpeningStartGateDoesNotStartOperation() async throws {
    let gate = AsyncGate()
    let readiness = OperationReadiness()
    let attempts = AttemptCounter()
    let queue = GitOperationQueue(
      clock: TestClock(Date(timeIntervalSince1970: 77)).now,
      beforeStartGateOpen: {
        await readiness.signal()
        await gate.wait()
      })
    let request = Self.request(id: "gate-cancelled", repoRoot: "/repo")
    let task = Task {
      try await queue.enqueue(request) { _ in
        await attempts.increment()
        return GitOperationCompletion(refreshDomains: [.status])
      }
    }

    try await readiness.waitForCount(1)
    task.cancel()
    await gate.open()

    do {
      _ = try await task.value
      Issue.record("Expected operation to be cancelled")
    } catch let error as GitContractError {
      #expect(error.code == .cancelled)
      #expect(error.operationFamily == .commit)
      #expect(error.repoRoot == "/repo")
    }

    #expect(await attempts.value == 0)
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

  private static func pending(id: String, repoRoot: String, requestID: String)
    -> GitPendingOperation
  {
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
  private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

  func wait() async {
    if isOpen || Task.isCancelled { return }
    let id = UUID()
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if isOpen || Task.isCancelled {
          continuation.resume()
        } else {
          waiters[id] = continuation
        }
      }
    } onCancel: {
      Task { await self.cancelWaiter(id: id) }
    }
  }

  func open() {
    isOpen = true
    let continuations = waiters.values
    waiters.removeAll()
    for continuation in continuations {
      continuation.resume()
    }
  }

  private func cancelWaiter(id: UUID) {
    waiters.removeValue(forKey: id)?.resume()
  }
}

private actor OperationReadiness {
  private var signalCount = 0
  private var waiters: [UUID: (count: Int, continuation: CheckedContinuation<Void, any Error>)] =
    [:]

  func signal() {
    signalCount += 1
    let readyIDs = waiters.compactMap { id, waiter in
      waiter.count <= signalCount ? id : nil
    }
    for id in readyIDs {
      waiters.removeValue(forKey: id)?.continuation.resume()
    }
  }

  func waitForCount(_ count: Int, timeout: Duration = .seconds(10)) async throws {
    if signalCount >= count { return }
    let id = UUID()
    try await withCheckedThrowingContinuation { continuation in
      waiters[id] = (count, continuation)
      Task {
        try? await Task.sleep(for: timeout)
        failWaiter(id: id, expectedCount: count)
      }
    }
  }

  private func failWaiter(id: UUID, expectedCount: Int) {
    waiters.removeValue(forKey: id)?.continuation.resume(
      throwing: ReadinessTimeoutError(
        description: "Timed out waiting for \(expectedCount) operation readiness signal(s)."
      ))
  }
}

private actor OperationRecorder {
  private(set) var events: [String] = []
  private var waiters: [UUID: (count: Int, continuation: CheckedContinuation<Void, any Error>)] =
    [:]

  func record(_ event: String) {
    events.append(event)
    resumeReadyWaiters()
  }

  func waitForCount(_ count: Int, timeout: Duration = .seconds(10)) async throws {
    if events.count >= count { return }
    let id = UUID()
    try await withCheckedThrowingContinuation { continuation in
      waiters[id] = (count, continuation)
      Task {
        try? await Task.sleep(for: timeout)
        failWaiter(id: id, expectedCount: count)
      }
    }
  }

  private func resumeReadyWaiters() {
    let readyIDs = waiters.compactMap { id, waiter in
      events.count >= waiter.count ? id : nil
    }
    for id in readyIDs {
      waiters.removeValue(forKey: id)?.continuation.resume()
    }
  }

  private func failWaiter(id: UUID, expectedCount: Int) {
    waiters.removeValue(forKey: id)?.continuation.resume(
      throwing: ReadinessTimeoutError(
        description: "Timed out waiting for \(expectedCount) recorded operation event(s)."
      ))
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
  private let onRead: @Sendable () -> Void

  init(_ date: Date, onRead: @escaping @Sendable () -> Void = {}) {
    self.date = date
    self.onRead = onRead
  }

  func now() -> Date {
    onRead()
    return date
  }
}

private struct ReadinessTimeoutError: Error, CustomStringConvertible {
  let description: String
}

private struct QueueTestFailure: Error, CustomStringConvertible {
  let description: String
}

struct FIFOQueueCase: Sendable, CustomStringConvertible {
  let name: String
  let attachStore: Bool
  let operationPrefix: String

  var description: String { name }
}

private let fifoQueueCases = [
  FIFOQueueCase(name: "without repository store", attachStore: false, operationPrefix: ""),
  FIFOQueueCase(name: "with repository store", attachStore: true, operationPrefix: "store-"),
]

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
