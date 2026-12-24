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
    #expect(String(decoding: body, as: UTF8.self).contains("headRefOid statusCheckRollup"))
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

  private func id() throws -> GitHubPullRequestID {
    try GitHubPullRequestID(
      repositoryID: GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r"), number: 1)
  }

  private func check(_ conclusion: String, started: String) -> String {
    "{\"__typename\":\"CheckRun\",\"name\":\"test\",\"status\":\"COMPLETED\",\"conclusion\":\"\(conclusion)\",\"startedAt\":\"\(started)\"}"
  }

  private func page(_ rows: [String], next: String? = nil) -> String {
    """
    {"data":{"repository":{"pullRequest":{"headRefOid":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","statusCheckRollup":{
    "contexts":{"nodes":[\(rows.joined(separator: ","))],"pageInfo":{"hasNextPage":\(next != nil),"endCursor":\(next.map { "\"\($0)\"" } ?? "null")}}
    }}}}}
    """
  }
}
