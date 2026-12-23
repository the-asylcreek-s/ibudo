import AppKit
import IbudoCore
import WebKit
import XCTest

@testable import IbudoBrowserRuntime

@MainActor
final class BrowserPortCallWebKitTests: XCTestCase {
  func testAPageReportsThePortsItCallsAndItsCallsStillWork() async throws {
    let page = try LoopbackHTTPServer()
    let fetched = try LoopbackHTTPServer()
    let socket = try LoopbackHTTPServer()
    defer {
      page.stop()
      fetched.stop()
      socket.stop()
    }
    fetched.serve("/data", "the body")
    // The calls run while the page is still loading.
    page.serve(
      "/",
      """
      <script>
      for (const detail of [70000, 1.5, '80', null])
        dispatchEvent(new CustomEvent('ibudo-port', { detail }));
      window.answer = fetch('http://127.0.0.1:\(fetched.port)/data').then(r => r.text());
      new WebSocket('ws://127.0.0.1:\(socket.port)/');
      </script>
      """)

    _ = NSApplication.shared
    let adapter = WKBrowserWebView(
      configuration: BrowserWebViewConfiguration(
        paneContentID: "browser-port-call-test", profileID: .default,
        dataStore: BrowserProfileDataStore(
          profileID: .default, websiteDataStore: .nonPersistent()),
        externalNavigationPolicy: .declining))
    defer { adapter.detachRuntimeObservers() }
    let webView = try XCTUnwrap(adapter.hostView as? WKWebView)
    var events: [String] = []
    var path: String?
    adapter.metadataHandler = {
      if $0.committed { events.append("committed") }
      if $0.updatesURL { path = $0.url?.path }
    }
    adapter.portCallHandler = { events.append("\($0)") }
    let loaded = expectation(description: "page loaded")
    adapter.lifecycleHandler = { if $0.phase == .loadFinished { loaded.fulfill() } }
    adapter.load(try XCTUnwrap(URL(string: "http://127.0.0.1:\(page.port)/")))
    await fulfillment(of: [loaded], timeout: 15)
    adapter.lifecycleHandler = nil

    let answer = try await webView.callAsyncJavaScript(
      "return await window.answer", contentWorld: .page)
    XCTAssertEqual(answer as? String, "the body")
    // Pages take `webkit` for a sign that a native app wraps them.
    let unchanged = try await webView.callAsyncJavaScript(
      "return !window.webkit && WebSocket.prototype.constructor === WebSocket", contentWorld: .page)
    XCTAssertEqual(unchanged as? Bool, true)
    // The page's own load is not a call, and the calls come after the commit that forgets them.
    let expected = ["committed", "\(fetched.port)", "\(socket.port)"]
    try await eventually { events.count >= expected.count }
    XCTAssertEqual(events, expected)

    // A new address in the same document commits nothing.
    _ = try await webView.evaluateJavaScript("history.pushState({}, '', '/same'); null")
    try await eventually { path == "/same" }
    XCTAssertEqual(events, expected)

    // Back restores the document without running it again, after a commit that forgot its calls.
    adapter.load(try XCTUnwrap(URL(string: "http://127.0.0.1:\(page.port)/next")))
    try await eventually { events.count > expected.count && !webView.isLoading }
    adapter.goBack()
    let restored = expected + ["committed"] + expected
    try await eventually { events.count >= restored.count }
    XCTAssertEqual(events, restored)
    XCTAssertEqual(page.paths.filter { $0 == "/" }.count, 1)
  }

  private func eventually(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(15)
    while !condition(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertTrue(condition())
  }
}
