import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubClosePullRequestSwiftPMTests additional evidence")
struct GitHubClosePullRequestSwiftPMTestsAdditional {
  @Test(arguments: [
    GitHubHTTPResult.success(),
    .failure(exitCode: 1),
    .failure(exitCode: 1, timedOut: true),
    .failure(exitCode: 1, cancelled: true),
    .failure(exitCode: -1),
  ])
  func everyStartedOutcomeUsesOpenReadbackAsNotApplied(_ process: GitHubHTTPResult)
    async throws
  {
    let fixture = try GitHubMutationFixture()
    let result = await close(
      fixture: fixture, process: process,
      postflight: .detail(try fixture.detail(checkStatus: .noChecks)))
    #expect(result.outcome == .notApplied)
    #expect(!result.terminationBlocked)
  }

  @Test(arguments: [
    GitHubHTTPResult.success(),
    .failure(exitCode: 1),
    .failure(exitCode: 1, timedOut: true),
    .failure(exitCode: 1, cancelled: true),
    .failure(exitCode: -1),
  ])
  func everyStartedOutcomeUsesUnavailableReadbackAsUnresolved(
    _ process: GitHubHTTPResult
  ) async throws {
    let fixture = try GitHubMutationFixture()
    let result = await close(fixture: fixture, process: process, postflight: .unavailable)
    #expect(result.outcome == .unresolved)
    #expect(result.terminationBlocked)
  }

  @Test
  func commandNotStartedReleasesOwnershipWithoutPostflightRead() async throws {
    let fixture = try GitHubMutationFixture()
    let presentation = try fixture.presentation()
    let details = GitHubDetailOutcomeSequence([
      .detail(try fixture.detail(checkStatus: .noChecks))
    ])
    let runner = RecordingGitHubRunner([
      GitHubHTTPResult.failure(
        exitCode: -1, didStart: false,
        startFailure: .credentialExecutableMissing)
    ])
    let coordinator = try await coordinator()
    let service = GitHubPullRequestMutationService(
      executor: runner, coordinator: coordinator, readPresentation: { _ in presentation },
      readDetail: { try await details.next($0) }, readAuthority: unavailableAuthority)
    let binding = GitHubCloseConfirmationBinding(presentation: presentation)
    let token = await service.confirmClose(binding)

    let result = await service.close(
      binding, confirmationID: token, localRepositoryRoot: "/repo",
      operationID: "close-not-started")
    #expect(result.failure == GitHubPullRequestMutationFailure.commandNotStarted)
    #expect(await details.readCount == 1)
    #expect(await coordinator.ownership(for: fixture.repository) == nil)
  }

  @Test(arguments: ["presentation", "state"])
  func openToChangedPresentationOrStateRefusesBeforeCommand(_ drift: String) async throws {
    let fixture = try GitHubMutationFixture()
    let presentation = try fixture.presentation()
    let summary = try fixture.summary(state: drift == "state" ? .closed : .open)
    let changedSummary =
      drift == "presentation"
      ? try GitHubPullRequestSummary(
        id: summary.id, title: "changed", state: summary.state, isDraft: summary.isDraft,
        baseRefName: summary.baseRefName, headRefName: summary.headRefName,
        headObjectID: summary.headObjectID, headRepositoryID: summary.headRepositoryID,
        crossRepository: summary.crossRepository, mergeability: summary.mergeability,
        mergeState: summary.mergeState, url: summary.url, updatedAt: summary.updatedAt)
      : summary
    let runner = RecordingGitHubRunner([])
    let service = GitHubPullRequestMutationService(
      executor: runner, coordinator: try await coordinator(),
      readPresentation: { _ in presentation },
      readDetail: { _ in
        GitHubPullRequestDetail(
          summary: changedSummary, checks: GitHubCheckSummary(counts: try GitHubCheckCounts()))
      },
      readAuthority: unavailableAuthority)
    let binding = GitHubCloseConfirmationBinding(presentation: presentation)
    let token = await service.confirmClose(binding)

    #expect(
      await service.close(
        binding, confirmationID: token, localRepositoryRoot: "/repo",
        operationID: "close-drift-\(drift)"
      ).failure == .unavailable)
    #expect(await runner.requests.isEmpty)
  }

  @Test(arguments: [
    #"{"message":"Validation Failed","errors":[{"message":"The branch is locked."}]}"#,
    #"{"message":"The branch is locked."}"#,
  ])
  func aRefusedCloseKeepsTheReasonGitHubGave(body: String) async throws {
    let fixture = try GitHubMutationFixture()
    let result = await close(
      fixture: fixture, process: .failure(exitCode: 1, stdout: body),
      postflight: .detail(try fixture.detail(checkStatus: .noChecks)))

    #expect(result.outcome == .notApplied)
    #expect(result.refusal == "The branch is locked.")
  }

  private func close(
    fixture: GitHubMutationFixture, process: GitHubHTTPResult,
    postflight: GitHubDetailOutcomeSequence.Outcome
  ) async -> GitHubPullRequestMutationResult {
    let presentation = try! fixture.presentation()
    let details = GitHubDetailOutcomeSequence([
      .detail(try! fixture.detail(checkStatus: .noChecks)), postflight,
    ])
    let service = GitHubPullRequestMutationService(
      executor: RecordingGitHubRunner([process]), coordinator: try! await coordinator(),
      readPresentation: { _ in presentation },
      readDetail: { try await details.next($0) }, readAuthority: unavailableAuthority)
    let binding = GitHubCloseConfirmationBinding(presentation: presentation)
    let token = await service.confirmClose(binding)
    return await service.close(
      binding, confirmationID: token, localRepositoryRoot: "/repo",
      operationID: UUID().uuidString)
  }

  private func coordinator() async throws -> GitHubOperationCoordinator {
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    return coordinator
  }
}

private let unavailableAuthority:
  @Sendable (GitHubPullRequestID) async throws -> GitHubPullRequestMergeAuthority = { _ in
    throw GitHubServiceError.mergeQueueAuthorityUnavailable
  }
