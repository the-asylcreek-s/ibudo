import Foundation

public struct GitHubCreateBranchChoice: Equatable, Sendable, Identifiable {
  public let fullRefName: String
  public let refName: String
  public let displayName: String
  public let kind: GitBranchKind
  public let objectID: GitObjectID
  public let remoteName: String?
  public let repositoryID: GitHubRepositoryID?
  public let upstreamFullRefName: String?

  public var id: String { fullRefName }

  public init(
    fullRefName: String, refName: String, displayName: String,
    kind: GitBranchKind, objectID: GitObjectID, remoteName: String?,
    repositoryID: GitHubRepositoryID?, upstreamFullRefName: String?
  ) {
    self.fullRefName = fullRefName
    self.refName = refName
    self.displayName = displayName
    self.kind = kind
    self.objectID = objectID
    self.remoteName = remoteName
    self.repositoryID = repositoryID
    self.upstreamFullRefName = upstreamFullRefName
  }
}

public struct GitHubCreateBranchChoices: Equatable, Sendable {
  public let heads: [GitHubCreateBranchChoice]
  public let bases: [GitHubCreateBranchChoice]
  public let selectedHeadFullRef: String?
  public let selectedBaseFullRef: String?

  public init(
    heads: [GitHubCreateBranchChoice], bases: [GitHubCreateBranchChoice],
    selectedHeadFullRef: String?, selectedBaseFullRef: String?
  ) {
    self.heads = heads
    self.bases = bases
    self.selectedHeadFullRef = selectedHeadFullRef
    self.selectedBaseFullRef = selectedBaseFullRef
  }
}
