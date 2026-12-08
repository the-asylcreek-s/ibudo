import AppKit
@testable import IbudoAppShell
import IbudoCore
import XCTest

@MainActor
final class FilePreviewSyntaxTests: XCTestCase {
  func testColorsUseUTF16OffsetsWithoutChangingTextSelectionOrViewport() async throws {
    for wrapsLines in [false, true] {
      let source = "😀 let value = 1\n" + String(repeating: "let other = 2\n", count: 100)
      let gate = TokenGate()
      let container = FilePreviewTextHost.makeContainer(
        content: FilePreviewTextContent(text: source), wrapsLines: wrapsLines,
        filePath: "/workspace/source.SWIFT",
        syntaxHighlight: { source, language in
          XCTAssertEqual(language, "swift")
          XCTAssertTrue(source.hasPrefix("😀 let"))
          return await gate.wait()
        })
      container.frame = NSRect(x: 0, y: 0, width: 300, height: 160)
      container.layoutSubtreeIfNeeded()
      let textView = try XCTUnwrap(container.scrollView.documentView as? NSTextView)
      let selection = NSRange(location: 3, length: 3)
      textView.setSelectedRange(selection)
      container.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 400))
      let origin = container.scrollView.contentView.bounds.origin
      let frame = textView.frame
      await gate.resolve([NativeSyntaxToken(offset: 3, length: 3, color: "#fb4934")])
      await container.syntax.task?.value

