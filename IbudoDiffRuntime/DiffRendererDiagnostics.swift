import Foundation
import IbudoCore
import IbudoDiagnostics

public enum DiffRendererDiagnosticPhase: String, Equatable, Sendable {
  case configuration
  case load
  case resource
  case policy
  case bridge
  case detach
  case open
  case ready
  case progress
  case completion
  case failure
  case recovery
  case retry
  case cancellation
  case release
  case reconciliation
}

public struct DiffRendererDiagnosticEvent: Equatable, Sendable {
  public let eventID: String
  public let paneID: String
  public let phase: DiffRendererDiagnosticPhase
  public let durationMilliseconds: Int
  public let protocolVersion: Int
  public let buildIdentity: String
  public let requestID: String?
  public let documentID: String?
  public let generation: Int?
  public let sequence: Int?
  public let operation: String?
  public let failureCode: String?
  public let recoveryAttempt: Int?

  public init(
    eventID: String,
    paneID: String,
    phase: DiffRendererDiagnosticPhase,
    durationMilliseconds: Int,
    protocolVersion: Int,
    buildIdentity: String,
    requestID: String? = nil,
    documentID: String? = nil,
    generation: Int? = nil,
    sequence: Int? = nil,
    operation: String? = nil,
    failureCode: String? = nil,
    recoveryAttempt: Int? = nil
  ) {
    self.eventID = "redacted"
    self.paneID = "redacted"
    self.phase = phase
    self.durationMilliseconds = min(max(0, durationMilliseconds), 86_400_000)
    self.protocolVersion = min(max(0, protocolVersion), 1_000_000)
    self.buildIdentity = "redacted"
    self.requestID = requestID.map { _ in "redacted" }
    self.documentID = documentID.map { _ in "redacted" }
    self.generation = generation.map(Self.safeCounter)
    self.sequence = sequence.map(Self.safeCounter)
    self.operation = Self.safeOperation(operation)
    self.failureCode = Self.safeFailureCode(failureCode)
    self.recoveryAttempt = recoveryAttempt.map { min(max(0, $0), 1) }
  }

  init(
    trustedEventID eventID: String,
    trustedPaneID paneID: String,
    phase: DiffRendererDiagnosticPhase,
    durationMilliseconds: Int,
    protocolVersion: Int,
    trustedBuildIdentity buildIdentity: String,
    trustedRequestID requestID: String? = nil,
    trustedDocumentID documentID: String? = nil,
    generation: Int? = nil,
    sequence: Int? = nil,
    operation: String? = nil,
    failureCode: String? = nil,
    recoveryAttempt: Int? = nil
  ) {
    self.eventID = Self.safeIdentifier(eventID)
    self.paneID = Self.safeIdentifier(paneID)
    self.phase = phase
    self.durationMilliseconds = min(max(0, durationMilliseconds), 86_400_000)
    self.protocolVersion = min(max(0, protocolVersion), 1_000_000)
    self.buildIdentity = Self.safeBuildIdentity(buildIdentity)
    self.requestID = requestID.map(Self.safeIdentifier)
    self.documentID = documentID.map(Self.safeIdentifier)
    self.generation = generation.map(Self.safeCounter)
    self.sequence = sequence.map(Self.safeCounter)
    self.operation = Self.safeOperation(operation)
    self.failureCode = Self.safeFailureCode(failureCode)
    self.recoveryAttempt = recoveryAttempt.map { min(max(0, $0), 1) }
  }

  private static func safeIdentifier(_ value: String) -> String {
    let allowed = value.unicodeScalars.allSatisfy {
      CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_")).contains($0)
    }
    return allowed && !value.isEmpty && value.count <= 128 ? value : "redacted"
  }

  private static func safeCounter(_ value: Int) -> Int {
    min(max(0, value), Int(Int32.max))
  }

  private static func safeBuildIdentity(_ value: String) -> String {
    let allowed = value.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.contains)
    return allowed && !value.isEmpty && value.count <= 128 ? value : "redacted"
  }

  private static func safeFailureCode(_ value: String?) -> String? {
    guard let value else { return nil }
    let stableCodes: Set<String> = [
      "body_too_large",
      "bounded_recovery_exhausted",
      "content_policy_unavailable",
      "contentUnavailable",
      "fragment_not_allowed",
      "fileRailUnavailable",
      "hash_mismatch",
      "highlightingUnavailable",
      "incompatibleProtocol",
      "invalid_path",
      "invalid_url",
      "load_failed",
      "malformedMessage",
      "document_unavailable",
      "navigation_denied",
      "query_not_allowed",
      "resource_unavailable",
      "resourceUnavailable",
      "renderer_failed",
      "renderer_event_rejected_incompatibleProtocolVersion",
      "renderer_event_rejected_malformedEvent",
      "renderer_event_rejected_malformedIdentity",
      "renderer_event_rejected_malformedPayload",
      "renderer_event_rejected_staleGeneration",
      "renderer_event_rejected_staleRequest",
      "renderer_event_rejected_subframeEvent",
      "renderer_event_rejected_unknownEvent",
      "renderFailed",
      "recoveryExhausted",
      "shell_readiness_timeout",
      "shell_ready_incompatible",
      "shell_ready_incompatible_build",
      "shell_ready_incompatible_protocol",
      "shell_ready_malformed",
      "shell_ready_unknown_message",
      "undeclared_resource",
      "unknown_host",
      "unknown_scheme",
      "unsupported_method",
      "workerFailed",
    ]
    return stableCodes.contains(value) ? value : "redacted"
  }

  private static func safeOperation(_ value: String?) -> String? {
    guard let value else { return nil }
    let operations: Set<String> = [
      "beginDocument", "appendItems", "completeDocument", "updateChangesPane",
      "beginFileUpdate", "appendFileUpdate", "completeFileUpdate", "activateFile",
      "updateOptions", "restoreHints", "cancelRequest", "release",
    ]
    return operations.contains(value) ? value : "redacted"
  }
}

public struct DiffRendererDiagnostics: Sendable {
  private let recorder: @Sendable (DiffRendererDiagnosticEvent) -> Void

  public init(recorder: @escaping @Sendable (DiffRendererDiagnosticEvent) -> Void = { _ in }) {
    self.recorder = recorder
  }

  public func record(_ event: DiffRendererDiagnosticEvent) {
    recorder(event)
  }
}

public enum DiffRendererEventRejectionDiagnostics {
  public static func event(
    rejection: DiffBridgeRejection,
    identity: DiffRendererIdentity,
    buildIdentity: String
  ) -> DiffRendererDiagnosticEvent {
    DiffRendererDiagnosticEvent(
      trustedEventID: "diff_renderer_event_rejected",
      trustedPaneID: identity.paneID,
      phase: .bridge,
      durationMilliseconds: 0,
      protocolVersion: DiffRendererEventProtocolVersion.current.rawValue,
      trustedBuildIdentity: buildIdentity,
      trustedRequestID: identity.requestID,
      trustedDocumentID: identity.documentID,
      generation: identity.generation,
      failureCode: "renderer_event_rejected_\(rejection.rawValue)"
    )
  }
}
