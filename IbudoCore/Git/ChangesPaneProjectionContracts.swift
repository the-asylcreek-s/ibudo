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
  public let comments: [DiffCommentProjection]
  public let commentMutationResult: DiffCommentMutationResult?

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
    restoreValues: [String: String],
    comments: [DiffCommentProjection] = [],
    commentMutationResult: DiffCommentMutationResult? = nil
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
    self.comments = comments
    self.commentMutationResult = commentMutationResult
  }
  private enum CodingKeys: String, CodingKey {
    case protocolVersion, paneContentID, repositoryID, repositoryDisplayLabel, revision, requestID,
      documentID, generation, sourceMode, selectedRelativeFile, phase, contentState, summary,
      fileRail, capabilities, pendingOperation, failure, restoreValues, comments,
      commentMutationResult
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      protocolVersion: try container.decode(
        ChangesPaneProjectionProtocolVersion.self, forKey: .protocolVersion),
      paneContentID: try container.decode(String.self, forKey: .paneContentID),
      repositoryID: try container.decode(String.self, forKey: .repositoryID),
      repositoryDisplayLabel: try container.decode(String.self, forKey: .repositoryDisplayLabel),
      revision: try container.decode(Int.self, forKey: .revision),
      requestID: try container.decode(String.self, forKey: .requestID),
      documentID: try container.decode(String.self, forKey: .documentID),
      generation: try container.decode(Int.self, forKey: .generation),
      sourceMode: try container.decode(ChangesPaneDiffMode.self, forKey: .sourceMode),
      selectedRelativeFile: try container.decodeIfPresent(
        String.self, forKey: .selectedRelativeFile),
      phase: try container.decode(ChangesPaneProjectionPhase.self, forKey: .phase),
      contentState: try container.decode(DiffRendererContentState.self, forKey: .contentState),
      summary: try container.decode(DiffDocumentSummary.self, forKey: .summary),
      fileRail: try container.decodeIfPresent(DiffFileRailSnapshot.self, forKey: .fileRail),
      capabilities: try container.decode(
        ChangesPaneProjectionCapabilities.self, forKey: .capabilities),
      pendingOperation: try container.decodeIfPresent(
        ChangesPanePendingOperationProjection.self, forKey: .pendingOperation),
      failure: try container.decodeIfPresent(ChangesPaneFailureProjection.self, forKey: .failure),
      restoreValues: try container.decode([String: String].self, forKey: .restoreValues),
      comments: try container.decodeIfPresent([DiffCommentProjection].self, forKey: .comments)
        ?? [],
      commentMutationResult: try container.decodeIfPresent(
        DiffCommentMutationResult.self, forKey: .commentMutationResult))
  }

}
