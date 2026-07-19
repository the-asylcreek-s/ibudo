import Foundation

public struct DiffRequestProtocolVersion: RawRepresentable, Sendable, Codable, Equatable {
  public static let current = DiffRequestProtocolVersion(rawValue: 1)
  public let rawValue: Int

  public init(rawValue: Int) { self.rawValue = rawValue }
  public init(from decoder: Decoder) throws { rawValue = try Int(from: decoder) }
  public func encode(to encoder: Encoder) throws { try rawValue.encode(to: encoder) }
}

public struct DiffRendererEventProtocolVersion: RawRepresentable, Sendable, Codable, Equatable {
  public static let current = DiffRendererEventProtocolVersion(rawValue: 1)
  public let rawValue: Int

  public init(rawValue: Int) { self.rawValue = rawValue }
  public init(from decoder: Decoder) throws { rawValue = try Int(from: decoder) }
  public func encode(to encoder: Encoder) throws { try rawValue.encode(to: encoder) }
}

public enum DiffRendererRequestOperation: String, Sendable, Codable, Equatable, CaseIterable {
  case beginDocument
  case appendItems
  case completeDocument
  case updateOptions
  case restoreHints
  case cancelRequest
  case release
}

public enum DiffRendererEventKind: String, Sendable, Codable, Equatable, CaseIterable {
  case ready
  case renderProgress
  case renderCompleted
  case renderFailed
  case restoreHintsChanged
  case selectionChanged
  case focusedTargetChanged
  case actionRequested
}

public enum DiffRendererContentState: String, Sendable, Codable, Equatable {
  case current
  case stale
}

public struct DiffRendererOptions: Sendable, Codable, Equatable {
  public let renderPolicy: DiffRenderPolicy
  public let capabilities: DiffRendererCapabilities
  public let contentState: DiffRendererContentState

  public init(
    renderPolicy: DiffRenderPolicy,
    capabilities: DiffRendererCapabilities = .disabled,
    contentState: DiffRendererContentState = .current
  ) {
    self.renderPolicy = renderPolicy
    self.capabilities = capabilities
    self.contentState = contentState
  }

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case renderPolicy
    case capabilities
    case contentState
  }

  public init(from decoder: Decoder) throws {
    do {
      try DiffBridgeStrictCoding.rejectUnknownKeys(
        from: decoder,
        allowed: Set(CodingKeys.allCases.map(\.rawValue))
      )
      let container = try decoder.container(keyedBy: CodingKeys.self)
      renderPolicy = try container.decode(DiffRenderPolicy.self, forKey: .renderPolicy)
      capabilities = try container.decode(DiffRendererCapabilities.self, forKey: .capabilities)
      contentState = try container.decode(DiffRendererContentState.self, forKey: .contentState)
    } catch {
      throw DiffBridgePayloadCodingError.invalidPayload
    }
  }
}

public struct DiffRendererDocumentMetadata: Sendable, Codable, Equatable {
  public let documentID: String
  public let sourceKey: String
  public let generation: Int
  public let summary: DiffDocumentSummary
  public let options: DiffRendererOptions
  public let fallback: DiffFallback?

  public init(
    documentID: String,
    sourceKey: String,
    generation: Int,
    summary: DiffDocumentSummary,
    options: DiffRendererOptions,
    fallback: DiffFallback?
  ) {
    self.documentID = documentID
    self.sourceKey = sourceKey
    self.generation = generation
    self.summary = summary
    self.options = options
    self.fallback = fallback
  }
}

public struct DiffRendererRequestPayload: Sendable, Codable, Equatable {
  public let documentMetadata: DiffRendererDocumentMetadata?
  public let items: [DiffFile]?
  public let options: DiffRendererOptions?
  public let restoreHints: DiffRestoreHints?

  private init(
    documentMetadata: DiffRendererDocumentMetadata? = nil,
    items: [DiffFile]? = nil,
    options: DiffRendererOptions? = nil,
    restoreHints: DiffRestoreHints? = nil
  ) {
    self.documentMetadata = documentMetadata
    self.items = items
    self.options = options
    self.restoreHints = restoreHints
  }

