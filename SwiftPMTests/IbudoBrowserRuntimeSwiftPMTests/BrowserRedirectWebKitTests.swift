import AppKit
import IbudoCore
import WebKit
import XCTest

@testable import IbudoBrowserRuntime

@MainActor
final class BrowserRedirectWebKitTests: XCTestCase {
  func testACrossPortNavigationLoadsTheRelayedURLOnceAndDoesNotLoop() async throws {
    // `owner` is the port a page names, `local` the relay that serves it: nothing may reach `owner`.
    let owner = try LoopbackHTTPServer()
    let local = try LoopbackHTTPServer()
    let unreachable = try LoopbackHTTPServer()
    defer {
      owner.stop()
      local.stop()
      unreachable.stop()
    }
    func url(_ server: LoopbackHTTPServer, _ path: String) -> URL {
      URL(string: "http://127.0.0.1:\(server.port)\(path)")!
    }
    local.redirect("/redirect", to: "/landed")
    local.redirect("/canonical", to: url(owner, "/landed").absoluteString)
    local.redirect("/loop", to: url(owner, "/loop").absoluteString)
    local.redirect("/elsewhere", to: url(unreachable, "/").absoluteString)

    let fixture = BrowserRedirectTestFixture(
      externalNavigationPolicy: .declining,
      relayURL: { requested in
        if requested.port == Int(unreachable.port) { return .failed }
        // A relayed URL relays to itself.
        return .relayed(requested.relayed(toLocalPort: local.port)!)
      })
    defer { fixture.adapter.detachRuntimeObservers() }
    var actions: [URL] = []
    fixture.interceptAction = { action, _ in
      actions.append(action.request.url!)
      return false
    }
    var errors: [BrowserPaneError?] = []
    fixture.adapter.metadataHandler = { if $0.updatesError { errors.append($0.error) } }

    func expectLoad(
      _ expected: [URL], file: StaticString = #filePath, line: UInt = #line,
      after navigate: () async throws -> Void
    ) async throws {
      let loaded = expectation(description: "loaded \(expected.last!.path)")
      fixture.finished = { loaded.fulfill() }
      actions = []
      try await navigate()
      await fulfillment(of: [loaded], timeout: 15)
      fixture.finished = nil
      XCTAssertEqual(actions, expected, file: file, line: line)
      XCTAssertEqual(fixture.webView.url, expected.last, file: file, line: line)
    }
    func assign(_ target: String) async throws {
      _ = try await fixture.webView.evaluateJavaScript("location.href = '\(target)'; null")
    }

    try await expectLoad([url(local, "/start")]) { fixture.adapter.load(url(local, "/start")) }
    try await expectLoad([url(owner, "/next"), url(local, "/next")]) {
      try await assign(url(owner, "/next").absoluteString)
    }
    XCTAssertEqual(local.paths.filter { $0 == "/next" }.count, 1)
    try await expectLoad([url(local, "/next")]) { fixture.adapter.reload() }
    try await expectLoad([url(local, "/start")]) { fixture.adapter.goBack() }
    try await expectLoad([url(local, "/next")]) { fixture.adapter.goForward() }

    // A redirect asks for each URL once; the last one is where the page landed.
    try await expectLoad([url(local, "/redirect"), url(local, "/landed")]) {
      try await assign("/redirect")
    }
    try await expectLoad([url(local, "/canonical"), url(owner, "/landed"), url(local, "/landed")]) {
      try await assign("/canonical")
    }
    XCTAssertEqual(owner.paths, [])
    XCTAssertFalse(errors.contains { $0 != nil })

    func expectFailure(_ code: String, loading path: String) async throws {
      errors = []
      try await assign(path)
      let deadline = ContinuousClock.now + .seconds(15)
      while fixture.webView.isLoading || !local.paths.contains(path) || errors.isEmpty,
        ContinuousClock.now < deadline
      {
        try await Task.sleep(for: .milliseconds(5))
      }
      XCTAssertEqual(errors.map { $0?.code }, [code])
    }
    try await expectFailure("relay_unavailable", loading: "/elsewhere")
    XCTAssertEqual(unreachable.paths, [])
    try await expectFailure("too_many_redirects", loading: "/loop")
    XCTAssertEqual(local.paths.filter { $0 == "/loop" }.count, 21)

    // A form's body cannot be sent on, so it goes nowhere.
    errors = []
    _ = try await fixture.webView.evaluateJavaScript(
      """
      const form = document.createElement('form'); form.method = 'post';
      form.action = '\(url(owner, "/form").absoluteString)'; document.body.append(form); form.submit(); null
      """)
    let deadline = ContinuousClock.now + .seconds(15)
    while errors.isEmpty, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(errors.map { $0?.code }, ["relay_unavailable"])
    XCTAssertEqual(owner.paths, [])
    XCTAssertFalse(local.paths.contains("/form"))
  }

