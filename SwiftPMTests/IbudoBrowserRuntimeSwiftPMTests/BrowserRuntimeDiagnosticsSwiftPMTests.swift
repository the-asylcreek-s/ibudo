import Foundation
import IbudoBrowserRuntime
import IbudoCore
import IbudoDiagnostics
import Testing

@Suite("BrowserRuntimeDiagnosticsSwiftPMTests")
struct BrowserRuntimeDiagnosticsSwiftPMTests {
  @Test
  func recordsRequiredTraceNamesWithRedactedURLAttributesOnly() throws {
    let sink = InMemoryTraceLineSink()
    let diagnostics = BrowserRuntimeDiagnostics(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)
    )
    let url = try #require(URL(string: "https://user:pass@example.com/path?q=secret#fragment"))

    BrowserRuntimeDiagnosticEvent.Name.allPlanNames.forEach { name in
      diagnostics.record(
        BrowserRuntimeDiagnosticEvent(
          name: name,
          paneContentID: PaneContentID("browser-pane"),
          profileID: .default,
          url: url,
          classification: .remoteWeb,
          failureCode: "authorization-token-cookie-dom-text-screenshot"
        )
      )
    }

    let objects = try sink.traceObjects()
    #expect(objects.count == BrowserRuntimeDiagnosticEvent.Name.allPlanNames.count)
    #expect(objects.compactMap { $0["name"] as? String } == BrowserRuntimeDiagnosticEvent.Name.allPlanNames.map(\.rawValue))

    for object in objects {
      let attributes = try #require(object["attributes"] as? [String: Any])
      #expect(attributes["browser.url"] == nil)
      #expect(attributes["url"] == nil)
      #expect(attributes["browser.url.scheme"] as? String == "https")
      #expect(attributes["browser.url.host"] as? String == "example.com")
      #expect(attributes["browser.url.classification"] as? String == "remote_web")
      #expect(String(describing: attributes).contains("secret") == false)
      #expect(String(describing: attributes).contains("fragment") == false)
      #expect(String(describing: attributes).contains("user:pass") == false)
      #expect(String(describing: attributes).contains("cookie") == false)
      #expect(String(describing: attributes).contains("dom-text") == false)
      #expect(String(describing: attributes).contains("screenshot") == false)
    }
  }

  @Test
  func deniedURLUsesPolicyReasonWithoutFullInput() throws {
    let sink = InMemoryTraceLineSink()
    let diagnostics = BrowserRuntimeDiagnostics(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)
    )

    diagnostics.recordDeniedURL(
      paneContentID: PaneContentID("browser-pane"),
      profileID: .default,
      reason: .unsafeScheme,
      rawInput: "javascript:alert('secret')"
    )

    let attributes = try #require(try sink.traceObjects().first?["attributes"] as? [String: Any])
    #expect(attributes["browser.url.denial_reason"] as? String == "unsafe_scheme")
    #expect(String(describing: attributes).contains("javascript:alert") == false)
    #expect(String(describing: attributes).contains("secret") == false)
  }
}
private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }

  func traceObjects() throws -> [[String: Any]] {
    try lines.map { line in
      try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    }
  }
}
