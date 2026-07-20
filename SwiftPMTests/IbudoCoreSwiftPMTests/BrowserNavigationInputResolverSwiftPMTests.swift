import Foundation
import XCTest

@testable import IbudoCore

final class BrowserNavigationInputResolverSwiftPMTests: XCTestCase {
  func testDuckDuckGoIsTheDefaultSearchEngine() {
    XCTAssertEqual(BrowserSearchEngine.default, .duckDuckGo)
    XCTAssertEqual(BrowserSearchEngine.duckDuckGo.rawValue, "duckduckgo")
  }

  func testResolvesOrdinaryTextWithDuckDuckGo() {
    XCTAssertEqual(
      BrowserNavigationInputResolver.resolve(
        "swift url components",
        searchEngine: .duckDuckGo
      ),
      .embeddedLoad(
        URL(string: "https://duckduckgo.com/?q=swift%20url%20components")!,
        .remoteWeb
      )
    )
  }

  func testResolvesOrdinaryTextWithGoogle() {
    XCTAssertEqual(
      BrowserNavigationInputResolver.resolve(
        "swift url components",
        searchEngine: .google
      ),
      .embeddedLoad(
        URL(string: "https://www.google.com/search?q=swift%20url%20components")!,
        .remoteWeb
      )
    )
  }

  func testPercentEncodesSearchQuery() {
    XCTAssertEqual(
      BrowserNavigationInputResolver.resolve(
        "swift & appkit",
        searchEngine: .duckDuckGo
      ),
      .embeddedLoad(
        URL(string: "https://duckduckgo.com/?q=swift%20%26%20appkit")!,
        .remoteWeb
      )
    )
  }

  func testSpecialCharactersRemainOneQueryValue() throws {
    let query = "Café + & # % ?"
    let result = BrowserNavigationInputResolver.resolve(query, searchEngine: .duckDuckGo)
    guard case .embeddedLoad(let url, .remoteWeb) = result else {
      return XCTFail("Expected a remote search URL")
    }

    let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))

    XCTAssertEqual(components.queryItems, [URLQueryItem(name: "q", value: query)])
  }

  func testAcceptsSearchURLAtMaximumLength() {
    let prefixLength = "https://duckduckgo.com/?q=".count
    let query = String(
      repeating: "a",
      count: BrowserNavigationInputResolver.maximumURLLength - prefixLength
    )

    guard
      case .embeddedLoad(let url, .remoteWeb) = BrowserNavigationInputResolver.resolve(
        query,
        searchEngine: .duckDuckGo
      )
    else {
      return XCTFail("Expected a remote search URL")
    }

    XCTAssertEqual(url.absoluteString.count, BrowserNavigationInputResolver.maximumURLLength)
  }

  func testRejectsSearchURLLongerThanMaximum() {
    XCTAssertEqual(
      BrowserNavigationInputResolver.resolve(
        String(repeating: "a", count: 3_000),
        searchEngine: .duckDuckGo
      ),
      .denied(.searchQueryTooLong)
    )
  }

  func testPreservesExplicitMalformedURLDenial() {
    XCTAssertEqual(
      BrowserNavigationInputResolver.resolve(
        "https://bad host",
        searchEngine: .duckDuckGo
      ),
      .denied(.malformed)
    )
  }

  func testPreservesUnsafeSchemeDenial() {
    XCTAssertEqual(
      BrowserNavigationInputResolver.resolve(
        "javascript:alert(1)",
        searchEngine: .duckDuckGo
      ),
      .denied(.unsafeScheme)
    )
  }

  func testPreservesLocalPathDenial() {
    XCTAssertEqual(
      BrowserNavigationInputResolver.resolve(
        "./notes.txt",
        searchEngine: .duckDuckGo
      ),
      .denied(.relativePath)
    )
  }

  func testPreservesNonSearchPolicyResults() {
    let inputs = [
      "example.com",
      "localhost:5173",
      "https://example.com",
      "mailto:user@example.com",
      "http://exa mple.com",
      "https://",
      "example.com:abc",
      "file:///tmp/file",
      "data:text/plain,hello",
      "ibudo://internal",
    ]

    for input in inputs {
      XCTAssertEqual(
        BrowserNavigationInputResolver.resolve(input, searchEngine: .duckDuckGo),
        BrowserURLPolicy.resolve(input),
        input
      )
    }
  }
}
