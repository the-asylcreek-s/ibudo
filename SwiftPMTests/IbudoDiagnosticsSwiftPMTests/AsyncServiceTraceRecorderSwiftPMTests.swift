import Foundation
import IbudoDiagnostics
import Testing

@Suite("AsyncServiceTraceRecorderSwiftPMTests")
struct AsyncServiceTraceRecorderSwiftPMTests {
  @Test
  func recordsStaleResultDiscardEvent() throws {
    let sink = InMemoryTraceLineSink()
    let recorder = AsyncServiceTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue))
    let span = recorder.startServiceSpan(name: "git.status.refresh", taskID: "task-1")

    recorder.recordStaleResultDiscarded(span: span, reason: "focus_changed")
    span.finish(status: RuntimeTraceStatus.cancelled)

    let line = try #require(sink.lines.first)
    let object = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    let events = try #require(object["events"] as? [[String: Any]])
    let event = try #require(events.first)
    let eventAttributes = try #require(event["attributes"] as? [String: Any])

    #expect(object["name"] as? String == "async.git.status.refresh")
    #expect(object["status"] as? String == "cancelled")
    #expect(event["name"] as? String == "async_service.stale_result_discarded")
    #expect(eventAttributes["reason"] as? String == "focus_changed")
  }
}

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
