import AppKit
import Foundation
import IbudoBrowserRuntime
import IbudoCore
import Testing

@MainActor
@Suite("BrowserRuntimeActionSwiftPMTests")
struct BrowserRuntimeActionSwiftPMTests {
  @Test
  func externalNavigationPolicyPreservesBrowserPaneSource() throws {
    var requests: [BrowserExternalOpenRequest] = []
    let policy = BrowserExternalNavigationPolicy { request in
      requests.append(request)
      return .accepted
    }
    let paneID = PaneContentID("browser-pane")
    let popupURL = try #require(URL(string: "https://example.com/popup"))
    let mailURL = try #require(URL(string: "mailto:user@example.com"))

    #expect(
      policy.decideNewWindow(url: popupURL, source: .browserPane(paneID))
        == .externalHandoffAccepted)
    #expect(
      policy.decideExternalScheme(url: mailURL, source: .browserPane(paneID))
        == .externalHandoffAccepted)
    #expect(requests.map(\.source) == [.browserPane(paneID), .browserPane(paneID)])
    #expect(requests.map(\.disposition) == [.newWindow, .externalScheme])
  }

  @Test
  func externalOpenRequestRepresentsPayloadFreeActionSource() throws {
    let request = BrowserExternalOpenRequest(
      url: try #require(URL(string: "mailto:user@example.com")),
      source: .action("browser.open_url"),
      disposition: .externalScheme
    )

    #expect(request.source == .action("browser.open_url"))
  }

  @Test
  func backAndForwardRecheckLiveCapabilitiesBeforeCallThrough() throws {
    let fixture = try Self.fixture(url: "https://example.com")

    fixture.webView.liveNavigationState.canGoBack = true
    fixture.webView.liveNavigationState.canGoForward = true
    #expect(fixture.handle.canGoBack)
    #expect(fixture.handle.canGoForward)

    fixture.webView.liveNavigationState.canGoBack = false
    #expect(fixture.handle.goBack() == false)
    #expect(fixture.webView.backCount == 0)

    fixture.webView.liveNavigationState.canGoForward = false
    #expect(fixture.handle.goForward() == false)
    #expect(fixture.webView.forwardCount == 0)

    fixture.webView.liveNavigationState.canGoBack = true
    fixture.webView.liveNavigationState.canGoForward = true
    let generationBeforeBack = fixture.handle.navigationGeneration
    #expect(fixture.handle.goBack())
    #expect(fixture.handle.navigationGeneration == generationBeforeBack + 1)
    #expect(fixture.webView.navigationGeneration == fixture.handle.navigationGeneration)

    let generationBeforeForward = fixture.handle.navigationGeneration
    #expect(fixture.handle.goForward())
    #expect(fixture.handle.navigationGeneration == generationBeforeForward + 1)
    #expect(fixture.webView.navigationGeneration == fixture.handle.navigationGeneration)
    #expect(fixture.webView.backCount == 1)
    #expect(fixture.webView.forwardCount == 1)
  }

  @Test(arguments: [
    ("https://example.com", true),
    ("http://localhost:3000", true),
    ("about:blank", false),
    ("file:///tmp/private.txt", false),
  ])
  func reloadRequiresCurrentEmbeddedPage(url: String, expected: Bool) throws {
    let fixture = try Self.fixture(url: url)

    #expect(fixture.handle.canReload == expected)
    let generationBeforeReload = fixture.handle.navigationGeneration
    #expect(fixture.handle.reload() == expected)
    #expect(
      fixture.handle.navigationGeneration
        == generationBeforeReload + (expected ? 1 : 0))
    #expect(fixture.webView.navigationGeneration == fixture.handle.navigationGeneration)
    #expect(fixture.webView.reloadCount == (expected ? 1 : 0))

    // After a failed first load WebKit has no page, so reload retries the attempted address.
    fixture.webView.liveNavigationState.currentURL = nil
    #expect(fixture.handle.canReload == expected)
    #expect(fixture.handle.reload() == expected)
    #expect(fixture.webView.reloadCount == (expected ? 1 : 0))
    #expect(fixture.webView.liveNavigationState.currentURL == (expected ? URL(string: url) : nil))
  }

  private static func fixture(url: String) throws -> (
    handle: BrowserRuntimeHandle,
    webView: ActionBrowserWebView
  ) {
    let factory = ActionBrowserWebViewFactory()
    let store = BrowserRuntimeStore(webViewFactory: factory)
    let handle = try #require(
      store.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: "browser-pane",
          context: BrowserPaneContext(currentURL: URL(string: url))
        )
      ).handle
    )
    return (handle, try #require(factory.webView))
  }
}

@MainActor
private final class ActionBrowserWebViewFactory: BrowserWebViewFactory {
  private(set) var webView: ActionBrowserWebView?

  func makeWebView(configuration _: BrowserWebViewConfiguration) -> any BrowserWebView {
    let webView = ActionBrowserWebView()
    self.webView = webView
    return webView
  }
}

@MainActor
private final class ActionBrowserWebView: BrowserWebView {
  let hostView = NSView()
  var metadataHandler: BrowserRuntimeMetadataHandler?
  var lifecycleHandler: BrowserRuntimeLifecycleHandler?
  var navigationGeneration = 0
  var liveNavigationState = BrowserWebViewNavigationState()
  private(set) var backCount = 0
  private(set) var forwardCount = 0
  private(set) var reloadCount = 0

  func load(_ url: URL) {
    liveNavigationState.currentURL = url
  }

  func focus() -> BrowserWebViewFocusOutcome { .focused }
  func goBack() { backCount += 1 }
  func goForward() { forwardCount += 1 }
  func reload() { reloadCount += 1 }
  func stopLoading() {}
  func detachRuntimeObservers() {}
}
