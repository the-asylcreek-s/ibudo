import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite struct GitHubRemoteQueueSwiftPMTests {
  @Test func checkoutUsesEndpointAwarePendingKey() async throws {
    let repository = try remoteRepository()
    let fixture = try GitHubMutationFixture()
    let context = GitHubCheckoutLiveContext(presentation: try fixture.presentation(), localRepositoryID: repository,
      localFullRef: "refs/heads/main", localHeadObjectID: fixture.localOID, workingTreeDirty: false)
    let gate = GitHubAsyncGate()
    let queue = GitOperationQueue(beforeStartGateOpen: { await gate.wait() })
    let coordinator = GitHubOperationCoordinator(loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let service = GitHubCheckoutPullRequestService(runner: RecordingNativeCheckoutRunner([]), queue: queue,
      coordinator: coordinator, observe: { context }, refreshLocal: { _ in }, refreshCurrentPullRequest: {})
    let authorization = try await service.prepare(context)
    let operation = Task { await service.checkout(authorization, operationID: "remote-checkout") }
    await gate.waitUntilEntered()
    #expect(await queue.pendingOperations(repositoryID: repository).count == 1)
    #expect(await queue.pendingOperations(repositoryID: GitRepositoryID(root: repository.root)).isEmpty)
    operation.cancel()
    await gate.open()
    _ = await operation.value
  }

  @Test func createPushUsesEndpointAwarePendingKey() async throws {
    let repository = try remoteRepository()
    let fixture = try GitHubMutationFixture()
    let before = try GitObjectID(String(repeating: "b", count: 40))
    let input = try GitHubCreatePolicyInput(localRepositoryID: repository, contextGeneration: 1,
      localFullRef: "refs/heads/topic", localHeadObjectID: fixture.localOID,
      baseRepositoryID: fixture.repository, baseRefName: "main", headRepositoryID: fixture.headRepository,
      headFullRef: "refs/heads/topic", existingPullRequest: false,
      upstream: GitHubCreateUpstreamObservation(remoteName: "origin", repositoryID: fixture.headRepository,
        remoteTrackingFullRef: "refs/remotes/origin/topic", objectID: before, ahead: 1, behind: 0), selectedRemote: nil)
    let head = try GitHubCreateHeadObservation(repositoryID: fixture.headRepository,
      fullRef: "refs/heads/topic", objectID: before, ownerKind: .user, ownerLogin: "fork")
    let gate = GitHubAsyncGate()
    let queue = GitOperationQueue(beforeStartGateOpen: { await gate.wait() })
    let coordinator = GitHubOperationCoordinator(loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let service = GitHubCreateService(executor: RecordingGitHubRunner([]), gitRunner: RecordingNativeCheckoutRunner([]),
      operationQueue: queue, operationCoordinator: coordinator, observeLocal: { input }, observeHead: { _, _ in head },
      readConsequence: { _ in false }, refreshLocalTruth: { _ in }, refreshApplied: { _ in })
    let authorization = try #require(service.authorize(input, liveHead: head).authorization)
    let operation = Task { await service.submit(authorization, title: "Title", body: Data(), draft: false, operationID: "remote-create") }
    await gate.waitUntilEntered()
    #expect(await queue.pendingOperations(repositoryID: repository).count == 1)
    #expect(await queue.pendingOperations(repositoryID: GitRepositoryID(root: repository.root)).isEmpty)
    operation.cancel()
    await gate.open()
    _ = await operation.value
  }

  private func remoteRepository() throws -> GitRepositoryID {
    let profile = try SSHProfileEditableDraft(displayName: "remote", address: "fixture.invalid")
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    return GitRepositoryID(root: "/repo", endpoint: .ssh(try .init(profile: profile)))
  }
}
