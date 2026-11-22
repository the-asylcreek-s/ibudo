import Foundation

public struct ServerGitRepositoryBinding: Sendable, Equatable {
  public let identity: ServerIdentity
  public let repository: GitRemoteRepositoryBinding
  public var repositoryID: GitRepositoryID { GitRepositoryID(serverCanonicalRoot: repository.root) }

  public init(identity: ServerIdentity, repository: GitRemoteRepositoryBinding) {
    self.identity = identity
    self.repository = repository
  }
}
