import AppKit
import Foundation
import IbudoDiffRuntime
import Testing
import WebKit

@MainActor
@Suite("Diff renderer WebView policy")
struct DiffRendererWebViewPolicySwiftPMTests {
  @Test("allows only the production entry as main-frame destination")
  func restrictsNavigation() throws {
    var externalRequests: [DiffRendererExternalLink] = []
    let policy = DiffRendererNavigationPolicy(
      entryURL: URL(string: "ibudo-diff://bundle/index.html")!,
      externalLinkHandler: { externalRequests.append($0) }
    )

    #expect(policy.decide(url: policy.entryURL, isMainFrame: true, opensNewWindow: false) == .allow)
    #expect(
      policy.decide(
        url: URL(string: "ibudo-diff://bundle/other.html"),
        isMainFrame: true,
        opensNewWindow: false
      ) == .deny
    )
    #expect(
      policy.decide(
        url: URL(string: "https://example.com"),
        isMainFrame: true,
        opensNewWindow: false
      ) == .externalReported
    )
    #expect(
      policy.decide(
        url: URL(string: "http://example.com"),
        isMainFrame: true,
        opensNewWindow: false
      ) == .externalReported
    )
    for scheme in ["file", "data", "blob", "javascript", "ftp", "ws", "custom"] {
      #expect(
        policy.decide(
          url: URL(string: "\(scheme)://example/path"),
          isMainFrame: true,
          opensNewWindow: false
        ) == .deny
      )
    }
    #expect(externalRequests.map(\.url.scheme) == ["https", "http"])
  }

  @Test("denies subframes and new windows")
  func deniesSecondaryContexts() {
    var externalRequests: [DiffRendererExternalLink] = []
    let policy = DiffRendererNavigationPolicy(
      entryURL: URL(string: "ibudo-diff://bundle/index.html")!,
      externalLinkHandler: { externalRequests.append($0) }
    )
    #expect(policy.decide(url: policy.entryURL, isMainFrame: false, opensNewWindow: false) == .deny)
    #expect(policy.decide(url: policy.entryURL, isMainFrame: true, opensNewWindow: true) == .deny)
    #expect(
      policy.decide(
        url: URL(string: "https://example.com"),
        isMainFrame: true,
        opensNewWindow: true
      ) == .externalReported
    )
    for value in [
      "file:///tmp/file", "data:text/html,unsafe", "blob:unsafe", "javascript:alert(1)",
      "ftp://example.com", "ws://example.com", "custom://example.com",
    ] {
      #expect(
        policy.decide(
          url: URL(string: value),
          isMainFrame: true,
          opensNewWindow: true
        ) == .deny
      )
    }
    #expect(externalRequests.map(\.url.scheme) == ["https"])
  }

  @Test("accepts only installed main-frame bridge messages")
  func restrictsBridgeMessages() {
    let policy = DiffRendererMessagePolicy(installedHandlerName: "ibudoDiffRenderer")
    #expect(policy.accepts(handlerName: "ibudoDiffRenderer", isMainFrame: true))
    #expect(!policy.accepts(handlerName: "other", isMainFrame: true))
    #expect(!policy.accepts(handlerName: "ibudoDiffRenderer", isMainFrame: false))
  }

  @Test("accepts only the exact compatible shell-ready payload")
  func validatesShellReadyPayload() {
    let policy = DiffRendererShellReadyPolicy(protocolVersion: 3, buildIdentity: "build-123")
    let valid: [String: Any] = [
      "kind": "shellReady",
      "protocolVersion": 3,
      "buildIdentity": "build-123",
      "shell": "ready",
    ]

    #expect(policy.validate(valid) == .success(
      DiffRendererShellReadyMessage(protocolVersion: 3, buildIdentity: "build-123")
    ))
    #expect(policy.validate(valid.merging(["kind": "other"]) { _, new in new }) == .failure(.unknownMessage))
    #expect(policy.validate(valid.merging(["extra": true]) { _, new in new }) == .failure(.malformed))
    #expect(policy.validate(valid.merging(["protocolVersion": 4]) { _, new in new }) == .failure(.incompatibleProtocol))
    #expect(policy.validate(valid.merging(["protocolVersion": true]) { _, new in new }) == .failure(.malformed))
    #expect(policy.validate(valid.merging(["protocolVersion": NSNumber(value: true)]) { _, new in new }) == .failure(.malformed))
    #expect(policy.validate(valid.merging(["protocolVersion": 3.5]) { _, new in new }) == .failure(.malformed))
    #expect(policy.validate(valid.merging(["protocolVersion": Double.infinity]) { _, new in new }) == .failure(.malformed))
    #expect(policy.validate(valid.merging(["protocolVersion": "3"]) { _, new in new }) == .failure(.malformed))
    #expect(policy.validate(valid.merging(["protocolVersion": 3.0]) { _, new in new }).isSuccess)
    #expect(policy.validate(valid.merging(["buildIdentity": "other"]) { _, new in new }) == .failure(.incompatibleBuild))
    #expect(policy.validate(valid.merging(["shell": "loading"]) { _, new in new }) == .failure(.malformed))
    #expect(policy.validate("shellReady") == .failure(.malformed))
  }

  @Test("configuration is nonpersistent with debug-only inspection")
  func securesConfiguration() {
    let debug = DiffRendererWebViewSecurityPolicy(isDebugBuild: true)
    let release = DiffRendererWebViewSecurityPolicy(isDebugBuild: false)
    #expect(debug.usesPersistentWebsiteData == false)
    #expect(debug.javaScriptCanOpenWindows == false)
    #expect(debug.isInspectable)
    #expect(!release.isInspectable)
    #expect(debug.allowedSubresourceOrigin == "ibudo-diff://bundle/")
  }

  @Test("degraded state remains retryable without retaining sensitive details")
  func exposesSafeDegradedState() {
    let state = DiffRendererWebViewState.degraded(.resourceUnavailable)
    #expect(state.retryAvailable)
    #expect(state.failureCode == .resourceUnavailable)
    #expect(DiffRendererWebViewState.degraded(.shellReadinessTimeout).retryAvailable)
    #expect(DiffRendererWebViewState.degraded(.shellReadyMalformed).retryAvailable)
    #expect(DiffRendererWebViewState.degraded(.shellReadyIncompatible).retryAvailable)
  }

  @Test("diagnostics expose only typed redacted fields")
  func redactsDiagnostics() {
    let event = DiffRendererDiagnosticEvent(
      eventID: "event-1",
      paneID: "pane-1",
      phase: .load,
      durationMilliseconds: 12,
      protocolVersion: 1,
      buildIdentity: "abc123",
      failureCode: "secret /Users/me/repo patch"
    )
    #expect(event.failureCode == "redacted")
    #expect(event.buildIdentity == "redacted")
    #expect(event.durationMilliseconds == 12)
  }

  @Test("focus reports unattached, rejected, and verified first-responder outcomes")
  func reportsFocusTruth() {
    let unattached = DiffRendererWebView(
      paneID: "pane-focus",
      source: focusSource(),
      factory: FocusWebViewFactory(rejectsFocus: false)
    )
    #expect(unattached.focus() == .notAttached)

    let window = NSWindow()
    let container = NSView()
    window.contentView = container
    container.addSubview(unattached.hostView)
    #expect(unattached.focus() == .focused)
    #expect(window.firstResponder === unattached.hostView)

    let descendant = FocusAcceptingView()
    unattached.hostView.addSubview(descendant)
    #expect(window.makeFirstResponder(descendant))
    #expect(unattached.focus() == .focused)
    #expect(window.firstResponder === descendant)

    let rejected = DiffRendererWebView(
      paneID: "pane-rejected",
      source: focusSource(),
      factory: FocusWebViewFactory(rejectsFocus: true)
    )
    container.addSubview(rejected.hostView)
    #expect(rejected.focus() == .rejected)
  }

  @Test("web lifecycle counters are content-free and bounded")
  func boundsWebLifecycleCounters() throws {
    let data = Data(
      """
      {"workerPoolReleaseCount":999999,"treeCleanupCount":999999,"treeMountCount":-1,"pierreMountCount":999999,"treeFocusCount":-1,"pierreFocusCount":999999,"emittedEventCount":-1}
      """.utf8)
    let snapshot = try JSONDecoder().decode(DiffRendererWebLifecycleSnapshot.self, from: data)

    #expect(snapshot.workerPoolReleaseCount == 64)
    #expect(snapshot.treeCleanupCount == 64)
    #expect(snapshot.treeMountCount == 0)
    #expect(snapshot.pierreMountCount == 64)
    #expect(snapshot.treeFocusCount == 0)
    #expect(snapshot.pierreFocusCount == 64)
    #expect(snapshot.emittedEventCount == 0)
  }

  private func focusSource() -> DiffRendererSchemeAssetSource {
    DiffRendererSchemeAssetSource(
      entryPath: "index.html",
      protocolVersion: 1,
      buildIdentity: "focus",
      resources: [
        DiffRendererSchemeResource(
          path: "index.html",
          sha256: String(repeating: "0", count: 64),
          mimeType: "text/html"
        )
      ],
      load: { _ in Data() }
    )
  }
}

@MainActor
private struct FocusWebViewFactory: DiffRendererWebViewFactory {
  let rejectsFocus: Bool

  func makeWebView(frame: CGRect, configuration: WKWebViewConfiguration) -> WKWebView {
    if rejectsFocus { return RejectingFocusWKWebView(frame: frame, configuration: configuration) }
    return WKWebView(frame: frame, configuration: configuration)
  }
}

private final class FocusAcceptingView: NSView {
  override var acceptsFirstResponder: Bool { true }
}

private final class RejectingFocusWKWebView: WKWebView {
  override func becomeFirstResponder() -> Bool { false }
}

private extension Result {
  var isSuccess: Bool {
    if case .success = self { return true }
    return false
  }
}
