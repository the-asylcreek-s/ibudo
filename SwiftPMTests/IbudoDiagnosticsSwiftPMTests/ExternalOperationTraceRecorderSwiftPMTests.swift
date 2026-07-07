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

  @Test
  func additionalAttributesCannotOverwriteReservedFailureAttributes() throws {
    let sink = InMemoryTraceLineSink()
    let recorder = ExternalOperationTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue))

    recorder.recordFailure(
      operation: "git.fetch",
      category: ExternalOperationTraceRecorder.OperationCategory.git,
      scopeID: "repo",
      diagnosticCode: "git_fetch_failed",
      message: "fetch failed",
      additionalAttributes: [
        "operation.scope_id": .string("overwritten"),
        "diagnostic.code": .string("overwritten"),
        "failure.message": .string("overwritten"),
        "git.error_code": .string("command_failed"),
      ]
    )

    let line = try #require(sink.lines.first)
    let object = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    let attributes = try #require(object["attributes"] as? [String: Any])

    #expect(attributes["operation.scope_id"] as? String == "repo")
    #expect(attributes["diagnostic.code"] as? String == "git_fetch_failed")
    #expect(attributes["failure.message"] as? String == "fetch failed")
    #expect(attributes["git.error_code"] as? String == "command_failed")
  }
}

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
