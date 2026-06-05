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
  private static let secretMetadataKeyMarkers: Set<String> = Set(
    [
    "token",
    "secret",
    "password",
    "authorization",
    "api_key",
    "private_key",
    "credential",
    "apikey",
    "privatekey"
    ].map { normalizeMetadataKey($0) }
  )
  private static let authorizationPattern =
    #"(?i)(Authorization:\s*)(Bearer|Basic)\s+[A-Za-z0-9._~+\/=-]+"#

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
    let sanitizedSummary = sanitizeAuthorizationSubstrings(draft.summary)

    return ActivityEventDraft(
      id: draft.id,
      occurredAt: draft.occurredAt,
      category: draft.category,
      eventType: draft.eventType,
      severity: draft.severity,
      status: draft.status,
      summary: truncate(sanitizedSummary, limit: limits.summaryCharacters),
      message: draft.message.map {
        sanitizeAndTruncate($0, limit: limits.messageCharacters)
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

  private func sanitizeMetadataValue(_ value: ActivityMetadataValue, for key: String) -> ActivityMetadataValue {
    if Self.isSecretMetadataKey(key) {
      return .string("[redacted]")
    }

    guard case let .string(string) = value else { return value }

    let redacted = sanitizeAuthorizationSubstrings(string)
    return .string(truncate(redacted, limit: limits.metadataStringCharacters))
  }

  private static func isSecretMetadataKey(_ key: String) -> Bool {
    let normalizedKey = normalizeMetadataKey(key)
    return secretMetadataKeyMarkers.contains { normalizedKey.contains($0) }
  }

  private func sanitizeAuthorizationSubstrings(_ value: String) -> String {
    guard let regex = try? NSRegularExpression(pattern: Self.authorizationPattern, options: []) else {
      return value
    }

    let range = NSRange(value.startIndex..., in: value)
    return regex.stringByReplacingMatches(
      in: value,
      options: [],
      range: range,
      withTemplate: "$1[redacted]"
    )
  }

  private func truncate(_ value: String, limit: Int) -> String {
    let clampedLimit = max(limit, 0)
    guard value.count > clampedLimit else { return value }
    return String(value.prefix(clampedLimit))
  }

  private func sanitizeAndTruncate(_ value: String, limit: Int) -> String {
    let sanitized = sanitizeAuthorizationSubstrings(value)
    return truncate(sanitized, limit: limit)
  }

  private static func normalizeMetadataKey(_ key: String) -> String {
    key.lowercased().filter { !$0.isWhitespace && $0 != "_" && $0 != "-" }
  }
}