  public static func documentMetadata(_ metadata: DiffRendererDocumentMetadata) -> Self {
    Self(documentMetadata: metadata)
  }

  public static func items(_ items: [DiffFile]) -> Self {
    Self(items: items)
  }

  public static func options(_ options: DiffRendererOptions) -> Self {
    Self(options: options)
  }

  public static func restoreHints(_ restoreHints: DiffRestoreHints) -> Self {
    Self(restoreHints: restoreHints)
  }

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case documentMetadata
    case items
    case options
    case restoreHints
  }

  public init(from decoder: Decoder) throws {
    try DiffBridgeStrictCoding.rejectUnknownKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue))
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    documentMetadata = try container.decodeIfPresent(
      DiffRendererDocumentMetadata.self,
      forKey: .documentMetadata
    )
    items = try container.decodeIfPresent([DiffFile].self, forKey: .items)
    options = try container.decodeIfPresent(DiffRendererOptions.self, forKey: .options)
    restoreHints = try container.decodeIfPresent(DiffRestoreHints.self, forKey: .restoreHints)
  }
}

public struct DiffRendererIdentity: Sendable, Codable, Equatable {
  public let requestID: String
  public let paneID: String
  public let documentID: String
  public let generation: Int

  public init(requestID: String, paneID: String, documentID: String, generation: Int) {
    self.requestID = requestID
    self.paneID = paneID
    self.documentID = documentID
    self.generation = generation
  }
}

public struct DiffRendererRequestEnvelope: Sendable, Codable, Equatable {
  public let protocolVersion: DiffRequestProtocolVersion
  public let requestID: String
  public let paneID: String
  public let documentID: String
  public let generation: Int
  public let sequence: Int
  public let operation: DiffRendererRequestOperation
  public let payload: DiffRendererRequestPayload?

  public init(
    protocolVersion: DiffRequestProtocolVersion,
    requestID: String,
    paneID: String,
    documentID: String,
    generation: Int,
    sequence: Int,
    operation: DiffRendererRequestOperation,
    payload: DiffRendererRequestPayload? = nil
  ) {
    self.protocolVersion = protocolVersion
    self.requestID = requestID
    self.paneID = paneID
    self.documentID = documentID
    self.generation = generation
    self.sequence = sequence
    self.operation = operation
    self.payload = payload
  }
}

public struct DiffRendererEventEnvelope: Sendable, Codable, Equatable {
  public let protocolVersion: DiffRendererEventProtocolVersion
  public let requestID: String
  public let paneID: String
  public let documentID: String
  public let generation: Int
  public let eventID: String
  public let event: DiffRendererEventKind
  public let payload: DiffRendererEventPayload?

  public init(
    protocolVersion: DiffRendererEventProtocolVersion,
    requestID: String,
    paneID: String,
    documentID: String,
    generation: Int,
    eventID: String,
    event: DiffRendererEventKind,
    payload: DiffRendererEventPayload? = nil
  ) {
    self.protocolVersion = protocolVersion
    self.requestID = requestID
    self.paneID = paneID
    self.documentID = documentID
    self.generation = generation
    self.eventID = eventID
    self.event = event
    self.payload = payload
  }
}

public enum DiffRenderProgressPhase: String, Sendable, Codable, Equatable, CaseIterable {
  case loading
  case receiving
  case rendering
  case ready
  case degraded
  case failed
}

public struct DiffRenderProgress: Sendable, Codable, Equatable {
  public let phase: DiffRenderProgressPhase
  public let completedItems: Int
  public let totalItems: Int?

  public init(phase: DiffRenderProgressPhase, completedItems: Int, totalItems: Int?) {
    self.phase = phase
    self.completedItems = completedItems
    self.totalItems = totalItems
  }
}

public enum DiffRendererDegradedCode: String, Sendable, Codable, Equatable, CaseIterable {
  case boundedFallback
  case highlightingUnavailable
  case staleContent
}

