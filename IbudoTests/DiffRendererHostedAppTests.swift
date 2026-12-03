import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiffRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class DiffRendererHostedAppTests: XCTestCase {
  func testNativeFocusAndProjectionUpdatePreserveWrappedTextSelectionAndScroll() async throws {
    _ = NSApplication.shared
    let session = NativeDiffPaneSession(paneID: "geometry-pane", intentConsumer: DisabledDiffRendererIntentConsumer(), dispatch: { _ in .unavailable(ActionUnavailable(reason: "Unused here.", diagnosticCode: "unused")) })
    let lines = (1...120).map { (index: Int) in
      DiffLine(lineID: "line-\(index)", kind: .addition, oldLineNumber: nil, newLineNumber: index,
        content: "let value\(index) = " + String(repeating: "someLongFunction(argument) ", count: 5))
    }
    let file = DiffFile(fileID: "file", displayPath: "Sources/App.swift", oldDisplayPath: nil,
      status: .modified, stats: DiffStats(additions: 120, deletions: 0), language: "swift",
      isBinary: false, isGenerated: false, sizeClass: .renderable, sizeReasons: [],
      hunks: [DiffHunk(hunkID: "hunk", header: "@@ -0,0 +1,120 @@",
        oldRange: DiffRange(start: 0, count: 0), newRange: DiffRange(start: 1, count: 120), lines: lines)],
      fallback: nil, lane: .unstaged)
    let document = DiffDocument(documentID: "geometry", sourceKey: "geometry", generation: 1,
      files: [file], summary: DiffDocumentSummary(filesChanged: 1, additions: 120, deletions: 0),
      renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 262_144),
      capabilities: DiffRendererCapabilities(navigation: true, copy: true, fileAction: false, discardHunk: false, commentChip: true))
    try await session.render(document, identity: DiffRendererIdentity(requestID: "request", paneID: "geometry-pane", documentID: "geometry", generation: 1))
    try await session.activateFile("file")
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = session.hostView
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil); window.contentView = nil }
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while !descendants(session.hostView).contains(where: { $0 is GitSidebarDiffTextView }), ContinuousClock.now < deadline {
      session.hostView.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(20))
    }
    let text = try XCTUnwrap(descendants(session.hostView).compactMap { $0 as? GitSidebarDiffTextView }.first)
    let range = (text.string as NSString).range(of: "let value61")
    XCTAssertNotEqual(range.location, NSNotFound)
    text.setSelectedRange(range)
    text.scrollRangeToVisible(range)
    let frame = text.frame
    let selection = text.selectedRange()
    let clip = text.enclosingScrollView?.contentView.bounds.origin
    _ = session.focus()
    try await session.updateDiffPane(document)
    session.hostView.layoutSubtreeIfNeeded()
    let retained = try XCTUnwrap(descendants(session.hostView).compactMap { $0 as? GitSidebarDiffTextView }.first)
    XCTAssertTrue(retained === text)
    XCTAssertEqual(retained.selectedRange(), selection)
    XCTAssertEqual(retained.frame, frame)
    XCTAssertEqual(retained.enclosingScrollView?.contentView.bounds.origin, clip)
    XCTAssertFalse(descendants(session.hostView).contains { String(describing: type(of: $0)).contains("WKWebView") })
    await session.release()
  }

  private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
}
