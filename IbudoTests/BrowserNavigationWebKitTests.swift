import AppKit
import IbudoCore
import WebKit
import XCTest

@testable import IbudoBrowserRuntime

@MainActor
final class BrowserNavigationWebKitTests: XCTestCase {
  func testSupersededNavigationCannotPublishLateCallbacksAsCurrentGeneration() async throws {
    let fixture = BrowserNavigationFixture()
    defer { fixture.adapter.detachRuntimeObservers() }
    fixture.adapter.navigationGeneration = 1
    let first = try await load(fixture) { fixture.adapter.load(URL(string: "about:blank")!) }
    fixture.adapter.navigationGeneration = 2
    _ = try await load(fixture) { fixture.adapter.load(URL(string: "about:blank")!) }

    assertStaleCallbacksAreIgnored(first, fixture: fixture)
  }

  func testImplicitNavigationSupersedesEarlierNavigationWithinSameGeneration() async throws {
    let fixture = BrowserNavigationFixture()
    defer { fixture.adapter.detachRuntimeObservers() }
    fixture.adapter.navigationGeneration = 1
    let first = try await load(fixture) { fixture.adapter.load(URL(string: "about:blank")!) }
    _ = try await load(fixture) {
      fixture.webView.loadHTMLString("<title>Next page</title>", baseURL: nil)
    }

    XCTAssertEqual(fixture.events.last?.navigationGeneration, 1)
    XCTAssertTrue(fixture.events.contains { $0.phase == .loadStarted })
    assertStaleCallbacksAreIgnored(first, fixture: fixture)
  }

  func testCurrentCancellationIsNotFailureButCurrentNavigationErrorIsPublished() async throws {
    let fixture = BrowserNavigationFixture()
    defer { fixture.adapter.detachRuntimeObservers() }
    fixture.adapter.navigationGeneration = 3
    let navigation = try await load(fixture) {
      fixture.adapter.load(URL(string: "about:blank")!)
    }
    fixture.clearEvents()

    fixture.adapter.webView(
      fixture.webView, didFailProvisionalNavigation: navigation,
      withError: URLError(.cancelled))
    XCTAssertTrue(fixture.events.isEmpty)
    XCTAssertTrue(fixture.metadata.isEmpty)

    fixture.adapter.webView(
      fixture.webView, didFail: navigation, withError: URLError(.cannotConnectToHost))
    XCTAssertEqual(fixture.events.count, 1)
    XCTAssertEqual(fixture.events.first?.navigationGeneration, 3)
    guard case .loadFailed = fixture.events.first?.phase else {
      return XCTFail("Current navigation failure was discarded")
    }
    XCTAssertEqual(fixture.metadata.last?.error?.code, "load_failed")
  }

  private func load(
    _ fixture: BrowserNavigationFixture,
    operation: () -> Void
  ) async throws -> WKNavigation {
    let finished = expectation(description: "real WebKit navigation finished")
    fixture.delegate.finished = { finished.fulfill() }
    operation()
    await fulfillment(of: [finished], timeout: 15)
    fixture.delegate.finished = nil
    return try XCTUnwrap(fixture.delegate.lastNavigation)
  }

  private func assertStaleCallbacksAreIgnored(
    _ navigation: WKNavigation,
    fixture: BrowserNavigationFixture,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    fixture.clearEvents()
    fixture.adapter.webView(fixture.webView, didStartProvisionalNavigation: navigation)
    fixture.adapter.webView(fixture.webView, didCommit: navigation)
    fixture.adapter.webView(fixture.webView, didFinish: navigation)
    fixture.adapter.webView(
      fixture.webView, didFailProvisionalNavigation: navigation,
      withError: URLError(.cancelled))
    fixture.adapter.webView(
      fixture.webView, didFail: navigation, withError: URLError(.cannotConnectToHost))
    XCTAssertTrue(
      fixture.events.isEmpty, "Stale lifecycle callback escaped", file: file, line: line)
    XCTAssertTrue(
      fixture.metadata.isEmpty, "Stale metadata callback escaped", file: file, line: line)
  }
}

@MainActor
private final class BrowserNavigationFixture {
  let adapter: WKBrowserWebView
  let webView: WKWebView
  let delegate: BrowserNavigationForwardingDelegate
  var metadata: [BrowserRuntimeMetadata] = []
  var events: [BrowserRuntimeLifecycleEvent] = []

  init() {
    _ = NSApplication.shared
    adapter = WKBrowserWebView(
      configuration: BrowserWebViewConfiguration(
        paneContentID: "browser-navigation-test", profileID: .default,
        dataStore: BrowserProfileDataStore(
          profileID: .default, websiteDataStore: .nonPersistent()),
        externalNavigationPolicy: .declining))
    webView = adapter.hostView as! WKWebView
    delegate = BrowserNavigationForwardingDelegate(adapter: adapter)
    webView.navigationDelegate = delegate
    adapter.metadataHandler = { [weak self] in self?.metadata.append($0) }
    adapter.lifecycleHandler = { [weak self] in self?.events.append($0) }
  }

  func clearEvents() {
    metadata.removeAll()
    events.removeAll()
  }
}

@MainActor
private final class BrowserNavigationForwardingDelegate: NSObject, WKNavigationDelegate {
  let adapter: WKBrowserWebView
  var lastNavigation: WKNavigation?
  var finished: (() -> Void)?

  init(adapter: WKBrowserWebView) {
    self.adapter = adapter
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    lastNavigation = navigation
    adapter.webView(webView, didStartProvisionalNavigation: navigation)
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    adapter.webView(webView, didCommit: navigation)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    adapter.webView(webView, didFinish: navigation)
    finished?()
  }
}
