import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

@Suite("GitHubRepositoryResolverSwiftPMTests")
struct GitHubRepositoryResolverSwiftPMTests {
  @Test(arguments: ["relative/repo", "git@github.com:owner/repo.git", "ssh://host/repo", "/"])
  func rejectsUnboundRoots(path: String) async {
    let executor = ReadGitHubHTTPExecutor([])
    await #expect(throws: GitHubServiceError.repositoryUnresolved) {
      try await GitHubService(executor: executor).resolveRepository(at: path)
    }
    #expect(await executor.requests.isEmpty)
  }

  @Test(arguments: [false, true])
  func noncanonicalLocalRootResolvesOnceThroughCanonicalScope(symlink: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let root = directory.appendingPathComponent("repo")
    let alias = directory.appendingPathComponent("alias")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
    let input = symlink ? alias.path : root.path + "/."
    let environment = RecordingDiscoveryEnvironment()
    let executor = ReadGitHubHTTPExecutor([.success(Self.repositoryJSON())])
    let git = DiscoveryGitRunner(remotes: ["origin": "https://git.example.test/owner/repo.git"])
    let resolved = try await GitHubService(executor: executor, gitRunner: git,
      environmentResolver: environment).resolveRepository(at: input, candidateHost: "git.example.test")
    #expect(resolved.id.nameWithOwner == "owner/repo")
    #expect(await executor.requests.count == 1)
    #expect(await environment.roots == [GitRepositoryPath.canonicalRoot(root.path)])
    #expect(GitHubEnvironmentScope.current == nil)
  }

  @Test
  func upstreamPrecedesOriginAndExplicitDefaultPrecedesBoth() async throws {
    let upstream = DiscoveryGitRunner(remotes: [
      "origin": "git@github.com:fork/repo.git", "upstream": "https://github.com/base/repo.git",
    ])
    let id = try await GitHubRepositoryDiscovery(
      runner: upstream, environmentResolver: DiscoveryEnvironment()
    ).resolve(root: "/repo", candidateHost: nil)
    #expect(id.nameWithOwner == "base/repo")
    let explicit = DiscoveryGitRunner(
      remotes: [
        "origin": "git@github.com:fork/repo.git", "upstream": "https://github.com/base/repo.git",
      ], defaults: ["origin": "base"])
    let selected = try await GitHubRepositoryDiscovery(
      runner: explicit, environmentResolver: DiscoveryEnvironment()
    ).resolve(root: "/repo", candidateHost: nil)
    #expect(selected.nameWithOwner == "fork/repo")
  }

  @Test
  func unrelatedUnnamedRemotesRequireAnExplicitChoice() async {
    let git = DiscoveryGitRunner(remotes: [
      "one": "https://github.com/one/repo.git", "two": "https://github.com/two/repo.git",
    ])
    await #expect(throws: GitHubServiceError.repositoryAmbiguous) {
      try await GitHubRepositoryDiscovery(runner: git, environmentResolver: DiscoveryEnvironment())
        .resolve(root: "/repo", candidateHost: nil)
    }
  }

  /// What an SSH host answers while its helper is busy, and when the connection drops.
  @Test(arguments: [(false, false), (true, true)])
  func aGitCallThatDidNotFinishSaysNothingAboutTheRepository(
    didStart: Bool, uncertain: Bool
  ) async {
    let git = StubGitRunner(
      result: GitCommandResult(
        stdout: Data(), stderr: Data(), exitCode: 126, commandSummary: "remote git",
        didStart: didStart, outcomeUncertain: uncertain))
    await #expect(throws: GitHubServiceError.environmentUnavailable) {
      try await GitHubRepositoryDiscovery(runner: git, environmentResolver: DiscoveryEnvironment())
        .resolve(root: "/repo", candidateHost: nil)
    }
  }

  @Test
  func repositoryMetadataAndViewerComeFromExactHost() async throws {
    let executor = ReadGitHubHTTPExecutor([.success(Self.repositoryJSON())])
    let git = DiscoveryGitRunner(remotes: ["origin": "https://git.example.test/Owner/Repo.git"])
    let result = try await GitHubService(
      executor: executor, gitRunner: git, environmentResolver: DiscoveryEnvironment()
    ).resolveRepository(at: "/repo", candidateHost: "git.example.test")
    #expect(result.id.host == "git.example.test")
    #expect(result.id.nameWithOwner == "owner/repo")
    #expect(await executor.requests.count == 1)
    #expect(await executor.requests.first?.host == "git.example.test")
  }

  @Test
  func mixedProviderRemoteCannotReceiveEnterpriseToken() async throws {
    let git = DiscoveryGitRunner(remotes: [
      "upstream": "https://gitlab.com/o/r.git", "origin": "https://github.com/o/r.git",
    ])
    let credentials = DiscoveryStoredLogin()
    let id = try await GitHubRepositoryDiscovery(
      runner: git,
      environmentResolver: DiscoveryEnvironment(values: ["GH_ENTERPRISE_TOKEN": "synthetic"]),
      credentialResolver: credentials
    ).resolve(root: "/repo", candidateHost: nil)
    #expect(id.host == "github.com")
    #expect(await credentials.sawEnvironmentToken == false)
  }

  @Test
  func configuredEnterpriseHostWorksWithoutGh() async throws {
    let git = DiscoveryGitRunner(remotes: ["origin": "https://git.example.test/o/r.git"])
    let id = try await GitHubRepositoryDiscovery(
      runner: git,
      environmentResolver: DiscoveryEnvironment(values: [
        "GH_HOST": "git.example.test", "GH_ENTERPRISE_TOKEN": "synthetic",
      ]),
      credentialResolver: DiscoveryStoredLogin()
    ).resolve(root: "/repo", candidateHost: nil)
    #expect(id.host == "git.example.test")
  }

  @Test
  func invalidCredentialFailsWithoutAnotherAccountAttempt() async throws {
    let executor = ReadGitHubHTTPExecutor([.init(statusCode: 401)])
    let candidate = try GitHubRepositoryID(host: "git.example.test", nameWithOwner: "owner/repo")
    await #expect(
      throws: GitHubServiceError.authenticationRequired(candidateHost: "git.example.test")
    ) {
      try await GitHubService(executor: executor).resolveRepository(candidate)
    }
    #expect(await executor.requests.count == 1)
  }

  @Test(arguments: ["", "topic name", "topic..name", "topic@{upstream", "topic/", "topic."])
  func rejectsMalformedDefaultBranch(branch: String) async throws {
    let executor = ReadGitHubHTTPExecutor([.success(Self.repositoryJSON(branch: branch))])
    let candidate = try GitHubRepositoryID(host: "git.example.test", nameWithOwner: "owner/repo")
    await #expect(throws: GitHubServiceError.malformedOutput) {
      try await GitHubService(executor: executor).resolveRepository(candidate)
    }
  }

  private static func repositoryJSON(branch: String = "main") -> String {
    """
    {"data":{"viewer":{"login":"viewer"},"repository":{
    "nameWithOwner":"Owner/Repo","url":"https://git.example.test/Owner/Repo","defaultBranchRef":{"name":"\(branch)"},
    "mergeCommitAllowed":true,"squashMergeAllowed":true,"rebaseMergeAllowed":false,
    "viewerDefaultMergeMethod":"SQUASH"}}}
    """
  }
}

