import Foundation
import IbudoDiagnostics
import Testing

@Suite("RuntimeTraceRedactorSwiftPMTests")
struct RuntimeTraceRedactorSwiftPMTests {
  @Test
  func redactsSecretLikeKeysAndAuthorizationValues() throws {
    let redactor = RuntimeTraceRedactor()
    let record = span(
      attributes: [
        "api_key": .string("abc123"),
        "authorization": .string("Bearer secret-token"),
        "safe": .string("visible"),
      ]
    )

    let sanitized = try redactor.sanitize(record)

    #expect(sanitized.attributes["api_key"] == .string("[REDACTED]"))
    #expect(sanitized.attributes["authorization"] == .string("[REDACTED]"))
    #expect(sanitized.attributes["safe"] == .string("visible"))
  }

  @Test
  func truncatesLongStringsAndEvents() throws {
    let redactor = RuntimeTraceRedactor(
      limits: RuntimeTraceRedactionLimits(
        stringValueMaxLength: 8,
        attributeJSONMaxBytes: 128,
        eventAttributeJSONMaxBytes: 128,
        eventCountLimit: 1
      )
    )
    let record = span(
      attributes: ["message": .string("abcdefghijklmnop")],
      events: [
        RuntimeTraceEvent(name: "one"),
        RuntimeTraceEvent(name: "two"),
      ]
    )

    let sanitized = try redactor.sanitize(record)

    #expect(sanitized.attributes["message"] == .string("abcdefgh..."))
    #expect(sanitized.events.map(\.name) == ["one"])
    #expect(sanitized.attributes["trace.events_dropped"] == .number(1))
  }

  @Test
  func boundsOversizedAttributeMaps() throws {
    let redactor = RuntimeTraceRedactor(
      limits: RuntimeTraceRedactionLimits(
        stringValueMaxLength: 2_000,
        attributeJSONMaxBytes: 48,
        eventAttributeJSONMaxBytes: 48,
        eventCountLimit: 64
      )
    )
    let record = span(attributes: ["large": .string(String(repeating: "x", count: 500))])

    let sanitized = try redactor.sanitize(record)

    #expect(sanitized.attributes["trace.attributes_truncated"] == .bool(true))
  }

  @Test
  func attributeSizeLimitMatchesSerializedBytesAtTheBoundary() throws {
    let samples: [[String: RuntimeTraceAttributeValue]] = [
      [:],
      ["path": .string("/Users/a/b/c"), "n": .number(0.1), "ok": .bool(true), "none": .null],
      ["text": .string("tab\there \"quoted\" \u{1}ctl é 日本 😀"), "big": .number(1.7976931348623157e308)],
      ["a": .string(String(repeating: "/", count: 40)), "b": .number(-12_345.678)],
    ]
    for attributes in samples {
      let exact = try JSONSerialization.data(
        withJSONObject: attributes.mapValues(RuntimeTraceRedactor.jsonValue),
        options: [.sortedKeys]
      ).count
      for limit in max(2, exact - 3)...(exact + 3) {
        let redactor = RuntimeTraceRedactor(
          limits: RuntimeTraceRedactionLimits(
            stringValueMaxLength: 2_000, attributeJSONMaxBytes: limit,
            eventAttributeJSONMaxBytes: limit, eventCountLimit: 64))
        let sanitized = try redactor.sanitize(span(attributes: attributes))
        #expect(
          (sanitized.attributes["trace.attributes_truncated"] != nil) == (exact > limit),
          "exact \(exact) limit \(limit)")
      }
    }
  }

  @Test
  func redactsAuthorizationInErrorText() throws {
    let redactor = RuntimeTraceRedactor()
    let record = span(
      attributes: ["ok": .string("true")],
      error: RuntimeTraceError(
        summary: "Bearer secret-token rejected",
        detail: "Basic secret credentials invalid"
      )
    )

    let sanitized = try redactor.sanitize(record)
    #expect(sanitized.error?.summary == "[REDACTED]")
    #expect(sanitized.error?.detail == "[REDACTED]")
  }

  @Test
  func truncatesAndRedactsOversizedErrorDetail() throws {
    let redactor = RuntimeTraceRedactor(
      limits: RuntimeTraceRedactionLimits(
        stringValueMaxLength: 6,
        attributeJSONMaxBytes: 256,
        eventAttributeJSONMaxBytes: 256,
        eventCountLimit: 64
      )
    )
    let record = span(
      attributes: [:],
      error: RuntimeTraceError(
        summary: "summary",
        detail: "Bearer abc123456789 Basic secret"
      )
    )

    let sanitized = try redactor.sanitize(record)
    let sanitizedDetail = try #require(sanitized.error?.detail)

    #expect(sanitizedDetail == "[REDAC...")
    #expect(!sanitizedDetail.contains("Bearer"))
    #expect(!sanitizedDetail.contains("Basic"))
  }

  @Test
  func redactsCamelCaseSecretLikeKeys() throws {
    let redactor = RuntimeTraceRedactor()
    let record = span(
      attributes: [
        "apiKey": .string("abc123"),
        "privateKey": .string("def456"),
      ]
    )

    let sanitized = try redactor.sanitize(record)

    #expect(sanitized.attributes["apiKey"] == .string("[REDACTED]"))
    #expect(sanitized.attributes["privateKey"] == .string("[REDACTED]"))
  }

  @Test
  func truncatesLongEventNames() throws {
    let redactor = RuntimeTraceRedactor(
      limits: RuntimeTraceRedactionLimits(
        stringValueMaxLength: 8,
        attributeJSONMaxBytes: 512,
        eventAttributeJSONMaxBytes: 128,
        eventCountLimit: 1
      )
    )
    let record = span(
      attributes: [:],
      events: [
        RuntimeTraceEvent(name: "averyverylongeventname")
      ]
    )

    let sanitized = try redactor.sanitize(record)

    #expect(sanitized.events.map(\.name) == ["averyver..."])
  }

  private func span(
    attributes: [String: RuntimeTraceAttributeValue],
    events: [RuntimeTraceEvent] = [],
    error: RuntimeTraceError? = nil
  ) -> RuntimeTraceSpanRecord {
    RuntimeTraceSpanRecord(
      name: "action.dispatch",
      category: .action,
      context: RuntimeTraceContext(traceID: "trace-1", spanID: "span-1"),
      startedAt: Date(timeIntervalSince1970: 1_800_000_000),
      endedAt: Date(timeIntervalSince1970: 1_800_000_001),
      status: .succeeded,
      attributes: attributes,
      events: events,
      error: error
    )
  }
}