      XCTAssertEqual(color(in: textView, at: 3), NSColor(hex: "#fb4934"))
      XCTAssertNil(color(in: textView, at: 2))
      XCTAssertEqual(textView.string, source)
      XCTAssertEqual(textView.selectedRange(), selection)
      XCTAssertEqual(container.scrollView.contentView.bounds.origin, origin)
      XCTAssertEqual(textView.frame, frame)
      XCTAssertNil(
        textView.layoutManager?.temporaryAttribute(
          .foregroundColor, atCharacterIndex: 3, effectiveRange: nil))
    }
  }

  func testCanonicallyEquivalentReloadAppliesItsExactText() throws {
    let composed = "caf\u{E9}\n"
    let decomposed = "cafe\u{301}\n"
    XCTAssertEqual(composed, decomposed, "Swift equates canonically equivalent strings")
    let container = FilePreviewTextHost.makeContainer(content: FilePreviewTextContent(text: composed))
    FilePreviewTextHost.update(container, content: FilePreviewTextContent(text: decomposed))
    let textView = try XCTUnwrap(container.scrollView.documentView as? NSTextView)
    XCTAssertEqual((textView.string as NSString).length, (decomposed as NSString).length)
  }

  func testChangedSourceClearsColorsAndRejectsLateCompletion() async throws {
    let content = FilePreviewTextContent(text: "let first = 1")
    let first = TokenGate()
    let container = FilePreviewTextHost.makeContainer(
      content: content, filePath: "/workspace/source.swift",
      syntaxHighlight: { _, _ in await first.wait() })
    let originalTask = container.syntax.task
    await first.waitUntilStarted()
    let replacement = TokenGate()
    FilePreviewTextHost.update(
      container, content: FilePreviewTextContent(text: "let second = 2"),
      filePath: "/workspace/source.swift", syntaxHighlight: { _, _ in await replacement.wait() })
    await replacement.resolve([NativeSyntaxToken(offset: 0, length: 3, color: "#b8bb26")])
    await container.syntax.task?.value
    await first.resolve([NativeSyntaxToken(offset: 0, length: 3, color: "#fb4934")])
    await originalTask?.value
    let textView = try XCTUnwrap(container.scrollView.documentView as? NSTextView)
    XCTAssertEqual(color(in: textView, at: 0), NSColor(hex: "#b8bb26"))

    FilePreviewTextHost.update(
      container, content: FilePreviewTextContent(text: "plain text"),
      filePath: "/workspace/source.swift",
      syntaxHighlight: { _, _ in throw CocoaError(.fileReadUnknown) })
    XCTAssertNil(color(in: textView, at: 0))
    await container.syntax.task?.value
    XCTAssertNil(color(in: textView, at: 0))
    XCTAssertEqual(textView.string, "plain text")
  }

  func testPathChangeRetokenizesIdenticalTextAndDismantleRejectsLateResult() async throws {
    let content = FilePreviewTextContent(text: "FROM image")
    let first = TokenGate()
    let container = FilePreviewTextHost.makeContainer(
      content: content, filePath: "/workspace/Dockerfile",
      syntaxHighlight: { _, language in
        XCTAssertEqual(language, "dockerfile")
        return await first.wait()
      })
    let firstTask = container.syntax.task
    await first.waitUntilStarted()
    let second = TokenGate()
    FilePreviewTextHost.update(
      container, content: content, filePath: "/workspace/plain.txt",
      syntaxHighlight: { _, language in
        XCTAssertEqual(language, "txt")
        return await second.wait()
      })
    let secondTask = container.syntax.task
    await second.waitUntilStarted()
    FilePreviewTextHost.dismantleNSView(container, coordinator: ())
    await second.resolve([NativeSyntaxToken(offset: 0, length: 4, color: "#b8bb26")])
    await first.resolve([NativeSyntaxToken(offset: 0, length: 4, color: "#fb4934")])
    await firstTask?.value
    await secondTask?.value
    let textView = try XCTUnwrap(container.scrollView.documentView as? NSTextView)
    XCTAssertNil(color(in: textView, at: 0))
    XCTAssertNil(container.syntax.task)
  }

  func testUnchangedSourceReusesColorsAcrossWrappingAndCommentUpdates() async throws {
    let content = FilePreviewTextContent(text: "let value = 1")
    let gate = TokenGate()
    let highlight: FilePreviewSyntaxHighlighter = { _, _ in await gate.wait() }
    let container = FilePreviewTextHost.makeContainer(
      content: content, filePath: "/workspace/file.swift", syntaxHighlight: highlight)
    await gate.resolve([NativeSyntaxToken(offset: 0, length: 3, color: "#fb4934")])
    await container.syntax.task?.value
    FilePreviewTextHost.update(
      container, content: content, wrapsLines: true, filePath: "/workspace/file.swift",
      syntaxHighlight: highlight,
      pendingSourceCommentRange: try ComposerSourceLineRange(startLine: 1, endLine: 1))
    await container.syntax.task?.value
    let calls = await gate.calls
    XCTAssertEqual(calls, 1)
    let textView = try XCTUnwrap(container.scrollView.documentView as? NSTextView)
    XCTAssertEqual(color(in: textView, at: 0), NSColor(hex: "#fb4934"))
  }

  func testSyntaxThemeChangeRehighlightsOnRefresh() async throws {
    let gate = TokenGate()
    await gate.resolve([NativeSyntaxToken(offset: 0, length: 3, color: "#fb4934")])
    let container = FilePreviewTextHost.makeContainer(
      content: FilePreviewTextContent(text: "let value = 1"), filePath: "/workspace/file.swift",
      syntaxHighlight: { _, _ in await gate.wait() })
    await container.syntax.task?.value
    container.refreshTheme()
    await container.syntax.task?.value
    var calls = await gate.calls
    XCTAssertEqual(calls, 1, "Refreshing without a syntax change keeps the colours")

    var themed = ThemeDefinition.gruvboxDark
    themed.id = "syntax-revision-test"
    themed.syntax = [.init(scopes: ["comment"], foreground: ThemeColor(hex: "#112233"))]
    ThemeState.shared.apply(themed)
    defer { ThemeState.shared.apply(.gruvboxDark) }
    container.refreshTheme()
    await container.syntax.task?.value
    calls = await gate.calls
    XCTAssertEqual(calls, 2)
  }

  private func color(in textView: NSTextView, at index: Int) -> NSColor? {
    guard let layout = textView.layoutManager, let drawing = layout.delegate as? NativeSyntaxDrawing
    else {
      return nil
    }
    var range = NSRange(location: 0, length: (textView.string as NSString).length)
    return drawing.layoutManager(
      layout, shouldUseTemporaryAttributes: [:], forDrawingToScreen: true,
      atCharacterIndex: index, effectiveRange: &range)?[.foregroundColor] as? NSColor
  }
}

private actor TokenGate {
  private var continuation: CheckedContinuation<[NativeSyntaxToken], Never>?
  private var result: [NativeSyntaxToken]?
  private var started: CheckedContinuation<Void, Never>?
  private(set) var calls = 0

  func wait() async -> [NativeSyntaxToken] {
    calls += 1
    started?.resume()
    started = nil
    if let result { return result }
    return await withCheckedContinuation { continuation = $0 }
  }

  func waitUntilStarted() async {
    guard calls == 0 else { return }
    await withCheckedContinuation { started = $0 }
  }

  func resolve(_ tokens: [NativeSyntaxToken]) {
    result = tokens
    continuation?.resume(returning: tokens)
    continuation = nil
  }
}