  func testOnlyARealRedirectAsksAfterLoadingAnAddressWebKitRewrites() async throws {
    let server = try LoopbackHTTPServer()
    defer { server.stop() }
    var confirmations: [URL] = []
    let fixture = BrowserRedirectTestFixture(
      externalNavigationPolicy: .init(
        externalOpener: { _ in .declined },
        confirmInPlaceRedirect: { url, _ in
          confirmations.append(url)
          return false
        }))
    defer { fixture.adapter.detachRuntimeObservers() }
    let loaded = expectation(description: "page of another host")
    fixture.finished = { loaded.fulfill() }
    fixture.adapter.load(URL(string: "http://127.0.0.1:\(server.port)/")!)
    await fulfillment(of: [loaded], timeout: 15)
    fixture.finished = nil

    for address in [
      "https://destination.invalid", "HTTPS://Destination.Invalid:443/page",
      "https://destination.invalid?query",
    ] {
      let decided = expectation(description: address)
      fixture.interceptAction = { [unowned fixture] action, resolve in
        fixture.adapter.webView(fixture.webView, decidePolicyFor: action) { _ in
          // Decided without sending traffic off the machine.
          resolve(.cancel)
          decided.fulfill()
        }
        return true
      }
      fixture.adapter.load(URL(string: address)!)
      await fulfillment(of: [decided], timeout: 15)
    }
    XCTAssertEqual(confirmations, [])

    fixture.interceptAction = nil
    let elsewhere = URL(string: "https://localhost:\(server.port)/")!
    server.redirect("/", to: elsewhere.absoluteString)
    fixture.adapter.load(URL(string: "http://127.0.0.1:\(server.port)")!)
    let deadline = ContinuousClock.now + .seconds(15)
    while confirmations.isEmpty, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(confirmations, [elsewhere])
  }

  func testScriptedHTTPSNavigationResolvesTheOriginalPolicyOnce() async throws {
    let source = try XCTUnwrap(URL(string: "https://source.example/"))
    let destination = try XCTUnwrap(URL(string: "https://destination.example/"))
    let cases: [(Bool, WKNavigationActionPolicy)] = [(true, .allow), (false, .cancel)]
    for (continueNavigation, expectedPolicy) in cases {
      var confirmations: [URL] = []
      var expectedAction: WKNavigationAction?
      var nestedPolicies: [WKNavigationActionPolicy] = []
      weak var adapter: WKBrowserWebView?
      let fixture = BrowserRedirectTestFixture(
        externalNavigationPolicy: .init(
          externalOpener: { _ in
            XCTFail("In-place navigation must not call the external opener")
            return .declined
          },
          confirmInPlaceRedirect: { url, _ in
            confirmations.append(url)
            if let adapter, let action = expectedAction {
              adapter.webView(
                adapter.hostView as! WKWebView, decidePolicyFor: action,
                decisionHandler: { nestedPolicies.append($0) })
            }
            return continueNavigation
          }))
      adapter = fixture.adapter
      defer {
        expectedAction = nil
        fixture.adapter.detachRuntimeObservers()
      }
      let loaded = expectation(description: "test page loaded")
      fixture.finished = { loaded.fulfill() }
      fixture.webView.loadHTMLString("<title>Navigation test</title>", baseURL: source)
      await fulfillment(of: [loaded], timeout: 15)
      fixture.finished = nil

      let decided = expectation(description: "scripted navigation policy")
      decided.assertForOverFulfill = true
      var decisions: [WKNavigationActionPolicy] = []
      fixture.interceptAction = { action, resolve in
        guard action.request.url == destination else { return false }
        expectedAction = action
        fixture.adapter.webView(fixture.webView, decidePolicyFor: action) { policy in
          decisions.append(policy)
          // Exercise the policy callback without sending traffic off the machine.
          resolve(.cancel)
          decided.fulfill()
        }
        expectedAction = nil
        return true
      }
      defer { fixture.interceptAction = nil }

      _ = try await fixture.webView.evaluateJavaScript(
        "location.href = '\(destination.absoluteString)'; null")
      await fulfillment(of: [decided], timeout: 15)
      XCTAssertEqual(confirmations, [destination])
      XCTAssertEqual(decisions, [expectedPolicy])
      XCTAssertEqual(nestedPolicies, [.cancel])
    }
  }
}

