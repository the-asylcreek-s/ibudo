import Foundation
@testable import IbudoCore
@testable import IbudoServices
import Testing

@Suite struct GitHubRemoteBackendSwiftPMTests {
  @Test func avatarsUseRemoteTransportAndNeverLocalHTTP() async throws {
    let transport = BackendTransport()
    let backend = try makeBackend(transport)
    let source = GitAuthorAvatarSource.image(
      host: "github.com",
      url: URL(string: "https://avatars.githubusercontent.com/u/1?s=64")!)
    let service = GitAuthorAvatarService(
      executor: GitHubRoutingHTTPExecutor(local: ForbiddenLocalHTTP()))
    _ = await service.images(repository: backend.repositoryID, sources: [source], backend: backend)
    #expect(await transport.methods == [.begin, .avatar, .end])
  }

  @Test func cachedImagesCrossEndpointsButRemoteMissesStillUseSSH() async throws {
    let transport = BackendTransport()
    let backend = try makeBackend(transport)
    let local = LocalAvatarHTTP()
    let service = GitAuthorAvatarService(executor: GitHubRoutingHTTPExecutor(local: local))
    let cached = GitAuthorAvatarSource.image(
      host: "github.com", url: URL(string: "https://avatars.githubusercontent.com/u/1")!)
    let missing = GitAuthorAvatarSource.image(
      host: "github.com", url: URL(string: "https://avatars.githubusercontent.com/u/2")!)
    _ = await service.images(repository: GitRepositoryID(root: "/local"), sources: [cached])
    let shared = await service.images(repository: backend.repositoryID, sources: [cached], backend: backend)
    #expect(shared.images[cached] == Data([1, 2, 3]))
    #expect(await transport.methods.isEmpty)
    let remote = await service.images(repository: backend.repositoryID, sources: [cached, missing], backend: backend)
    #expect(remote.images[missing] == Data([1, 2, 3]))
    #expect(await local.calls == 1)
    #expect(await transport.methods == [.begin, .avatar, .end])
  }

  @Test func failedRemoteImageDoesNotPoisonLocalCache() async throws {
    let transport = BackendTransport(disconnect: true)
    let backend = try makeBackend(transport)
    let local = LocalAvatarHTTP()
    let service = GitAuthorAvatarService(executor: GitHubRoutingHTTPExecutor(local: local))
    let source = GitAuthorAvatarSource.image(
      host: "github.com", url: URL(string: "https://avatars.githubusercontent.com/u/1")!)
    let remote = await service.images(repository: backend.repositoryID, sources: [source], backend: backend)
    #expect(remote.images[source] == nil)
    let retried = await service.images(repository: GitRepositoryID(root: "/local"), sources: [source])
    #expect(retried.images[source] == Data([1, 2, 3]))
    #expect(await local.calls == 1)
  }

  @Test func workflowUsesOneOpaqueContextThenEndsAndNeverResolvesLocalEnvironment() async throws {
    let transport = BackendTransport()
    let backend = try makeBackend(transport)
    let executor = GitHubRoutingHTTPExecutor(local: ForbiddenLocalHTTP())
    await GitHubEnvironmentScope.withRepository(backend.repositoryID, backend: backend) {
      let a = await executor.execute(.init(host: "github.com", path: "user"))
      let b = await executor.execute(
        .init(
          host: "github.com", path: "graphql", method: .post,
          semantics: .mutation, body: Data("mutation".utf8)))
      #expect(a.succeeded && b.succeeded)
      #expect(!GitHubEnvironmentScope.contains(backend.repositoryID.root))
      do {
        _ = try await GitHubEnvironmentScope.current?.environment(using: ForbiddenEnvironment())
        Issue.record("Remote snapshot exposed environment")
      } catch {}
    }
    #expect(await transport.methods == [.begin, .http, .http, .end])
    #expect(await transport.contexts == ["opaque", "opaque", "opaque"])
  }

