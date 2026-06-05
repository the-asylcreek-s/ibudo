import Foundation
import IbudoDiagnostics
import XCTest

final class ExternalOperationTraceRecorderTests: XCTestCase {
  func testRecordsExternalOperationFailure() throws {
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

    let line = try XCTUnwrap(sink.lines.first)
    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
    )
    let attributes = try XCTUnwrap(object["attributes"] as? [String: Any])

    XCTAssertEqual(object["name"] as? String, "external.git.fetch")
    XCTAssertEqual(object["status"] as? String, "failed")
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "git_fetch_failed")
    XCTAssertEqual(attributes["failure.message"] as? String, "fetch failed")
  }
}

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
