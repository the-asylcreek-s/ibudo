import AppKit
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class FilePreviewTextScrollTests: XCTestCase {
  func testSameFileRefreshPreservesViewportForWrappedAndUnwrappedText() {
    for wrapsLines in [false, true] {
      let original = content(lineCount: 500)
      let container = FilePreviewTextHost.makeContainer(
        content: original, wrapsLines: wrapsLines, filePath: "/workspace/notes.txt")
      container.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
      container.layoutSubtreeIfNeeded()
      let scroll = container.scrollView
      let origin = NSPoint(x: wrapsLines ? 0 : 120, y: 1200)
      scroll.contentView.scroll(to: origin)
      scroll.reflectScrolledClipView(scroll.contentView)
      XCTAssertEqual(scroll.contentView.bounds.origin, origin)

      FilePreviewTextHost.update(
        container, content: content(lineCount: 501), wrapsLines: wrapsLines,
        filePath: "/workspace/notes.txt")
      container.layoutSubtreeIfNeeded()

      XCTAssertEqual(scroll.contentView.bounds.origin.x, origin.x, accuracy: 0.5)
      XCTAssertEqual(scroll.contentView.bounds.origin.y, origin.y, accuracy: 0.5)
    }
  }

  func testSameFileRefreshClampsViewportToRemainingText() throws {
    let container = FilePreviewTextHost.makeContainer(content: content(lineCount: 500))
    container.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
    container.layoutSubtreeIfNeeded()
    let scroll = container.scrollView
    scroll.contentView.scroll(to: NSPoint(x: 120, y: 6000))
    scroll.reflectScrolledClipView(scroll.contentView)

    FilePreviewTextHost.update(container, content: content(lineCount: 50))
    container.layoutSubtreeIfNeeded()

    let document = try XCTUnwrap(scroll.documentView)
    let maximumY = max(0, document.frame.height - scroll.contentSize.height)
    XCTAssertGreaterThan(maximumY, 0)
    XCTAssertEqual(scroll.contentView.bounds.origin.y, maximumY, accuracy: 0.5)
    XCTAssertEqual(scroll.contentView.bounds.origin.x, 120, accuracy: 0.5)
  }

  func testSwitchingFilesResetsViewportEvenWhenContentsMatch() {
    let original = content(lineCount: 500)
    let container = FilePreviewTextHost.makeContainer(
      content: original, filePath: "/workspace/first.txt")
    container.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
    container.layoutSubtreeIfNeeded()
    let scroll = container.scrollView
    scroll.contentView.scroll(to: NSPoint(x: 120, y: 1200))
    scroll.reflectScrolledClipView(scroll.contentView)

    FilePreviewTextHost.update(
      container, content: original, filePath: "/workspace/second.txt")
    container.layoutSubtreeIfNeeded()

    XCTAssertEqual(scroll.contentView.bounds.origin, .zero)
  }

  func testRemountedPaneReusesItsTextViewWithoutTakingFocus() throws {
    let cache = FilePreviewTextContainerCache()
    let reuse = FilePreviewTextContainerReuse(cache: cache, paneID: "pane-preview")
    let text = content(lineCount: 500)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.borderless],
      backing: .buffered, defer: false)
    func preview() -> FilePreviewTextView {
      FilePreviewTextView(content: text, filePath: "/workspace/a.txt", reuse: reuse)
    }
    func find(_ view: NSView) -> FilePreviewTextContainerView? {
      view as? FilePreviewTextContainerView ?? view.subviews.lazy.compactMap(find).first
    }
    // Tab switches hide and re-show the pane inside one long-lived host.
    let host = NSHostingView(rootView: AnyView(preview()))
    host.frame = window.contentLayoutRect
    window.contentView = host
    func show(_ visible: Bool) -> FilePreviewTextContainerView? {
      host.rootView = visible ? AnyView(preview()) : AnyView(Color.clear)
      host.layoutSubtreeIfNeeded()
      RunLoop.main.run(until: Date().addingTimeInterval(0.05))
      return find(host)
    }

    let container = try XCTUnwrap(show(true))
    container.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 1200))
    XCTAssertNil(show(false))

    XCTAssertTrue(show(true) === container)
    XCTAssertTrue(container.window === window)
    XCTAssertEqual(container.scrollView.contentView.bounds.origin.y, 1200, accuracy: 0.5)
    XCTAssertFalse(window.firstResponder is NSTextView)

    _ = show(false)
    cache.discard("pane-preview")
    XCTAssertFalse(show(true) === container)
    _ = show(false)

    // A second host for the same pane must not take the view while the first still owns it,
    // even when neither host is in a window yet.
    func offWindowHost() -> NSHostingView<FilePreviewTextView> {
      let host = NSHostingView(rootView: preview())
      host.frame = window.contentLayoutRect
      host.layoutSubtreeIfNeeded()
      return host
    }
    let firstHost = offWindowHost()
    let owned = try XCTUnwrap(find(firstHost))
    let secondHost = offWindowHost()
    XCTAssertTrue(find(firstHost) === owned)
    XCTAssertFalse(find(secondHost) === owned)
  }

  func testRevealAppliesToContentThatArrivesAfterTheRequest() throws {
    let container = FilePreviewTextHost.makeContainer(content: FilePreviewTextContent(text: ""))
    container.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
    container.layoutSubtreeIfNeeded()
    let request = FilePreviewRevealRequest(line: 100, nonce: 1)

    // The pane shows a spinner until the file loads; the request waits for the text.
    FilePreviewTextHost.update(
      container, content: content(lineCount: 500), filePath: "/workspace/a.txt",
      revealRequest: request)
    container.layoutSubtreeIfNeeded()

    let lineTop = try lineTop(100, in: container)
    let origin = container.scrollView.contentView.bounds.origin
    let height = container.scrollView.contentView.bounds.height
    XCTAssertEqual(lineTop - origin.y, height / 3, accuracy: 1)
    XCTAssertEqual(origin.x, 0, accuracy: 0.5)
  }

  func testRevealOnAViewThatHasNoSizeYetWaitsForItsFirstLayout() throws {
    let container = FilePreviewTextHost.makeContainer(
      content: content(lineCount: 500), filePath: "/workspace/a.txt",
      revealRequest: FilePreviewRevealRequest(line: 100, nonce: 1))
    XCTAssertEqual(container.scrollView.contentView.bounds.origin.y, 0)

    container.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
    container.layoutSubtreeIfNeeded()

    let lineTop = try lineTop(100, in: container)
    let clip = container.scrollView.contentView.bounds
    XCTAssertEqual(lineTop - clip.origin.y, clip.height / 3, accuracy: 1)
  }

  func testRevealAppliesOncePerRequestAndAgainForANewOne() throws {
    let container = FilePreviewTextHost.makeContainer(
      content: content(lineCount: 500), filePath: "/workspace/a.txt")
    container.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
    container.layoutSubtreeIfNeeded()
    let scroll = container.scrollView
    func update(_ request: FilePreviewRevealRequest) {
      FilePreviewTextHost.update(
        container, content: content(lineCount: 500), filePath: "/workspace/a.txt",
        revealRequest: request)
      container.layoutSubtreeIfNeeded()
    }
    update(FilePreviewRevealRequest(line: 100, nonce: 1))

    // Scrolling away and a repeated update (a refresh, a remount) leave the view where it is.
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 3000))
    scroll.reflectScrolledClipView(scroll.contentView)
    update(FilePreviewRevealRequest(line: 100, nonce: 1))
    XCTAssertEqual(scroll.contentView.bounds.origin.y, 3000, accuracy: 0.5)

    // A click on another line, or the same line again, is a new request.
    update(FilePreviewRevealRequest(line: 200, nonce: 2))
    let clip = scroll.contentView.bounds
    XCTAssertEqual(try lineTop(200, in: container) - clip.origin.y, clip.height / 3, accuracy: 1)
    update(FilePreviewRevealRequest(line: 200, nonce: 3))
    XCTAssertEqual(
      try lineTop(200, in: container) - scroll.contentView.bounds.origin.y,
      scroll.contentView.bounds.height / 3, accuracy: 1)
  }

  func testRevealPastTheEndLandsOnTheLastLine() throws {
    let container = FilePreviewTextHost.makeContainer(content: FilePreviewTextContent(text: ""))
    container.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
    container.layoutSubtreeIfNeeded()

    FilePreviewTextHost.update(
      container, content: content(lineCount: 500), filePath: "/workspace/a.txt",
      revealRequest: FilePreviewRevealRequest(line: 1_000_000, nonce: 1))
    container.layoutSubtreeIfNeeded()

    let scroll = container.scrollView
    let document = try XCTUnwrap(scroll.documentView)
    let maximumY = document.frame.height - scroll.contentSize.height
    XCTAssertEqual(scroll.contentView.bounds.origin.y, maximumY, accuracy: 0.5)
  }

  func testRevealRangeClampsToTheLinesThatHaveText() {
    let content = FilePreviewTextContent(text: "one\ntwo\n\nfour\n")
    func text(_ line: Int) -> String {
      (content.text as NSString).substring(with: content.revealRange(line: line))
    }
    XCTAssertEqual(text(1), "one")
    XCTAssertEqual(text(3), "")
    XCTAssertEqual(text(4), "four")
    // Line 5 is the empty line after the final line break.
    XCTAssertEqual(text(5), "four")
    XCTAssertEqual(text(99), "four")
    XCTAssertEqual(text(0), "one")
    XCTAssertEqual(text(-4), "one")
    XCTAssertEqual(FilePreviewTextContent(text: "").revealRange(line: 7), NSRange(location: 0, length: 0))
    XCTAssertEqual(
      FilePreviewTextContent(text: "a\nb").revealRange(line: 2), NSRange(location: 2, length: 1))
  }

  private func lineTop(_ line: Int, in container: FilePreviewTextContainerView) throws -> CGFloat {
    let textView = try XCTUnwrap(container.scrollView.documentView as? NSTextView)
    let layoutManager = try XCTUnwrap(textView.layoutManager)
    let range = content(lineCount: 500).revealRange(line: line)
    let glyph = layoutManager.glyphIndexForCharacter(at: range.location)
    return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
      + textView.textContainerOrigin.y
  }

  private func content(lineCount: Int) -> FilePreviewTextContent {
    FilePreviewTextContent(
      text: (1...lineCount).map { "Line \($0) " + String(repeating: "wide ", count: 30) }
        .joined(separator: "\n"))
  }
}
