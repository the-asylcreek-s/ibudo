import Foundation
import IbudoCore

/// Flat wire records preserve the native store's strict required enums and tolerant metadata.
struct ServerActivityRecord: Codable, Sendable {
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

  init(draft: ActivityEventDraft, metadata: Metadata) {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    id = draft.id
    occurredAt = formatter.string(from: draft.occurredAt)
    category = draft.category.rawValue
    eventType = draft.eventType
    severity = draft.severity.rawValue
    status = draft.status.rawValue
    summary = draft.summary
    message = draft.message
    actionID = draft.actionID?.rawValue
    diagnosticCode = draft.diagnosticCode
    recovery = draft.recovery?.rawValue
    durationMS = draft.durationMS
    attentionState = draft.attentionState.rawValue
    context = Context(draft.context)
    self.metadata = metadata
    traceID = draft.traceID
    spanID = draft.spanID
  }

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
          paneKind: context.paneKind.flatMap(PaneKind.init(persistedRawValue:)),
          paneTitle: context.paneTitle,
          cwd: context.cwd, repoPath: context.repoPath, hostAlias: context.hostAlias,
          remoteContext: context.remoteContext,
          scopeType: context.scopeType.flatMap(ActivityEventScopeType.init(rawValue:)),
          scopeID: context.scopeID),
        metadata: metadata?.values ?? [:], traceID: traceID, spanID: spanID))
  }

  struct Context: Codable, Sendable {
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

    init(_ context: ActivityEventContext) {
      workspaceID = context.workspaceID?.rawValue
      workspaceTabID = context.workspaceTabID?.rawValue
      paneID = context.paneID?.rawValue
      paneIndexAtCreation = context.paneIndexAtCreation
      paneKind = context.paneKind?.rawValue
      paneTitle = context.paneTitle
      cwd = context.cwd
      repoPath = context.repoPath
      hostAlias = context.hostAlias
      remoteContext = context.remoteContext
      scopeType = context.scopeType?.rawValue
      scopeID = context.scopeID
    }
  }

  struct Metadata: Codable, Sendable {
    let values: [String: ActivityMetadataValue]
    init(_ values: [String: ActivityMetadataValue], byteLimit: Int) throws {
      let encoder = JSONEncoder()
      encoder.outputFormatting = .withoutEscapingSlashes
      let data = try encoder.encode(values.mapValues(Value.init(value:)))
      self.values = data.count <= byteLimit ? values : [:]
    }

    func encode(to encoder: any Encoder) throws {
      try values.mapValues(Value.init(value:)).encode(to: encoder)
    }

    init(from decoder: any Decoder) throws {
      values = (try? [String: Value](from: decoder))?.mapValues(\.value) ?? [:]
    }
    private struct Value: Codable {
      let value: ActivityMetadataValue

      init(value: ActivityMetadataValue) { self.value = value }

      func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch value {
        case .null: try container.encodeNil()
        case .bool(let flag): try container.encode(flag)
        case .number(let number) where number.isFinite: try container.encode(number)
        case .number: try container.encodeNil()
        case .string(let text): try container.encode(text)
        }
      }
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
