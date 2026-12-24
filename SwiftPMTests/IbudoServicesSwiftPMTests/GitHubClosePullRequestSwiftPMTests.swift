import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubClosePullRequestSwiftPMTests")
struct GitHubClosePullRequestSwiftPMTests {
  @Test func closeUsesPatchWithClosedState() async throws {
    let fixture = try GitHubMutationFixture()
    let executor = RecordingGitHubRunner([.success()])
    _ = await GitHubService(executor: executor).closePullRequest(try fixture.summary().id)
    let request = try #require(await executor.requests.first)
    #expect(request.method == .patch)
    #expect(request.path == "repos/acme/widgets/pulls/7")
    #expect(
      try JSONSerialization.jsonObject(with: request.body!) as? [String: String] == [
        "state": "closed"
      ])
  }

  @Test
  func aFailedReadBeforeClosingIsNotCalledUnavailable() async throws {
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let presentation = try GitHubMutationFixture().presentation()
    let runner = RecordingGitHubRunner([])
    let service = GitHubPullRequestMutationService(
      executor: runner, coordinator: coordinator, readPresentation: { _ in presentation },
      readDetail: { _ in throw GitHubServiceError.unreachable },
      readAuthority: { _ in throw GitHubServiceError.mergeQueueAuthorityUnavailable })
    let binding = GitHubCloseConfirmationBinding(presentation: presentation)
    let confirmation = await service.confirmClose(binding)

    let result = await service.close(
      binding, confirmationID: confirmation, localRepositoryRoot: "/repo", operationID: "close-7")

    #expect(result.failure == .gitHubUnreadable)
    #expect(await runner.requests.isEmpty)
  }

  @Test
  func startedCloseUsesAuthoritativeClosedReadback() async throws {
    let fixture = try GitHubMutationFixture()
    let open = GitHubPullRequestDetail(
      summary: try fixture.summary(), checks: GitHubCheckSummary(counts: try GitHubCheckCounts()))
    let closed = GitHubPullRequestDetail(
      summary: try fixture.summary(state: .closed),
      checks: GitHubCheckSummary(counts: try GitHubCheckCounts()))
    let details = GitHubDetailSequence([open, closed])
    let runner = RecordingGitHubRunner([.failure(exitCode: 1)])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let presentation = try fixture.presentation()
    let service = GitHubPullRequestMutationService(
      executor: runner, coordinator: coordinator, readPresentation: { _ in presentation },
      readDetail: { try await details.next($0) },
      readAuthority: { _ in throw GitHubServiceError.mergeQueueAuthorityUnavailable })
    let binding = GitHubCloseConfirmationBinding(presentation: presentation)
    let confirmation = await service.confirmClose(binding)
    let result = await service.close(
      binding, confirmationID: confirmation, localRepositoryRoot: "/repo",
      operationID: "close-7")

    #expect(result.outcome == .applied)
    #expect(await coordinator.ownership(for: fixture.repository) == nil)
  }

  @Test(arguments: [
    GitHubHTTPResult.success(),
    .failure(exitCode: 1),
    .failure(exitCode: 1, timedOut: true),
    .failure(exitCode: 1, cancelled: true),
    .failure(exitCode: -1),
  ])
  func everyStartedCloseResultUsesClosedReadback(_ commandResult: GitHubHTTPResult)
    async throws
  {
    let fixture = try GitHubMutationFixture()
    let open = try fixture.detail(checkStatus: .noChecks)
    let closed = try fixture.detail(state: .closed, checkStatus: .noChecks)
    let details = GitHubDetailSequence([open, closed])
    let runner = RecordingGitHubRunner([commandResult])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let presentation = try fixture.presentation()
    let service = GitHubPullRequestMutationService(
      executor: runner, coordinator: coordinator, readPresentation: { _ in presentation },
      readDetail: { try await details.next($0) },
      readAuthority: { _ in throw GitHubServiceError.mergeQueueAuthorityUnavailable })
    let binding = GitHubCloseConfirmationBinding(presentation: presentation)
    let token = await service.confirmClose(binding)
    #expect(
      await service.close(
        binding, confirmationID: token, localRepositoryRoot: "/repo",
        operationID: UUID().uuidString
      ).outcome == .applied)
  }

  @Test
  func closeRejectsCrossReadPresentationDriftAndConsumesConfirmation() async throws {
    let fixture = try GitHubMutationFixture()
    let presentation = try fixture.presentation()
    let original = try fixture.summary()
    let drifted = try GitHubPullRequestSummary(
      id: original.id, title: "Changed title", state: original.state,
      isDraft: original.isDraft, baseRefName: original.baseRefName,
      headRefName: original.headRefName, headObjectID: original.headObjectID,
      headRepositoryID: original.headRepositoryID, crossRepository: original.crossRepository,
      mergeability: original.mergeability, mergeState: original.mergeState,
      url: original.url, updatedAt: original.updatedAt)
    let runner = RecordingGitHubRunner([])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let service = GitHubPullRequestMutationService(
      executor: runner, coordinator: coordinator, readPresentation: { _ in presentation },
      readDetail: { _ in
        GitHubPullRequestDetail(
          summary: drifted, checks: GitHubCheckSummary(counts: try GitHubCheckCounts()))
      },
      readAuthority: { _ in throw GitHubServiceError.mergeQueueAuthorityUnavailable })
    let binding = GitHubCloseConfirmationBinding(presentation: presentation)
    let token = await service.confirmClose(binding)
    #expect(
      await service.close(
        binding, confirmationID: token, localRepositoryRoot: "/repo",
        operationID: "close-drift"
      ).failure == .unavailable)
    #expect(
      await service.close(
        binding, confirmationID: token, localRepositoryRoot: "/repo",
        operationID: "close-replay"
      ).failure == .confirmationInvalid(.replayed))
  }
}
