import IbudoCore
import IbudoDiagnostics
import XCTest

final class RuntimeTraceContractTests: XCTestCase {
  func testTraceContextStoresParentChildIdentity() {
    let context = RuntimeTraceContext(
      traceID: "trace-1",
      spanID: "span-2",
      parentSpanID: "span-1"
    )

    XCTAssertEqual(context.traceID, "trace-1")
    XCTAssertEqual(context.spanID, "span-2")
    XCTAssertEqual(context.parentSpanID, "span-1")
  }

  func testSpanRecordStoresTimingStatusAttributesAndEvents() {
    let started = Date(timeIntervalSince1970: 1_800_000_000)
    let ended = Date(timeIntervalSince1970: 1_800_000_001.25)
    let record = RuntimeTraceSpanRecord(
      name: "action.dispatch",
      category: .action,
      context: RuntimeTraceContext(traceID: "trace-1", spanID: "span-1"),
      startedAt: started,
      endedAt: ended,
      status: .failed,
      attributes: [
        "action.id": .string("terminal.clear"),
        "duration.expected": .number(1),
        "has.context": .bool(true),
      ],
      events: [
        RuntimeTraceEvent(
          name: "activity_event.append.failed",
          occurredAt: ended,
          attributes: ["diagnostic_code": .string("activity_event_append_failed")]
        )
      ],
      error: RuntimeTraceError(summary: "Dispatch failed", detail: "No focused pane")
    )

    XCTAssertEqual(record.name, "action.dispatch")
    XCTAssertEqual(record.category, .action)
    XCTAssertEqual(record.durationMS, 1_250)
    XCTAssertEqual(record.status, .failed)
    XCTAssertEqual(record.events.first?.name, "activity_event.append.failed")
    XCTAssertEqual(record.error?.summary, "Dispatch failed")
  }

  func testDefaultLimitsMatchRuntimeTracePolicy() {
    XCTAssertEqual(RuntimeTraceWriterLimits.default.activeFileMaxBytes, 8 * 1_024 * 1_024)
    XCTAssertEqual(RuntimeTraceWriterLimits.default.pendingLineLimit, 1_024)
    XCTAssertEqual(RuntimeTraceWriterLimits.default.rotatedFileHardLimit, 16)
    XCTAssertEqual(RuntimeTraceRedactionLimits.default.attributeJSONMaxBytes, 16 * 1_024)
    XCTAssertEqual(RuntimeTraceRedactionLimits.default.eventCountLimit, 64)
  }

  func testIDGeneratorProducesDistinctCompactIdentifiers() {
    let generator = RuntimeTraceIDGenerator()

    let first = generator.makeTraceID()
    let second = generator.makeTraceID()
    let span = generator.makeSpanID()

    XCTAssertNotEqual(first, second)
    XCTAssertFalse(first.isEmpty)
    XCTAssertFalse(span.isEmpty)
    XCTAssertFalse(first.contains(" "))
    XCTAssertFalse(span.contains(" "))
  }
}
