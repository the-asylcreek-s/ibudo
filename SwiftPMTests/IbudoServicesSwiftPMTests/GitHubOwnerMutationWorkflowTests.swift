import IbudoCore
import Testing

@testable import IbudoServices

struct GitHubOwnerMutationWorkflowTests {
  @Test(arguments: [true, false])
  func localCloseRequiresConfirmationAndNeverFallsBackToRawWrites(journal: Bool) async throws {
    let fixture = try GitHubMutationFixture()
    let transport = GitHubOwnerStub(journal: journal, dropBegin: false)
    let owner = try await makeGitHubOwnerService(transport)
    let coordinator = emptyCoordinator()
    let runner = RecordingGitHubRunner([])
    let binding = try GitHubCloseConfirmationBinding(presentation: fixture.presentation())
    let detail = try fixture.detail()
    let service = GitHubPullRequestMutationService(
      executor: runner, coordinator: coordinator, readPresentation: { _ in binding.presentation },
      readDetail: { _ in detail },
      readAuthority: { _ in throw GitHubServiceError.mergeQueueAuthorityUnavailable },
      ownerMutation: .init(client: { _ in owner }, coordinator: coordinator, reconcile: { _ in }))
    let token = await service.confirmClose(binding)
    let rejected = await service.close(
      binding, confirmationID: GitHubConfirmationID(), localRepositoryRoot: "/repo",
      operationID: "unconfirmed")
    #expect(rejected.failure != nil)
    #expect(await transport.operations.isEmpty)
    let result = await service.close(
      binding, confirmationID: token, localRepositoryRoot: "/repo", operationID: "close")
    if journal {
      #expect(result.outcome == .applied)
      #expect(await transport.operations == ["github.mutation.begin:close"])
    } else {
      #expect(result.failure == .ownerUpgradeRequired)
      #expect(await transport.operations.isEmpty)
    }
    #expect(await runner.requests.isEmpty)
    #expect(await coordinator.ownership(for: fixture.repository) == nil)
  }

  @Test
  func localMergeMapsOwnerCleanupWithoutRunningSwiftCleanup() async throws {
    let fixture = try GitHubMutationFixture()
    let transport = GitHubOwnerStub(dropBegin: false)
    let owner = try await makeGitHubOwnerService(transport)
    let coordinator = emptyCoordinator()
    let runner = RecordingGitHubRunner([])
    let detail = try fixture.detail()
    let authority = try fixture.ordinaryAuthority()
    let checkout = GitRepositoryID(root: "/repo")
    let cleanup = try GitHubMergeCleanupProgress(requested: [.deleteRemoteHead], completed: [])
    let binding = try GitHubMergeConfirmationBinding(
      presentation: fixture.presentation(), checks: detail.checks,
      authorization: .init(authority: authority, selectedMethod: .squash),
      consequence: .immediate, cleanup: cleanup,
      cleanupBindings: .init(
        progress: cleanup, localRepositoryID: checkout, localHead: nil, switchTarget: nil,
        remoteHead: .init(
          repositoryID: fixture.headRepository,
          fullRef: "refs/heads/feature", objectID: fixture.headOID)))
    let service = GitHubPullRequestMutationService(
      executor: runner, coordinator: coordinator, readPresentation: { _ in binding.presentation },
      readDetail: { _ in detail }, readAuthority: { _ in authority },
      runCleanup: { _ in
        Issue.record("The owner runs cleanup")
        return GitHubMergeCleanupReport(progress: cleanup, steps: [])
      }, ownerMutation: .init(client: { _ in owner }, coordinator: coordinator, reconcile: { _ in })
    )
    let token = await service.confirmMerge(binding)
    let result = await service.merge(
      binding, confirmationID: token, workingRepositoryID: checkout, operationID: "merge")
    #expect(result.outcome == .applied)
    #expect(result.cleanup?.remaining == [.deleteRemoteHead])
    #expect(
      result.cleanupSteps == [
        .init(
          step: .deleteRemoteHead, status: .skipped,
          message: "The head moved.", diagnosticCode: "head_changed")
      ])
    #expect(await transport.operations == ["github.mutation.begin:merge"])
    #expect(await runner.requests.isEmpty)
    #expect(await coordinator.ownership(for: fixture.repository) == nil)
  }

  private func emptyCoordinator() -> GitHubOperationCoordinator {
    GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
  }

  @Test
  func legacyRowBlocksUntilReconciliationDrainsIt() async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo")
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "legacy-close", kind: .close,
      target: .pullRequest(GitHubPullRequestID(repositoryID: repository, number: 7)),
      intendedConsequence: .close, localRepositoryRoot: "/repo")
    let store = GitHubOperationCoordinator(
      loadUnresolved: { [record] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await store.restoreUnresolved()
    let recovery = LegacyRecoveryFixture()
    let transport = GitHubOwnerStub(dropBegin: false)
    let owner = try await makeGitHubOwnerService(transport)
    let checkout = GitRepositoryID(root: "/repo")
    let intent = ServerGitHubMutation.close(
      number: 7,
      .init(
        baseRef: "refs/heads/main", headRepository: "owner/repo",
        head: .init(fullRef: "refs/heads/topic", objectID: String(repeating: "a", count: 40))))
    let workflow = GitHubOwnerMutationWorkflow(
      client: { _ in owner }, coordinator: store,
      reconcile: { record in
        guard await store.beginReconciliation(record) else { return }
        try? await store.completeReconciliation(record, outcome: recovery.next())
      })
    await #expect(throws: GitHubOwnerMutationWorkflow.Failure.legacyExcluded) {
      _ = try await workflow.submit(
        intent, repository: repository, checkout: checkout, operationID: "new-close")
    }
    #expect(await transport.operations.isEmpty)
    #expect(await store.syncDisposition(for: repository) == .reconcile(record))
    let status = try await workflow.submit(
      intent, repository: repository, checkout: checkout, operationID: "new-close")
    #expect(status.result?.outcome == .applied)
    #expect(await transport.operations == ["github.mutation.begin:new-close"])
    #expect(await store.syncDisposition(for: repository) == .ordinary)
  }
}

private actor LegacyRecoveryFixture {
  private var attempts = 0

  func next() -> GitHubMutationOutcome {
    attempts += 1
    return attempts == 1 ? .unresolved : .applied
  }
}
