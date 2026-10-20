import Foundation
import IbudoCore

public enum GitChangesDiffSourceMode: String, Sendable, Codable, Equatable, CaseIterable {
  case workingTree = "working_tree"
  case staged
}

public enum GitChangesDiffError: Error, Sendable, Equatable {
  case cancelled
  case timeout
  case commandFailed
  case invalidRepositoryPath
  case invalidFileRail
}

public struct GitChangesStatusIdentity: RawRepresentable, Sendable, Equatable, Hashable {
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  public init(_ rawValue: String) {
    self.rawValue = rawValue
  }
}

public struct GitChangesPendingFileOperation: Sendable, Equatable {
  public let operationID: GitOperationID
  public let family: GitOperationFamily
  public let paths: [RepositoryRelativePath]

  public init(
    operationID: GitOperationID,
    family: GitOperationFamily,
    paths: [RepositoryRelativePath]
  ) {
    self.operationID = operationID
    self.family = family
    self.paths = paths
  }
}

public enum GitChangesDiffSnapshotClassification: Sendable, Equatable {
  case complete
}

public enum GitUnifiedPatchClassification: Sendable, Equatable {
  case complete
  case containsFallback
  case truncated
}

public struct GitUnifiedPatchResult: Sendable, Equatable {
  public let files: [DiffFile]
  public let classification: GitUnifiedPatchClassification

  public init(files: [DiffFile], classification: GitUnifiedPatchClassification) {
    self.files = files
    self.classification = classification
  }
}

public enum GitChangesFileActionOperation: String, Sendable, Equatable {
  case stage
  case unstage
}

public struct GitChangesFileAction: Sendable, Equatable {
  public let actionID: DiffOpaqueActionID
  public let operation: GitChangesFileActionOperation
  public let repositoryID: GitRepositoryID
  public let repoRoot: String
  public let paneContentID: PaneContentID
  public let documentID: String
  public let generation: Int
  public let path: RepositoryRelativePath
  public let relatedPaths: [RepositoryRelativePath]
  public let status: GitChangedFile
  public let pendingOperationID: GitOperationID?
  public let isPending: Bool
  public let isEligible: Bool

  public init(
    actionID: DiffOpaqueActionID,
    operation: GitChangesFileActionOperation,
    repoRoot: String,
    repositoryID: GitRepositoryID? = nil,
    paneContentID: PaneContentID,
    documentID: String,
    generation: Int,
    path: RepositoryRelativePath,
    relatedPaths: [RepositoryRelativePath],
    status: GitChangedFile,
    pendingOperationID: GitOperationID?,
    isPending: Bool,
    isEligible: Bool
  ) {
    self.actionID = actionID
    self.operation = operation
    self.repositoryID = repositoryID ?? GitRepositoryID(root: repoRoot)
    self.repoRoot = self.repositoryID.root
    self.paneContentID = paneContentID
    self.documentID = documentID
    self.generation = generation
    self.path = path
    self.relatedPaths = relatedPaths
    self.status = status
    self.pendingOperationID = pendingOperationID
    self.isPending = isPending
    self.isEligible = isEligible
  }
}

public struct GitChangesDiffRequest: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let repoRoot: String
  public let paneContentID: PaneContentID
  public let requestID: GitRequestID
  public let documentID: String
  public let generation: Int
  public let sourceMode: GitChangesDiffSourceMode
  public let workingTree: GitWorkingTreeSnapshot
  public let statusIdentity: GitChangesStatusIdentity
  public let pendingOperations: [GitChangesPendingFileOperation]
  public var contextLines: Int = 3

  public init(
    repoRoot: String,
    repositoryID: GitRepositoryID? = nil,
    paneContentID: PaneContentID,
    requestID: GitRequestID,
    documentID: String,
    generation: Int,
    sourceMode: GitChangesDiffSourceMode,
    workingTree: GitWorkingTreeSnapshot,
    statusIdentity: GitChangesStatusIdentity,
    pendingOperations: [GitChangesPendingFileOperation] = []
  ) {
    self.repositoryID = repositoryID ?? GitRepositoryID(root: repoRoot)
    self.repoRoot = self.repositoryID.root
    self.paneContentID = paneContentID
    self.requestID = requestID
    self.documentID = documentID
    self.generation = generation
    self.sourceMode = sourceMode
    self.workingTree = workingTree
    self.statusIdentity = statusIdentity
    self.pendingOperations = pendingOperations
  }
}

public struct GitChangesDiffSnapshot: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let repoRoot: String
  public let sourceMode: GitChangesDiffSourceMode
  public let requestID: GitRequestID
  public let statusIdentity: GitChangesStatusIdentity
  public let classification: GitChangesDiffSnapshotClassification
  public let document: DiffDocument
  public let fileActionsByID: [DiffOpaqueActionID: GitChangesFileAction]

  public init(
    repoRoot: String,
    repositoryID: GitRepositoryID? = nil,
    sourceMode: GitChangesDiffSourceMode,
    requestID: GitRequestID,
    statusIdentity: GitChangesStatusIdentity,
    classification: GitChangesDiffSnapshotClassification,
    document: DiffDocument,
    fileActionsByID: [DiffOpaqueActionID: GitChangesFileAction]
  ) {
    self.repositoryID = repositoryID ?? GitRepositoryID(root: repoRoot)
    self.repoRoot = self.repositoryID.root
    self.sourceMode = sourceMode
    self.requestID = requestID
    self.statusIdentity = statusIdentity
    self.classification = classification
    self.document = document
    self.fileActionsByID = fileActionsByID
  }
}
