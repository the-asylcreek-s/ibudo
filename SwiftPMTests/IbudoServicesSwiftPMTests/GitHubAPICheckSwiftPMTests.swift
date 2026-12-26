import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubAPICheckSwiftPMTests")
struct GitHubAPICheckSwiftPMTests {
  @Test
  func paginatesAndUsesLatestRunForEachJob() async throws {
    let executor = ReadGitHubHTTPExecutor([
      .success(page([check("FAILURE", started: "2026-01-01T00:00:00Z")], next: "next")),
      .success(page([check("SUCCESS", started: "2026-01-02T00:00:00Z")])),
    ])
    let result = try await GitHubService(executor: executor).checks(id())
    #expect(result.overallStatus == .passing)
    #expect(result.headObjectID == (try GitObjectID(String(repeating: "a", count: 40))))
    #expect(await executor.requests.count == 2)
    let last = try #require(await executor.requests.last?.body)
    let root = try #require(JSONSerialization.jsonObject(with: last) as? [String: Any])
    #expect((root["variables"] as? [String: Any])?["cursor"] as? String == "next")
  }

  @Test
  func missingRollupIsAuthoritativeNoChecks() async throws {
    let executor = ReadGitHubHTTPExecutor([
      .success(
        "{\"data\":{\"repository\":{\"pullRequest\":{\"headRefOid\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"statusCheckRollup\":null}}}}"
      )
    ])
    let result = try await GitHubService(executor: executor).checks(id())
    #expect(result.overallStatus == .noChecks)
    #expect(result.headObjectID == (try GitObjectID(String(repeating: "a", count: 40))))
  }

  @Test
  func headComesFromHeadRefOidNotFromTheCommitList() async throws {
    // Listed commits follow author date, so the last one need not be the head.
    let executor = ReadGitHubHTTPExecutor([
      .success(
        """
        {"data":{"repository":{"pullRequest":{"headRefOid":"\(String(repeating: "b", count: 40))",
        "commits":{"nodes":[{"commit":{"oid":"\(String(repeating: "a", count: 40))"}}]},
        "statusCheckRollup":{"contexts":{"nodes":[\(check("SUCCESS", started: "2026-01-01T00:00:00Z"))],
        "pageInfo":{"hasNextPage":false,"endCursor":null}}}}}}}
        """)
    ])
    let result = try await GitHubService(executor: executor).checks(id())
    #expect(result.overallStatus == .passing)
    #expect(result.headObjectID == (try GitObjectID(String(repeating: "b", count: 40))))
    let body = try #require(await executor.requests.first?.body)
    #expect(String(decoding: body, as: UTF8.self).contains("headRefOid mergeStateStatus statusCheckRollup"))
  }

  @Test
  func aCheckThatCouldNotStartHasFailed() async throws {
    let executor = ReadGitHubHTTPExecutor([
      .success(page([check("STARTUP_FAILURE", started: "2026-01-01T00:00:00Z")]))
    ])
    #expect(try await GitHubService(executor: executor).checks(id()).overallStatus == .failing)
  }

