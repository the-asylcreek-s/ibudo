import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubPublishedHeadResolverSwiftPMTests")
struct GitHubPublishedHeadResolverSwiftPMTests {
  @Test(arguments: [
    "git@github.com:Fork/Repository.git",
    "https://github.com/Fork/Repository.git",
  ])
  func resolvesOnlyTheConfiguredRemoteAndReturnsTheLiveServerHead(
    remoteURL: String
  ) async throws {
    let localRepositoryID = GitRepositoryID(root: "/repo")
    let upstream = try GitHubPublishedUpstream(
      remoteName: "team", remoteTrackingFullRef: "refs/remotes/team/topic",
      headFullRef: "refs/heads/topic",
      remoteTrackingObjectID: GitObjectID(String(repeating: "a", count: 40)))
    let git = PublishedHeadGitRunner(remoteURL: remoteURL)
    let serverObjectID = String(repeating: "b", count: 40)
    let gh = RecordingGitHubRunner([
      .success(
        "{\"data\":{\"viewer\":{\"login\":\"fixture\"},\"repository\":\(Self.repositoryJSON)}}"),
      .success("{\"object\":{\"sha\":\"\(serverObjectID)\"}}"),
    ])
    let resolver = GitHubPublishedHeadResolver(
      gitRunner: git, gitHubService: GitHubService(executor: gh))

    let head = try await resolver.resolve(
      localRepositoryID: localRepositoryID, upstream: upstream)

    #expect(head.repositoryID.nameWithOwner == "fork/repository")
    #expect(head.fullRef == "refs/heads/topic")
    #expect(head.objectID?.rawValue == serverObjectID)
    #expect(head.objectID != upstream.remoteTrackingObjectID)
    let gitRequests = await git.requests
    #expect(gitRequests.map(\.arguments) == [["remote", "get-url", "--", "team"]])
    let ghRequests = await gh.requests
    #expect(ghRequests[0].path == "graphql")
    #expect(ghRequests[1].path == "repos/fork/repository/git/ref/heads/topic")
  }

  @Test
  func aBranchDeletedOnGitHubHasNoHead() async throws {
    let gh = RecordingGitHubRunner([
      .success(
        "{\"data\":{\"viewer\":{\"login\":\"fixture\"},\"repository\":\(Self.repositoryJSON)}}"),
      GitHubHTTPResult(statusCode: 404),
    ])
    let resolver = GitHubPublishedHeadResolver(
      gitRunner: PublishedHeadGitRunner(remoteURL: "git@github.com:Fork/Repository.git"),
      gitHubService: GitHubService(executor: gh))

    let head = try await resolver.resolve(
      localRepositoryID: GitRepositoryID(root: "/repo"),
      upstream: GitHubPublishedUpstream(
        remoteName: "team", remoteTrackingFullRef: "refs/remotes/team/topic",
        headFullRef: "refs/heads/topic",
        remoteTrackingObjectID: GitObjectID(String(repeating: "a", count: 40))))

    #expect(head.fullRef == "refs/heads/topic")
    #expect(head.objectID == nil)
  }

  @Test
  func rejectsAnUnparseableConfiguredRemoteWithoutCallingGh() async throws {
    let localRepositoryID = GitRepositoryID(root: "/repo")
    let upstream = try GitHubPublishedUpstream(
      remoteName: "team", remoteTrackingFullRef: "refs/remotes/team/main",
      headFullRef: "refs/heads/main",
      remoteTrackingObjectID: GitObjectID(String(repeating: "a", count: 40)))
    let gh = RecordingGitHubRunner([])
    let resolver = GitHubPublishedHeadResolver(
      gitRunner: PublishedHeadGitRunner(remoteURL: "/private/repository"),
      gitHubService: GitHubService(executor: gh))

    await #expect(throws: GitHubServiceError.repositoryUnresolved) {
      try await resolver.resolve(localRepositoryID: localRepositoryID, upstream: upstream)
    }
    #expect(await gh.requests.isEmpty)
  }

  private static let repositoryJSON = """
    {"nameWithOwner":"Fork/Repository","url":"https://github.com/Fork/Repository",
    "defaultBranchRef":{"name":"main"},"mergeCommitAllowed":true,
    "squashMergeAllowed":true,"rebaseMergeAllowed":false,
    "viewerDefaultMergeMethod":"MERGE"}
    """
  private static let authJSON =
    "{\"hosts\":{\"github.com\":[{\"active\":true,\"state\":\"success\"}]}}"
}

actor PublishedHeadGitRunner: GitCommandRunning {
  private(set) var requests: [GitCommandRequest] = []
  private let remoteURL: String

  init(remoteURL: String) { self.remoteURL = remoteURL }

  func run(_ request: GitCommandRequest) -> GitCommandResult {
    requests.append(request)
    return GitCommandResult(
      stdout: Data("\(remoteURL)\n".utf8), stderr: Data(), exitCode: 0,
      commandSummary: "git remote get-url")
  }
}