  @Test func absentOrWrongEndpointBackendFailsClosed() async throws {
    let transport = BackendTransport()
    let first = try makeBackend(transport)
    let second = try makeBackend(transport)
    #expect(first.repositoryID != second.repositoryID)
    await GitHubEnvironmentScope.withRepository(second.repositoryID, backend: first) {
      let result = await GitHubRoutingHTTPExecutor(local: ForbiddenLocalHTTP())
        .execute(.init(host: "github.com", path: "user"))
      #expect(result.outcome == .notDispatched)
      #expect(!result.succeeded)
    }
    #expect(await transport.methods.isEmpty)
  }

  @Test func mutationLostAfterDispatchIsNeverRetried() async throws {
    let transport = BackendTransport(disconnect: true)
    let backend = try makeBackend(transport)
    await GitHubEnvironmentScope.withRepository(backend.repositoryID, backend: backend) {
      let result = await GitHubRoutingHTTPExecutor(local: ForbiddenLocalHTTP()).execute(
        .init(host: "github.com", path: "repos/o/r/pulls", method: .post, semantics: .mutation))
      #expect(result.outcome == .uncertain)
    }
    #expect(await transport.methods.filter { $0 == .http }.count == 1)
  }

  @Test func nativeGitUsesOpaqueContextAndRejectsMacEnvironment() async throws {
    let transport = BackendTransport()
    let backend = try makeBackend(transport)
    let allowed = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo")
    await GitHubEnvironmentScope.withRepository(backend.repositoryID, backend: backend) {
      let runner = GitHubRoutingGitRunner(local: ForbiddenLocalGit())
      #expect(runner.boundRepositoryID == backend.repositoryID)
      let mismatched = await runner.run(
        .init(
          repoRoot: "/project", arguments: ["status"],
          timeout: 1, requestID: GitRequestID("mismatch")))
      #expect(!mismatched.didStart)
      let leaked = await runner.run(
        .init(
          repoRoot: "/project", repositoryID: backend.repositoryID,
          arguments: ["status"], environmentSnapshot: ["GH_TOKEN": "synthetic"],
          timeout: 1, requestID: GitRequestID("snapshot")))
      #expect(!leaked.didStart)
      let override = await runner.run(
        .init(
          repoRoot: "/project", repositoryID: backend.repositoryID,
          arguments: ["status"], environmentOverrides: ["GH_TOKEN": "synthetic"],
          timeout: 1, requestID: GitRequestID("override")))
      #expect(!override.didStart)
      let result = await GitHubEnvironmentScope.$allowedFetchRepositories.withValue([allowed]) {
        await runner.run(
          .init(
            repoRoot: "/project", repositoryID: backend.repositoryID,
            arguments: ["fetch", "--", "origin"], timeout: 1, requestID: GitRequestID("fetch")))
      }
      #expect(result.succeeded)
    }
    let request = try #require(await transport.gitRequest)
    #expect(request.githubContext == "opaque")
    #expect(request.githubFetchRepositories == [allowed])
    #expect(request.environment == [:])
    #expect(await transport.gitCount == 1)
  }

