import Foundation
import IbudoCore
import XCTest

final class BrowserContractSwiftPMTests: XCTestCase {
  func testProfileIDProvidesStableDefaultValidationAndCodableRoundTrip() throws {
    XCTAssertEqual(BrowserProfileID.default.rawValue, "default")
    XCTAssertThrowsError(try BrowserProfileID("")) { error in
      XCTAssertEqual(error as? BrowserProfileIDValidationError, .empty)
    }
    XCTAssertThrowsError(
      try BrowserProfileID(String(repeating: "a", count: BrowserProfileID.maximumLength + 1))
    ) { error in
      XCTAssertEqual(error as? BrowserProfileIDValidationError, .tooLong)
    }

    let profileID = try BrowserProfileID("work")
    let encoded = try JSONEncoder().encode(profileID)
    let decoded = try JSONDecoder().decode(BrowserProfileID.self, from: encoded)

    XCTAssertEqual(decoded, profileID)
  }

  func testBrowserPaneContextRoundTripsDurableIntentAndBoundedRuntimeMetadata() throws {
    let expectedTitle = String(repeating: "T", count: 256)
    let context = BrowserPaneContext(
      currentURL: URL(string: "https://example.com/start?token=secret#frag"),
      profileID: try BrowserProfileID("work"),
      title: expectedTitle + String(repeating: "T", count: 400),
      lastCommittedURL: URL(string: "https://example.com/committed"),
      isLoading: true,
      estimatedProgress: 1.4,
      canGoBack: true,
      canGoForward: false,
      lastError: BrowserPaneError(code: "network", message: String(repeating: "x", count: 600))
    )

    XCTAssertEqual(context.title, expectedTitle)
    XCTAssertEqual(context.estimatedProgress, 1)
    XCTAssertEqual(context.lastError?.message.count, BrowserPaneError.maximumMessageLength)

    let encoded = try JSONEncoder().encode(context)
    let decoded = try JSONDecoder().decode(BrowserPaneContext.self, from: encoded)

    XCTAssertEqual(decoded, context)
    XCTAssertEqual(decoded.title, expectedTitle)
  }

  func testBrowserTitleResolverUsesExpectedPrecedence() {
    let context = BrowserPaneContext(currentURL: URL(string: "https://example.com/path"))

    XCTAssertEqual(
      BrowserPaneTitleResolver.title(
        userTitleOverride: "Pinned title",
        context: BrowserPaneContext(currentURL: URL(string: "https://example.com"), title: "Page"),
        fallbackPaneTitle: "Browser"
      ),
      "Pinned title"
    )
    XCTAssertEqual(
      BrowserPaneTitleResolver.title(
        userTitleOverride: nil,
        context: BrowserPaneContext(currentURL: URL(string: "https://example.com"), title: "Page"),
        fallbackPaneTitle: "Browser"
      ),
      "Page"
    )
    XCTAssertEqual(
      BrowserPaneTitleResolver.title(
        userTitleOverride: nil,
        context: context,
        fallbackPaneTitle: "Browser"
      ),
      "example.com"
    )
    XCTAssertEqual(
      BrowserPaneTitleResolver.title(
        userTitleOverride: " ",
        context: BrowserPaneContext(currentURL: URL(string: "about:blank")),
        fallbackPaneTitle: "Browser"
      ),
      "about:blank"
    )
    XCTAssertEqual(
      BrowserPaneTitleResolver.title(
        userTitleOverride: nil,
        context: BrowserPaneContext(),
        fallbackPaneTitle: "Browser"
      ),
      "Browser"
    )
  }

  func testURLPolicyOpensASingleLabelHostWithAPort() {
    for input in ["nas:5000", "my-nas:5000/photos?x=1"] {
      XCTAssertEqual(
        BrowserURLPolicy.resolve(input),
        .embeddedLoad(URL(string: "http://\(input)")!, .remoteWeb), input)
    }
    for link in ["tel:911", "sms:40404", "nas:70000", "slack:open"] {
      XCTAssertEqual(
        BrowserURLPolicy.resolve(link), .externalHandoff(URL(string: link)!, .externalHandoff), link)
    }
  }

