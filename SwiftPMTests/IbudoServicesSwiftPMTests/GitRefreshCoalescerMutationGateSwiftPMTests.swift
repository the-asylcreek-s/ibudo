import IbudoCore
import IbudoServices
import Testing

@Suite("GitRefreshCoalescerMutationGateSwiftPMTests")
struct GitRefreshCoalescerMutationGateSwiftPMTests {
  @Test
  func mutationGateAbsorbsWatcherBurstAndDefersOneTrailingPass() async throws {
    let scheduler = ManualGitRefreshCoalescerScheduler()
    let acquisitions = ControlledGitRefreshAcquisitions()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: GitRepositoryStore(),
      scheduler: scheduler,
      acquire: acquisitions.acquire
    )
    let repositoryID = GitRepositoryID(root: "/repo")
    let operationID = GitOperationID("switch-branch")

    await coalescer.beginMutation(repositoryID: repositoryID, operationID: operationID)
    for _ in 0..<253 {
      await coalescer.submit(
        repositoryID: repositoryID,
        effect: GitRefreshRoutingPolicy.effect(for: .worktreeContent(.changed))
      )
    }
    await scheduler.advance()
    #expect(await acquisitions.count == 0)

    await coalescer.submit(
      repositoryID: repositoryID,
      effect: GitRepositoryRefreshEffect(
        repositorySlices: [.branch, .workingTree],
        operationIDs: [operationID],
        operationFamilies: [.branch],
        triggers: [.mutation],
        requestCount: 1
      )
    )
    await acquisitions.waitForCount(1)
    let mutationRefresh = try #require(await acquisitions.request(at: 0))
    #expect(mutationRefresh.effect.triggers == [.watcher, .mutation])
    #expect(mutationRefresh.effect.eventCount == 253)
    #expect(mutationRefresh.effect.requestCount == 1)

    await coalescer.submit(
      repositoryID: repositoryID,
      effect: GitRefreshRoutingPolicy.effect(for: .worktreeContent(.changed))
    )
    await acquisitions.complete(at: 0)
    await coalescer.drain(repositoryID: repositoryID)
    #expect(await acquisitions.count == 1)

    await coalescer.endMutation(repositoryID: repositoryID, operationID: operationID)
    await scheduler.advance()
    await acquisitions.waitForCount(2)
    let trailingRefresh = try #require(await acquisitions.request(at: 1))
    #expect(trailingRefresh.effect.triggers == [.watcher])
    #expect(trailingRefresh.effect.eventCount == 1)
    await acquisitions.complete(at: 1)
    await coalescer.drain(repositoryID: repositoryID)
  }

  @Test
  func postMutationQuietWindowRestartsForEveryWatcherEvent() async throws {
    let scheduler = StepGitRefreshCoalescerScheduler()
    let acquisitions = ControlledGitRefreshAcquisitions()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: GitRepositoryStore(),
      scheduler: scheduler,
      acquire: acquisitions.acquire
    )
    let repositoryID = GitRepositoryID(root: "/repo")
    let operationID = GitOperationID("switch-branch")

    await coalescer.beginMutation(repositoryID: repositoryID, operationID: operationID)
    await coalescer.submit(
      repositoryID: repositoryID,
      effect: GitRepositoryRefreshEffect(
        repositorySlices: [.branch, .workingTree],
        operationIDs: [operationID],
        operationFamilies: [.branch],
        triggers: [.mutation],
        requestCount: 1
      )
    )
    await acquisitions.waitForCount(1)
    await acquisitions.complete(at: 0)
    await coalescer.drain(repositoryID: repositoryID)

    await coalescer.endMutation(repositoryID: repositoryID, operationID: operationID)
    await coalescer.submit(
      repositoryID: repositoryID,
      effect: GitRefreshRoutingPolicy.effect(for: .worktreeContent(.changed))
    )
    try #require(await scheduler.count == 1)
    await scheduler.advanceNext()
    #expect(await acquisitions.count == 1)

    await coalescer.submit(
      repositoryID: repositoryID,
      effect: GitRefreshRoutingPolicy.effect(for: .worktreeContent(.changed))
    )
    await scheduler.advanceNext()
    #expect(await acquisitions.count == 1)

    await scheduler.advanceNext()
    await acquisitions.waitForCount(2)
    let trailingRefresh = try #require(await acquisitions.request(at: 1))
    #expect(trailingRefresh.effect.triggers == [.watcher])
    #expect(trailingRefresh.effect.eventCount == 2)
    await acquisitions.complete(at: 1)
    await coalescer.drain(repositoryID: repositoryID)
  }
}

private actor StepGitRefreshCoalescerScheduler: GitRefreshCoalescerScheduler {
  private var operations: [@Sendable () async -> Void] = []

  var count: Int {
    operations.count
  }

  func schedule(
    after duration: Duration,
    _ operation: @escaping @Sendable () async -> Void
  ) {
    operations.append(operation)
  }

  func advanceNext() async {
    guard operations.isEmpty == false else { return }
    let operation = operations.removeFirst()
    await operation()
  }
}