  @Test func cleanupFetchCarriesOnlyCapturedSwitchRepository() async throws {
    let transport = BackendTransport()
    let backend = try makeBackend(transport)
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let destination = try GitHubRepositoryID(host: "github.com", nameWithOwner: "other/repo")
    let oid = try GitObjectID(String(repeating: "a", count: 40))
    let progress = try GitHubMergeCleanupProgress(requested: [.switchBranch], completed: [])
    let bindings = try GitHubMergeCleanupBindings(progress: progress, localRepositoryID: backend.repositoryID,
      localHead: nil, switchTarget: GitHubLocalRefIdentity(fullRef: "refs/heads/main", objectID: oid),
      switchRemote: GitHubMergeSwitchRemote(remoteName: "other", fullRef: "refs/heads/main", repositoryID: destination),
      remoteHead: nil)
    let record = try GitHubDurableUnresolvedMutation(operationID: "cleanup", kind: .merge,
      target: .merge(GitHubPullRequestID(repositoryID: base, number: 1),
        head: GitHubHeadRefIdentity(repositoryID: base, fullRef: "refs/heads/topic", objectID: oid)),
      intendedConsequence: .merge(.immediate), cleanup: progress, cleanupBindings: bindings,
      workingRepositoryID: backend.repositoryID)
    let service = GitHubMergeCleanupService(executor: ForbiddenLocalHTTP(),
      localAdapter: CleanupFetchAdapter(), liveRemoteHead: { _ in nil })
    await GitHubEnvironmentScope.withRepository(backend.repositoryID, backend: backend) {
      let report = await service.run(record)
      #expect(report.progress.completed == [.switchBranch])
      #expect(GitHubEnvironmentScope.allowedFetchRepositories.isEmpty)
    }
    let request = try #require(await transport.gitRequest)
    #expect(request.arguments == ["fetch", "--no-tags", "--", "other", "refs/heads/main"])
    #expect(request.githubFetchRepositories == [destination])
    #expect(request.githubContext == "opaque")
    let decoded = try JSONDecoder().decode(GitHubDurableUnresolvedMutation.self, from: JSONEncoder().encode(record))
    #expect(decoded.cleanupBindings?.switchRemote?.repositoryID == destination)
  }

  @Test(arguments: ["https://github.com/owner/repo.git", "git@github.com:owner/repo.git",
    "https://workspace.ghe.com/owner/repo.git", "https://enterprise.example/owner/repo.git"])
  func knownOrExplicitHostsNeverInspectStoredLogin(remoteURL: String) async throws {
    let transport = BackendTransport()
    let backend = try makeBackend(transport)
    let candidate = try GitHubPublishedHeadResolver.repositoryID(remoteURL)
    let explicit = candidate.host == "enterprise.example" ? candidate.host : nil
    let result = try await GitHubEnvironmentScope.withRepository(backend.repositoryID, backend: backend) {
      try await GitHubRepositoryDiscovery(runner: CloudDiscoveryGit(remoteURL: remoteURL),
        environmentResolver: ForbiddenEnvironment()).resolve(root: backend.repositoryID.root,
          candidateHost: explicit)
    }
    #expect(result == candidate)
    #expect(await transport.methods.isEmpty)
  }

  @Test func anAliasOnAHostOutOfReachIsNotAMissingRepository() async throws {
    let backend = try makeBackend(BackendTransport(disconnect: true))
    await #expect(throws: GitHubServiceError.environmentUnavailable) {
      try await GitHubEnvironmentScope.withRepository(backend.repositoryID, backend: backend) {
        try await GitHubRepositoryDiscovery(
          runner: CloudDiscoveryGit(remoteURL: "git@work:owner/repo.git"),
          environmentResolver: ForbiddenEnvironment()
        ).resolve(root: backend.repositoryID.root, candidateHost: nil)
      }
    }
  }

  private func makeBackend(_ transport: BackendTransport) throws -> GitHubRemoteBackend {
    let profile = try SSHProfileEditableDraft(displayName: "fixture", address: "fixture.invalid")
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    let endpoint = GitRepositoryEndpoint.ssh(try SSHPaneLaunchIdentity(profile: profile))
    let target = TerminalContextTarget(
      locality: .remote, paneContentID: "git-test", cwdSource: .sshRemote,
      path: "/project", remoteConnectionGeneration: .init(), remoteCapabilitySessionID: "session",
      remoteSession: nil, remoteTool: nil, registrationGeneration: nil)
    let receipt = try #require(
      GitRemoteExecutionReceipt(endpoint: endpoint, terminalTarget: target))
    return GitHubRemoteBackend(
      transport: transport, receipt: receipt,
      binding: .init(root: "/project", token: "bound"))
  }
}

