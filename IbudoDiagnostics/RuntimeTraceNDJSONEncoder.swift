import Foundation

public struct RuntimeTraceNDJSONEncoder: Sendable {
  public init() {}

  public func encodeLine(_ record: RuntimeTraceSpanRecord) throws -> String {
    let formatter = makeFormatter()

    var object: [String: Any] = [
      "name": record.name,
      "category": record.category.rawValue,
      "traceId": record.context.traceID,
      "spanId": record.context.spanID,
      "startedAt": formatter.string(from: record.startedAt),
      "endedAt": formatter.string(from: record.endedAt),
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

  private func makeFormatter() -> ISO8601DateFormatter {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }

  private func eventObject(_ event: RuntimeTraceEvent) -> [String: Any] {
    [
      "name": event.name,
      "occurredAt": makeFormatter().string(from: event.occurredAt),
      "attributes": event.attributes.mapValues(RuntimeTraceRedactor.jsonValue),
    ]
  }
}
