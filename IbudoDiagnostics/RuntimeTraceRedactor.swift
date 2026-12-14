import Foundation
import IbudoCore

public struct RuntimeTraceRedactor: Sendable {
  private let limits: RuntimeTraceRedactionLimits
  private let sensitiveDataRedaction = SensitiveDataRedaction(replacement: "[REDACTED]")

  public init(limits: RuntimeTraceRedactionLimits = .default) {
    self.limits = limits
  }

  public func sanitize(_ record: RuntimeTraceSpanRecord) throws -> RuntimeTraceSpanRecord {
    var attributes = sanitizedAttributes(record.attributes, maxBytes: limits.attributeJSONMaxBytes)
    let events = record.events.prefix(limits.eventCountLimit).map {
      RuntimeTraceEvent(
        name: truncate($0.name),
        occurredAt: $0.occurredAt,
        attributes: sanitizedAttributes($0.attributes, maxBytes: limits.eventAttributeJSONMaxBytes)
      )
    }
    let droppedEvents = record.events.count - events.count
    if droppedEvents > 0 {
      attributes["trace.events_dropped"] = .number(Double(droppedEvents))
    }

    return RuntimeTraceSpanRecord(
      name: truncate(record.name),
      category: record.category,
      context: record.context,
      startedAt: record.startedAt,
      endedAt: record.endedAt,
      status: record.status,
      attributes: attributes,
      events: events,
      error: record.error.map {
        RuntimeTraceError(
          summary: redactAuthorizationText(truncate($0.summary)),
          detail: $0.detail.map(sanitizeErrorText)
        )
      }
    )
  }

  private func sanitizedAttributes(
    _ attributes: [String: RuntimeTraceAttributeValue],
    maxBytes: Int
  ) -> [String: RuntimeTraceAttributeValue] {
    var sanitized = attributes.reduce(into: [String: RuntimeTraceAttributeValue]()) { result, pair in
      result[pair.key] = sanitizedValue(pair.value, key: pair.key)
    }

    if exceedsEncodedLimit(sanitized, maxBytes: maxBytes) {
      sanitized = ["trace.attributes_truncated": .bool(true)]
    }

    return sanitized
  }

  private func sanitizedValue(_ value: RuntimeTraceAttributeValue, key: String) -> RuntimeTraceAttributeValue {
    if isSecretKey(key) {
      return .string("[REDACTED]")
    }

    switch value {
    case .string(let string):
      return .string(redactAuthorizationText(truncate(string)))
    case .number, .bool, .null:
      return value
    }
  }

  private func isSecretKey(_ key: String) -> Bool {
    sensitiveDataRedaction.isSensitiveKey(key)
  }

  private func redactAuthorizationText(_ string: String) -> String {
    sensitiveDataRedaction.sanitizeAuthorizationSubstrings(string)
  }

  private func sanitizeErrorText(_ string: String) -> String {
    truncate(redactAuthorizationText(string))
  }

  private func truncate(_ string: String) -> String {
    guard string.count > limits.stringValueMaxLength else { return string }
    return String(string.prefix(limits.stringValueMaxLength)) + "..."
  }

  /// True when the attributes' JSON would be larger than `maxBytes` (or cannot be encoded).
  /// Byte bounds settle almost every set; only one near the limit is actually serialized.
  private func exceedsEncodedLimit(
    _ attributes: [String: RuntimeTraceAttributeValue], maxBytes: Int
  ) -> Bool {
    // JSON escaping turns one UTF-8 byte into at most six (`\u00XX`); a double prints in at most 24.
    var lower = 2
    var upper = 2
    for (key, value) in attributes {
      let keyBytes = key.utf8.count
      lower += keyBytes + 3
      upper += keyBytes * 6 + 4
      switch value {
      case .string(let string):
        let bytes = string.utf8.count
        lower += bytes + 2
        upper += bytes * 6 + 2
      case .number(let number):
        guard number.isFinite else { return true }
        lower += 1
        upper += 24
      case .bool:
        lower += 4
        upper += 5
      case .null:
        lower += 4
        upper += 4
      }
    }
    if upper <= maxBytes { return false }
    if lower > maxBytes { return true }
    let object = attributes.mapValues(Self.jsonValue)
    let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return (data?.count ?? Int.max) > maxBytes
  }

  public static func jsonValue(_ value: RuntimeTraceAttributeValue) -> Any {
    switch value {
    case .string(let string):
      return string
    case .number(let number):
      return number
    case .bool(let bool):
      return bool
    case .null:
      return NSNull()
    }
  }
}
