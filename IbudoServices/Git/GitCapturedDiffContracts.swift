import Foundation
import IbudoCore

public enum GitCapturedDiffSource: Sendable, Equatable, Hashable {
  case commit(objectID: GitObjectID)
  case stash(objectID: GitObjectID)

  public var objectID: GitObjectID {
    switch self {
    case .commit(let objectID), .stash(let objectID):
      objectID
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

  public init(
    repoRoot: String,
    repositoryID: GitRepositoryID? = nil,
    requestID: GitRequestID,
    source: GitCapturedDiffSource,
    classification: GitUnifiedPatchClassification,
    document: DiffDocument
  ) {
    self.repositoryID = repositoryID ?? GitRepositoryID(root: repoRoot)
    self.repoRoot = self.repositoryID.root
    self.requestID = requestID
    self.source = source
    self.classification = classification
    self.document = document
  }
}
