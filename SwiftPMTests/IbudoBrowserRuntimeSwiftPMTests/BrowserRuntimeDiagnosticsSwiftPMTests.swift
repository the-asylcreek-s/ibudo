import Foundation
import IbudoBrowserRuntime
import IbudoCore
import IbudoDiagnostics
import Testing

@Suite("BrowserRuntimeDiagnosticsSwiftPMTests")
struct BrowserRuntimeDiagnosticsSwiftPMTests {
  @Test
  func externalHandoffTraceIncludesBoundedRequestEvidence() throws {
    let lines = InMemoryTraceLineSink()
    let diagnostics = BrowserRuntimeDiagnostics(
      traceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue)
    )
    let url = try #require(
      URL(string: "https://user:pass@example.com/private?token=query-sentinel#fragment-sentinel"))

    diagnostics.recordExternalHandoff(
      BrowserExternalOpenRequest(
        url: url,
        source: .browserPane("browser-pane"),
        disposition: .systemBrowser
      ),
      result: .declined
    )
    diagnostics.recordExternalHandoff(
      BrowserExternalOpenRequest(
        url: url,
        source: .browserPane("browser-pane"),
        disposition: .systemBrowser
      ),
      result: .accepted
    )

    let output = lines.lines.joined(separator: "\n")
    #expect(output.contains("browser.external_handoff"))
    #expect(output.contains("browser-pane"))
    #expect(output.contains("system_browser"))
    #expect(output.contains("declined"))
    #expect(output.contains("accepted"))
    #expect(output.contains("https"))
    #expect(output.contains("example.com"))
    #expect(!output.contains("user:pass"))
    #expect(!output.contains("query-sentinel"))
    #expect(!output.contains("fragment-sentinel"))
    for forbidden in [
      "https://user:pass@example.com/private",
      "address_input", "address-input-sentinel",
      "clipboard", "clipboard-sentinel",
      "page_content", "page-content-sentinel",
      "dom", "dom-sentinel",
      "screenshot", "screenshot-sentinel",
    ] {
      #expect(!output.contains(forbidden))
    }
    let allowedAttributeKeys: Set<String> = [
      "browser.external.source",
      "browser.external.disposition",
      "browser.external.result",
      "browser.url.scheme",
      "browser.url.host",
      "browser.pane_content_id",
    ]
    for object in try lines.traceObjects() {
      let attributes = try #require(object["attributes"] as? [String: Any])
      #expect(Set(attributes.keys) == allowedAttributeKeys)
      #expect(attributes["browser.url"] == nil)
      #expect(attributes["url"] == nil)
    }
  }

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
