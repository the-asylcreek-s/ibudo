import Foundation
import IbudoCore

/// Flat wire records preserve the native store's strict required enums and tolerant metadata.
struct ServerActivityRecord: Decodable, Sendable {
  let id: String
  let occurredAt: String
  let category: String
  let eventType: String
  let severity: String
  let status: String
  let summary: String
  let message: String?
  let actionID: String?
  let diagnosticCode: String?
  let recovery: String?
  let durationMS: Int?
  let attentionState: String
  let context: Context
  let metadata: Metadata?
  let traceID: String?
  let spanID: String?

  func record() throws -> ActivityEventRecord {
    func required<T: RawRepresentable>(_ raw: String, as: T.Type) throws -> T
    where T.RawValue == String {
      guard let value = T(rawValue: raw) else { throw ServerServiceError.invalidResponse }
      return value
    }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    var date = formatter.date(from: occurredAt)
    if date == nil {
      formatter.formatOptions = [.withInternetDateTime]
      date = formatter.date(from: occurredAt)
    }
    guard let date else { throw ServerServiceError.invalidResponse }
    return try ActivityEventRecord(
      draft: ActivityEventDraft(
        id: id, occurredAt: date, category: required(category, as: ActivityEventCategory.self),
        eventType: eventType, severity: required(severity, as: ActivityEventSeverity.self),
        status: required(status, as: ActivityEventStatus.self), summary: summary, message: message,
        actionID: actionID.map(ActionID.init(rawValue:)), diagnosticCode: diagnosticCode,
        recovery: recovery.flatMap(RecoveryKind.init(rawValue:)), durationMS: durationMS,
        attentionState: required(attentionState, as: ActivityAttentionState.self),
        context: ActivityEventContext(
          workspaceID: context.workspaceID.map(WorkspaceID.init(rawValue:)),
          workspaceTabID: context.workspaceTabID.map(WorkspaceTabID.init(rawValue:)),
          paneID: context.paneID.map(PaneContentID.init(rawValue:)),
          paneIndexAtCreation: context.paneIndexAtCreation,
          paneKind: context.paneKind.flatMap(PaneKind.init(rawValue:)),
          paneTitle: context.paneTitle,
          cwd: context.cwd, repoPath: context.repoPath, hostAlias: context.hostAlias,
          remoteContext: context.remoteContext,
          scopeType: context.scopeType.flatMap(ActivityEventScopeType.init(rawValue:)),
          scopeID: context.scopeID),
        metadata: metadata?.values ?? [:], traceID: traceID, spanID: spanID))
  }

  struct Context: Decodable, Sendable {
    let workspaceID: String?
    let workspaceTabID: String?
    let paneID: String?
    let paneIndexAtCreation: Int?
    let paneKind: String?
    let paneTitle: String?
    let cwd: String?
    let repoPath: String?
    let hostAlias: String?
    let remoteContext: String?
    let scopeType: String?
    let scopeID: String?
  }

  struct Metadata: Decodable, Sendable {
    let values: [String: ActivityMetadataValue]
    init(from decoder: any Decoder) throws {
      values = (try? [String: Value](from: decoder))?.mapValues(\.value) ?? [:]
    }
    private struct Value: Decodable {
      let value: ActivityMetadataValue
      init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
          value = .null
        } else if let decoded = try? container.decode(Bool.self) {
          value = .bool(decoded)
        } else if let decoded = try? container.decode(Double.self) {
          value = .number(decoded)
        } else {
          value = .string(try container.decode(String.self))
        }
      }
    }
  }
}
