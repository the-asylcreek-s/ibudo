import Foundation

public struct GitConflictFileCapture: Codable, Sendable, Equatable {
  public static let byteLimit = 4 * 1024 * 1024
  public let data: Data
  public let fileIdentity: Data
  public let indexState: Data
  public let operationIdentity: Data
  public let markerWidth: Int

  public init(data: Data, fileIdentity: Data, indexState: Data, operationIdentity: Data, markerWidth: Int) {
    self.data = data
    self.fileIdentity = fileIdentity
    self.indexState = indexState
    self.operationIdentity = operationIdentity
    self.markerWidth = markerWidth
  }
}

public struct GitConflictWriteRequest: Codable, Sendable {
  public let expected: GitConflictFileCapture
  public let data: Data?

  public init(expected: GitConflictFileCapture, data: Data? = nil) {
    self.expected = expected
    self.data = data
  }
}

public struct GitConflictFileSnapshot: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let path: String
  public let document: GitConflictDocument
  public let markerWidth: Int
  public let indexState: Data
  public let operationIdentity: Data
  public let fileIdentity: Data
  public let currentLabel: String
  public let incomingLabel: String
  public let diff: DiffFile

  public init(repositoryID: GitRepositoryID, path: String, document: GitConflictDocument,
    markerWidth: Int, indexState: Data, operationIdentity: Data, fileIdentity: Data,
    currentLabel: String, incomingLabel: String, diff: DiffFile) {
    self.repositoryID = repositoryID
    self.path = path
    self.document = document
    self.markerWidth = markerWidth
    self.indexState = indexState
    self.operationIdentity = operationIdentity
    self.fileIdentity = fileIdentity
    self.currentLabel = currentLabel
    self.incomingLabel = incomingLabel
    self.diff = diff
  }

  public var capture: GitConflictFileCapture {
    GitConflictFileCapture(data: document.data, fileIdentity: fileIdentity, indexState: indexState,
      operationIdentity: operationIdentity, markerWidth: markerWidth)
  }
}

public enum GitConflictServiceError: Error, Sendable, Equatable, LocalizedError {
  case staleSnapshot
  case unsupported(String)
  case outcomeUncertain
  case unavailable(String)
  case contextChanged

  public var errorDescription: String? {
    switch self {
    case .staleSnapshot: "The file or Git operation changed. Refresh before resolving this conflict."
    case .unsupported(let reason): reason
    case .outcomeUncertain: "The operation may have completed. Refresh and review the file before making further changes. Undo is unavailable for this operation."
    case .unavailable(let reason): reason
    case .contextChanged: "The active repository changed. Reopen the conflict before continuing."
    }
  }
}