public enum DiffRendererFailureCode: String, Sendable, Codable, Equatable, CaseIterable {
  case incompatibleProtocol
  case malformedMessage
  case resourceUnavailable
  case renderFailed
  case workerFailed
  case contentUnavailable
  case recoveryExhausted
}

public struct DiffRendererFailure: Sendable, Codable, Equatable {
  public let code: DiffRendererFailureCode
  public let message: String

  public init(code: DiffRendererFailureCode, message: String) {
    self.code = code
    self.message = message
  }
}

public struct DiffFocusedTargetAnchor: Sendable, Codable, Equatable {
  public let fileID: String
  public let hunkID: String?
  public let lineID: String?

  public init(fileID: String, hunkID: String?, lineID: String?) {
    self.fileID = fileID
    self.hunkID = hunkID
    self.lineID = lineID
  }
}

public enum DiffLineSide: String, Sendable, Codable, Equatable {
  case old
  case new
}

public struct DiffLineAnchor: Sendable, Codable, Equatable {
  public let fileID: String
  public let lineID: String
  public let side: DiffLineSide
  public let offset: Int

  public init(fileID: String, lineID: String, side: DiffLineSide, offset: Int) {
    self.fileID = fileID
    self.lineID = lineID
    self.side = side
    self.offset = offset
  }
}

public struct DiffSelectionAnchor: Sendable, Codable, Equatable {
  public let start: DiffLineAnchor
  public let end: DiffLineAnchor

  public init(start: DiffLineAnchor, end: DiffLineAnchor) {
    self.start = start
    self.end = end
  }
}

public enum DiffSelectionChange: Sendable, Codable, Equatable {
  case set(DiffSelectionAnchor)
  case cleared

  private enum CodingKeys: String, CodingKey {
    case state
    case selection
  }

  private enum State: String, Codable {
    case set
    case cleared
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let state = try container.decode(State.self, forKey: .state)
    let allowed = state == .set ? ["state", "selection"] : ["state"]
    try DiffBridgeStrictCoding.rejectUnknownKeys(from: decoder, allowed: Set(allowed))
    switch state {
    case .set:
      self = .set(try container.decode(DiffSelectionAnchor.self, forKey: .selection))
    case .cleared:
      self = .cleared
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .set(let selection):
      try container.encode(State.set, forKey: .state)
      try container.encode(selection, forKey: .selection)
    case .cleared:
      try container.encode(State.cleared, forKey: .state)
    }
  }
}

public enum DiffFocusedTargetChange: Sendable, Codable, Equatable {
  case set(DiffFocusedTargetAnchor)
  case cleared

  private enum CodingKeys: String, CodingKey {
    case state
    case focusedTarget
  }

  private enum State: String, Codable {
    case set
    case cleared
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let state = try container.decode(State.self, forKey: .state)
    let allowed = state == .set ? ["state", "focusedTarget"] : ["state"]
    try DiffBridgeStrictCoding.rejectUnknownKeys(from: decoder, allowed: Set(allowed))
    switch state {
    case .set:
      self = .set(try container.decode(DiffFocusedTargetAnchor.self, forKey: .focusedTarget))
    case .cleared:
      self = .cleared
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .set(let target):
      try container.encode(State.set, forKey: .state)
      try container.encode(target, forKey: .focusedTarget)
    case .cleared:
      try container.encode(State.cleared, forKey: .state)
    }
  }
}

public struct DiffRestoreHints: Sendable, Codable, Equatable {
  public let focusedTarget: DiffFocusedTargetAnchor?
  public let selection: DiffSelectionAnchor?

  public init(focusedTarget: DiffFocusedTargetAnchor?, selection: DiffSelectionAnchor?) {
    self.focusedTarget = focusedTarget
    self.selection = selection
  }
}

public enum DiffNavigationTarget: String, Sendable, Codable, Equatable, CaseIterable {
  case previousFile
  case nextFile
  case previousHunk
  case nextHunk
}

public struct DiffNavigationIntent: Sendable, Codable, Equatable {
  public let target: DiffNavigationTarget
  public init(target: DiffNavigationTarget) { self.target = target }
}

