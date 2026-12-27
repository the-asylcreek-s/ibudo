import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

/// Remotes that still have the name from before a rename. Every test has its own names, because
/// GitHub's answers are remembered for the whole process.
@Suite("GitHubRenamedRepositorySwiftPMTests")
struct GitHubRenamedRepositorySwiftPMTests {
  @Test
  func aRenamedRepositoryResolvesToItsCurrentName() async throws {
    let former = try id("rename-one/former")
    let current = try id("rename-one/current")
    let git = FormerRemoteGitRunner(remotes: ["origin": former])
    let executor = RecordingGitHubRunner([
      .success(Self.repositoryJSON("Rename-One/Current")),
      .success(Self.repositoryJSON("Rename-One/Current")),
    ])
    let service = GitHubService(
      executor: executor, gitRunner: git, environmentResolver: GitHubTestEnvironment())

    let resolved = try await service.resolveRepository(at: "/repo")

    #expect(resolved.id == current)
    let remotes = try await GitHubCreateRemoteResolver(runner: git).repositories(
      localRepositoryID: GitRepositoryID(root: "/repo"), host: "github.com")
    #expect(remotes == ["origin": resolved.id])
    // A pull request or a sheet holds the name it was opened with, which must still be the current one.
    await #expect(throws: GitHubServiceError.repositoryUnresolved) {
      try await service.resolveRepository(former)
    }
  }

  @Test
  func aPushAsksAgainBecauseAnotherRepositoryCanTakeTheFormerName() async throws {
    let former = try id("rename-taken/former")
    let current = try id("rename-taken/current")
    let executor = RecordingGitHubRunner([
      .success(Self.repositoryJSON("rename-taken/current")),
      .success(Self.repositoryJSON("rename-taken/current")),
      .success(Self.repositoryJSON("rename-taken/former")),
    ])
    let service = GitHubService(executor: executor)
    _ = try await service.currentRepository(former)

    let renamed = try await service.pushDestination(former)
    let taken = try await service.pushDestination(former)
    #expect(renamed == current)
    #expect(taken == former)
    let unchanged = try await service.pushDestination(current)
    #expect(unchanged == current)
    #expect(await executor.requests.count == 3)
  }

  @Test(
    arguments: [
      ("push-same", ["https://github.com/push-same/current.git"], nil, true),
      ("push-former", ["git@github.com:push-former/former.git"], "push-former/current", true),
      ("push-other", ["https://github.com/push-other/other.git"], "push-other/other", false),
      ("push-folder", ["/elsewhere.git"], nil, false),
      ("push-mirror", ["/mirror.git", "https://github.com/push-mirror/current.git"], nil, true),
      ("push-gone", ["https://github.com/push-gone/deleted.git"], "", false),
      (
        "push-hidden",
        [
          "https://github.com/push-hidden/private.git",
          "https://github.com/push-hidden/current.git",
        ], "", true
      ),
    ] as [(String, [String], String?, Bool)])
  func aPushReachesTheRepositoryThatItsAddressesLeadTo(
    owner: String, addresses: [String], answer: String?, reaches: Bool
  ) async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.git(["remote", "add", "origin", "https://github.com/\(owner)/current.git"])
    for address in addresses {
      try repo.git(["remote", "set-url", "--add", "--push", "origin", address])
    }
    let current = try id("\(owner)/current")
    let missing = """
      {"data":{"viewer":{"login":"viewer"},"repository":null},
       "errors":[{"type":"NOT_FOUND","path":["repository"]}]}
      """
    let executor = RecordingGitHubRunner(
      answer.map { [.success($0.isEmpty ? missing : Self.repositoryJSON($0))] } ?? [])

    let result = try await GitHubEnvironmentScope.withRoot(repo.repositoryID.root) {
      try await GitHubCreateRemoteResolver(runner: GitProcessCommandRunner()).pushes(
        to: current, remote: "origin", localRepositoryID: repo.repositoryID,
        service: GitHubService(executor: executor))
    }

    #expect(result == reaches)
    #expect(await executor.requests.count == (answer == nil ? 0 : 1))
  }

  @Test
  func anAnswerFromAnotherHostIsRefused() async throws {
    let executor = RecordingGitHubRunner([.success(Self.repositoryJSON("rename-host/current"))])
    await #expect(throws: GitHubServiceError.repositoryUnresolved) {
      try await GitHubService(executor: executor).currentRepository(
        GitHubRepositoryID(host: "git.example.test", nameWithOwner: "rename-host/former"))
    }
  }

  @Test
  func theUpstreamOfARenamedForkIsReadUnderItsCurrentName() async throws {
    let current = try id("rename-two/current")
    let oid = String(repeating: "b", count: 40)
    let executor = RecordingGitHubRunner([
      .success(Self.repositoryJSON("rename-two/current")),
      .success("{\"object\":{\"sha\":\"\(oid)\"}}"),
    ])
    let head = try await GitHubPublishedHeadResolver(
      gitRunner: FormerRemoteGitRunner(remotes: ["team": try id("rename-two/former")]),
      gitHubService: GitHubService(executor: executor)
    ).resolve(
      localRepositoryID: GitRepositoryID(root: "/repo"),
      upstream: GitHubPublishedUpstream(
        remoteName: "team", remoteTrackingFullRef: "refs/remotes/team/topic",
        headFullRef: "refs/heads/topic", remoteTrackingObjectID: GitObjectID(oid)))

    #expect(head.repositoryID == current)
    #expect(await executor.requests.last?.path == "repos/rename-two/current/git/ref/heads/topic")
  }

  @Test
  func currentBranchFindsThePullRequestOfARenamedFork() async throws {
    let base = try id("rename-three/base")
    let rows = Self.listJSON(
      base: base.nameWithOwner, heads: ["stranger/base", "rename-three-fork/current"])
    let executor = RecordingGitHubRunner([
      .success(rows), .success(Self.repositoryJSON("rename-three-fork/current")), .success(rows),
    ])
    let service = GitHubService(
      executor: executor,
      gitRunner: FormerRemoteGitRunner(remotes: ["team": try id("rename-three-fork/former")]))
    let query = try GitHubPullRequestListQuery(
      repositoryID: base,
      selection: GitHubPullRequestListSelection(
        filter: .open,
        currentBranch: GitHubPullRequestCurrentBranchScope(
          localFullRef: "refs/heads/topic", remoteName: "team", headFullRef: "refs/heads/topic")),
      generation: 1)

    try await GitHubEnvironmentScope.withRepository(GitRepositoryID(root: "/repo")) {
      for requests in [2, 3] {
        let numbers = try await service.pullRequests(query).map(\.id.number)
        #expect(numbers == [2])
        #expect(await executor.requests.count == requests)
      }
    }
  }

  /// The old address is unusable here, as it is on GitHub for a fetch that follows no redirect.
  @Test
  func checkoutTracksTheRemoteThatStillHasTheFormerName() async throws {
    let working = try BranchMutationRepository()
    let base = try BranchMutationRepository()
    defer {
      working.remove()
      base.remove()
    }
    try base.branch("feature")
    try base.switchTo("feature")
    try base.write("feature.txt", "published head\n")
    try base.commitAll("feature")
    let oid = try GitObjectID(base.objectID("HEAD"))
    try base.git(["update-ref", "refs/pull/7/head", oid.rawValue])
    try working.git(["remote", "add", "origin", "https://github.com/rename-four/former.git"])
    try working.git([
      "config", "url.\(base.root.path).insteadOf", "https://github.com/rename-four/current.git",
    ])
    try working.git([
      "config", "url./missing.insteadOf", "https://github.com/rename-four/former.git",
    ])
    let current = try id("rename-four/current")
    GitHubRepositoryNames.record(try id("rename-four/former"), answer: current)
    let summary = try GitHubPullRequestSummary(
      id: GitHubPullRequestID(repositoryID: current, number: 7), title: "Renamed", state: .open,
      isDraft: false, baseRefName: "main", headRefName: "feature", headObjectID: oid,
      headRepositoryID: current, crossRepository: .no, mergeability: .mergeable,
      url: #require(URL(string: "https://github.com/rename-four/current/pull/7")), updatedAt: Date()
    )
    let context = GitHubCheckoutLiveContext(
      presentation: try GitHubPullRequestPresentationIdentity(
        summary: summary, acceptedTargetID: "checkout", contextGeneration: 1),
      localRepositoryID: working.repositoryID, localFullRef: "refs/heads/main",
      localHeadObjectID: try GitObjectID(working.objectID("HEAD")), workingTreeDirty: false)

    let result = try await GitHubEnvironmentScope.withRoot(working.repositoryID.root) {
      try await GitHubNativePullRequestCheckout(
        runner: LocalMirrorCheckoutGitRunner(), environmentResolver: GitHubTestEnvironment(),
        credentialResolver: GitHubCredentialResolver(), timeout: 10
      ).checkout(context)
    }

    #expect(result.succeeded)
    #expect(try working.currentBranch() == "feature")
    #expect(try working.upstream("feature") == "refs/remotes/origin/feature")
    #expect(try working.objectID("@{upstream}") == oid.rawValue)
  }

  /// The former address is unusable here too.
  @Test
  func cleanupAfterAMergeUpdatesTheSwitchTargetOfARenamedRepository() async throws {
    let base = try BranchMutationRepository()
    let working = try BranchMutationRepository(commandRunner: LocalMirrorCheckoutGitRunner())
    defer {
      working.remove()
      base.remove()
    }
    let captured = try GitObjectID(base.objectID("HEAD"))
    try working.git(["fetch", base.root.path, "main:refs/remotes/origin/main"])
    try working.git(["switch", "-c", "feature", "refs/remotes/origin/main"])
    try working.git(["branch", "--force", "main", "refs/remotes/origin/main"])
    try working.git(["remote", "add", "origin", "https://github.com/rename-six/former.git"])
    try working.git([
      "config", "url.\(base.root.path).insteadOf", "https://github.com/rename-six/current.git",
    ])
    try working.git([
      "config", "url./missing.insteadOf", "https://github.com/rename-six/former.git",
    ])
    try base.write("merged.txt", "merged\n")
    try base.commitAll("merged")
    let merged = try base.objectID("HEAD")
    let current = try id("rename-six/current")
    GitHubRepositoryNames.record(try id("rename-six/former"), answer: current)
    let target = try GitHubLocalRefIdentity(fullRef: "refs/heads/main", objectID: captured)
    let remote = try GitHubMergeSwitchRemote(remoteName: "origin", fullRef: "refs/heads/main")

    let result = await GitHubEnvironmentScope.$allowedFetchRepositories.withValue([current]) {
      await GitHubMergeCleanupLocalAdapter(
        mutationService: working.service, validate: { _ in true }
      ).switchBranch(
        repositoryID: working.repositoryID, target: target, remote: remote,
        operationID: "switch-renamed")
    }

    #expect(result.status == .completed)
    #expect(try working.currentBranch() == "main")
    #expect(try working.objectID("refs/heads/main") == merged)
    #expect(try working.objectID("refs/remotes/origin/main") == merged)
  }

  @Test
  func aViewerLearnsTheFormerNameFromTheOwner() async throws {
    let transport = GitHubOwnerStub(supportsList: true, formerName: "rename-five/former")
    let client = ServerServiceClient(transport: transport)
    let handshake = try await client.handshake()
    let binding = ServerGitRepositoryBinding(
      identity: handshake.cursor.identity, repository: .init(root: "/repo", token: "binding"))
    let backend = GitHubRemoteBackend(
      server: ServerGitService(client: client), binding: binding,
      forwardedGitHub: try ServerGitHubService.forwarded(
        client: client, handshake: handshake, binding: binding))
    let former = try id("rename-five/former")

    try await GitHubEnvironmentScope.withRepository(binding.repositoryID, backend: backend) {
      let resolved = try await GitHubService().resolveRepository(at: "/repo")
      let remotes = try await GitHubCreateRemoteResolver(
        runner: FormerRemoteGitRunner(remotes: ["origin": former])
      ).repositories(localRepositoryID: binding.repositoryID, host: "github.com")
      #expect(remotes == ["origin": resolved.id])
    }
  }

  @Test
  func aForksNameIsAskedOnce() async throws {
    let former = try id("rename-fork/former")
    let executor = RecordingGitHubRunner([.success(Self.repositoryJSON("rename-fork/current"))])
    let service = GitHubService(executor: executor)
    for _ in 0..<2 {
      let name = try await service.currentName(
        of: former, remote: "fork", headFullRef: "refs/heads/topic")
      #expect(name == (try id("rename-fork/current")))
    }
    #expect(await executor.requests.count == 1)
  }

  @Test
  func aViewerAsksTheOwnerForAForksName() async throws {
    let transport = GitHubOwnerStub(supportsList: true)
    let client = ServerServiceClient(transport: transport)
    let handshake = try await client.handshake()
    let binding = ServerGitRepositoryBinding(
      identity: handshake.cursor.identity, repository: .init(root: "/repo", token: "binding"))
    let backend = GitHubRemoteBackend(
      server: ServerGitService(client: client), binding: binding,
      forwardedGitHub: try ServerGitHubService.forwarded(
        client: client, handshake: handshake, binding: binding))

    try await GitHubEnvironmentScope.withRepository(binding.repositoryID, backend: backend) {
      for _ in 0..<2 {
        let name = try await GitHubService().currentName(
          of: id("fork-before/repo"), remote: "fork", headFullRef: "refs/heads/topic")
        #expect(name == (try id("fork-now/repo")))
      }
    }
    #expect(await transport.operations == ["github.pr.head:"])
  }

  private func id(_ name: String) throws -> GitHubRepositoryID {
    try GitHubRepositoryID(host: "github.com", nameWithOwner: name)
  }

  private static func repositoryJSON(_ name: String) -> String {
    """
    {"data":{"viewer":{"login":"viewer"},"repository":{
    "nameWithOwner":"\(name)","url":"https://github.com/\(name)","defaultBranchRef":{"name":"main"},
    "mergeCommitAllowed":true,"squashMergeAllowed":true,"rebaseMergeAllowed":false,
    "viewerDefaultMergeMethod":"SQUASH"}}}
    """
  }

  private static func listJSON(base: String, heads: [String]) -> String {
    let rows = heads.enumerated().map { index, head in
      """
      {"number":\(index + 1),"title":"Topic","state":"OPEN","isDraft":false,"baseRefName":"main",
      "headRefName":"topic","headRefOid":"\(String(repeating: "a", count: 40))",
      "headRepository":{"nameWithOwner":"\(head)","url":"https://github.com/\(head)"},
      "isCrossRepository":true,"mergeable":"MERGEABLE",
      "url":"https://github.com/\(base)/pull/\(index + 1)","updatedAt":"2026-12-26T12:00:00Z"}
      """
    }
    return
      "{\"data\":{\"repository\":{\"pullRequests\":{\"nodes\":[\(rows.joined(separator: ","))]}}}}"
  }
}

private struct FormerRemoteGitRunner: GitCommandRunning {
  let remotes: [String: GitHubRepositoryID]

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    switch request.arguments {
    case ["remote"]:
      return .succeeded(
        stdout: Data(remotes.keys.joined(separator: "\n").utf8), stderr: Data())
    case let arguments where arguments.starts(with: ["remote", "get-url"]):
      guard let remote = remotes[arguments.last ?? ""] else { break }
      return .succeeded(
        stdout: Data("https://github.com/\(remote.nameWithOwner).git".utf8), stderr: Data())
    default: break
    }
    return .failed(exitCode: 1, stdout: Data(), stderr: Data())
  }
}