  func testURLPolicyAllowsHttpHttpsAboutBlankLoopbackAndHostLikeInputs() {
    XCTAssertEqual(
      BrowserURLPolicy.resolve("https://example.com/a?secret=1#frag"),
      .embeddedLoad(URL(string: "https://example.com/a?secret=1#frag")!, .remoteWeb)
    )
    XCTAssertEqual(
      BrowserURLPolicy.resolve("http://example.com/a"),
      .embeddedLoad(URL(string: "http://example.com/a")!, .remoteWeb)
    )
    XCTAssertEqual(BrowserURLPolicy.resolve("about:blank", isEmptyNewPane: true), .emptyNewPane)
    XCTAssertEqual(
      BrowserURLPolicy.resolve("localhost:5173"),
      .embeddedLoad(URL(string: "http://localhost:5173")!, .loopback)
    )
    XCTAssertEqual(
      BrowserURLPolicy.resolve("127.0.0.1:8080"),
      .embeddedLoad(URL(string: "http://127.0.0.1:8080")!, .loopback)
    )
    for wildcard in ["0.0.0.0:3000", "[::]:3000"] {
      XCTAssertEqual(
        BrowserURLPolicy.resolve(wildcard),
        .embeddedLoad(URL(string: "http://\(wildcard)")!, .loopback))
    }
    XCTAssertEqual(
      BrowserURLPolicy.resolve("example.com/path"),
      .embeddedLoad(URL(string: "https://example.com/path")!, .remoteWeb)
    )
    XCTAssertEqual(
      BrowserURLPolicy.resolve("example.com:443"),
      .embeddedLoad(URL(string: "https://example.com:443")!, .remoteWeb)
    )
    XCTAssertEqual(
      BrowserURLPolicy.resolve("example.com:8080/path"),
      .embeddedLoad(URL(string: "https://example.com:8080/path")!, .remoteWeb)
    )
    XCTAssertEqual(
      BrowserURLPolicy.resolve("example.com?x=1"),
      .embeddedLoad(URL(string: "https://example.com?x=1")!, .remoteWeb)
    )
    XCTAssertEqual(
      BrowserURLPolicy.resolve("example.com/search?q=a..b"),
      .embeddedLoad(URL(string: "https://example.com/search?q=a..b")!, .remoteWeb)
    )
    XCTAssertEqual(
      BrowserURLPolicy.resolve("example.com#frag"),
      .embeddedLoad(URL(string: "https://example.com#frag")!, .remoteWeb)
    )
    XCTAssertEqual(
      BrowserURLPolicy.resolve("[::1]"),
      .embeddedLoad(URL(string: "http://[::1]")!, .loopback)
    )
    XCTAssertEqual(
      BrowserURLPolicy.resolve("[::1]:5173"),
      .embeddedLoad(URL(string: "http://[::1]:5173")!, .loopback)
    )
  }

  func testURLPolicyOnlyClassifiesNumericIPv4LoopbackHostsAsLoopback() {
    XCTAssertEqual(
      BrowserURLPolicy.resolve("127.255.255.255:8080"),
      .embeddedLoad(URL(string: "http://127.255.255.255:8080")!, .loopback)
    )
    XCTAssertEqual(
      BrowserURLPolicy.resolve("127.example.com"),
      .embeddedLoad(URL(string: "https://127.example.com")!, .remoteWeb)
    )
    XCTAssertEqual(
      BrowserURLPolicy.resolve("127.0.0.1.evil.com"),
      .embeddedLoad(URL(string: "https://127.0.0.1.evil.com")!, .remoteWeb)
    )
    XCTAssertEqual(
      BrowserURLPolicy.resolve("http://127.0.0.1.evil.com"),
      .embeddedLoad(URL(string: "http://127.0.0.1.evil.com")!, .remoteWeb)
    )
  }

