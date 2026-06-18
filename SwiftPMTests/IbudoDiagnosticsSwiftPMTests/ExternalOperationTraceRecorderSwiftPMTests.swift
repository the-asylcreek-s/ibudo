import Foundation
import IbudoDiagnostics
import Testing

@Suite("ExternalOperationTraceRecorderSwiftPMTests")
struct ExternalOperationTraceRecorderSwiftPMTests {
  @Test
  func recordsExternalOperationFailure() throws {
    let sink = InMemoryTraceLineSink()
    let recorder = ExternalOperationTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue))

    recorder.recordFailure(
      operation: "git.fetch",
      category: ExternalOperationTraceRecorder.OperationCategory.git,
      scopeID: "/Users/asyl/Documents/ibudo",
      diagnosticCode: "git_fetch_failed",
      message: "fetch failed"
    )

    let line = try #require(sink.lines.first)
    let object = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    let attributes = try #require(object["attributes"] as? [String: Any])

    #expect(object["name"] as? String == "external.git.fetch")
    #expect(object["status"] as? String == "failed")
    #expect(attributes["diagnostic.code"] as? String == "git_fetch_failed")
    #expect(attributes["failure.message"] as? String == "fetch failed")
  }
}

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