  @Test
  func repeatingCursorFailsInsteadOfLooping() async throws {
    let executor = ReadGitHubHTTPExecutor([
      .success(page([], next: "same")), .success(page([], next: "same")),
    ])
    await #expect(throws: GitHubServiceError.malformedOutput) {
      try await GitHubService(executor: executor).checks(id())
    }
    #expect(await executor.requests.count == 2)
  }

  @Test
  func deniedChecksDoNotBecomeNoChecks() async throws {
    let executor = ReadGitHubHTTPExecutor([.init(statusCode: 403)])
    await #expect(throws: GitHubServiceError.commandFailed) {
      try await GitHubService(executor: executor).checks(id())
    }
  }

  @Test
  func attentionChecksAreTheLatestRunsThatNeedSomeone() async throws {
    let nodes = [
      run("zeta", "FAILURE", link: "https://ci.example/zeta"),
      // Re-run since: only the newer, passing run counts.
      run("rerun", "FAILURE"),
      run("rerun", "SUCCESS", started: "2026-01-02T00:00:00Z"),
      run("alpha", "FAILURE", link: "javascript:alert(1)"),
      run("stopped", "CANCELLED"),
      run("skipped", "SKIPPED"),
      #"{"__typename":"CheckRun","name":"build","status":"IN_PROGRESS","startedAt":"2026-01-01T00:00:00Z"}"#,
      #"{"__typename":"StatusContext","context":"deploy","state":"PENDING","targetUrl":"http://ci.example/deploy"}"#,
    ]
    let executor = ReadGitHubHTTPExecutor([.success(page(nodes, mergeState: "BLOCKED"))])

    let result = try await GitHubService(executor: executor).checks(id())

    #expect(
      result.counts == (try GitHubCheckCounts(pass: 1, fail: 2, pending: 2, skipping: 1, cancelled: 1)))
    #expect(result.mergeState == .blocked)
    #expect(
      result.attentionChecks.map(\.name) == ["alpha", "zeta", "stopped", "build", "deploy"])
    #expect(
      result.attentionChecks.map(\.outcome) == [.failed, .failed, .cancelled, .running, .running])
    #expect(
      result.attentionChecks.map(\.url?.absoluteString)
        == [nil, "https://ci.example/zeta", nil, nil, "http://ci.example/deploy"])
    #expect(result.attentionChecks.first?.startedAt != nil)
    #expect(result.attentionChecks.last?.startedAt == nil)
    let body = try #require(await executor.requests.first?.body)
    let query = String(decoding: body, as: UTF8.self)
    #expect(query.contains("detailsUrl") && query.contains("targetUrl"))
  }

  @Test
  func anUnrecognisedMergeStateIsUnknownAndAMissingOneStaysUnreported() async throws {
    let executor = ReadGitHubHTTPExecutor([
      .success(page([], mergeState: "FUTURE_VALUE")), .success(page([])),
    ])
    let service = GitHubService(executor: executor)
    #expect(try await service.checks(id()).mergeState == .unknown)
    #expect(try await service.checks(id()).mergeState == nil)
  }

  @Test
  func statusDetailKeepsHiddenReviewersAndPagesTheRemainingChecks() async throws {
    let status = """
      "latestOpinionatedReviews":{"nodes":[null,
      {"state":"CHANGES_REQUESTED","bodyText":"\(String(repeating: "x", count: 600))",
      "submittedAt":"2026-01-03T00:00:00Z",
      "author":{"login":"ann","avatarUrl":"https://avatars.githubusercontent.com/u/1"}},
      {"state":"APPROVED","bodyText":"","submittedAt":null,"author":null},
      {"state":"COMMENTED","bodyText":"note","author":{"login":"bo"}}]},
      "reviewRequests":{"nodes":[
      {"requestedReviewer":{"__typename":"User","login":"cy"}},
      {"requestedReviewer":{"__typename":"Team","name":"core"}},
      {"requestedReviewer":null}]},
      "comments":{"totalCount":4},
      """
    let executor = ReadGitHubHTTPExecutor([
      .success(page([run("one", "SUCCESS")], next: "next", status: status)),
      .success(page([run("two", "FAILURE")], mergeState: "BLOCKED")),
    ])

    let detail = try await GitHubService(executor: executor).pullRequestStatusDetail(id())

    #expect(detail.checks.counts == (try GitHubCheckCounts(pass: 1, fail: 1)))
    #expect(detail.checks.attentionChecks.map(\.name) == ["two"])
    #expect(detail.checks.mergeState == .blocked)
    #expect(detail.reviews.map(\.outcome) == [.changesRequested, .approved])
    #expect(detail.reviews.map(\.author?.login) == ["ann", nil])
    #expect(detail.reviews.first?.author?.avatarURL != nil)
    #expect(detail.reviews.first?.submittedAt != nil)
    #expect(detail.reviews.first?.body?.count == 500)
    #expect(
      detail.requestedReviewers == [.user(GitHubAuthor(login: "cy")), .team("core"), .unnamed])
    #expect(detail.commentCount == 4)
    #expect(await executor.requests.count == 2)
  }

  @Test
  func statusDetailReadsANullReviewConnectionAsNoReviews() async throws {
    let executor = ReadGitHubHTTPExecutor([
      .success(
        page(
          [],
          status: #""latestOpinionatedReviews":null,"reviewRequests":null,"comments":{"totalCount":0},"#
        ))
    ])
    let detail = try await GitHubService(executor: executor).pullRequestStatusDetail(id())
    #expect(detail.reviews.isEmpty && detail.requestedReviewers.isEmpty)
  }

  private func run(
    _ name: String, _ conclusion: String, started: String = "2026-01-01T00:00:00Z",
    link: String? = nil
  ) -> String {
    let details = link.map { ",\"detailsUrl\":\"\($0)\"" } ?? ""
    return
      "{\"__typename\":\"CheckRun\",\"name\":\"\(name)\",\"status\":\"COMPLETED\",\"conclusion\":\"\(conclusion)\",\"startedAt\":\"\(started)\"\(details)}"
  }

  private func id() throws -> GitHubPullRequestID {
    try GitHubPullRequestID(
      repositoryID: GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r"), number: 1)
  }

  private func check(_ conclusion: String, started: String) -> String {
    "{\"__typename\":\"CheckRun\",\"name\":\"test\",\"status\":\"COMPLETED\",\"conclusion\":\"\(conclusion)\",\"startedAt\":\"\(started)\"}"
  }

  private func page(
    _ rows: [String], next: String? = nil, mergeState: String? = nil, status: String = ""
  ) -> String {
    let state = mergeState.map { "\"mergeStateStatus\":\"\($0)\"," } ?? ""
    return """
    {"data":{"repository":{"pullRequest":{\(status)\(state)"headRefOid":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","statusCheckRollup":{
    "contexts":{"nodes":[\(rows.joined(separator: ","))],"pageInfo":{"hasNextPage":\(next != nil),"endCursor":\(next.map { "\"\($0)\"" } ?? "null")}}
    }}}}}
    """
  }
}
