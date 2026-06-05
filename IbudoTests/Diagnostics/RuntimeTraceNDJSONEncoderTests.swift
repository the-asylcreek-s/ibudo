import IbudoDiagnostics
import XCTest

final class RuntimeTraceNDJSONEncoderTests: XCTestCase {
  func testEncodesOneSpanAsOneJSONLine() throws {
    let encoder = RuntimeTraceNDJSONEncoder()
    let record = RuntimeTraceSpanRecord(
      name: "startup.storage",
      category: .startup,
      context: RuntimeTraceContext(traceID: "trace-1", spanID: "span-1", parentSpanID: "span-0"),
      startedAt: Date(timeIntervalSince1970: 1_800_000_000),
      endedAt: Date(timeIntervalSince1970: 1_800_000_001),
      status: .failed,
      attributes: ["storage.path": .string("/tmp/ibudo.sqlite")],
      events: [
        RuntimeTraceEvent(
          name: "storage.recovered", occurredAt: Date(timeIntervalSince1970: 1_800_000_001))
      ],
      error: RuntimeTraceError(summary: "Storage failed", detail: "migrated fresh database")
    )

    let line = try encoder.encodeLine(record)

    XCTAssertFalse(line.contains("\n"))
    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
    )
    XCTAssertEqual(object["name"] as? String, "startup.storage")
    XCTAssertEqual(object["category"] as? String, "startup")
    XCTAssertEqual(object["traceId"] as? String, "trace-1")
    XCTAssertEqual(object["spanId"] as? String, "span-1")
    XCTAssertEqual(object["parentSpanId"] as? String, "span-0")
    XCTAssertEqual(object["durationMs"] as? Int, 1_000)
    XCTAssertEqual(object["status"] as? String, "failed")
    XCTAssertNotNil(object["attributes"] as? [String: Any])
    XCTAssertNotNil(object["events"] as? [[String: Any]])
    XCTAssertNotNil(object["error"] as? [String: Any])
  }
}