  func testURLPolicyOnlyAllowsExactAboutBlankForEmptyNewPane() {
    XCTAssertEqual(BrowserURLPolicy.resolve("about:blank", isEmptyNewPane: true), .emptyNewPane)
    XCTAssertEqual(
      BrowserURLPolicy.resolve("about:blank", isEmptyNewPane: false),
      .denied(.aboutBlankRequiresEmptyPane)
    )
    XCTAssertEqual(BrowserURLPolicy.resolve("about:config"), .denied(.unsupportedScheme))
    XCTAssertEqual(BrowserURLPolicy.resolve("ABOUT:BLANK", isEmptyNewPane: true), .denied(.unsupportedScheme))
    XCTAssertEqual(BrowserURLPolicy.resolve("about:blank?x=1", isEmptyNewPane: true), .denied(.unsupportedScheme))
  }

  func testURLPolicyTreatsEmptyPortSyntaxAsMalformed() {
    XCTAssertEqual(BrowserURLPolicy.resolve("localhost:"), .denied(.malformed))
    XCTAssertEqual(BrowserURLPolicy.resolve("localhost:/path"), .denied(.malformed))
    XCTAssertEqual(BrowserURLPolicy.resolve("localhost:?x=1"), .denied(.malformed))
    XCTAssertEqual(BrowserURLPolicy.resolve("127.0.0.1:/path"), .denied(.malformed))
    XCTAssertEqual(BrowserURLPolicy.resolve("[::1]:/path"), .denied(.malformed))
    XCTAssertEqual(BrowserURLPolicy.resolve("example.com:"), .denied(.malformed))
    XCTAssertEqual(BrowserURLPolicy.resolve("http://localhost:"), .denied(.malformed))
    XCTAssertEqual(BrowserURLPolicy.resolve("example.com:/path"), .denied(.malformed))
  }

  func testURLPolicyTreatsNonnumericHostPortsAsMalformed() {
    XCTAssertEqual(BrowserURLPolicy.resolve("example.com:abc"), .denied(.malformed))
    XCTAssertEqual(BrowserURLPolicy.resolve("example.com:abc/path"), .denied(.malformed))
  }

  func testURLPolicyDeniesUnsafeMalformedLocalRelativeAndSearchInputs() {
    for input in [
      "about:blank",
      "/Users/asyl/index.html",
      "./index.html",
      "../index.html",
      "file:///Users/asyl/index.html",
      "javascript:alert(1)",
      "data:text/html,hello",
      "blob:https://example.com/id",
      "ibudo://internal",
      "ibudo-local-control://open",
      "not a url",
      "http://",
      "https://exa mple.com",
    ] {
      guard case .denied = BrowserURLPolicy.resolve(input) else {
        XCTFail("Expected denied result for \(input)")
        continue
      }
    }
  }

  func testURLPolicyClassifiesExternalHandoffSchemesWithoutEmbeddedLoad() {
    XCTAssertTrue(BrowserURLPolicy.resolve("mailto:user@example.com").isExternalHandoff)
    XCTAssertTrue(BrowserURLPolicy.resolve("tel:+15551234567").isExternalHandoff)
    XCTAssertTrue(BrowserURLPolicy.resolve("obsidian://open?vault=Notes").isExternalHandoff)
  }

  func testDiagnosticAttributesRedactQueriesAndFragments() {
    let attributes = BrowserURLPolicy.diagnosticAttributes(
      for: URL(string: "https://example.com/path?token=secret#frag")!,
      classification: .remoteWeb
    )

    XCTAssertEqual(attributes.scheme, "https")
    XCTAssertEqual(attributes.host, "example.com")
    XCTAssertEqual(attributes.classification, .remoteWeb)
    XCTAssertEqual(attributes.redactedDescription, "scheme=https host=example.com class=remote_web")
    XCTAssertFalse(attributes.redactedDescription.contains("token"))
    XCTAssertFalse(attributes.redactedDescription.contains("frag"))
  }
}
