import Foundation
import IbudoDiagnostics
import XCTest

final class AsyncServiceTraceRecorderTests: XCTestCase {
  func testRecordsStaleResultDiscardEvent() throws {
    let sink = InMemoryTraceLineSink()
    let recorder = AsyncServiceTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue))
    let span = recorder.startServiceSpan(name: "git.status.refresh", taskID: "task-1")

    recorder.recordStaleResultDiscarded(span: span, reason: "focus_changed")
    span.finish(status: RuntimeTraceStatus.cancelled)

    let line = try XCTUnwrap(sink.lines.first)
    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
    )
    let events = try XCTUnwrap(object["events"] as? [[String: Any]])
    let event = try XCTUnwrap(events.first)
    let eventAttributes = try XCTUnwrap(event["attributes"] as? [String: Any])

    XCTAssertEqual(object["name"] as? String, "async.git.status.refresh")
    XCTAssertEqual(object["status"] as? String, "cancelled")
    XCTAssertEqual(event["name"] as? String, "async_service.stale_result_discarded")
    XCTAssertEqual(eventAttributes["reason"] as? String, "focus_changed")
  }
}

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
