import Foundation
import IbudoDiagnostics
import Testing

@Suite("RuntimeTraceNDJSONEncoderSwiftPMTests")
struct RuntimeTraceNDJSONEncoderSwiftPMTests {
  @Test
  func encodesOneSpanAsOneJSONLine() throws {
    let encoder = RuntimeTraceNDJSONEncoder()
    let record = RuntimeTraceSpanRecord(
      name: "startup.storage",
      category: .startup,
      context: RuntimeTraceContext(traceID: "trace-1", spanID: "span-1", parentSpanID: "span-0"),
      startedAt: Date(timeIntervalSince1970: 1_800_000_000),
      endedAt: Date(timeIntervalSince1970: 1_800_000_001),
      status: .failed,
      attributes: ["storage.path": .string("/tmp/server.sqlite")],
      events: [
        RuntimeTraceEvent(
          name: "storage.recovered", occurredAt: Date(timeIntervalSince1970: 1_800_000_001))
      ],
      error: RuntimeTraceError(summary: "Storage failed", detail: "migrated fresh database")
    )

    let line = try encoder.encodeLine(record)

    #expect(!line.contains("\n"))
    let object = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    #expect(object["name"] as? String == "startup.storage")
    #expect(object["category"] as? String == "startup")
    #expect(object["traceId"] as? String == "trace-1")
    #expect(object["spanId"] as? String == "span-1")
    #expect(object["parentSpanId"] as? String == "span-0")
    #expect(object["durationMs"] as? Int == 1_000)
    #expect(object["status"] as? String == "failed")
    #expect((object["attributes"] as? [String: Any]) != nil)
    #expect((object["events"] as? [[String: Any]]) != nil)
    #expect((object["error"] as? [String: Any]) != nil)
  }
}