public struct DiffCopyIntent: Sendable, Codable, Equatable {
  public let range: DiffSelectionAnchor?
  public init(range: DiffSelectionAnchor?) { self.range = range }
}

public struct DiffHunkIntent: Sendable, Codable, Equatable {
  public let fileID: String
  public let hunkID: String

  public init(fileID: String, hunkID: String) {
    self.fileID = fileID
    self.hunkID = hunkID
  }
}

public struct DiffCommentChipIntent: Sendable, Codable, Equatable {
  public let fileID: String
  public let lineID: String
  public let side: DiffLineSide

  public init(fileID: String, lineID: String, side: DiffLineSide) {
    self.fileID = fileID
    self.lineID = lineID
    self.side = side
  }
}

public enum DiffRendererIntent: Sendable, Codable, Equatable {
  case navigate(DiffNavigationIntent)
  case copy(DiffCopyIntent)
  case stageHunk(DiffHunkIntent)
  case unstageHunk(DiffHunkIntent)
  case discardHunk(DiffHunkIntent)
  case requestCommentChip(DiffCommentChipIntent)

  fileprivate enum Kind: String, Codable {
    case navigate
    case copy
    case stageHunk
    case unstageHunk
    case discardHunk
    case requestCommentChip
  }

  private enum CodingKeys: String, CodingKey {
    case type
    case target
    case range
    case fileID
    case hunkID
    case lineID
    case side
  }

  public init(from decoder: Decoder) throws {
    do {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      let kind = try container.decode(Kind.self, forKey: .type)
      try DiffBridgeStrictCoding.rejectUnknownKeys(from: decoder, allowed: kind.allowedKeys)
      switch kind {
      case .navigate:
        self = .navigate(
          DiffNavigationIntent(
            target: try container.decode(DiffNavigationTarget.self, forKey: .target))
        )
      case .copy:
        self = .copy(
          DiffCopyIntent(
            range: try container.decodeIfPresent(DiffSelectionAnchor.self, forKey: .range))
        )
      case .stageHunk, .unstageHunk, .discardHunk:
        let intent = DiffHunkIntent(
          fileID: try container.decode(String.self, forKey: .fileID),
          hunkID: try container.decode(String.self, forKey: .hunkID)
        )
        switch kind {
        case .stageHunk: self = .stageHunk(intent)
        case .unstageHunk: self = .unstageHunk(intent)
        case .discardHunk: self = .discardHunk(intent)
        default: throw DiffBridgePayloadCodingError.invalidPayload
        }
      case .requestCommentChip:
        self = .requestCommentChip(
          DiffCommentChipIntent(
            fileID: try container.decode(String.self, forKey: .fileID),
            lineID: try container.decode(String.self, forKey: .lineID),
            side: try container.decode(DiffLineSide.self, forKey: .side)
          )
        )
      }
    } catch is DiffBridgePayloadCodingError {
      throw DiffBridgePayloadCodingError.invalidPayload
    } catch {
      throw DiffBridgePayloadCodingError.invalidPayload
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .navigate(let intent):
      try container.encode(Kind.navigate, forKey: .type)
      try container.encode(intent.target, forKey: .target)
    case .copy(let intent):
      try container.encode(Kind.copy, forKey: .type)
      try container.encodeIfPresent(intent.range, forKey: .range)
    case .stageHunk(let intent):
      try encodeHunk(intent, kind: .stageHunk, into: &container)
    case .unstageHunk(let intent):
      try encodeHunk(intent, kind: .unstageHunk, into: &container)
    case .discardHunk(let intent):
      try encodeHunk(intent, kind: .discardHunk, into: &container)
    case .requestCommentChip(let intent):
      try container.encode(Kind.requestCommentChip, forKey: .type)
      try container.encode(intent.fileID, forKey: .fileID)
      try container.encode(intent.lineID, forKey: .lineID)
      try container.encode(intent.side, forKey: .side)
    }
  }

  private func encodeHunk(
    _ intent: DiffHunkIntent,
    kind: Kind,
    into container: inout KeyedEncodingContainer<CodingKeys>
  ) throws {
    try container.encode(kind, forKey: .type)
    try container.encode(intent.fileID, forKey: .fileID)
    try container.encode(intent.hunkID, forKey: .hunkID)
  }
}

