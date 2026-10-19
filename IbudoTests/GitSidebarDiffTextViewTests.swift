import AppKit
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitSidebarDiffTextViewTests: XCTestCase {
  func testHeightEndsAtLastSourceRowWithoutSyntheticEmptyParagraph() throws {
    for lines in [["short"], ["short", ""], [String(repeating: "wrapped code ", count: 30), "", ""]] {
      let view = GitSidebarDiffTextView()
      view.update(hunks: [hunk(lines)])
      for width: CGFloat in [180, 700] {
        let size = view.size(for: width)
        let layout = try XCTUnwrap(view.layoutManager)
        let lastRow = layout.lineFragmentRect(forGlyphAt: layout.numberOfGlyphs - 1, effectiveRange: nil)
        XCTAssertEqual(size.height, ceil(lastRow.maxY + 4),
          "Keep real blank source rows without allocating the extra paragraph after their terminator")
      }
    }
    let empty = GitSidebarDiffTextView()
    XCTAssertEqual(empty.size(for: 500).height, 0)
  }

  func testWordHighlightingPreservesTextWrappingAndSelection() throws {
    let old = "let emoji = 👩🏽‍💻; " + String(repeating: "shared wrapping context ", count: 12) + "oldValue"
    let new = old.replacingOccurrences(of: "oldValue", with: "newValue")
    let replacement = DiffHunk(hunkID: "replacement", header: "", oldRange: DiffRange(start: 1, count: 1),
      newRange: DiffRange(start: 1, count: 1), lines: hunk([old], kind: .deletion).lines + [
        DiffLine(lineID: "new", kind: .addition, oldLineNumber: nil, newLineNumber: 1, content: new)
      ])
    let view = GitSidebarDiffTextView()
    view.update(hunks: [replacement])
    let layout = try XCTUnwrap(view.layoutManager)
    let oldRange = (view.string as NSString).range(of: "oldValue")
    let newRange = (view.string as NSString).range(of: "newValue")
    XCTAssertNotNil(layout.temporaryAttribute(.backgroundColor, atCharacterIndex: oldRange.location, effectiveRange: nil))
    XCTAssertNotNil(layout.temporaryAttribute(.backgroundColor, atCharacterIndex: newRange.location, effectiveRange: nil))
    XCTAssertNil(layout.temporaryAttribute(.backgroundColor, atCharacterIndex: 0, effectiveRange: nil))
    XCTAssertEqual(view.string, old + "\n" + new + "\n")
    XCTAssertEqual(layout.firstUnlaidCharacterIndex(), 0)
    let container = try XCTUnwrap(view.textContainer)
    for width: CGFloat in [220, 700, 320] {
      let size = view.size(for: width)
      let highlightedRect = layout.usedRect(for: container)
      let plain = GitSidebarDiffTextView()
      plain.update(hunks: [hunk([old, new])])
      XCTAssertEqual(size, plain.size(for: width))
      XCTAssertEqual(highlightedRect, plain.layoutManager?.usedRect(for: plain.textContainer!))
    }
    view.setSelectedRange(newRange)
    view.update(hunks: [replacement])
    XCTAssertEqual(view.selectedRange(), newRange)
    XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), "newValue")
    view.update(hunks: [hunk([old, new])])
    XCTAssertNil(layout.temporaryAttribute(.backgroundColor, atCharacterIndex: newRange.location, effectiveRange: nil),
      "Refreshing to different hunks must clear old highlights")
  }

  func testFinalEmptyChangedLineHasAGlyphFragment() throws {
    for kind in [DiffLineKind.addition, .deletion] {
      let view = GitSidebarDiffTextView()
      view.update(hunks: [hunk(["Unicode 👩🏽‍💻 é", ""], kind: kind)])
      _ = view.size(for: 500)
      let layout = try XCTUnwrap(view.layoutManager)
      let finalCharacter = (view.string as NSString).length - 1
      var finalRowWasEnumerated = false
      layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) {
        _, _, _, glyphs, _ in
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        if NSLocationInRange(finalCharacter, characters) { finalRowWasEnumerated = true }
      }
      XCTAssertEqual(view.string.suffix(2), "\n\n")
      XCTAssertTrue(finalRowWasEnumerated, "The last empty row must participate in gutter/background drawing")
    }
  }

  func testWrappingRecomputesHeightWhenWidthOrContentChanges() {
    let view = GitSidebarDiffTextView()
    view.update(hunks: [hunk([String(repeating: "wrapped code 👩🏽‍💻 ", count: 40)])])
    let narrow = view.size(for: 180)
    let wide = view.size(for: 700)
    XCTAssertGreaterThan(narrow.height, wide.height)
    XCTAssertEqual(view.size(for: 180), narrow)

    view.update(hunks: [hunk(["short"])])
    XCTAssertLessThan(view.size(for: 180).height, narrow.height)
  }

  func testIdenticalUpdatePreservesUnicodeSelectionWithoutGutterText() {
    let view = GitSidebarDiffTextView()
    let content = "let emoji = \"👩🏽‍💻\""
    let hunks = [hunk([content])]
    view.update(hunks: hunks)
    _ = view.size(for: 300)
    let selection = (view.string as NSString).range(of: content)
    view.setSelectedRange(selection)

    view.update(hunks: hunks)
    XCTAssertEqual(view.selectedRange(), selection)
    XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), content)
    XCTAssertFalse(view.isEditable)
    XCTAssertTrue(view.isSelectable)

    view.update(hunks: [hunk([""])])
    XCTAssertLessThanOrEqual(NSMaxRange(view.selectedRange()), (view.string as NSString).length)
  }

  func testInstallingTextDefersLayoutUntilTheWrappingWidthIsKnown() throws {
    let view = GitSidebarDiffTextView()
    view.update(hunks: [hunk((1...1_000).map { "row \($0) Unicode 👩🏽‍💻" })])
    let layout = try XCTUnwrap(view.layoutManager)
    XCTAssertEqual(layout.firstUnlaidCharacterIndex(), 0,
      "Installing text must not lay out the document in the initial zero-width container")
    _ = view.size(for: 400)
    XCTAssertEqual(layout.firstUnlaidCharacterIndex(), (view.string as NSString).length)
  }

  func testTenThousandLinePreviewIncludesLastLineAndReleasesOldContent() {
    let view = GitSidebarDiffTextView()
    let lines = (1...10_000).map { "row \($0) Unicode 👩🏽‍💻" }
    view.update(hunks: [hunk(lines)])
    _ = view.size(for: 400)
    XCTAssertTrue(view.string.hasSuffix("row 10000 Unicode 👩🏽‍💻\n"))
    let lastLine = (view.string as NSString).range(of: "row 10000 Unicode 👩🏽‍💻")
    view.setSelectedRange(lastLine)
    XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), "row 10000 Unicode 👩🏽‍💻")
    view.update(hunks: [hunk(["short"])])
    XCTAssertFalse(view.string.contains("row 10000"))
    XCTAssertLessThan(view.size(for: 400).height, 100)
  }

  func testHostedDiffUsesAllocatedWidthAfterResizing() throws {
    let hunks = [hunk([
      "mini remote preview marker FhL0Ee", "base line",
      "remote working-tree addition", "remote refresh verified FhL0Ee"
    ])]
    let host = NSHostingView(rootView: hostedDiff(hunks))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 400),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    for width: CGFloat in [240, 900, 400, 1200] {
      window.setContentSize(NSSize(width: width, height: 400))
      try assertHostedLayout(host)
    }
    // Refreshing content must restore the drawing width even when the frame size stays the same.
    host.rootView = hostedDiff([hunk([
      "updated remote preview marker", "updated base line",
      "updated working-tree addition", "updated refresh verification"
    ])])
    try assertHostedLayout(host)
  }

  private func hostedDiff(_ hunks: [DiffHunk]) -> some View {
    HSplitView {
      GeometryReader { geometry in
        ScrollView {
          VStack(spacing: 0) {
            Text("preview.txt").frame(maxWidth: .infinity, minHeight: 34)
            GitSidebarDiffText(hunks: hunks).frame(width: geometry.size.width)
          }
        }
      }.frame(minWidth: 120, maxWidth: .infinity)
    }
  }

  private func assertHostedLayout(_ host: NSView, file: StaticString = #filePath, line: UInt = #line) throws {
    for _ in 0..<5 {
      host.layoutSubtreeIfNeeded()
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    let text = try XCTUnwrap(descendants(host).compactMap { $0 as? GitSidebarDiffTextView }.first)
    let container = try XCTUnwrap(text.textContainer)
    let layout = try XCTUnwrap(text.layoutManager)
    XCTAssertEqual(container.containerSize.width, text.bounds.width - text.textContainerOrigin.x - 5, accuracy: 1,
      "Text must wrap to its allocated view width, not a speculative size proposal", file: file, line: line)
    layout.ensureLayout(for: container)
    let lastRow = layout.lineFragmentRect(forGlyphAt: layout.numberOfGlyphs - 1, effectiveRange: nil)
    XCTAssertLessThanOrEqual(lastRow.maxY + text.textContainerOrigin.y, text.bounds.height,
      "The last wrapped line must fit inside the text view and its background", file: file, line: line)
  }

  private func descendants(_ view: NSView) -> [NSView] {
    view.subviews.flatMap { [$0] + descendants($0) }
  }

  private func hunk(_ lines: [String], kind: DiffLineKind = .addition) -> DiffHunk {
    DiffHunk(hunkID: "file:hunk", header: "@@ -1,1 +1,\(lines.count) @@",
      oldRange: DiffRange(start: 1, count: 1), newRange: DiffRange(start: 1, count: lines.count),
      lines: lines.enumerated().map { offset, content in
        DiffLine(lineID: "file:\(offset)", kind: kind,
          oldLineNumber: kind == .addition ? nil : offset + 1,
          newLineNumber: kind == .deletion ? nil : offset + 1, content: content)
      })
  }
}
