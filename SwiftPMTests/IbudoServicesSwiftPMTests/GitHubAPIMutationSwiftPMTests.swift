import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubAPIMutationSwiftPMTests")
struct GitHubAPIMutationSwiftPMTests {
  @Test func knownCreationSurvivesMetadataFailureAndNeverCreatesAgain() async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "acme/repo")
    let executor = RecordingGitHubRunner([.success(#"{"number":7}"#), .failure(exitCode: 1)])
    let result = await GitHubService(executor: executor).createPullRequest(
      repository: repository,
      base: "main", head: "topic", title: "title", body: Data(), draft: false,
      metadata: .init(reviewerHandles: ["alice"]))
    #expect(result.created)
    #expect(!result.metadataComplete)
    #expect(
      await executor.requests.map(\.path) == [
        "repos/acme/repo/pulls", "repos/acme/repo/pulls/7/requested_reviewers",
      ])
  }

  @Test func currentAssigneeResolvesViewerAndForeignTeamNeverDispatches() async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "acme/repo")
    let executor = RecordingGitHubRunner([
      .success(#"{"number":7}"#), .success(#"{"login":"active-account"}"#), .success(),
    ])
    let result = await GitHubService(executor: executor).createPullRequest(
      repository: repository,
      base: "main", head: "topic", title: "title", body: Data(), draft: false,
      metadata: .init(reviewerHandles: ["other/team"], assigneeLogins: ["@me"]))
    #expect(result.created)
    #expect(!result.metadataComplete)
    let requests = await executor.requests
    #expect(requests.map(\.path) == ["repos/acme/repo/pulls", "user", "repos/acme/repo/issues/7"])
    let payload = try #require(
      JSONSerialization.jsonObject(with: requests[2].body!) as? [String: [String]])
    #expect(payload["assignees"] == ["active-account"])
  }

  @Test func failedMergeLookupDispatchesNoMutation() async throws {
    let fixture = try GitHubMutationFixture()
    let executor = RecordingGitHubRunner([.failure(exitCode: 1)])
    let result = await GitHubService(executor: executor).mergePullRequest(
      try fixture.summary().id,
      headObjectID: fixture.headOID, authorization: .ordinary(.squash))
    #expect(result.outcome == .notDispatched)
    #expect(await executor.requests.count == 1)
    #expect(await executor.requests.first?.semantics == .read)
  }
}
