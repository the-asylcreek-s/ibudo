import Foundation
import IbudoCore
import IbudoDiagnostics
import Testing

@Suite("PaneLifecycleTraceRecorderSwiftPMTests")
struct PaneLifecycleTraceRecorderSwiftPMTests {
  @Test
  func recordsPaneSurfaceFailureSpan() throws {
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

    let line = try #require(sink.lines.first)
    let object = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    let attributes = try #require(object["attributes"] as? [String: Any])

    #expect(object["name"] as? String == "pane.lifecycle.surface_failed")
    #expect(attributes["diagnostic.code"] as? String == "surface_create_failed")
    #expect(attributes["failure.message"] as? String == "Surface failed")
  }

  @Test
  func recordsCorePaneLifecycleSpans() throws {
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
      try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    }

    #expect(entries.count == expectedNames.count)

    for (entry, expectedName) in zip(entries, expectedNames) {
      #expect(entry["name"] as? String == expectedName)
      #expect(entry["category"] as? String == "pane_lifecycle")
      #expect(entry["status"] as? String == "succeeded")

      let attributes = try #require(entry["attributes"] as? [String: Any])
      #expect(attributes["pane.id"] as? String == paneID.rawValue)
      #expect(attributes["pane.kind"] as? String == paneKind.rawValue)
    }
  }
}

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
