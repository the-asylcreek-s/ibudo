import Foundation

/// Human-facing persisted activity, excluding context identities and raw metadata.
public struct ActivityHistoryEntry: Identifiable, Equatable, Sendable {
  public let id: String
  public let occurredAt: Date
  public let category: ActivityEventCategory
  public let status: ActivityEventStatus
  public let summary: String
  public let message: String?
  public let diagnosticCode: String?
  public let recovery: RecoveryKind?
  public let durationMS: Int?
  public let eventType: String
  public let action: String?

  public init(record: ActivityEventRecord) {
    let draft = record.draft
    let redaction = SensitiveDataRedaction()
    func text(_ value: String, limit: Int) -> String {
      redaction.sanitizeNotificationText(value, maxLength: limit)
    }
    id = draft.id
    occurredAt = draft.occurredAt
    category = draft.category
    status = draft.status
    summary = text(draft.summary, limit: 200)
    message = draft.message.map { text($0, limit: 2_000) }
    diagnosticCode = draft.diagnosticCode.map { text($0, limit: 160) }
    recovery = draft.recovery
    durationMS = draft.durationMS.map { max(0, $0) }
    eventType = text(draft.eventType, limit: 160)
    action = draft.actionID.map { text($0.rawValue, limit: 160) }
  }
}
