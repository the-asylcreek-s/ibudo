import Foundation
import IbudoCore

public struct RuntimeTraceNDJSONEncoder: Sendable {
  public init() {}

  public func encodeLine(_ record: RuntimeTraceSpanRecord) throws -> String {

    var object: [String: Any] = [
      "name": record.name,
      "category": record.category.rawValue,
      "traceId": record.context.traceID,
      "spanId": record.context.spanID,
      "startedAt": ISO8601Timestamp.string(from: record.startedAt),
      "endedAt": ISO8601Timestamp.string(from: record.endedAt),
      "durationMs": record.durationMS,
      "status": record.status.rawValue,
      "attributes": record.attributes.mapValues(RuntimeTraceRedactor.jsonValue),
      "events": record.events.map(eventObject),
    ]
    if let parentSpanID = record.context.parentSpanID {
      object["parentSpanId"] = parentSpanID
    }
    if let error = record.error {
      let detail: Any = error.detail ?? NSNull()
      object["error"] = ["summary": error.summary, "detail": detail]
    }

    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return String(decoding: data, as: UTF8.self)
  }

  private func eventObject(_ event: RuntimeTraceEvent) -> [String: Any] {
    [
      "name": event.name,
      "occurredAt": ISO8601Timestamp.string(from: event.occurredAt),
      "attributes": event.attributes.mapValues(RuntimeTraceRedactor.jsonValue),
    ]
  }
}