private struct ForbiddenLocalHTTP: GitHubHTTPExecuting {
  func execute(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult {
    Issue.record("Remote workflow fell back to local HTTP")
    return .init(outcome: .notDispatched, failure: .transport)
  }
}
private struct ForbiddenEnvironment: RepositoryEnvironmentResolving {
  func resolve(root: String) async throws -> [String: String] {
    Issue.record("Remote workflow resolved Mac environment")
    return [:]
  }
}
private struct ForbiddenLocalGit: GitCommandRunning {
  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    Issue.record("Remote workflow fell back to Mac Git")
    return .init(
      stdout: Data(), stderr: Data(), exitCode: 126, commandSummary: "git", didStart: false)
  }
}
private actor BackendTransport: GitHubRemoteTransporting, GitRemoteTransporting {
  var gitRequest: GitRemoteRequest?
  var gitCount = 0
  func performGit(
    _ request: GitRemoteRequest, receipt: GitRemoteExecutionReceipt,
    input: Data, onStart: @escaping @Sendable () -> Void
  ) async throws -> GitRemoteResponse {
    gitRequest = request
    gitCount += 1
    let result = try JSONDecoder().decode(
      GitRemoteResult.self,
      from: Data(
        #"{"exitCode":0,"didStart":true,"timedOut":false,"cancelled":false,"stdoutTruncated":false,"stderrTruncated":false}"#
          .utf8))
    return .init(result: result)
  }
  var methods: [GitHubRemoteMethod] = []
  var contexts: [String] = []
  let disconnect: Bool
  init(disconnect: Bool = false) { self.disconnect = disconnect }
  func supportsGitHub(receipt: GitRemoteExecutionReceipt) async -> Bool { true }
  func performGitHub(
    _ request: GitHubRemoteRequest, receipt: GitRemoteExecutionReceipt,
    input: Data
  ) async throws -> GitHubRemoteResponse {
    methods.append(request.method)
    if let context = request.context { contexts.append(context) }
    #expect(request.repository == "bound" && request.root == "/project")
    var result = GitHubRemoteResult()
    if request.method == .begin { result.context = "opaque" }
    if disconnect, request.method != .begin {
      throw GitRemoteTransportError.interrupted(didStart: false, dispatched: true)
    }
    if request.method == .http || request.method == .avatar {
      result.statusCode = 200
      result.outcome = "responseReceived"
    }
    return .init(result: result, body: request.method == .avatar ? Data([1, 2, 3]) : Data())
  }
}

private struct CleanupFetchAdapter: GitHubMergeCleanupLocalAdapting {
  func switchBranch(repositoryID: GitRepositoryID, target: GitHubLocalRefIdentity,
    remote: GitHubMergeSwitchRemote?, operationID: String) async -> GitHubMergeCleanupStepResult {
    guard let remote else { return .init(step: .switchBranch, status: .failed) }
    let result = await GitHubRoutingGitRunner(local: ForbiddenLocalGit()).run(.init(
      repoRoot: repositoryID.root, repositoryID: repositoryID,
      arguments: ["fetch", "--no-tags", "--", remote.remoteName, remote.fullRef],
      timeout: 1, requestID: GitRequestID(operationID)))
    return .init(step: .switchBranch, status: result.succeeded ? .completed : .failed)
  }
  func deleteBranch(repositoryID: GitRepositoryID, target: GitHubLocalRefIdentity,
    operationID: String) async -> GitHubMergeCleanupStepResult {
    Issue.record("Unexpected cleanup deletion")
    return .init(step: .deleteLocalHead, status: .failed)
  }
}

private struct CloudDiscoveryGit: GitCommandRunning {
  let remoteURL: String
  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    if request.arguments == ["remote"] {
      return .init(stdout: Data("origin\n".utf8), stderr: Data(), exitCode: 0, commandSummary: "git")
    }
    if request.arguments.starts(with: ["remote", "get-url"]) {
      return .init(stdout: Data(remoteURL.utf8), stderr: Data(), exitCode: 0, commandSummary: "git")
    }
    return .init(stdout: Data(), stderr: Data(), exitCode: 1, commandSummary: "git")
  }
}

private actor LocalAvatarHTTP: GitHubHTTPExecuting {
  var calls = 0
  func execute(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult {
    calls += 1
    #expect(request.avatarURL != nil)
    return .init(body: Data([1, 2, 3]), statusCode: 200)
  }
}
