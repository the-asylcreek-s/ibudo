import Foundation
import Testing
import WebKit

@testable import IbudoBrowserRuntime

struct BrowserLinkNavigationSwiftPMTests {
  @Test @MainActor
  func redirectIdentityAndSupersededProvisionalNavigation() throws {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let webView = WKWebView(frame: .zero, configuration: configuration)
    defer { webView.stopLoading() }
    let request = URLRequest(url: try #require(URL(string: "about:blank")))
    let redirect = try #require(webView.load(request))
    let next = try #require(webView.load(request))
    let provisional = BrowserProvisionalNavigations()

    provisional.start(redirect, isCurrent: true)
    #expect(provisional.contains(redirect))
    #expect(!provisional.contains(next))
    #expect(provisional.contains(nil))

    provisional.start(next, isCurrent: true)
    #expect(provisional.contains(redirect))
    provisional.end(redirect)
    #expect(!provisional.contains(redirect))
    #expect(provisional.contains(next))
    #expect(provisional.contains(nil))

    provisional.end(next)
    #expect(!provisional.contains(next))
    #expect(!provisional.contains(nil))

    provisional.start(redirect, isCurrent: false)
    #expect(provisional.contains(redirect))
    #expect(!provisional.contains(nil))
    provisional.reset()
    #expect(!provisional.contains(redirect))
  }

  @Test
  func crossHostLinkCreatesFreshRequest() throws {
    let destination = try #require(URL(string: "https://target.example/page?q=1#section"))
    var original = URLRequest(url: destination)
    original.setValue("https://source.example/", forHTTPHeaderField: "Referer")
    original.setValue("Bearer test-value", forHTTPHeaderField: "Authorization")
    original.setValue("session=test-value", forHTTPHeaderField: "Cookie")

    let freshRequest = try #require(replacement(for: original))

    #expect(freshRequest.url == original.url)
    #expect(freshRequest.httpMethod == "GET")
    #expect(freshRequest.allHTTPHeaderFields?.isEmpty ?? true)
  }

  @Test(arguments: [
    WKNavigationType.formSubmitted, .formResubmitted, .backForward, .reload, .other,
  ])
  func nonLinkNavigationKeepsOriginalRequest(type: WKNavigationType) throws {
    let request = URLRequest(url: try #require(URL(string: "https://target.example/")))
    #expect(replacement(for: request, type: type) == nil)
  }

  @Test
  func frameNavigationsAndDownloadsKeepOriginalRequest() throws {
    let request = URLRequest(url: try #require(URL(string: "https://target.example/")))
    #expect(replacement(for: request, sourceIsMainFrame: false) == nil)
    #expect(replacement(for: request, targetIsMainFrame: false) == nil)
    #expect(replacement(for: request, download: true) == nil)
    #expect(replacement(for: request, sourceURL: nil) == nil)
  }

  @Test(arguments: [
    "https://SOURCE.example:8443/other",
    "http://target.example/",
    "mailto:user@target.example",
    "https://user:password@target.example/",
  ])
  func ineligibleDestinationsKeepOriginalRequest(destination: String) throws {
    let request = URLRequest(url: try #require(URL(string: destination)))
    #expect(replacement(for: request) == nil)
  }

  @Test
  func methodsAndBodiesKeepOriginalRequest() throws {
    var request = URLRequest(url: try #require(URL(string: "https://target.example/")))
    request.httpMethod = "POST"
    #expect(replacement(for: request) == nil)
    request.httpMethod = "GET"
    request.httpBody = Data("body".utf8)
    #expect(replacement(for: request) == nil)
    request.httpBodyStream = InputStream(data: Data("body".utf8))
    #expect(replacement(for: request) == nil)
  }

  private func replacement(
    for request: URLRequest,
    type: WKNavigationType = .linkActivated,
    sourceURL: URL? = URL(string: "https://source.example/private"),
    sourceIsMainFrame: Bool = true,
    targetIsMainFrame: Bool = true,
    download: Bool = false
  ) -> URLRequest? {
    BrowserLinkNavigation.replacementRequest(
      for: request,
      navigationType: type,
      sourceURL: sourceURL,
      sourceIsMainFrame: sourceIsMainFrame,
      targetIsMainFrame: targetIsMainFrame,
      shouldPerformDownload: download
    )
  }
}
