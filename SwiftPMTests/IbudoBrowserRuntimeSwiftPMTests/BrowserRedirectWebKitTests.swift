import AppKit
import IbudoCore
import WebKit
import XCTest

@testable import IbudoBrowserRuntime

@MainActor
final class BrowserRedirectWebKitTests: XCTestCase {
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

  init(externalNavigationPolicy: BrowserExternalNavigationPolicy) {
    _ = NSApplication.shared
    adapter = WKBrowserWebView(
      configuration: BrowserWebViewConfiguration(
        paneContentID: "browser-redirect-test", profileID: .default,
        dataStore: BrowserProfileDataStore(
          profileID: .default, websiteDataStore: .nonPersistent()),
        externalNavigationPolicy: externalNavigationPolicy))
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
}
