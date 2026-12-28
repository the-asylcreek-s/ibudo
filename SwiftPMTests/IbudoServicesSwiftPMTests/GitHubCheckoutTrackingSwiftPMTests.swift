import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

@Suite("GitHubCheckoutTrackingSwiftPMTests")
struct GitHubCheckoutTrackingSwiftPMTests {
  @Test(arguments: [(false, false), (true, false), (false, true)])
  func newBranchTracksExactPublishedHeadInDisposableRepository(
    forked: Bool, singleBranch: Bool
  ) async throws {
    let working = try BranchMutationRepository()
    let base = try BranchMutationRepository()
    let fork = try BranchMutationRepository()
    defer {
      working.remove()
      base.remove()
      fork.remove()
    }
    let source = forked ? fork : base
    try source.branch("feature")
    try source.switchTo("feature")
    try source.write("feature.txt", "published head\n")
    try source.commitAll("feature")
    let oid = try GitObjectID(source.objectID("HEAD"))
    try base.git(["fetch", source.root.path, "refs/heads/feature"])
    try base.git(["update-ref", "refs/pull/7/head", oid.rawValue])
    try working.git(
      ["remote", "add"] + (singleBranch ? ["-t", "main"] : [])
        + ["origin", "https://github.com/acme/widgets.git"])
    try working.git([
      "config", "url.\(base.root.path).insteadOf", "https://github.com/acme/widgets.git",
    ])
    try working.git([
      "config", "url.\(fork.root.path).insteadOf", "https://github.com/fork/widgets.git",
    ])
    let fixture = try GitHubMutationFixture()
    let headRepository = forked ? fixture.headRepository : fixture.repository
    let summary = try GitHubPullRequestSummary(
      id: fixture.summary().id, title: "Checkout fixture",
      state: .open, isDraft: false, baseRefName: "main", headRefName: "feature", headObjectID: oid,
      headRepositoryID: headRepository, crossRepository: forked ? .yes : .no,
      mergeability: .mergeable,
      url: URL(string: "https://github.com/acme/widgets/pull/7")!, updatedAt: Date())
    let context = GitHubCheckoutLiveContext(
      presentation: try GitHubPullRequestPresentationIdentity(
        summary: summary, acceptedTargetID: "checkout", contextGeneration: 1),
      localRepositoryID: working.repositoryID, localFullRef: "refs/heads/main",
      localHeadObjectID: try GitObjectID(working.objectID("HEAD")), workingTreeDirty: false)
    let runner = LocalMirrorCheckoutGitRunner()
    let result = try await GitHubEnvironmentScope.withRoot(working.repositoryID.root) {
      try await GitHubNativePullRequestCheckout(
        runner: runner,
        environmentResolver: GitHubTestEnvironment(),
        credentialResolver: GitHubCredentialResolver(), timeout: 10
      ).checkout(context)
    }
    #expect(result.succeeded)
    let remote = forked ? "fork" : "origin"
    #expect(try working.currentBranch() == "feature")
    #expect(try working.objectID("HEAD") == oid.rawValue)
    #expect(try working.gitString(["status", "--porcelain"]).isEmpty)
    #expect(
      try working.upstream("feature") == (singleBranch ? "" : "refs/remotes/\(remote)/feature"))
    let repositoryJSON = """
      {"data":{"viewer":{"login":"fixture"},"repository":{"nameWithOwner":"\(headRepository.nameWithOwner)","url":"https://github.com/\(headRepository.nameWithOwner)","defaultBranchRef":{"name":"main"},"mergeCommitAllowed":true,"squashMergeAllowed":true,"rebaseMergeAllowed":true,"viewerDefaultMergeMethod":"MERGE"}}}
      """
    let http = RecordingGitHubRunner([
      .success(repositoryJSON), .success("{\"object\":{\"sha\":\"\(oid.rawValue)\"}}"),
    ])
    let upstream = try GitHubPublishedUpstream(
      remoteName: remote,
      remoteTrackingFullRef: "refs/remotes/\(remote)/feature", headFullRef: "refs/heads/feature",
      remoteTrackingObjectID: oid)
    let published = try await GitHubPublishedHeadResolver(
      gitRunner: runner,
      gitHubService: GitHubService(executor: http)
    ).resolve(localRepositoryID: working.repositoryID, upstream: upstream)
    #expect(published.repositoryID == headRepository)
    #expect(published.fullRef == "refs/heads/feature")
    #expect(published.objectID == oid)
  }
}

/// Identity reads expose fixture GitHub URLs; Git itself fetches local mirrors via insteadOf.
struct LocalMirrorCheckoutGitRunner: GitCommandRunning {
  let base = GitProcessCommandRunner()
  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    if request.arguments.prefix(2) == ["remote", "get-url"], let name = request.arguments.last {
      return await base.run(
        .init(
          repoRoot: request.repoRoot,
          arguments: ["config", "--get", "remote.\(name).url"],
          environmentSnapshot: request.environmentSnapshot,
          standardInput: .closed, timeout: request.timeout, requestID: request.requestID))
    }
    return await base.run(request)
  }
}