extension DiffRendererIntent.Kind {
  fileprivate var allowedKeys: Set<String> {
    switch self {
    case .navigate: ["type", "target"]
    case .copy: ["type", "range"]
    case .stageHunk, .unstageHunk, .discardHunk: ["type", "fileID", "hunkID"]
    case .requestCommentChip: ["type", "fileID", "lineID", "side"]
    }
  }
}

public struct DiffRendererEventPayload: Sendable, Codable, Equatable {
  public let progress: DiffRenderProgress?
  public let restoreHints: DiffRestoreHints?
  public let selectionChange: DiffSelectionChange?
  public let focusedTargetChange: DiffFocusedTargetChange?
  public let degradedCode: DiffRendererDegradedCode?
  public let failure: DiffRendererFailure?
  public let intent: DiffRendererIntent?

  public init(
    progress: DiffRenderProgress? = nil,
    restoreHints: DiffRestoreHints? = nil,
    selectionChange: DiffSelectionChange? = nil,
    focusedTargetChange: DiffFocusedTargetChange? = nil,
    degradedCode: DiffRendererDegradedCode? = nil,
    failure: DiffRendererFailure? = nil,
    intent: DiffRendererIntent? = nil
  ) {
    self.progress = progress
    self.restoreHints = restoreHints
    self.selectionChange = selectionChange
    self.focusedTargetChange = focusedTargetChange
    self.degradedCode = degradedCode
    self.failure = failure
    self.intent = intent
  }

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case progress
    case restoreHints
    case selectionChange
    case focusedTargetChange
    case degradedCode
    case failure
    case intent
  }

  public init(from decoder: Decoder) throws {
    try DiffBridgeStrictCoding.rejectUnknownKeys(
      from: decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue))
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    progress = try container.decodeIfPresent(DiffRenderProgress.self, forKey: .progress)
    restoreHints = try container.decodeIfPresent(DiffRestoreHints.self, forKey: .restoreHints)
    selectionChange = try container.decodeIfPresent(
      DiffSelectionChange.self, forKey: .selectionChange)
    focusedTargetChange = try container.decodeIfPresent(
      DiffFocusedTargetChange.self,
      forKey: .focusedTargetChange
    )
    degradedCode = try container.decodeIfPresent(
      DiffRendererDegradedCode.self, forKey: .degradedCode)
    failure = try container.decodeIfPresent(DiffRendererFailure.self, forKey: .failure)
    intent = try container.decodeIfPresent(DiffRendererIntent.self, forKey: .intent)
  }
}

public enum DiffBridgeRejection: String, Sendable, Codable, Equatable {
  case incompatibleProtocolVersion
  case malformedIdentity
  case staleRequest
  case staleGeneration
  case mismatchedAcknowledgement
  case malformedPayload
  case unknownOperation
  case unknownEvent
  case malformedEvent
  case subframeEvent
}

public enum DiffBridgeValidationOutcome: Sendable, Codable, Equatable {
  case accepted
  case rejected(DiffBridgeRejection)

  private enum Status: String, Codable {
    case accepted
    case rejected
  }

  private enum CodingKeys: String, CodingKey {
    case status
    case reason
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let status = try container.decode(Status.self, forKey: .status)
    let allowed = status == .accepted ? ["status"] : ["status", "reason"]
    try DiffBridgeStrictCoding.rejectUnknownKeys(from: decoder, allowed: Set(allowed))
    switch status {
    case .accepted:
      self = .accepted
    case .rejected:
      self = .rejected(try container.decode(DiffBridgeRejection.self, forKey: .reason))
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .accepted:
      try container.encode(Status.accepted, forKey: .status)
    case .rejected(let reason):
      try container.encode(Status.rejected, forKey: .status)
      try container.encode(reason, forKey: .reason)
    }
  }
}

public enum DiffRendererEventDecodingOutcome: Sendable, Equatable {
  case accepted(DiffRendererEventEnvelope)
  case rejected(DiffBridgeRejection)
}

