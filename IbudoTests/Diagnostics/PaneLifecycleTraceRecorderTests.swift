import Foundation
import IbudoCore
import IbudoDiagnostics
import XCTest

final class PaneLifecycleTraceRecorderTests: XCTestCase {
  func testRecordsPaneSurfaceFailureSpan() throws {
    let sink = InMemoryTraceLineSink()
    let recorder = PaneLifecycleTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)
    )

    recorder.recordSurfaceFailed(
      paneID: "pane-1",
      paneKind: PaneKind.terminal,
      diagnosticCode: "surface_create_failed",
      message: "Surface failed"
    )

    let line = try XCTUnwrap(sink.lines.first)
    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
    )
    let attributes = try XCTUnwrap(object["attributes"] as? [String: Any])

    XCTAssertEqual(object["name"] as? String, "pane.lifecycle.surface_failed")
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "surface_create_failed")
    XCTAssertEqual(attributes["failure.message"] as? String, "Surface failed")
  }

  func testRecordsCorePaneLifecycleSpans() throws {
    let sink = InMemoryTraceLineSink()
    let recorder = PaneLifecycleTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)
    )
    let paneID: PaneContentID = "pane-1"
    let paneKind = PaneKind.terminal

    recorder.recordCreate(paneID: paneID, paneKind: paneKind)
    recorder.recordMount(paneID: paneID, paneKind: paneKind)
    recorder.recordFocus(paneID: paneID, paneKind: paneKind)
    recorder.recordClose(paneID: paneID, paneKind: paneKind)

    let expectedNames = [
      "pane.lifecycle.create",
      "pane.lifecycle.mount",
      "pane.lifecycle.focus",
      "pane.lifecycle.close",
    ]
    let entries = try sink.lines.map { line in
      try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    }

    XCTAssertEqual(entries.count, expectedNames.count)

    for (entry, expectedName) in zip(entries, expectedNames) {
      XCTAssertEqual(entry["name"] as? String, expectedName)
      XCTAssertEqual(entry["category"] as? String, "pane_lifecycle")
      XCTAssertEqual(entry["status"] as? String, "succeeded")

      let attributes = try XCTUnwrap(entry["attributes"] as? [String: Any])
      XCTAssertEqual(attributes["pane.id"] as? String, paneID.rawValue)
      XCTAssertEqual(attributes["pane.kind"] as? String, paneKind.rawValue)
    }
  }
}

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
