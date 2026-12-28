import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubServiceSwiftPMTests")
struct GitHubServiceSwiftPMTests {
  @Test(arguments: [GitHubPullRequestFilter.open, .closed, .merged, .all])
  func listUsesExactHostAndBoundedGraphQL(filter: GitHubPullRequestFilter) async throws {
    let repository = try GitHubRepositoryID(host: "git.example.test", nameWithOwner: "o/r")
    let executor = ReadGitHubHTTPExecutor([
      .success("{\"data\":{\"repository\":{\"pullRequests\":{\"nodes\":[]}}}}")
    ])
    let rows = try await GitHubService(executor: executor).pullRequests(
      GitHubPullRequestListQuery(repositoryID: repository, filter: filter, generation: 1))
    #expect(rows.isEmpty)
    let request = try #require(await executor.requests.first)
    #expect(request.host == "git.example.test")
    #expect(request.path == "graphql")
    #expect(request.method == .post)
    let body = try #require(request.body)
    let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    let variables = try #require(json["variables"] as? [String: Any])
    #expect(variables["owner"] as? String == "o")
    let expectedStates: [String]
    switch filter {
    case .open: expectedStates = ["OPEN"]
    case .closed: expectedStates = ["CLOSED", "MERGED"]
    case .merged: expectedStates = ["MERGED"]
    case .all: expectedStates = ["OPEN", "CLOSED", "MERGED"]
    }
    #expect(variables["states"] as? [String] == expectedStates)
    #expect((json["query"] as? String)?.contains("pullRequests(first:30") == true)
    #expect((json["query"] as? String)?.contains("orderBy:{field:UPDATED_AT,") == true)
    // Rows never show the merge state and it doubles the cost of the list; checks carry it.
    #expect((json["query"] as? String)?.contains("mergeStateStatus") == false)
    #expect((json["query"] as? String)?.contains("latestOpinionatedReviews(first:10)") == true)
  }