private struct StubGitRunner: GitCommandRunning {
  let result: GitCommandResult
  func run(_ request: GitCommandRequest) async -> GitCommandResult { result }
}

private struct DiscoveryGitRunner: GitCommandRunning {
  let remotes: [String: String]
  var defaults: [String: String] = [:]
  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    let args = request.arguments
    let output: String
    let code: Int32
    if args == ["remote"] {
      output = remotes.keys.sorted().joined(separator: "\n")
      code = 0
    } else if args.starts(with: ["remote", "get-url", "--"]), let name = args.last {
      output = remotes[name] ?? ""
      code = remotes[name] == nil ? 1 : 0
    } else if args.starts(with: ["config", "--get"]), let key = args.last {
      let name = String(key.dropFirst("remote.".count).dropLast(".gh-resolved".count))
      output = defaults[name] ?? ""
      code = defaults[name] == nil ? 1 : 0
    } else {
      output = ""
      code = 1
    }
    return GitCommandResult(
      stdout: Data(output.utf8), stderr: Data(), exitCode: code, commandSummary: "git")
  }
}

typealias ReadGitHubHTTPExecutor = RecordingGitHubRunner

private struct DiscoveryEnvironment: RepositoryEnvironmentResolving {
  var values: [String: String] = [:]
  func resolve(root: String) async throws -> [String: String] { values }
}

private actor DiscoveryStoredLogin: GitHubCredentialResolving {
  var sawEnvironmentToken = false
  func token(host: String, root: String, environment: [String: String]) async throws -> String {
    sawEnvironmentToken = environment["GH_ENTERPRISE_TOKEN"] != nil
    throw GitHubHTTPFailure.authenticationRequired
  }
}

private actor RecordingDiscoveryEnvironment: RepositoryEnvironmentResolving {
  var roots: [String] = []
  func resolve(root: String) async throws -> [String: String] {
    roots.append(root)
    return [:]
  }
}
