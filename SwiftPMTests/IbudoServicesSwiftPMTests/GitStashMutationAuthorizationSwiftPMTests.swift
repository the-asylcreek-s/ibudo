import IbudoCore
import IbudoServices
import Testing

@Suite("GitStashMutationAuthorizationSwiftPMTests")
struct GitStashMutationAuthorizationSwiftPMTests {
  @Test
  func validatedUnstagedRechecksAuthorizationImmediatelyBeforeUpdateRef() async throws {
    let runner = StashSuspendedValidatedAuthorizationRunner()
    let authorization = StashLiveAuthorization()
    let service = GitStashMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue(),
      preflightObserver: StashFixedPreflightObserver(
        observation: GitStashPreflightObservation(
          workingTree: GitWorkingTreeSnapshot(statusBuckets: [.unstaged]),
          supportState: .supported,
          stateGeneration: 1
        ))
    )
    let mutation = Task {
      await service.create(
        GitStashCreateRequest(
          repoRoot: "/repo",
          target: .validatedUnstaged,
          operationID: GitOperationID("validated-authorization")
        ),
        authorization: { await authorization.isCurrent }
      )
    }
    await runner.waitUntilPlumbingFinished()
    await authorization.revoke()
    await runner.releasePlumbing()

    guard case .refused(let error) = await mutation.value else {
      Issue.record("Expected stale live authorization refusal")
      return
    }
    #expect(error.diagnosticCode == "git_stash_authorization_stale")
    #expect(await runner.didRunUpdateRef == false)
    #expect(await runner.didRunReverseApply == false)
  }

  @Test
  func createRefusesWhenLiveAuthorizationChangesDuringQueueWait() async throws {
    let runner = StashRecordingCommandRunner()
    let queue = GitOperationQueue()
    let authorization = StashLiveAuthorization()
    let service = GitStashMutationService(
      commandRunner: runner,
      operationQueue: queue,
      preflightObserver: StashFixedPreflightObserver(
        observation: GitStashPreflightObservation(
          workingTree: GitWorkingTreeSnapshot(statusBuckets: [.unstaged]),
          supportState: .supported,
          stateGeneration: 1
        ))
    )
    let gate = StashAsyncGate()
    let readiness = StashReadiness()

    async let blocker = queue.enqueue(
      GitOperationRequest(
        operationID: GitOperationID("create-blocker"),
        family: .stash,
        repoRoot: "/repo"
      )
    ) { _ in
      await readiness.signal()
      await gate.wait()
      return GitOperationCompletion()
    }
    await readiness.wait()
    let mutation = Task {
      await service.create(
        GitStashCreateRequest(
          repoRoot: "/repo",
          target: .tracked,
          operationID: GitOperationID("create-after-wait")
        ),
        authorization: { await authorization.isCurrent }
      )
    }
    try await Self.waitForPendingCount(2, queue: queue)
    await authorization.revoke()
    await gate.open()
    _ = try await blocker

    guard case .refused(let error) = await mutation.value else {
      Issue.record("Expected stale live authorization refusal")
      return
    }
    #expect(error.diagnosticCode == "git_stash_authorization_stale")
    #expect(await runner.requests.isEmpty)
  }

  @Test
  func confirmedActionRevokesAuthorityWhenLiveAuthorizationChangesDuringQueueWait()
    async throws
  {
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let runner = StashRecordingCommandRunner()
    let queue = GitOperationQueue()
    let authorization = StashLiveAuthorization()
    let service = GitStashMutationService(
      commandRunner: runner,
      operationQueue: queue,
      preflightObserver: StashFixedPreflightObserver(
        observation: GitStashPreflightObservation(
          workingTree: GitWorkingTreeSnapshot(statusBuckets: [.unstaged]),
          supportState: .supported,
          stateGeneration: 1
        )),
      objectResolver: StashFixedObjectResolver(objectID: objectID)
    )
    let request = GitStashActionRequest(
      repoRoot: "/repo",
      action: .apply,
      selector: "stash@{0}",
      objectID: objectID,
      operationID: GitOperationID("confirmed-after-wait")
    )
    let confirmationID = try #require(try await service.prepare(request).confirmationID)
    let gate = StashAsyncGate()
    let readiness = StashReadiness()

    async let blocker = queue.enqueue(
      GitOperationRequest(
        operationID: GitOperationID("confirmed-blocker"),
        family: .stash,
        repoRoot: "/repo"
      )
    ) { _ in
      await readiness.signal()
      await gate.wait()
      return GitOperationCompletion()
    }
    await readiness.wait()
    let mutation = Task {
      await service.perform(
        request,
        confirmationID: confirmationID,
        authorization: { await authorization.isCurrent }
      )
    }
    try await Self.waitForPendingCount(2, queue: queue)
    await authorization.revoke()
    await gate.open()
    _ = try await blocker

    guard case .refused(let error) = await mutation.value else {
      Issue.record("Expected stale live authorization refusal")
      return
    }
    #expect(error.diagnosticCode == "git_stash_authorization_stale")
    let counts = await service.confirmationAuthorityCounts()
    #expect(counts.issued == 0)
    #expect(counts.consumed == 0)
    #expect(await runner.requests.isEmpty)
  }

  private static func waitForPendingCount(
    _ count: Int,
    queue: GitOperationQueue,
    timeout: Duration = .seconds(10)
  ) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while await queue.pendingOperations(repoRoot: "/repo").count < count {
      guard clock.now < deadline else {
        throw StashTestFailure(description: "Timed out waiting for queued stash operations.")
      }
      await Task.yield()
    }
  }
}