  @Test
  func partialGraphQLErrorCannotAuthorizeOrMasqueradeAsEmpty() async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r")
    let executor = ReadGitHubHTTPExecutor([
      .success(
        "{\"data\":{\"repository\":{\"pullRequests\":{\"nodes\":[]}}},\"errors\":[{\"message\":\"denied\"}]}"
      )
    ])
    await #expect(throws: GitHubServiceError.malformedOutput) {
      try await GitHubService(executor: executor).pullRequests(
        GitHubPullRequestListQuery(repositoryID: repository, filter: .open, generation: 1))
    }
  }

  /// GitHub's answers for a repository that is gone or hidden, and for a missing pull request.
  @Test(arguments: [
    (
      #"{"data":{"repository":null},"errors":[{"type":"NOT_FOUND","path":["repository"]}]}"#,
      GitHubServiceError.repositoryUnresolved
    ),
    (
      #"{"data":{"repository":{"pullRequest":null}},"errors":[{"type":"NOT_FOUND","path":["repository","pullRequest"]}]}"#,
      .malformedOutput
    ),
    (
      #"{"data":{"repository":null},"errors":[{"type":"FORBIDDEN","path":["repository"]}]}"#,
      .malformedOutput
    ),
  ])
  func onlyAMissingRepositoryIsReportedAsOne(answer: String, error: GitHubServiceError) async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r")
    let service = GitHubService(
      executor: ReadGitHubHTTPExecutor([.success(answer), .success(answer)]))
    await #expect(throws: error) {
      try await service.pullRequests(
        GitHubPullRequestListQuery(repositoryID: repository, filter: .open, generation: 1))
    }
    await #expect(throws: error) {
      try await service.pullRequest(GitHubPullRequestID(repositoryID: repository, number: 1))
    }
  }

  @Test(arguments: [
    ("https://github.com/fork/r.git", [2]),
    ("/srv/mirror.git", [1]),
  ])
  func currentBranchListKeepsOnlyTheRepositoryTheBranchWasPushedTo(
    remoteURL: String, expected: [Int]
  ) async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r")
    let oid = String(repeating: "a", count: 40)
    let nodes = [(1, "o/r"), (2, "fork/r"), (3, "stranger/r")].map {
      Self.graphQLPullRequest(number: $0.0, base: "o/r", head: $0.1, oid: oid)
    }
    let selection = GitHubPullRequestListSelection(
      filter: .merged,
      currentBranch: try GitHubPullRequestCurrentBranchScope(
        localFullRef: "refs/heads/local", remoteName: "team", headFullRef: "refs/heads/published"))
    let executor = ReadGitHubHTTPExecutor([
      .success(
        "{\"data\":{\"repository\":{\"pullRequests\":{\"nodes\":[\(nodes.joined(separator: ","))]}}}}")
    ])
    let git = PublishedHeadGitRunner(remoteURL: remoteURL)
    let rows = try await GitHubEnvironmentScope.withRepository(GitRepositoryID(root: "/repo")) {
      try await GitHubService(executor: executor, gitRunner: git).pullRequests(
        GitHubPullRequestListQuery(repositoryID: repository, selection: selection, generation: 1))
    }
    #expect(rows.map(\.id.number) == expected)
    let request = try #require(await executor.requests.first)
    let body = try #require(request.body)
    let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    #expect((json["variables"] as? [String: Any])?["head"] as? String == "published")
  }

  @Test
  func liveRefEncodesLiteralBranchName() async throws {
    let repository = try GitHubRepositoryID(host: "git.example.test", nameWithOwner: "owner/repo")
    let executor = ReadGitHubHTTPExecutor([
      .success("{\"object\":{\"sha\":\"\(String(repeating: "b", count: 40))\"}}")
    ])
    _ = try await GitHubService(executor: executor).liveHeadIfPresent(
      repository: repository, fullRef: "refs/heads/topic#1/x")
    let request = try #require(await executor.requests.first)
    #expect(request.path == "repos/owner/repo/git/ref/heads/topic%231%2Fx")
    #expect(request.host == "git.example.test")
  }

  @Test
  func currentBranchQueryBindsExactHeadAndTreatsNoMatchAsAbsence() async throws {
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let head = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/repo")
    let identity = try GitHubCurrentBranchQueryIdentity(
      repositoryID: base, localFullRef: "refs/heads/local-topic",
      localHeadObjectID: GitObjectID(String(repeating: "a", count: 40)),
      head: GitHubHeadRefIdentity(
        repositoryID: head, fullRef: "refs/heads/topic",
        objectID: GitObjectID(String(repeating: "a", count: 40))), generation: 2)
    let runner = ReadGitHubHTTPExecutor([.success(Self.currentGraphQL(nodes: []))])

    let result = try await GitHubService(executor: runner).currentPullRequest(identity)

    #expect(result == nil)
    let request = await runner.requests.first
    #expect(request?.path == "graphql")
    #expect(request?.host == "github.com")
    let input = try #require(request?.body)
    let json = try #require(try JSONSerialization.jsonObject(with: input) as? [String: Any])
    let variables = try #require(json["variables"] as? [String: Any])
    #expect(variables["owner"] as? String == "fork")
    #expect(variables["name"] as? String == "repo")
    #expect(variables["qualifiedName"] as? String == "refs/heads/topic")
    let query = try #require(json["query"] as? String)
    #expect(query.contains("associatedPullRequests(first:30,states:OPEN)"))
    #expect(query.contains("body") == false)
  }

  @Test
  func currentBranchExactServerSelectorCannotBeCrowdedOutBySameNameForks() async throws {
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let head = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/repo")
    let objectID = String(repeating: "a", count: 40)
    let identity = try GitHubCurrentBranchQueryIdentity(
      repositoryID: base, localFullRef: "refs/heads/topic",
      localHeadObjectID: GitObjectID(objectID),
      head: GitHubHeadRefIdentity(
        repositoryID: head, fullRef: "refs/heads/topic", objectID: GitObjectID(objectID)),
      generation: 3)
    let unrelated = Self.graphQLPullRequest(
      number: 8, base: "base/repo", head: "other/repo", oid: objectID)
    let closed = Self.graphQLPullRequest(
      number: 10, base: "base/repo", head: "fork/repo", oid: objectID, state: "CLOSED")
    let merged = Self.graphQLPullRequest(
      number: 11, base: "base/repo", head: "fork/repo", oid: objectID, state: "MERGED")
    let exact = Self.graphQLPullRequest(
      number: 9, base: "base/repo", head: "fork/repo", oid: objectID,
      mergeable: "MERGEABLE")
    let runner = ReadGitHubHTTPExecutor([
      .success(
        Self.currentGraphQL(nodes: [unrelated, closed, merged, exact], targetOID: objectID))
    ])

    let result = try await GitHubService(executor: runner).currentPullRequest(identity)

    #expect(result?.id.number == 9)
    #expect(result?.mergeability == .mergeable)
  }

  @Test(arguments: [String(repeating: "b", count: 40), String(repeating: "c", count: 40)])
  func currentBranchUsesRemoteHeadWhenLocalHeadHasDiverged(localObjectID: String) async throws {
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let head = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/repo")
    let remoteObjectID = String(repeating: "a", count: 40)
    let identity = try GitHubCurrentBranchQueryIdentity(
      repositoryID: base, localFullRef: "refs/heads/topic",
      localHeadObjectID: GitObjectID(localObjectID),
      head: GitHubHeadRefIdentity(
        repositoryID: head, fullRef: "refs/heads/topic", objectID: GitObjectID(remoteObjectID)),
      generation: 4)
    let row = Self.graphQLPullRequest(
      number: 12, base: "base/repo", head: "fork/repo", oid: remoteObjectID)
    let service = GitHubService(
      executor: ReadGitHubHTTPExecutor([
        .success(Self.currentGraphQL(nodes: [row], targetOID: remoteObjectID))
      ]))

    let result = try await service.currentPullRequest(identity)

    #expect(result?.id.number == 12)
    #expect(result?.headObjectID.rawValue == remoteObjectID)
  }

  @Test
  func checksFailureCancelsSummaryAndPreservesTheReadError() async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r")
    let pullRequest = try GitHubPullRequestID(repositoryID: repository, number: 7)
    let executor = ChecksFailureExecutor()
    await #expect(throws: GitHubServiceError.authenticationRequired(candidateHost: "github.com")) {
      try await GitHubService(executor: executor).pullRequestDetail(pullRequest)
    }
    #expect(await executor.summaryCancelled)
  }

  @Test
  func mergeAuthorityIntersectsRepositoryMethodsWithExactBaseRules() async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r")
    let runner = ReadGitHubHTTPExecutor([
      .success(
        """
        {"data":{"repository":{"pullRequest":{"baseRefName":"release","viewerCanEnableAutoMerge":true,
        "mergeQueue":null,"mergeQueueEntry":null,"autoMergeRequest":null}}}}
        """),
      .success(
        """
        [{"type":"required_linear_history"},
        {"type":"pull_request","parameters":{"allowed_merge_methods":["merge","squash"]}}]
        """),
    ])
    let info = try GitHubResolvedRepository(
      id: repository, url: URL(string: "https://github.com/o/r")!,
      defaultBranch: "main", allowedMergeMethods: [.mergeCommit, .squash, .rebase],
      defaultMergeMethod: .mergeCommit)

    let authority = try await GitHubService(executor: runner).mergeAuthority(
      repository: info, number: 4)

    #expect(authority.mode == .ordinary(allowedMethods: [.squash], defaultMethod: nil))
  }

  @Test
  func mergeAuthorityUsesTheReportedBaseWhenTheExpectedBaseIsStale() async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r")
    let runner = PathGitHubRunner([
      "graphql": """
        {"data":{"repository":{"pullRequest":{"baseRefName":"release","viewerCanEnableAutoMerge":true,
        "mergeQueue":null,"mergeQueueEntry":null,"autoMergeRequest":null}}}}
        """,
      "rules/branches/main": #"[{"type":"pull_request","parameters":{"allowed_merge_methods":["rebase"]}}]"#,
      "rules/branches/release": #"[{"type":"pull_request","parameters":{"allowed_merge_methods":["squash"]}}]"#,
    ])
    let info = try GitHubResolvedRepository(
      id: repository, url: URL(string: "https://github.com/o/r")!,
      defaultBranch: "main", allowedMergeMethods: [.mergeCommit, .squash, .rebase],
      defaultMergeMethod: .mergeCommit)

    let authority = try await GitHubService(executor: runner).mergeAuthority(
      repository: info, number: 4, expectedBaseRefName: "main")

    #expect(authority.mode == .ordinary(allowedMethods: [.squash], defaultMethod: nil))
  }

  @Test
  func mergeAuthorityPreservesUnavailableQueueEntryAuthority() async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r")
    let runner = ReadGitHubHTTPExecutor([
      .success(
        """
        {"data":{"repository":{"pullRequest":{"baseRefName":"main",
        "viewerCanEnableAutoMerge":true,
        "mergeQueue":{"configuration":{"mergeMethod":"SQUASH"}},
        "mergeQueueEntry":{"id":"MQE_1","state":"FUTURE_STATE"},
        "autoMergeRequest":null}}}}
        """), .success("[{\"type\":\"merge_queue\",\"parameters\":{\"merge_method\":\"SQUASH\"}}]"),
    ])
    let info = try GitHubResolvedRepository(
      id: repository, url: URL(string: "https://github.com/o/r")!,
      defaultBranch: "main", allowedMergeMethods: [.squash], defaultMergeMethod: .squash)

    await #expect(throws: GitHubServiceError.mergeQueueAuthorityUnavailable) {
      try await GitHubService(executor: runner).mergeAuthority(repository: info, number: 4)
    }
  }

  private static func graphQLPullRequest(
    number: Int, base: String, head: String, oid: String,
    mergeable: String = "UNKNOWN", state: String = "OPEN"
  ) -> String {
    """
    {"number":\(number),"title":"Topic","state":"\(state)","isDraft":false,
    "baseRefName":"main","headRefName":"topic","headRefOid":"\(oid)",
    "repository":{"nameWithOwner":"\(base)","url":"https://github.com/\(base)"},
    "headRepository":{"nameWithOwner":"\(head)","url":"https://github.com/\(head)"},
    "isCrossRepository":true,"mergeable":"\(mergeable)",
    "url":"https://github.com/\(base)/pull/\(number)","updatedAt":"2026-07-30T12:34:56Z"}
    """
  }

  private static func currentGraphQL(
    nodes: [String], targetOID: String = String(repeating: "a", count: 40)
  ) -> String {
    """
    {"data":{"repository":{"ref":{"target":{"oid":"\(targetOID)"},
    "associatedPullRequests":{"nodes":[\(nodes.joined(separator: ","))]}}}}}
    """
  }
}

private actor ChecksFailureExecutor: GitHubHTTPExecuting {
  private(set) var summaryCancelled = false

  func execute(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult {
    if let body = request.body, String(decoding: body, as: UTF8.self).contains("statusCheckRollup") {
      return .init(statusCode: 401)
    }
    do {
      try await Task.sleep(for: .seconds(2))
      return .init(failure: .timeout)
    } catch {
      summaryCancelled = true
      return .init(failure: .cancelled)
    }
  }
}

/// Answers by request path, so reads that run in parallel get the right response.
private actor PathGitHubRunner: GitHubHTTPExecuting {
  private let responses: [String: String]

  init(_ responses: [String: String]) {
    self.responses = responses
  }

  func execute(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult {
    let path = request.path.split(separator: "?")[0]
    guard let key = responses.keys.first(where: { path.hasSuffix($0) }) else {
      return .failure(exitCode: 1)
    }
    return .success(responses[key]!)
  }
}
