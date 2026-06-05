import IbudoDiagnostics
import XCTest

final class RuntimeTraceRedactorTests: XCTestCase {
  func testRedactsSecretLikeKeysAndAuthorizationValues() throws {
    let redactor = RuntimeTraceRedactor()
    let record = span(
      attributes: [
        "api_key": .string("abc123"),
        "authorization": .string("Bearer secret-token"),
        "safe": .string("visible"),
      ]
    )

    let sanitized = try redactor.sanitize(record)

    XCTAssertEqual(sanitized.attributes["api_key"], .string("[REDACTED]"))
    XCTAssertEqual(sanitized.attributes["authorization"], .string("[REDACTED]"))
    XCTAssertEqual(sanitized.attributes["safe"], .string("visible"))
  }

  func testTruncatesLongStringsAndEvents() throws {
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

    XCTAssertEqual(sanitized.attributes["message"], .string("abcdefgh..."))
    XCTAssertEqual(sanitized.events.map(\.name), ["one"])
    XCTAssertEqual(sanitized.attributes["trace.events_dropped"], .number(1))
  }

  func testBoundsOversizedAttributeMaps() throws {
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

    XCTAssertEqual(sanitized.attributes["trace.attributes_truncated"], .bool(true))
  }

  func testRedactsAuthorizationInErrorText() throws {
    let redactor = RuntimeTraceRedactor()
    let record = span(
      attributes: ["ok": .string("true")],
      error: RuntimeTraceError(
        summary: "Bearer secret-token rejected",
        detail: "Basic secret credentials invalid"
      )
    )

    let sanitized = try redactor.sanitize(record)
    XCTAssertEqual(sanitized.error?.summary, "[REDACTED]")
    XCTAssertEqual(sanitized.error?.detail, "[REDACTED]")
  }

  func testTruncatesAndRedactsOversizedErrorDetail() throws {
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
    let sanitizedDetail = try XCTUnwrap(sanitized.error?.detail)

    XCTAssertEqual(sanitizedDetail, "[REDAC...")
    XCTAssertFalse(sanitizedDetail.contains("Bearer"))
    XCTAssertFalse(sanitizedDetail.contains("Basic"))
  }

  func testRedactsCamelCaseSecretLikeKeys() throws {
    let redactor = RuntimeTraceRedactor()
    let record = span(
      attributes: [
        "apiKey": .string("abc123"),
        "privateKey": .string("def456"),
      ]
    )

    let sanitized = try redactor.sanitize(record)

    XCTAssertEqual(sanitized.attributes["apiKey"], .string("[REDACTED]"))
    XCTAssertEqual(sanitized.attributes["privateKey"], .string("[REDACTED]"))
  }

  func testTruncatesLongEventNames() throws {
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
        RuntimeTraceEvent(name: "averyverylongeventname"),
      ]
    )

    let sanitized = try redactor.sanitize(record)

    XCTAssertEqual(sanitized.events.map(\.name), ["averyver..."])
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
