import Foundation

public struct ChangesPaneProjectionProtocolVersion:
  RawRepresentable, Sendable, Codable, Equatable
{
  public static let current = ChangesPaneProjectionProtocolVersion(rawValue: 1)
  public let rawValue: Int

  public init(rawValue: Int) { self.rawValue = rawValue }
  public init(from decoder: Decoder) throws { rawValue = try Int(from: decoder) }
  public func encode(to encoder: Encoder) throws { try rawValue.encode(to: encoder) }
}

public enum ChangesPaneProjectionPhase: String, Sendable, Codable, Equatable {
  case loading
  case clean
  case ready
  case refreshing
  case pending
  case unavailable
  case failure
  case degraded
}

public struct ChangesPaneProjectionCapabilities: Sendable, Codable, Equatable {
  public let availableSourceModes: [ChangesPaneDiffMode]
  public let canRefresh: Bool
  public let canRetry: Bool
  public let canToggleFileRail: Bool

  public init(
    availableSourceModes: [ChangesPaneDiffMode],
    canRefresh: Bool,
    canRetry: Bool,
    canToggleFileRail: Bool
  ) {
    self.availableSourceModes = availableSourceModes
    self.canRefresh = canRefresh
    self.canRetry = canRetry
    self.canToggleFileRail = canToggleFileRail
  }
}

public struct ChangesPanePendingOperationProjection: Sendable, Codable, Equatable {
  public let operationID: String
  public let family: GitOperationFamily

  public init(operationID: String, family: GitOperationFamily) {
    self.operationID = operationID
    self.family = family
  }
}

public struct ChangesPaneFailureProjection: Sendable, Codable, Equatable {
  public let message: String
  public let diagnosticCode: String

  public init(message: String, diagnosticCode: String) {
    self.message = message
    self.diagnosticCode = diagnosticCode
  }
}

public struct ChangesPaneProjection: Sendable, Codable, Equatable {
  public let protocolVersion: ChangesPaneProjectionProtocolVersion
  public let paneContentID: String
  public let repositoryID: String
  public let repositoryDisplayLabel: String
  public let revision: Int
  public let requestID: String
  public let documentID: String
  public let generation: Int
  public let sourceMode: ChangesPaneDiffMode
  public let selectedRelativeFile: String?
  public let phase: ChangesPaneProjectionPhase
  public let contentState: DiffRendererContentState
  public let summary: DiffDocumentSummary
  public let fileRail: DiffFileRailSnapshot?
  public let capabilities: ChangesPaneProjectionCapabilities
  public let pendingOperation: ChangesPanePendingOperationProjection?
  public let failure: ChangesPaneFailureProjection?
  public let restoreValues: [String: String]

  public init(
    protocolVersion: ChangesPaneProjectionProtocolVersion,
    paneContentID: String,
    repositoryID: String,
    repositoryDisplayLabel: String,
    revision: Int,
    requestID: String,
    documentID: String,
    generation: Int,
    sourceMode: ChangesPaneDiffMode,
    selectedRelativeFile: String?,
    phase: ChangesPaneProjectionPhase,
    contentState: DiffRendererContentState,
    summary: DiffDocumentSummary,
    fileRail: DiffFileRailSnapshot?,
    capabilities: ChangesPaneProjectionCapabilities,
    pendingOperation: ChangesPanePendingOperationProjection?,
    failure: ChangesPaneFailureProjection?,
    restoreValues: [String: String]
  ) {
    self.protocolVersion = protocolVersion
    self.paneContentID = paneContentID
    self.repositoryID = repositoryID
    self.repositoryDisplayLabel = repositoryDisplayLabel
    self.revision = revision
    self.requestID = requestID
    self.documentID = documentID
    self.generation = generation
    self.sourceMode = sourceMode
    self.selectedRelativeFile = selectedRelativeFile
    self.phase = phase
    self.contentState = contentState
    self.summary = summary
    self.fileRail = fileRail
    self.capabilities = capabilities
    self.pendingOperation = pendingOperation
    self.failure = failure
    self.restoreValues = restoreValues
  }
}
