import Foundation
import IbudoCore
import IbudoDiffRuntime
import Testing

@Suite("Diff renderer diagnostics")
struct DiffRendererDiagnosticsSwiftPMTests {
  @Test("bridge diagnostics retain stable identity and redact content-bearing values")
  func bridgeRedaction() {
    let event = DiffRendererDiagnosticEvent(
      eventID: "event-1",
      paneID: "pane-1",
      phase: .bridge,
      durationMilliseconds: 3,
      protocolVersion: 1,
      buildIdentity: "build123",
      requestID: "request-1",
      documentID: "/private/repo/secret.patch",
      generation: 4,
      sequence: 9,
      operation: "appendItems"
    )

    #expect(event.requestID == "redacted")
    #expect(event.documentID == "redacted")
    #expect(event.generation == 4)
    #expect(event.sequence == 9)
    #expect(event.operation == "appendItems")
  }

  @Test("lifecycle diagnostics permit bounded policy fields and redact raw bodies")
  func lifecycleRedaction() {
    let event = DiffRendererDiagnosticEvent(
      eventID: "window.ibudoDiffRenderer.dispatch(secret)",
      paneID: "/Users/example/repo/private.patch",
      phase: .recovery,
      durationMilliseconds: 4,
      protocolVersion: 1,
      buildIdentity: "build<script>",
      requestID: "raw patch body",
      documentID: "document-1",
      generation: 3,
      sequence: 2,
      operation: "console.log(source)",
      failureCode: "private source line",
      recoveryAttempt: 99
    )

    #expect(event.eventID == "redacted")
    #expect(event.paneID == "redacted")
    #expect(event.buildIdentity == "redacted")
    #expect(event.requestID == "redacted")
    #expect(event.documentID == "redacted")
    #expect(event.operation == "redacted")
    #expect(event.failureCode == "redacted")
    #expect(event.recoveryAttempt == 1)
  }

  @Test("recorder preserves every lifecycle phase without content-bearing attributes")
  func lifecyclePhaseRecordingAndProhibitedMatrix() {
    let recorder = LockedDiffDiagnosticRecorder()
    let diagnostics = DiffRendererDiagnostics(recorder: recorder.record)
    let phases: [DiffRendererDiagnosticPhase] = [
      .open, .ready, .progress, .completion, .failure, .recovery, .retry, .cancellation,
      .release, .reconciliation,
    ]
    for phase in phases {
      diagnostics.record(
        DiffRendererDiagnosticEvent(
          eventID: "@@ -1 +1 patch text",
          paneID: "let secret = source content",
          phase: phase,
          durationMilliseconds: .max,
          protocolVersion: .max,
          buildIdentity: "selected private text",
          requestID: "/Users/example/private/repository/file.swift",
          documentID: "window.ibudoDiffRenderer.dispatch(payload)",
          generation: .max,
          sequence: .max,
          operation: #"{"rawBridgeBody":"secret"}"#,
          failureCode: String(repeating: "x", count: 1_000),
          recoveryAttempt: .max
        )
      )
    }

    let events = recorder.events
    #expect(events.map(\.phase) == phases)
    #expect(events.allSatisfy { event in
      event.eventID == "redacted" && event.paneID == "redacted"
        && event.buildIdentity == "redacted" && event.requestID == "redacted"
        && event.documentID == "redacted" && event.operation == "redacted"
        && event.failureCode == "redacted"
    })
    #expect(events.allSatisfy { $0.durationMilliseconds == 86_400_000 })
    #expect(events.allSatisfy { $0.protocolVersion == 1_000_000 })
    #expect(events.allSatisfy { $0.generation == Int(Int32.max) })
    #expect(events.allSatisfy { $0.sequence == Int(Int32.max) })
    #expect(events.allSatisfy { $0.recoveryAttempt == 1 })
  }

  @Test("alphanumeric content is omitted from untrusted diagnostic fields")
  func alphanumericContentRedaction() {
    let tokens = ["password", "secretsourcetoken", "selectiontext", "patchcontent"]

    for token in tokens {
      let event = DiffRendererDiagnosticEvent(
        eventID: token,
        paneID: token,
        phase: .failure,
        durationMilliseconds: 0,
        protocolVersion: 1,
        buildIdentity: token,
        requestID: token,
        documentID: token,
        operation: token,
        failureCode: token
      )
      #expect(event.eventID == "redacted")
      #expect(event.paneID == "redacted")
      #expect(event.buildIdentity == "redacted")
      #expect(event.requestID == "redacted")
      #expect(event.documentID == "redacted")
      #expect(event.operation == "redacted")
      #expect(event.failureCode == "redacted")
    }
  }

  @Test("renderer event rejection diagnostics cover policy codes without content")
  func rendererEventRejectionCodes() {
    let identity = DiffRendererIdentity(
      requestID: "request-1",
      paneID: "pane-1",
      documentID: "document-1",
      generation: 3)
    let rejections: [DiffBridgeRejection] = [
      .malformedEvent, .incompatibleProtocolVersion, .staleRequest, .staleGeneration,
      .unknownEvent, .subframeEvent,
    ]

    let events = rejections.map {
      DiffRendererEventRejectionDiagnostics.event(
        rejection: $0, identity: identity, buildIdentity: "build123")
    }

    #expect(events.map(\.failureCode) == rejections.map {
      "renderer_event_rejected_\($0.rawValue)"
    })
    #expect(events.allSatisfy { $0.eventID == "diff_renderer_event_rejected" })
    #expect(events.allSatisfy { $0.phase == .bridge })
    #expect(events.allSatisfy { $0.operation == nil })
    #expect(events.allSatisfy { $0.requestID == "request-1" })
    #expect(events.allSatisfy { $0.documentID == "document-1" })

    let redacted = DiffRendererEventRejectionDiagnostics.event(
      rejection: .malformedEvent,
      identity: DiffRendererIdentity(
        requestID: "raw patch body",
        paneID: "/Users/me/repo",
        documentID: "console.log(secret)",
        generation: 1),
      buildIdentity: "<script>secret</script>")
    #expect(redacted.paneID == "redacted")
    #expect(redacted.requestID == "redacted")
    #expect(redacted.documentID == "redacted")
    #expect(redacted.buildIdentity == "redacted")
  }
}

private final class LockedDiffDiagnosticRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var storedEvents: [DiffRendererDiagnosticEvent] = []

  var events: [DiffRendererDiagnosticEvent] {
    lock.lock()
    defer { lock.unlock() }
    return storedEvents
  }

  func record(_ event: DiffRendererDiagnosticEvent) {
    lock.lock()
    storedEvents.append(event)
    lock.unlock()
  }
}
