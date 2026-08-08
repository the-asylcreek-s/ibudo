import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubServiceSwiftPMTests")
struct GitHubServiceSwiftPMTests {
  @Test
  func listIsBoundedStructuredAndUsesExactEnterpriseRepository() async throws {
    let repository = try GitHubRepositoryID(host: "git.example.test", nameWithOwner: "o/r")
    let runner = RecordingGitHubRunner([.success("[]")])
    let service = GitHubService(commandRunner: runner)

    _ = try await service.pullRequests(
      GitHubPullRequestListQuery(repositoryID: repository, filter: .open, generation: 1))

    let request = await runner.requests.first
    #expect(
      request?.arguments == [
        "pr", "list", "--repo", "git.example.test/o/r", "--state", "open", "--limit", "30",
        "--json", GitHubService.pullRequestFields,
      ])
  }

  @Test
  func currentBranchListAddsOnlyThePublishedHeadConstraint() async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r")
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let selection = GitHubPullRequestListSelection(
      filter: .merged,
      currentBranch: try GitHubPullRequestCurrentBranchScope(
        localFullRef: "refs/heads/local-topic", localHeadObjectID: objectID,
        headFullRef: "refs/heads/published-topic", headObjectID: objectID))
    let runner = RecordingGitHubRunner([.success("[]")])

    _ = try await GitHubService(commandRunner: runner).pullRequests(
      GitHubPullRequestListQuery(
        repositoryID: repository, selection: selection, generation: 1))

    let request = await runner.requests.first
    #expect(
      request?.arguments == [
        "pr", "list", "--repo", "o/r", "--state", "merged", "--limit", "30",
        "--json", GitHubService.pullRequestFields, "--head", "published-topic",
      ])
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
    let runner = RecordingGitHubRunner([.success(Self.currentGraphQL(nodes: []))])

    let result = try await GitHubService(commandRunner: runner).currentPullRequest(identity)

    #expect(result == nil)
    let request = await runner.requests.first
    #expect(request?.arguments == ["api", "graphql", "--hostname", "github.com", "--input", "-"])
    let input = try #require(request?.standardInput)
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
      mergeable: "MERGEABLE", mergeState: "CLEAN")
    let runner = RecordingGitHubRunner([
      .success(
        Self.currentGraphQL(nodes: [unrelated, closed, merged, exact], targetOID: objectID))
    ])

    let result = try await GitHubService(commandRunner: runner).currentPullRequest(identity)

    #expect(result?.id.number == 9)
    #expect(result?.mergeability == .mergeable)
    #expect(result?.mergeState == .clean)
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
      commandRunner: RecordingGitHubRunner([
        .success(Self.currentGraphQL(nodes: [row], targetOID: remoteObjectID))
      ]))

    let result = try await service.currentPullRequest(identity)

    #expect(result?.id.number == 12)
    #expect(result?.headObjectID.rawValue == remoteObjectID)
  }

  @Test
  func liveRefUsesLiteralPercentEncodedEndpointAndExactHostname() async throws {
    let repository = try GitHubRepositoryID(
      host: "git.example.test", nameWithOwner: "Owner/Repo")
    let runner = RecordingGitHubRunner([
      .success("{\"object\":{\"sha\":\"\(String(repeating: "b", count: 40))\"}}")
    ])
    let service = GitHubService(commandRunner: runner)

    _ = try await service.liveHead(repository: repository, fullRef: "refs/heads/topic#1/x")

    let request = await runner.requests.first
    #expect(
      request?.arguments == [
        "api", "--hostname", "git.example.test",
        "repos/owner/repo/git/ref/heads/topic%231%2Fx",
      ])
    #expect(request?.arguments.contains("--repo") == false)
    #expect(request?.environmentOverrides["GH_REPO"] == nil)
  }

  @Test
  func mutationRequestsAreExactAndNonInteractive() throws {
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/repo")
    let service = GitHubService(commandRunner: RecordingGitHubRunner([]))
    let body = Data("private body".utf8)

    let create = service.createRequest(
      repository: base, base: "main", head: "fork:topic", title: "private title",
      body: body, draft: true,
      metadata: GitHubCreatePullRequestMetadata(
        reviewerHandles: ["alice", "acme/platform"],
        assigneeLogins: ["bob", "@me"],
        labelNames: ["enhancement", "help wanted"]),
      currentDirectory: "/repo")
    let checkout = service.checkoutRequest(repository: base, number: 7, currentDirectory: "/repo")
    let close = service.closeRequest(repository: base, number: 7, currentDirectory: "/repo")
    let merge = service.mergeRequest(
      repository: base, number: 7, headObjectID: try GitObjectID(String(repeating: "c", count: 40)),
      authorization: .ordinary(.squash), currentDirectory: "/repo")
    let queued = service.mergeRequest(
      repository: base, number: 7, headObjectID: try GitObjectID(String(repeating: "c", count: 40)),
      authorization: .queueRequired(.mergeCommit), currentDirectory: "/repo")
    let delete = try service.deleteRemoteHeadRequest(
      repository: fork, fullRef: "refs/heads/topic/x", currentDirectory: "/repo")

    #expect(
      create.arguments == [
        "pr", "create", "--repo", "base/repo", "--base", "main", "--head", "fork:topic",
        "--title", "private title", "--body-file", "-", "--draft",
        "--reviewer", "alice", "--reviewer", "acme/platform",
        "--assignee", "bob", "--assignee", "@me",
        "--label", "enhancement", "--label", "help wanted",
      ])
    #expect(create.standardInput == body)
    #expect(checkout.arguments == ["pr", "checkout", "7", "--repo", "base/repo"])
    #expect(close.arguments == ["pr", "close", "7", "--repo", "base/repo"])
    #expect(
      merge.arguments == [
        "pr", "merge", "7", "--repo", "base/repo", "--match-head-commit",
        String(repeating: "c", count: 40), "--squash",
      ])
    #expect(
      queued.arguments == [
        "pr", "merge", "7", "--repo", "base/repo", "--match-head-commit",
        String(repeating: "c", count: 40),
      ])
    #expect(
      delete.arguments == [
        "api", "--hostname", "github.com", "--method", "DELETE",
        "repos/fork/repo/git/refs/heads/topic%2Fx",
      ])
    let forbidden = [
      "--force", "--admin", "--auto", "--delete-branch", "--detach", "--recurse-submodules",
    ]
    #expect(
      [create, checkout, close, merge, queued, delete].flatMap(\.arguments).contains(
        where: forbidden.contains) == false)
    #expect(throws: GitHubServiceError.malformedOutput) {
      try service.deleteRemoteHeadRequest(
        repository: fork, fullRef: "topic/x", currentDirectory: "/repo")
    }
    #expect(throws: GitHubServiceError.malformedOutput) {
      try service.deleteRemoteHeadRequest(
        repository: fork, fullRef: "refs/tags/v1", currentDirectory: "/repo")
    }
  }

  @Test
  func mergeAuthorityUsesBoundedGraphQLWithExactHostAndExplicitInput() async throws {
    let repository = try GitHubRepositoryID(host: "git.example.test", nameWithOwner: "o/r")
    let runner = RecordingGitHubRunner([
      .success(
        """
        {"data":{"repository":{"pullRequest":{"baseRefName":"main","viewerCanEnableAutoMerge":true,
        "mergeQueue":null,"mergeQueueEntry":null,"autoMergeRequest":null}}}}
        """), .success("[]"),
    ])
    let info = try GitHubResolvedRepository(
      id: repository, url: URL(string: "https://git.example.test/o/r")!,
      defaultBranch: "main", allowedMergeMethods: [.mergeCommit], defaultMergeMethod: .mergeCommit)

    _ = try await GitHubService(commandRunner: runner).mergeAuthority(
      repository: info, number: 4)

    let requests = await runner.requests
    #expect(
      requests[0].arguments == ["api", "graphql", "--hostname", "git.example.test", "--input", "-"])
    #expect(requests[0].standardInput != nil)
    #expect(requests[0].arguments.joined().contains("o/r") == false)
    #expect(
      requests[1].arguments == [
        "api", "--hostname", "git.example.test", "--method", "GET",
        "repos/o/r/rules/branches/main",
        "-f", "per_page=100",
      ])
  }

  @Test
  func mergeAuthorityIntersectsRepositoryMethodsWithExactBaseRules() async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r")
    let runner = RecordingGitHubRunner([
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

    let authority = try await GitHubService(commandRunner: runner).mergeAuthority(
      repository: info, number: 4)

    #expect(authority.mode == .ordinary(allowedMethods: [.squash], defaultMethod: nil))
  }

  @Test
  func mergeAuthorityPreservesUnavailableQueueEntryAuthority() async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r")
    let runner = RecordingGitHubRunner([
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
      try await GitHubService(commandRunner: runner).mergeAuthority(repository: info, number: 4)
    }
  }

  @Test
  func checksAcceptPendingAndAuthoritativeZeroButRejectTimeoutAndCancellation() async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r")
    let id = try GitHubPullRequestID(repositoryID: repository, number: 2)
    let pending = GitHubService(
      commandRunner: RecordingGitHubRunner([
        .failure(exitCode: 8, stdout: "[{\"bucket\":\"pending\"}]")
      ]))
    let zero = GitHubService(
      commandRunner: RecordingGitHubRunner([
        .failure(exitCode: 1, stderr: "no checks reported on the 'topic' branch")
      ]))
    let wrongExit = GitHubService(
      commandRunner: RecordingGitHubRunner([
        .failure(exitCode: 2, stderr: "no checks reported on the 'topic' branch")
      ]))
    let stdoutPresent = GitHubService(
      commandRunner: RecordingGitHubRunner([
        .failure(exitCode: 1, stdout: "[]", stderr: "no checks reported on the 'topic' branch")
      ]))
    let malformedMessage = GitHubService(
      commandRunner: RecordingGitHubRunner([
        .failure(exitCode: 1, stderr: "prefix no checks reported on the 'topic' branch suffix")
      ]))
    let apostrophe = GitHubService(
      commandRunner: RecordingGitHubRunner([
        .failure(exitCode: 1, stderr: "no checks reported on the 'author's-topic' branch\n")
      ]))
    let embeddedNewline = GitHubService(
      commandRunner: RecordingGitHubRunner([
        .failure(exitCode: 1, stderr: "no checks reported on the 'topic\nbranch' branch")
      ]))
    let timeout = GitHubService(
      commandRunner: RecordingGitHubRunner([
        .failure(exitCode: 8, stdout: "[{\"bucket\":\"pending\"}]", timedOut: true)
      ]))
    let cancellation = GitHubService(
      commandRunner: RecordingGitHubRunner([
        .failure(exitCode: 8, stdout: "[{\"bucket\":\"pending\"}]", cancelled: true)
      ]))

    #expect(try await pending.checks(id).overallStatus == .pending)
    #expect(try await zero.checks(id).overallStatus == .noChecks)
    await #expect(throws: GitHubServiceError.commandFailed) { try await wrongExit.checks(id) }
    await #expect(throws: GitHubServiceError.commandFailed) { try await stdoutPresent.checks(id) }
    await #expect(throws: GitHubServiceError.commandFailed) {
      try await malformedMessage.checks(id)
    }
    #expect(try await apostrophe.checks(id).overallStatus == .noChecks)
    await #expect(throws: GitHubServiceError.commandFailed) { try await embeddedNewline.checks(id) }
    await #expect(throws: GitHubServiceError.timeout) { try await timeout.checks(id) }
    await #expect(throws: GitHubServiceError.cancelled) { try await cancellation.checks(id) }
  }

  private static func graphQLPullRequest(
    number: Int, base: String, head: String, oid: String,
    mergeable: String = "UNKNOWN", mergeState: String = "UNKNOWN", state: String = "OPEN"
  ) -> String {
    """
    {"number":\(number),"title":"Topic","state":"\(state)","isDraft":false,
    "baseRefName":"main","headRefName":"topic","headRefOid":"\(oid)",
    "repository":{"nameWithOwner":"\(base)","url":"https://github.com/\(base)"},
    "headRepository":{"nameWithOwner":"\(head)","url":"https://github.com/\(head)"},
    "isCrossRepository":true,"mergeable":"\(mergeable)","mergeStateStatus":"\(mergeState)",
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
