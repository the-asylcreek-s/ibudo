import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubRepositoryResolverSwiftPMTests")
struct GitHubRepositoryResolverSwiftPMTests {
  @Test(arguments: ["relative/repo", "git@github.com:owner/repo.git", "ssh://host/repo"])
  func rejectsNonLocalAbsolutePathsBeforeRunningGh(path: String) async {
    let runner = RecordingGitHubRunner([])
    let service = GitHubService(commandRunner: runner)

    await #expect(throws: GitHubServiceError.repositoryUnresolved) {
      try await service.resolveRepository(at: path)
    }
    #expect(await runner.requests.isEmpty)
  }

  @Test(arguments: [
    ("https://github.com/Owner/Repo", "github.com", "owner/repo"),
    ("https://git.example.test/Owner/Repo", "git.example.test", "owner/repo"),
  ])
  func resolvesIdentityThenValidatesParsedActiveHost(
    url: String, host: String, name: String
  ) async throws {
    let runner = RecordingGitHubRunner([
      .success(Self.repositoryJSON(url: url)),
      .success(Self.authJSON(host: host, active: true)),
    ])
    let service = GitHubService(commandRunner: runner)

    let result = try await service.resolveRepository(at: "/repo")

    #expect(result.id.host == host)
    #expect(result.id.nameWithOwner == name)
    let requests = await runner.requests
    #expect(requests[0].currentDirectory == "/repo")
    #expect(requests[0].arguments == [
      "repo", "view", "--json",
      "nameWithOwner,url,defaultBranchRef,mergeCommitAllowed,squashMergeAllowed,rebaseMergeAllowed,viewerDefaultMergeMethod",
    ])
    #expect(requests[1].arguments == [
      "auth", "status", "--active", "--hostname", host, "--json", "hosts",
    ])
    #expect(requests.flatMap(\.arguments).contains("--show-token") == false)
  }

  @Test(arguments: [
    (GitHubCommandResult.failure(
      exitCode: 127, didStart: false, startFailure: .executableMissing),
      GitHubServiceError.executableMissing),
    (GitHubCommandResult.failure(
      exitCode: 127, didStart: false, startFailure: .launchFailed),
      GitHubServiceError.commandFailed),
    (GitHubCommandResult.failure(exitCode: 1, stderr: "not a git repository"), .repositoryUnresolved),
    (GitHubCommandResult.failure(exitCode: 1, stderr: "multiple remotes match"), .repositoryAmbiguous),
    (GitHubCommandResult.failure(exitCode: 1, stderr: "please run gh repo set-default"), .repositoryAmbiguous),
    (GitHubCommandResult.failure(exitCode: 4, stderr: "authenticate first"), .authenticationRequired(candidateHost: nil)),
    (GitHubCommandResult.failure(exitCode: 1, stderr: "TLS handshake failed"), .commandFailed),
    (GitHubCommandResult.failure(exitCode: 0, stdout: "{truncated", truncated: true), .malformedOutput),
  ])
  func classifiesResolutionFailures(result: GitHubCommandResult, expected: GitHubServiceError) async {
    let service = GitHubService(commandRunner: RecordingGitHubRunner([result]))
    await #expect(throws: expected) { try await service.resolveRepository(at: "/repo") }
  }

  @Test
  func zeroExitInactiveAuthIsAuthenticationRequired() async {
    let service = GitHubService(commandRunner: RecordingGitHubRunner([
      .success(Self.repositoryJSON(url: "https://unknown.example/Owner/Repo")),
      .success(Self.authJSON(host: "unknown.example", active: false)),
    ]))
    await #expect(throws: GitHubServiceError.authenticationRequired(candidateHost: "unknown.example")) {
      try await service.resolveRepository(at: "/repo")
    }
  }

  @Test
  func zeroExitActiveAccountWithFailedStateIsAuthenticationRequired() async {
    let service = GitHubService(commandRunner: RecordingGitHubRunner([
      .success(Self.repositoryJSON(url: "https://github.com/Owner/Repo")),
      .success("{\"hosts\":{\"github.com\":[{\"active\":true,\"state\":\"failure\"}]}}"),
    ]))
    await #expect(throws: GitHubServiceError.authenticationRequired(candidateHost: "github.com")) {
      try await service.resolveRepository(at: "/repo")
    }
  }

  @Test
  func failedExactHostAuthIsAuthenticationRequired() async {
    let service = GitHubService(commandRunner: RecordingGitHubRunner([
      .success(Self.repositoryJSON(url: "https://github.com/Owner/Repo")),
      .failure(exitCode: 4, stderr: "authentication required"),
    ]))
    await #expect(throws: GitHubServiceError.authenticationRequired(candidateHost: "github.com")) {
      try await service.resolveRepository(at: "/repo")
    }
  }

  @Test
  func preResolutionAuthenticationUsesOnlyExplicitCandidateHost() async {
    let known = GitHubService(commandRunner: RecordingGitHubRunner([
      .failure(exitCode: 4, stderr: "authenticate first"),
    ]))
    let unknown = GitHubService(commandRunner: RecordingGitHubRunner([
      .failure(exitCode: 4, stderr: "authenticate first"),
    ]))

    await #expect(throws: GitHubServiceError.authenticationRequired(candidateHost: "safe.example")) {
      try await known.resolveRepository(at: "/repo", candidateHost: "safe.example")
    }
    await #expect(throws: GitHubServiceError.authenticationRequired(candidateHost: nil)) {
      try await unknown.resolveRepository(at: "/repo")
    }
  }

  @Test(arguments: [
    "", "topic name", "topic\u{0001}", String(repeating: "x", count: 1_025),
    "topic..name", "topic@{upstream", "topic/", "topic.",
  ])
  func rejectsMalformedDefaultBranch(branch: String) async {
    let service = GitHubService(commandRunner: RecordingGitHubRunner([
      .success(Self.repositoryJSON(url: "https://github.com/Owner/Repo", branch: branch)),
    ]))
    await #expect(throws: GitHubServiceError.malformedOutput) {
      try await service.resolveRepository(at: "/repo")
    }
  }

  @Test(arguments: [
    "ssh://github.com/Owner/Repo",
    "https://github.com/Owner/Repo/" + String(repeating: "x", count: 2_048),
  ])
  func rejectsInvalidRepositoryURL(url: String) async {
    let service = GitHubService(commandRunner: RecordingGitHubRunner([
      .success(Self.repositoryJSON(url: url)),
    ]))
    await #expect(throws: GitHubServiceError.malformedOutput) {
      try await service.resolveRepository(at: "/repo")
    }
  }

  private static func repositoryJSON(url: String, branch: String = "main") -> String {
    """
    {"nameWithOwner":"Owner/Repo","url":"\(url)","defaultBranchRef":{"name":"\(branch)"},
    "mergeCommitAllowed":true,"squashMergeAllowed":true,"rebaseMergeAllowed":false,
    "viewerDefaultMergeMethod":"SQUASH"}
    """
  }

  private static func authJSON(host: String, active: Bool) -> String {
    "{\"hosts\":{\"\(host)\":[{\"active\":\(active),\"state\":\"success\"}]}}"
  }
}
