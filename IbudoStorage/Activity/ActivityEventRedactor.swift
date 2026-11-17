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
      context: ActivityEventContext(
        workspaceID: draft.context.workspaceID, workspaceTabID: draft.context.workspaceTabID,
        paneID: draft.context.paneID, paneIndexAtCreation: draft.context.paneIndexAtCreation,
        paneKind: draft.context.paneKind,
        paneTitle: draft.context.paneTitle.map(sanitizeContext),
        cwd: draft.context.cwd.map(sanitizeContext),
        repoPath: draft.context.repoPath.map(sanitizeContext),
        hostAlias: draft.context.hostAlias.map(sanitizeContext),
        remoteContext: draft.context.remoteContext.map(sanitizeContext),
        scopeType: draft.context.scopeType, scopeID: draft.context.scopeID),
      metadata: metadata,
      traceID: draft.traceID,
      spanID: draft.spanID
    )
  }

  private func sanitizeContext(_ value: String) -> String {
    sensitiveDataRedaction.sanitizeActivityContext(value)
  }

  private func sanitizeMetadataValue(_ value: ActivityMetadataValue, for key: String)
    -> ActivityMetadataValue
  {
    if sensitiveDataRedaction.isSensitiveKey(key) {
      return .string(sensitiveDataRedaction.replacement)
    }

    guard case .string(let string) = value else { return value }
    if ["display_name", "source_name", "destination_name"].contains(key) {
      return .string(sanitizeContext(string))
    }

    return .string(sanitizeMetadataValueForString(string, limit: limits.metadataStringCharacters))
  }

  private func sanitizeMetadataValueForString(_ value: String, limit: Int) -> String {
    return sensitiveDataRedaction.sanitize(value, maxLength: limit)
  }

}
