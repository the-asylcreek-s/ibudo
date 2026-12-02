import Foundation
import IbudoCore

public enum GitCapturedDiffSource: Sendable, Equatable, Hashable {
  case commit(objectID: GitObjectID)
  case stash(objectID: GitObjectID)
  /// `direct` diffs the two committed snapshots without a merge base.
  case branch(GitBranchScopeRefs, direct: Bool)

  public var objectID: GitObjectID? {
    switch self {
    case .commit(let objectID), .stash(let objectID):
      objectID
    case .branch:
      nil
    }
  }
}

public enum GitCapturedDiffError: Error, Sendable, Equatable {
  case cancelled
  case timeout
  case gitUnavailable
  case objectUnavailable
  case outputBound
  case parseFailure
  case commandFailure
  case invalidFileRail
}

public struct GitCapturedDiffRequest: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let repoRoot: String
  public let requestID: GitRequestID
  public let documentID: String
  public let generation: Int
  public let source: GitCapturedDiffSource

  public init(
    repoRoot: String,
    repositoryID: GitRepositoryID? = nil,
    requestID: GitRequestID,
    documentID: String,
    generation: Int,
    source: GitCapturedDiffSource
  ) {
    self.repositoryID = repositoryID ?? GitRepositoryID(root: repoRoot)
    self.repoRoot = self.repositoryID.root
    self.requestID = requestID
    self.documentID = documentID
    self.generation = generation
    self.source = source
  }
}

public struct GitCapturedDiffSnapshot: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let repoRoot: String
  public let requestID: GitRequestID
  public let source: GitCapturedDiffSource
  public let classification: GitUnifiedPatchClassification
  public let document: DiffDocument
  /// Set for branch sources.
  public let branch: GitBranchDiffResolution?

  public init(
    repoRoot: String,
    repositoryID: GitRepositoryID? = nil,
    requestID: GitRequestID,
    source: GitCapturedDiffSource,
    classification: GitUnifiedPatchClassification,
    document: DiffDocument,
    branch: GitBranchDiffResolution? = nil
  ) {
    self.branch = branch
    self.repositoryID = repositoryID ?? GitRepositoryID(root: repoRoot)
    self.repoRoot = self.repositoryID.root
    self.requestID = requestID
    self.source = source
    self.classification = classification
    self.document = document
  }
}
