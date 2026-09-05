import AppKit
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

  private func content(lineCount: Int) -> FilePreviewTextContent {
    FilePreviewTextContent(
      text: (1...lineCount).map { "Line \($0) " + String(repeating: "wide ", count: 30) }
        .joined(separator: "\n"))
  }
}
