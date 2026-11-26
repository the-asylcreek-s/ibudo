import Foundation
import IbudoCore

public struct GitHubPublishedUpstream: Codable, Equatable, Hashable, Sendable {
  public let remoteName: String
  public let remoteTrackingFullRef: String
  public let headFullRef: String
  public let remoteTrackingObjectID: GitObjectID

  public init(
    remoteName: String, remoteTrackingFullRef: String, headFullRef: String,
    remoteTrackingObjectID: GitObjectID
  ) throws {
    guard !remoteName.isEmpty, remoteName.count <= 256,
      !remoteName.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    else { throw GitHubServiceError.malformedOutput }
    self.remoteName = remoteName
    self.remoteTrackingFullRef = try GitHubMetadataValidator.refName(
      remoteTrackingFullRef, field: "remoteTrackingFullRef")
    self.headFullRef = try GitHubMetadataValidator.refName(
      headFullRef, field: "headFullRef")
    self.remoteTrackingObjectID = remoteTrackingObjectID
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      remoteName: container.decode(String.self, forKey: .remoteName),
      remoteTrackingFullRef: container.decode(
        String.self, forKey: .remoteTrackingFullRef),
      headFullRef: container.decode(String.self, forKey: .headFullRef),
      remoteTrackingObjectID: container.decode(
        GitObjectID.self, forKey: .remoteTrackingObjectID))
  }
}

public struct GitHubPersistedCurrentQuery: Codable, Equatable, Hashable, Sendable {
  public let query: GitHubCurrentBranchQueryIdentity
  public let upstream: GitHubPublishedUpstream

  public init(
    query: GitHubCurrentBranchQueryIdentity, upstream: GitHubPublishedUpstream
  ) {
    self.query = query
    self.upstream = upstream
  }
}

public struct GitHubPublishedHeadResolver: Sendable {
  private let gitRunner: GitCommandRunning
  private let gitHubService: GitHubService
  private let timeout: TimeInterval

  public init(
    gitRunner: GitCommandRunning = GitHubRoutingGitRunner(),
    gitHubService: GitHubService = GitHubService(), timeout: TimeInterval = 5
  ) {
    self.gitRunner = gitRunner
    self.gitHubService = gitHubService
    self.timeout = timeout
  }

  public func resolve(
    localRepositoryID: GitRepositoryID, upstream: GitHubPublishedUpstream
  ) async throws -> GitHubHeadRefIdentity {
    if !GitHubEnvironmentScope.contains(localRepositoryID) {
      return try await GitHubEnvironmentScope.withRepository(localRepositoryID) {
        try await self.resolve(localRepositoryID: localRepositoryID, upstream: upstream)
      }
    }
    if gitHubService.forwardedOwner != nil {
      let head = try await gitHubService.forwardedHead(
        fullRef: upstream.headFullRef, remote: upstream.remoteName)
      return try GitHubHeadRefIdentity(
        repositoryID: head.repositoryID, fullRef: head.fullRef, objectID: head.objectID)
    }
    let result = await gitRunner.run(
      GitCommandRequest(
        repoRoot: localRepositoryID.root, repositoryID: localRepositoryID,
        arguments: ["remote", "get-url", "--", upstream.remoteName],
        timeout: timeout, requestID: GitRequestID("github-published-head"),
        stdoutLimit: 4_096, stderrLimit: 4_096))
    guard result.didStart, result.succeeded, !result.stdoutTruncated,
      !result.stderrTruncated,
      let remoteURL = String(data: result.stdout, encoding: .utf8)?.trimmingCharacters(
        in: .whitespacesAndNewlines),
      let candidate = try? await GitHubRemoteURLResolver().resolve(remoteURL, root: localRepositoryID.root)
    else { throw GitHubServiceError.repositoryUnresolved }
    let repository = try await gitHubService.resolveRepository(candidate)
    guard repository.id == candidate else { throw GitHubServiceError.repositoryUnresolved }
    return try await gitHubService.liveHead(
      repository: repository.id, fullRef: upstream.headFullRef)
  }

  public static func repositoryID(_ remoteURL: String) throws -> GitHubRepositoryID {
    let host: String
    let path: String
    if let components = URLComponents(string: remoteURL),
      let parsedHost = components.host, !parsedHost.isEmpty
    {
      host = parsedHost
      path = components.path
    } else if let separator = remoteURL.firstIndex(of: ":"),
      let at = remoteURL[..<separator].lastIndex(of: "@")
    {
      host = String(remoteURL[remoteURL.index(after: at)..<separator])
      path = String(remoteURL[remoteURL.index(after: separator)...])
    } else {
      throw GitHubServiceError.repositoryUnresolved
    }
    var nameWithOwner = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    if nameWithOwner.hasSuffix(".git") { nameWithOwner.removeLast(4) }
    return try GitHubRepositoryID(host: host, nameWithOwner: nameWithOwner)
  }
}
