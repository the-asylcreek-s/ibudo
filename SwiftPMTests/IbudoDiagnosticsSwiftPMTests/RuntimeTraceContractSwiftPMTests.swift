import Foundation
import IbudoCore
import IbudoDiagnostics
import Testing

@Suite("RuntimeTraceContractSwiftPMTests")
struct RuntimeTraceContractSwiftPMTests {
  @Test
  func traceContextStoresParentChildIdentity() {
    let context = RuntimeTraceContext(
      traceID: "trace-1",
      spanID: "span-2",
      parentSpanID: "span-1"
    )

    #expect(context.traceID == "trace-1")
    #expect(context.spanID == "span-2")
    #expect(context.parentSpanID == "span-1")
  }

  @Test
  func spanRecordStoresTimingStatusAttributesAndEvents() {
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

    #expect(record.name == "action.dispatch")
    #expect(record.category == .action)
    #expect(record.durationMS == 1_250)
    #expect(record.status == .failed)
    #expect(record.events.first?.name == "activity_event.append.failed")
    #expect(record.error?.summary == "Dispatch failed")
  }

  @Test
  func defaultLimitsMatchRuntimeTracePolicy() {
    #expect(RuntimeTraceWriterLimits.default.activeFileMaxBytes == 8 * 1_024 * 1_024)
    #expect(RuntimeTraceWriterLimits.default.pendingLineLimit == 1_024)
    #expect(RuntimeTraceWriterLimits.default.rotatedFileHardLimit == 16)
    #expect(RuntimeTraceRedactionLimits.default.attributeJSONMaxBytes == 16 * 1_024)
    #expect(RuntimeTraceRedactionLimits.default.eventCountLimit == 64)
  }

  @Test
  func idGeneratorProducesDistinctCompactIdentifiers() {
    let generator = RuntimeTraceIDGenerator()

    let first = generator.makeTraceID()
    let second = generator.makeTraceID()
    let span = generator.makeSpanID()

    #expect(first != second)
    #expect(!first.isEmpty)
    #expect(!span.isEmpty)
    #expect(!first.contains(" "))
    #expect(!span.contains(" "))
  }
}
