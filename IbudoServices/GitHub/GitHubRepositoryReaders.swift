import Foundation
import IbudoCore

public struct GitHubRepositoryReaders: Sendable {
  public let metadata: @Sendable (GitHubRepositoryBinding) async throws -> GitHubRepositoryMetadata
  public let current:
    @Sendable (GitHubCurrentBranchQueryIdentity) async throws -> GitHubPullRequestSummary?
  public let list: @Sendable (GitHubPullRequestListQuery) async throws -> [GitHubPullRequestSummary]
  public let checks: (@Sendable (GitHubPullRequestID) async throws -> GitHubCheckSummary)?

  public init(
    metadata:
      @escaping @Sendable (GitHubRepositoryBinding) async throws -> GitHubRepositoryMetadata,
    current:
      @escaping @Sendable (GitHubCurrentBranchQueryIdentity) async throws ->
      GitHubPullRequestSummary?,
    list:
      @escaping @Sendable (GitHubPullRequestListQuery) async throws -> [GitHubPullRequestSummary],
    checks: (@Sendable (GitHubPullRequestID) async throws -> GitHubCheckSummary)? = nil
  ) {
    self.metadata = metadata
    self.current = current
    self.list = list
    self.checks = checks
  }
}

public struct GitHubRepositoryMetadata: Codable, Equatable, Sendable {
  public let repositoryID: GitHubRepositoryID
  public let url: URL
  public let defaultBranch: String

  public init(repositoryID: GitHubRepositoryID, url: URL, defaultBranch: String) throws {
    self.repositoryID = repositoryID
    self.url = try GitHubMetadataValidator.repositoryURL(
      url, matching: repositoryID, field: "repositoryURL")
    self.defaultBranch = try GitHubMetadataValidator.refName(
      defaultBranch, field: "defaultBranch")
  }
}