/// Answers on a 127.0.0.1 port the system picks, with a page or a redirect, and records the paths.
final class LoopbackHTTPServer: @unchecked Sendable {
  private struct ListenFailed: Error {}

  let port: UInt16
  private let source: DispatchSourceRead
  private let lock = NSLock()
  private var recorded: [String] = []
  private var redirects: [String: String] = [:]
  private var pages: [String: String] = [:]

  var paths: [String] { lock.withLock { recorded } }

  init() throws {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let listening = withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(descriptor, $0, length) == 0 && listen(descriptor, 16) == 0
          && getsockname(descriptor, $0, &length) == 0
      }
    }
    guard listening else {
      close(descriptor)
      throw ListenFailed()
    }
    port = UInt16(bigEndian: address.sin_port)
    source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .global())
    source.setEventHandler { [weak self] in
      let client = accept(descriptor, nil, nil)
      guard client >= 0 else { return }
      DispatchQueue.global().async { self?.answer(client) }
    }
    source.setCancelHandler { close(descriptor) }
    source.resume()
  }

  func redirect(_ path: String, to location: String) {
    lock.withLock { redirects[path] = location }
  }

  func serve(_ path: String, _ body: String) {
    lock.withLock { pages[path] = body }
  }

  func stop() {
    source.cancel()
  }

  private func answer(_ client: Int32) {
    defer { close(client) }
    var buffer = [UInt8](repeating: 0, count: 8192)
    let count = read(client, &buffer, buffer.count)
    let words = String(decoding: buffer.prefix(max(count, 0)), as: UTF8.self).split(separator: " ")
    // WebKit can open a connection it never uses.
    guard words.count > 1 else { return }
    let path = String(words[1])
    let (location, page) = lock.withLock {
      recorded.append(path)
      return (redirects[path], pages[path])
    }
    let status = location.map { "302 Found\r\nLocation: \($0)" } ?? "200 OK"
    let body = page ?? "<title>\(path)</title>"
    let response =
      "HTTP/1.1 \(status)\r\nContent-Type: text/html\r\nCache-Control: no-store\r\n"
      + "Access-Control-Allow-Origin: *\r\n"
      + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
    _ = response.withCString { write(client, $0, response.utf8.count) }
  }
}

@MainActor
private final class BrowserRedirectTestFixture: NSObject, WKNavigationDelegate {
  let adapter: WKBrowserWebView
  let webView: WKWebView
  var finished: (() -> Void)?
  var interceptAction:
    (
      (WKNavigationAction, @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) ->
        Bool
    )?

  init(
    externalNavigationPolicy: BrowserExternalNavigationPolicy,
    relayURL: @escaping @MainActor (URL) -> RelayedURL = { _ in .notNeeded }
  ) {
    _ = NSApplication.shared
    var configuration = BrowserWebViewConfiguration(
      paneContentID: "browser-redirect-test", profileID: .default,
      dataStore: BrowserProfileDataStore(
        profileID: .default, websiteDataStore: .nonPersistent()),
      externalNavigationPolicy: externalNavigationPolicy)
    configuration.relayURL = relayURL
    adapter = WKBrowserWebView(configuration: configuration)
    webView = adapter.hostView as! WKWebView
    super.init()
    webView.navigationDelegate = self
  }

  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
  ) {
    if interceptAction?(navigationAction, decisionHandler) == true { return }
    adapter.webView(webView, decidePolicyFor: navigationAction, decisionHandler: decisionHandler)
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    adapter.webView(webView, didStartProvisionalNavigation: navigation)
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    adapter.webView(webView, didCommit: navigation)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    adapter.webView(webView, didFinish: navigation)
    finished?()
  }

  func webView(
    _ webView: WKWebView,
    didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: any Error
  ) {
    adapter.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
  }
}
