import AppKit
import Foundation
import IbudoAppShell
import IbudoCore
import IbudoPaneRuntime
import SwiftUI
import XCTest

@MainActor
final class BrowserPaneViewModelTests: XCTestCase {
  func testValidAddressCallsDirectLoadCallbackWithNormalizedURL() throws {
    var viewModel = BrowserPaneViewModel(request: request())
    var navigationRequests: [BrowserPaneNavigationRequest] = []

    viewModel.addressText = "example.com/docs"
    viewModel.submitAddress { navigationRequests.append($0) }

    XCTAssertEqual(
      navigationRequests,
      [.load(try XCTUnwrap(URL(string: "https://example.com/docs")))]
    )
    XCTAssertNil(viewModel.validationMessage)
    XCTAssertEqual(viewModel.addressText, "https://example.com/docs")
  }

  func testOrdinaryTextSearchesWithDuckDuckGo() throws {
    var viewModel = BrowserPaneViewModel(request: request())
    var navigationRequests: [BrowserPaneNavigationRequest] = []

    viewModel.addressText = "swift url components"
    viewModel.submitAddress { navigationRequests.append($0) }

    XCTAssertEqual(
      navigationRequests,
      [.load(try XCTUnwrap(URL(string: "https://duckduckgo.com/?q=swift%20url%20components")))]
    )
    XCTAssertNil(viewModel.validationMessage)
  }

  func testOrdinaryTextSearchesWithGoogleWhenConfigured() throws {
    var viewModel = BrowserPaneViewModel(request: request(), searchEngine: .google)
    var navigationRequests: [BrowserPaneNavigationRequest] = []

    viewModel.addressText = "swift url components"
    viewModel.submitAddress { navigationRequests.append($0) }

    XCTAssertEqual(
      navigationRequests,
      [
        .load(
          try XCTUnwrap(URL(string: "https://www.google.com/search?q=swift%20url%20components")))
      ]
    )
    XCTAssertNil(viewModel.validationMessage)
  }

  func testOverlongSearchShowsSpecificValidationMessage() {
    var viewModel = BrowserPaneViewModel(request: request())

    viewModel.addressText = String(repeating: "a", count: 3_000)
    viewModel.submitAddress { _ in XCTFail("Unexpected navigation") }

    XCTAssertEqual(viewModel.validationMessage, "Search query is too long.")
  }

  func testAddressFieldSubmitDisplaysAcceptedCanonicalURL() {
    var text = "swift url components"
    let textBinding = Binding(
      get: { text },
      set: { text = $0 }
    )
    let coordinator = BrowserAddressField.Coordinator(
      text: textBinding,
      placeholder: "Search or enter URL",
      isFocused: .constant(true),
      claimPaneFocus: {},
      onSubmit: {
        text = "https://duckduckgo.com/?q=swift%20url%20components"
      }
    )
    let textField = NSTextField(string: text)

    coordinator.submit(textField)

    XCTAssertEqual(
      textField.stringValue,
      "https://duckduckgo.com/?q=swift%20url%20components"
    )
  }

  func testAboutBlankCallsEmptyPaneCallback() throws {
    var viewModel = BrowserPaneViewModel(request: request())
    var navigationRequests: [BrowserPaneNavigationRequest] = []

    viewModel.addressText = "about:blank"
    viewModel.submitAddress { navigationRequests.append($0) }

    XCTAssertEqual(
      navigationRequests,
      [.emptyNewPane(try XCTUnwrap(URL(string: "about:blank")))]
    )
    XCTAssertNil(viewModel.validationMessage)
  }

  func testExternalSchemeCallsTypedHandoffCallback() throws {
    var viewModel = BrowserPaneViewModel(request: request())
    var navigationRequests: [BrowserPaneNavigationRequest] = []

    viewModel.addressText = "mailto:person@example.com"
    viewModel.submitAddress { navigationRequests.append($0) }

    XCTAssertEqual(
      navigationRequests,
      [.externalHandoff(try XCTUnwrap(URL(string: "mailto:person@example.com")))]
    )
    XCTAssertNil(viewModel.validationMessage)
  }

  func testContextUpdateDoesNotClobberEditedAddressText() throws {
    let initialURL = try XCTUnwrap(URL(string: "https://example.com"))
    let updatedURL = try XCTUnwrap(URL(string: "https://example.com/updated"))
    var viewModel = BrowserPaneViewModel(
      request: request(context: BrowserPaneContext(currentURL: initialURL))
    )

    viewModel.addressText = "example.org"
    viewModel.update(request: request(context: BrowserPaneContext(currentURL: updatedURL)))

    XCTAssertEqual(viewModel.addressText, "example.org")
    XCTAssertEqual(viewModel.title, "example.com")
  }

  func testFocusedEmptyPaneRequestsAddressFocus() {
    let viewModel = BrowserPaneViewModel(request: request(isKeyboardFocused: true))

    XCTAssertTrue(viewModel.shouldFocusAddressFieldWhenPaneReceivesKeyboardFocus)
  }

  func testFocusedLoadedPaneDoesNotRequestAddressFocus() throws {
    let url = try XCTUnwrap(URL(string: "https://example.com"))
    let viewModel = BrowserPaneViewModel(
      request: request(
        context: BrowserPaneContext(currentURL: url),
        isKeyboardFocused: true
      )
    )

    XCTAssertFalse(viewModel.shouldFocusAddressFieldWhenPaneReceivesKeyboardFocus)
  }

  private func request(
    context: BrowserPaneContext = BrowserPaneContext(),
    isKeyboardFocused: Bool = true
  ) -> PaneContentRenderRequest {
    PaneContentRenderRequest(
      paneContentID: "pane-1",
      displayIndex: 1,
      title: "Browser",
      kind: .browser,
      paneContent: PaneContentRecord(
        id: "pane-1",
        displayIndex: 1,
        kind: .browser,
        browserContext: context,
        fallbackTitle: "Browser"
      ),
      isKeyboardFocused: isKeyboardFocused
    )
  }
}
