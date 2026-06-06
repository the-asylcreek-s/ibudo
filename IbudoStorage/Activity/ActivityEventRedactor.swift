import Foundation
import IbudoCore

public struct ActivityEventRedactionLimits: Equatable, Sendable {
  public let summaryCharacters: Int
  public let messageCharacters: Int
  public let metadataStringCharacters: Int
  public let metadataJSONBytes: Int

  public static let `default` = ActivityEventRedactionLimits(
    summaryCharacters: 200,
    messageCharacters: 2000,
    metadataStringCharacters: 2000,
    metadataJSONBytes: 16 * 1024
  )

  public init(
    summaryCharacters: Int,
    messageCharacters: Int,
    metadataStringCharacters: Int,
    metadataJSONBytes: Int
  ) {
    self.summaryCharacters = summaryCharacters
    self.messageCharacters = messageCharacters
    self.metadataStringCharacters = metadataStringCharacters
    self.metadataJSONBytes = metadataJSONBytes
  }
}

public struct ActivityEventRedactor: Sendable {
  private let sensitiveDataRedaction = SensitiveDataRedaction(replacement: "[redacted]")

  public let limits: ActivityEventRedactionLimits

  public init(limits: ActivityEventRedactionLimits = .default) {
    self.limits = limits
  }

  public func sanitize(_ draft: ActivityEventDraft) throws -> ActivityEventDraft {
    let metadata = Dictionary(
      uniqueKeysWithValues: draft.metadata.map { key, value in
        let sanitizedValue = sanitizeMetadataValue(value, for: key)
        return (key, sanitizedValue)
      }
    )
    let sanitizedSummary = sanitizeMetadataValueForString(
      draft.summary, limit: limits.summaryCharacters)

    return ActivityEventDraft(
      id: draft.id,
      occurredAt: draft.occurredAt,
      category: draft.category,
      eventType: draft.eventType,
      severity: draft.severity,
      status: draft.status,
      summary: sanitizedSummary,
      message: draft.message.map {
        sanitizeMetadataValueForString($0, limit: limits.messageCharacters)
      },
      actionID: draft.actionID,
      diagnosticCode: draft.diagnosticCode,
      recovery: draft.recovery,
      durationMS: draft.durationMS,
      attentionState: draft.attentionState,
      context: draft.context,
      metadata: metadata,
      traceID: draft.traceID,
      spanID: draft.spanID
    )
  }

  private func sanitizeMetadataValue(_ value: ActivityMetadataValue, for key: String)
    -> ActivityMetadataValue
  {
    if sensitiveDataRedaction.isSensitiveKey(key) {
      return .string(sensitiveDataRedaction.replacement)
    }

    guard case .string(let string) = value else { return value }

    return .string(sanitizeMetadataValueForString(string, limit: limits.metadataStringCharacters))
  }

  private func sanitizeMetadataValueForString(_ value: String, limit: Int) -> String {
    return sensitiveDataRedaction.sanitize(value, maxLength: limit)
  }

}
