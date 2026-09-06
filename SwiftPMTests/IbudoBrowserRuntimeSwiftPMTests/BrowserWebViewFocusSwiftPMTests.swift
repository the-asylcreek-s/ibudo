import AppKit
import Testing
import WebKit

@testable import IbudoBrowserRuntime

@MainActor
@Suite("BrowserWebViewFocusSwiftPMTests")
struct BrowserWebViewFocusSwiftPMTests {
  @Test
  func backgroundWebViewRejectsImplicitFocus() throws {
    let window = NSWindow()
    let container = NSView()
    let sentinel = FocusSentinelView()
    let webView = FocusManagedWKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    window.contentView = container
    container.addSubview(sentinel)
    container.addSubview(webView)
    webView.allowsImplicitFocus = false
    #expect(window.makeFirstResponder(sentinel))
    webView.prepareForImplicitFocusAttempt()

    _ = window.makeFirstResponder(webView)

    #expect(window.firstResponder === sentinel)
  }

  @Test
  func authorizedBrowserFocusSucceedsWhileImplicitFocusIsDisabled() throws {
    let window = NSWindow()
    let container = NSView()
    let sentinel = FocusSentinelView()
    let webView = FocusManagedWKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    window.contentView = container
    container.addSubview(sentinel)
    container.addSubview(webView)
    webView.allowsImplicitFocus = false
    #expect(window.makeFirstResponder(sentinel))

    let focused = webView.performAuthorizedFocus(in: window)

    #expect(focused)
    #expect(window.firstResponder === webView)
  }

  @Test
  func productionAdapterRestoresCapturedDescendantWhileImplicitFocusIsDisabled() {
    let window = NSWindow()
    let adapter = WKBrowserWebView(
      configuration: BrowserWebViewConfiguration(
        paneContentID: "browser-a", profileID: .default,
        dataStore: BrowserProfileDataStore(profileID: .default, websiteDataStore: .nonPersistent()),
        externalNavigationPolicy: .declining))
    window.contentView = adapter.hostView
    let captured = NSTextView(frame: NSRect(x: 0, y: 0, width: 120, height: 60))
    let palette = NSTextView(frame: NSRect(x: 0, y: 60, width: 120, height: 60))
    adapter.hostView.addSubview(captured)
    adapter.hostView.addSubview(palette)
    #expect(window.makeFirstResponder(captured))
    captured.string = "retained input"
    captured.setSelectedRange(NSRange(location: 3, length: 4))
    #expect(window.makeFirstResponder(palette))
    adapter.setAllowsImplicitFocus(false)

    #expect(adapter.restoreFocus(to: captured) == .focused)

    #expect(window.firstResponder === captured)
    #expect(captured.string == "retained input")
    #expect(captured.selectedRange() == NSRange(location: 3, length: 4))
    let foreign = NSTextView()
    #expect(adapter.restoreFocus(to: foreign) == .focusRejected)
    #expect(window.firstResponder === captured)
  }

  @Test
  func authorizedFocusDoesNotRedirectWebKitReassertionToPreviousResponder() {
    let window = NSWindow()
    let container = NSView()
    let sentinel = FocusSentinelView()
    let webView = FocusManagedWKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    window.contentView = container
    container.addSubview(sentinel)
    container.addSubview(webView)
    #expect(window.makeFirstResponder(sentinel))
    webView.prepareForImplicitFocusAttempt()
    #expect(webView.performAuthorizedFocus(in: window))

    #expect(webView.becomeFirstResponder())

    #expect(window.firstResponder === webView)
    #expect(window.makeFirstResponder(sentinel))
    webView.allowsImplicitFocus = false
    _ = window.makeFirstResponder(webView)
    #expect(window.firstResponder === sentinel)
  }

  @Test
  func implicitFocusSucceedsWhenBrowserOwnsKeyboardFocus() throws {
    let window = NSWindow()
    let container = NSView()
    let sentinel = FocusSentinelView()
    let webView = FocusManagedWKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    window.contentView = container
    container.addSubview(sentinel)
    container.addSubview(webView)
    #expect(window.makeFirstResponder(sentinel))
    webView.allowsImplicitFocus = true

    let focused = window.makeFirstResponder(webView)

    #expect(focused)
    #expect(window.firstResponder === webView)
  }
}

private final class FocusSentinelView: NSView {
  override var acceptsFirstResponder: Bool {
    true
  }
}
