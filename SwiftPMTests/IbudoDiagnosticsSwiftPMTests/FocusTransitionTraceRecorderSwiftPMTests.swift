import Foundation
import IbudoDiagnostics
import Testing

@Suite("FocusTransitionTraceRecorderSwiftPMTests")
struct FocusTransitionTraceRecorderSwiftPMTests {
  @Test
  func recordsCoreFocusTransitionSpans() throws {
    let sink = FocusTransitionTraceLineSink()
    let recorder = FocusTransitionTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)
    )
    let attributes: [String: RuntimeTraceAttributeValue] = [
      "focus.reason": .string("command_palette_opened"),
      "focus.owner.current": .string("terminal"),
      "focus.owner.captured": .string("terminal"),
      "focus.owner.restored": .null,
      "window.id": .string("main-window"),
      "appkit.first_responder.class": .string("GhosttySurfaceView"),
      "appkit.first_responder.is_text_input": .bool(false),
      "appkit.first_responder.has_marked_text": .bool(false),
      "pane.focused.id": .string("pane-1"),
      "pane.focused.kind": .string("terminal"),
      "pane.last_terminal_like.id": .string("pane-1"),
      "terminal_runtime.focused_pane.id": .string("pane-1"),
      "route.command_palette_open": .bool(false),
      "route.composer_focused": .bool(false),
      "route.native_text_input_focused": .bool(false),
      "route.terminal_focused": .bool(true),
      "route.modal_active": .bool(false),
      "diagnostic.code": .null,
    ]

    recorder.recordCapture(attributes: attributes)
    recorder.recordRestoreRequested(attributes: attributes)
    recorder.recordFirstResponderRequest(attributes: attributes, status: .failed)
    recorder.recordRouteContext(attributes: attributes)
    recorder.recordDivergenceDetected(
      diagnosticCode: "focus_product_terminal_runtime_disagreement",
      attributes: attributes
    )

    let entries = try sink.lines.map { line in
      try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    }

    #expect(entries.map { $0["name"] as? String } == [
      "focus.transition.capture",
      "focus.transition.restore_requested",
      "focus.transition.first_responder_request",
      "focus.transition.route_context",
      "focus.transition.divergence_detected",
    ])
    #expect(entries.map { $0["category"] as? String }.allSatisfy { $0 == "diagnostics" })
    #expect(entries.map { $0["status"] as? String } == [
      "succeeded",
      "succeeded",
      "failed",
      "succeeded",
      "succeeded",
    ])

    let captureAttributes = try #require(entries[0]["attributes"] as? [String: Any])
    #expect(captureAttributes["focus.reason"] as? String == "command_palette_opened")
    #expect(captureAttributes["focus.owner.current"] as? String == "terminal")
    #expect(captureAttributes["focus.owner.captured"] as? String == "terminal")
    #expect(captureAttributes["focus.owner.restored"] is NSNull)
    #expect(captureAttributes["window.id"] as? String == "main-window")
    #expect(captureAttributes["appkit.first_responder.class"] as? String == "GhosttySurfaceView")
    #expect(captureAttributes["appkit.first_responder.is_text_input"] as? Bool == false)
    #expect(captureAttributes["appkit.first_responder.has_marked_text"] as? Bool == false)
    #expect(captureAttributes["pane.focused.id"] as? String == "pane-1")
    #expect(captureAttributes["pane.focused.kind"] as? String == "terminal")
    #expect(captureAttributes["pane.last_terminal_like.id"] as? String == "pane-1")
    #expect(captureAttributes["terminal_runtime.focused_pane.id"] as? String == "pane-1")
    #expect(captureAttributes["route.command_palette_open"] as? Bool == false)
    #expect(captureAttributes["route.composer_focused"] as? Bool == false)
    #expect(captureAttributes["route.native_text_input_focused"] as? Bool == false)
    #expect(captureAttributes["route.terminal_focused"] as? Bool == true)
    #expect(captureAttributes["route.modal_active"] as? Bool == false)

    let divergenceAttributes = try #require(entries[4]["attributes"] as? [String: Any])
    #expect(
      divergenceAttributes["diagnostic.code"] as? String
        == "focus_product_terminal_runtime_disagreement"
    )
  }
}

private final class FocusTransitionTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
