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

    if encodedByteCount(sanitized) > maxBytes {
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

  private func encodedByteCount(_ attributes: [String: RuntimeTraceAttributeValue]) -> Int {
    let object = attributes.mapValues(Self.jsonValue)
    let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return data?.count ?? Int.max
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