public enum DiffRendererRequestDecodingOutcome: Sendable, Equatable {
  case accepted(DiffRendererRequestEnvelope)
  case rejected(DiffBridgeRejection)
}

public enum DiffBridgeValidator {
  public static func decodeRendererRequest(_ data: Data) -> DiffRendererRequestDecodingOutcome {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return .rejected(.malformedEvent)
    }
    guard let operationName = object["operation"] as? String else {
      return .rejected(.malformedEvent)
    }
    guard DiffRendererRequestOperation(rawValue: operationName) != nil else {
      return .rejected(.unknownOperation)
    }
    do {
      try DiffBridgeRawSchemaValidator.validateRequest(object)
    } catch {
      return .rejected(.malformedPayload)
    }
    let request: DiffRendererRequestEnvelope
    do {
      request = try JSONDecoder().decode(DiffRendererRequestEnvelope.self, from: data)
    } catch is DiffBridgePayloadCodingError {
      return .rejected(.malformedPayload)
    } catch {
      return .rejected(.malformedEvent)
    }
    switch validate(request) {
    case .accepted:
      return .accepted(request)
    case .rejected(let rejection):
      return .rejected(rejection)
    }
  }

  public static func validate(
    _ request: DiffRendererRequestEnvelope
  ) -> DiffBridgeValidationOutcome {
    guard request.protocolVersion == .current else {
      return .rejected(.incompatibleProtocolVersion)
    }
    guard valid(request.requestID), valid(request.paneID), valid(request.documentID),
      request.generation >= 0, request.sequence >= 0
    else {
      return .rejected(.malformedIdentity)
    }
    guard requestPayloadMatchesOperation(request) else {
      return .rejected(.malformedPayload)
    }
    return .accepted
  }

  public static func validate(
    _ event: DiffRendererEventEnvelope,
    isMainFrame: Bool,
    current: DiffRendererIdentity
  ) -> DiffBridgeValidationOutcome {
    guard isMainFrame else { return .rejected(.subframeEvent) }
    guard event.protocolVersion == .current else {
      return .rejected(.incompatibleProtocolVersion)
    }
    guard valid(event.requestID), valid(event.paneID), valid(event.documentID),
      valid(event.eventID), event.generation >= 0
    else {
      return .rejected(.malformedIdentity)
    }
    guard event.requestID == current.requestID else { return .rejected(.staleRequest) }
    guard event.generation == current.generation else { return .rejected(.staleGeneration) }
    guard event.paneID == current.paneID, event.documentID == current.documentID else {
      return .rejected(.malformedIdentity)
    }
    guard eventPayloadMatchesKind(event) else { return .rejected(.malformedPayload) }
    return .accepted
  }

  public static func validate(
    _ acknowledgement: DiffRendererAcknowledgement,
    matching request: DiffRendererRequestEnvelope
  ) -> DiffBridgeValidationOutcome {
    switch validate(request) {
    case .accepted:
      break
    case .rejected(let rejection):
      return .rejected(rejection)
    }
    guard acknowledgement.protocolVersion == .current else {
      return .rejected(.incompatibleProtocolVersion)
    }
    guard valid(acknowledgement.requestID), valid(acknowledgement.paneID),
      valid(acknowledgement.documentID), acknowledgement.generation >= 0,
      acknowledgement.sequence >= 0
    else {
      return .rejected(.malformedIdentity)
    }
    guard acknowledgement.protocolVersion == request.protocolVersion,
      acknowledgement.requestID == request.requestID,
      acknowledgement.paneID == request.paneID,
      acknowledgement.documentID == request.documentID,
      acknowledgement.generation == request.generation,
      acknowledgement.sequence == request.sequence
    else {
      return .rejected(.mismatchedAcknowledgement)
    }
    return .accepted
  }

  public static func decodeRendererEvent(
    _ data: Data,
    isMainFrame: Bool,
    current: DiffRendererIdentity
  ) -> DiffRendererEventDecodingOutcome {
    guard isMainFrame else { return .rejected(.subframeEvent) }
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return .rejected(.malformedEvent)
    }
    guard let eventName = object["event"] as? String else {
      return .rejected(.malformedEvent)
    }
    guard DiffRendererEventKind(rawValue: eventName) != nil else {
      return .rejected(.unknownEvent)
    }
    do {
      try DiffBridgeRawSchemaValidator.validateEvent(object)
    } catch {
      return .rejected(.malformedPayload)
    }
    let event: DiffRendererEventEnvelope
    do {
      event = try JSONDecoder().decode(DiffRendererEventEnvelope.self, from: data)
    } catch is DiffBridgePayloadCodingError {
      return .rejected(.malformedPayload)
    } catch {
      return .rejected(.malformedEvent)
    }
    switch validate(event, isMainFrame: true, current: current) {
    case .accepted:
      return .accepted(event)
    case .rejected(let rejection):
      return .rejected(rejection)
    }
  }

  private static func valid(_ value: String) -> Bool {
    !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private static func requestPayloadMatchesOperation(
    _ request: DiffRendererRequestEnvelope
  ) -> Bool {
    switch request.operation {
    case .beginDocument:
      guard let payload = request.payload, payload.containsOnlyDocument,
        let metadata = payload.documentMetadata
      else {
        return false
      }
      return metadata.documentID == request.documentID && metadata.generation == request.generation
    case .appendItems:
      return request.payload?.containsOnlyItems == true
    case .updateOptions:
      return request.payload?.containsOnlyOptions == true
    case .restoreHints:
      return request.payload?.containsOnlyRestoreHints == true
    case .completeDocument, .cancelRequest, .release:
      return request.payload == nil
    }
  }

  private static func eventPayloadMatchesKind(_ event: DiffRendererEventEnvelope) -> Bool {
    switch event.event {
    case .ready, .renderCompleted:
      return event.payload == nil
    case .renderProgress:
      guard event.payload?.containsOnlyProgress == true, let progress = event.payload?.progress
      else {
        return false
      }
      return progress.completedItems >= 0 && (progress.totalItems.map { $0 >= 0 } ?? true)
    case .renderFailed:
      return event.payload?.containsOnlyFailure == true
    case .restoreHintsChanged:
      guard event.payload?.containsOnlyRestoreHints == true,
        let restoreHints = event.payload?.restoreHints
      else {
        return false
      }
      return DiffRendererEventValueValidator.valid(restoreHints)
    case .selectionChanged:
      guard event.payload?.containsOnlySelection == true,
        let selectionChange = event.payload?.selectionChange
      else {
        return false
      }
      return DiffRendererEventValueValidator.valid(selectionChange)
    case .focusedTargetChanged:
      guard event.payload?.containsOnlyFocusedTarget == true,
        let focusedTargetChange = event.payload?.focusedTargetChange
      else {
        return false
      }
      return DiffRendererEventValueValidator.valid(focusedTargetChange)
    case .actionRequested:
      guard event.payload?.containsOnlyIntent == true, let intent = event.payload?.intent else {
        return false
      }
      return valid(intent)
    }
  }

  private static func valid(_ intent: DiffRendererIntent) -> Bool {
    switch intent {
    case .navigate:
      return true
    case .copy(let copy):
      guard let range = copy.range else { return true }
      return valid(range)
    case .stageHunk(let hunk), .unstageHunk(let hunk), .discardHunk(let hunk):
      return valid(hunk.fileID) && valid(hunk.hunkID)
    case .requestCommentChip(let comment):
      return valid(comment.fileID) && valid(comment.lineID)
    }
  }

  private static func valid(_ range: DiffSelectionAnchor) -> Bool {
    guard valid(range.start), valid(range.end) else { return false }
    let sameLine =
      range.start.fileID == range.end.fileID
      && range.start.lineID == range.end.lineID
      && range.start.side == range.end.side
    return !sameLine || range.start.offset <= range.end.offset
  }

  private static func valid(_ anchor: DiffLineAnchor) -> Bool {
    valid(anchor.fileID) && valid(anchor.lineID) && anchor.offset >= 0
  }

}
