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
