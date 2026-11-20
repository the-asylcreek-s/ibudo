import AppKit
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitSidebarDiffTextViewTests: XCTestCase {
  func testRetainedHiddenDiffReleasesKeyboardFocusAndReusesTextView() throws {
    let hunks = [hunk(["retained diff"])]
    func content(active: Bool) -> some View {
      GitSidebarDiffText(hunks: hunks)
        .opacity(active ? 1 : 0)
        .allowsHitTesting(active)
        .disabled(!active)
        .accessibilityHidden(!active)
    }
    let host = NSHostingView(rootView: content(active: true))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    func flushLayout() {
      for _ in 0..<5 {
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
      }
    }
    flushLayout()
    let text = try XCTUnwrap(descendants(host).compactMap { $0 as? GitSidebarDiffTextView }.first)
    XCTAssertTrue(window.makeFirstResponder(text))
    XCTAssertTrue(window.firstResponder === text)

    host.rootView = content(active: false)
    flushLayout()
    XCTAssertFalse(window.firstResponder === text, "Hidden diff must release keyboard focus")
    XCTAssertFalse(text.isSelectable)

    host.rootView = content(active: true)
    flushLayout()
    let restored = try XCTUnwrap(descendants(host).compactMap { $0 as? GitSidebarDiffTextView }.first)
    XCTAssertTrue(restored === text, "Switching tabs must retain the native text view")
    XCTAssertTrue(restored.isSelectable)
    XCTAssertTrue(window.makeFirstResponder(restored))
  }

  func testHunkHoverRequiresPointerMovementOverChangedLines() throws {
    let view = GitSidebarDiffTextView()
    let lines: [DiffLine] = [
      DiffLine(lineID: "before", kind: .context, oldLineNumber: 1, newLineNumber: 1, content: "before"),
      DiffLine(lineID: "old", kind: .deletion, oldLineNumber: 2, newLineNumber: nil, content: "old"),
      DiffLine(lineID: "new", kind: .addition, oldLineNumber: nil, newLineNumber: 2,
        content: String(repeating: "wrapped change ", count: 20)),
      DiffLine(lineID: "after", kind: .context, oldLineNumber: 3, newLineNumber: 3, content: "after"),
      DiffLine(lineID: "footer", kind: .addition, oldLineNumber: nil, newLineNumber: 4, content: "footer = incoming")
    ]
    view.update(hunks: [DiffHunk(hunkID: "hover", header: "", oldRange: DiffRange(start: 1, count: 3),
      newRange: DiffRange(start: 1, count: 4), lines: lines)])
    view.frame.size = view.size(for: 300)
    let window = HunkHoverTestWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 500),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = view
    view.frame.size = view.size(for: 300)
    var selectedLines: [DiffLine] = []
    view.configureHunkAction(GitSidebarHunkAction(id: "hover", title: "Stage hunk",
      accessibilityLabel: "Stage hunk", isEnabled: true, perform: { selectedLines.append($0) }))
    var actionHidden: Bool { view.subviews.compactMap { $0 as? NSButton }.first?.isHidden ?? true }
    let layout = try XCTUnwrap(view.layoutManager)
    func point(_ text: String, lastFragment: Bool = false) -> NSPoint {
      let range = (view.string as NSString).range(of: text)
      let character = lastFragment ? NSMaxRange(range) - 1 : range.location
      let fragment = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: character), effectiveRange: nil)
      return NSPoint(x: 240, y: fragment.midY + view.textContainerOrigin.y)
    }
    func move(_ point: NSPoint) throws {
      window.pointer = view.convert(point, to: nil)
      let event = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: window.pointer,
        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 0, clickCount: 0, pressure: 0))
      view.mouseMoved(with: event)
    }
    window.pointer = view.convert(point("old"), to: nil)
    view.layout()
    view.updateTrackingAreas()
    XCTAssertTrue(actionHidden, "Mounting or expanding must not reveal an action")
    try move(point("before"))
    XCTAssertTrue(actionHidden, "Leading context must not trigger the action")
    try move(point("old"))
    XCTAssertFalse(actionHidden)
    let button = try XCTUnwrap(view.subviews.compactMap { $0 as? NSButton }.first)
    XCTAssertEqual(button.title, "Stage hunk")
    button.performClick(nil)
    XCTAssertEqual(selectedLines, [lines[1]])
    try move(NSPoint(x: button.frame.midX, y: button.frame.midY))
    XCTAssertFalse(button.isHidden, "Moving onto the action must keep it reachable")
    try move(point(lines[2].content, lastFragment: true))
    XCTAssertTrue(button.isHidden, "Later changed lines in the same hunk must not reveal its action, including wrapped fragments")
    try move(point(lines[2].content))
    XCTAssertTrue(button.isHidden, "Only the first changed line of a replacement reveals its action")
    try move(point("after"))
    XCTAssertTrue(button.isHidden, "Trailing context must not trigger the action")
    try move(point("footer = incoming"))
    XCTAssertFalse(button.isHidden)
    button.performClick(nil)
    XCTAssertEqual(selectedLines, [lines[1], lines[4]])
    let menuEvent = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: view.convert(point("old"), to: nil),
      modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
      eventNumber: 0, clickCount: 1, pressure: 0))
    let menu = try XCTUnwrap(view.menu(for: menuEvent))
    let menuIndex = try XCTUnwrap(menu.items.firstIndex { $0.title == "Stage hunk" })
    menu.performActionForItem(at: menuIndex)
    XCTAssertEqual(selectedLines, [lines[1], lines[4], lines[1]], "Menu targets its clicked hunk, not the hovered one")
    XCTAssertFalse(menu.items.contains { $0.title == "Stage line" })
    XCTAssertEqual(button.frame.midY, point("footer = incoming").y,
      accuracy: 0.5, "A separate hunk reveals its action beside its own first change")
    try move(NSPoint(x: button.frame.midX, y: button.frame.midY))
    XCTAssertFalse(button.isHidden, "The relocated action must remain reachable")
    try move(point("old"))
    window.pointer = view.convert(NSPoint(x: 240, y: -10), to: nil)
    view.layout()
    XCTAssertTrue(button.isHidden, "Layout moving a hunk away from the pointer must clear hover")
    window.contentView = nil
  }

  func testOnlyFirstChangedRowOfEachHunkRevealsStageAndUnstageActions() throws {
    let kinds: [DiffLineKind] = [.addition, .addition, .context, .deletion, .deletion,
      .noNewline, .addition, .context, .addition]
    let lines = kinds.enumerated().map { index, kind in
      DiffLine(lineID: "row-\(index)", kind: kind, oldLineNumber: index + 1,
        newLineNumber: index + 1, content: kind == .context ? "" : "row-\(index)")
    }
    let nextLines = (0..<2).map { index in
      DiffLine(lineID: "next-\(index)", kind: .deletion, oldLineNumber: 20 + index,
        newLineNumber: nil, content: "next-\(index)")
    }
    for title in ["Stage hunk", "Unstage hunk"] {
      let view = GitSidebarDiffTextView()
      view.update(hunks: [
        DiffHunk(hunkID: "first", header: "", oldRange: DiffRange(start: 1, count: 9),
          newRange: DiffRange(start: 1, count: 9), lines: lines),
        DiffHunk(hunkID: "next", header: "", oldRange: DiffRange(start: 20, count: 2),
          newRange: DiffRange(start: 20, count: 0), lines: nextLines)
      ])
      let window = HunkHoverTestWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 500),
        styleMask: [.borderless], backing: .buffered, defer: false)
      window.contentView = view
      view.frame.size = view.size(for: 300)
      var anchors: [String] = []
      view.configureHunkAction(GitSidebarHunkAction(id: "starts", title: title,
        accessibilityLabel: title, isEnabled: true, perform: { anchors.append($0.lineID) }))
      var button: NSButton? { view.subviews.compactMap { $0 as? NSButton }.first }
      let layout = try XCTUnwrap(view.layoutManager)
      let starts: Set<String> = ["row-0", "row-3", "row-8", "next-0"]
      var offset = 0
      for line in lines + nextLines {
        let fragment = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: offset), effectiveRange: nil)
        let point = NSPoint(x: 240, y: fragment.midY + view.textContainerOrigin.y)
        window.pointer = view.convert(point, to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: window.pointer,
          modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
          eventNumber: 0, clickCount: 0, pressure: 0))
        view.mouseMoved(with: event)
        XCTAssertEqual(button?.isHidden ?? true, !starts.contains(line.lineID), "\(title): \(line.lineID)")
        if let button, !button.isHidden { button.performClick(nil) }
        offset += (line.content as NSString).length + 1
      }
      XCTAssertEqual(anchors, ["row-0", "row-3", "row-8", "next-0"])
      window.contentView = nil
    }
  }

  func testHunkButtonUsesFirstChangedFragmentWithoutChangingWrappedLayout() throws {
    for contextCount in [0, 3, 25] {
      for changeCount in [1, 5] {
        let context = (0..<contextCount).map { index in
          DiffLine(lineID: "context-\(index)", kind: .context,
            oldLineNumber: index + 1, newLineNumber: index + 1,
            content: String(repeating: "unchanged context ", count: 8))
        }
        let changes = (0..<changeCount).map { index in
          DiffLine(lineID: "change-\(index)", kind: .addition,
            oldLineNumber: nil, newLineNumber: contextCount + index + 1,
            content: String(repeating: "changed content ", count: 12))
        }
        let hunk = DiffHunk(hunkID: "hover", header: "",
          oldRange: DiffRange(start: 1, count: contextCount),
          newRange: DiffRange(start: 1, count: contextCount + changeCount), lines: context + changes)
        let view = GitSidebarDiffTextView()
        view.update(hunks: [hunk])
        var calls = 0
        view.configureHunkAction(GitSidebarHunkAction(id: "hover", title: "Stage hunk",
          accessibilityLabel: "Stage hunk", isEnabled: true, perform: { _ in calls += 1 }))
        let location = context.reduce(0) { $0 + ($1.content as NSString).length + 1 }
        let window = HunkHoverTestWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 4000),
          styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        let button = try revealHunkButton(in: view, window: window, character: location)
        for width: CGFloat in [240, 700] {
          let size = view.size(for: width)
          view.frame.size = size
          view.layout()
          let layout = try XCTUnwrap(view.layoutManager)
          let glyph = layout.glyphIndexForCharacter(at: location)
          let fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
          XCTAssertEqual(button.frame.minY, fragment.minY + view.textContainerOrigin.y)
          XCTAssertEqual(button.frame.height, fragment.height)
          XCTAssertEqual(button.frame.maxX, width - 8)
          XCTAssertEqual(view.size(for: width), size, "The overlay must not affect wrapping or height")
        }
        button.isHidden = false
        button.performClick(nil)
        XCTAssertEqual(calls, 1)
        view.configureHunkAction(GitSidebarHunkAction(id: "hover", title: "Unstage hunk",
          accessibilityLabel: "Unstage hunk", isEnabled: false, perform: { _ in calls += 1 }))
        button.performClick(nil)
        XCTAssertEqual(calls, 1)
        view.configureHunkAction(nil)
        XCTAssertFalse(view.subviews.contains(button))
        window.contentView = nil
      }
    }
  }

  func testSyntaxColorsPreserveWrappingSelectionAndWordBackgrounds() throws {
    let old = "let oldValue = \"👩🏽‍💻\" " + String(repeating: "wrapped ", count: 30)
    let new = old.replacingOccurrences(of: "oldValue", with: "newValue")
    let changed = DiffHunk(hunkID: "h", header: "", oldRange: DiffRange(start: 1, count: 1),
      newRange: DiffRange(start: 1, count: 1), lines: [
        DiffLine(lineID: "old", kind: .deletion, oldLineNumber: 1, newLineNumber: nil, content: old),
        DiffLine(lineID: "new", kind: .addition, oldLineNumber: nil, newLineNumber: 1, content: new)
      ])
    let view = GitSidebarDiffTextView()
    view.update(hunks: [changed])
    let size = view.size(for: 240)
    let layout = try XCTUnwrap(view.layoutManager)
    let selected = (view.string as NSString).range(of: "newValue")
    view.setSelectedRange(selected)
    let wordBackground = layout.temporaryAttribute(.backgroundColor, atCharacterIndex: selected.location, effectiveRange: nil) as? NSColor
    view.updateSyntaxHighlights(["new": [NativeSyntaxToken(offset: 4, length: 8, color: "#b8bb26")]])
    XCTAssertEqual(view.size(for: 240), size)
    XCTAssertEqual(view.selectedRange(), selected)
    XCTAssertEqual(drawingAttributes(view, at: selected.location)?[.foregroundColor] as? NSColor,
      NSColor(hex: "#b8bb26"))
    XCTAssertEqual(layout.temporaryAttribute(.backgroundColor, atCharacterIndex: selected.location, effectiveRange: nil) as? NSColor, wordBackground)
    view.updateSyntaxHighlights([:])
    XCTAssertNil(drawingAttributes(view, at: selected.location)?[.foregroundColor])
    XCTAssertEqual(view.selectedRange(), selected)
    view.updateSyntaxHighlights(["new": [NativeSyntaxToken(offset: 4, length: 8, color: "#b8bb26")]])
    view.update(hunks: [hunk(["replacement"])])
    XCTAssertNil(drawingAttributes(view, at: 4)?[.foregroundColor])
  }

  func testSyntaxDelegateSuppliesColorsWhenDrawingHasNoTemporaryAttributes() throws {
    let view = GitSidebarDiffTextView()
    view.update(hunks: [hunk(["let value = 42"])])
    view.updateSyntaxHighlights(["file:0": [NativeSyntaxToken(offset: 0, length: 3, color: "#fb4934")]])
    _ = view.size(for: 300)
    let layout = try XCTUnwrap(view.layoutManager)
    let drawing = try XCTUnwrap(layout.delegate as? NativeSyntaxDrawing)
    let probe = SyntaxDrawingProbe(drawing)
    layout.delegate = probe
    let image = NSImage(size: NSSize(width: 300, height: 80))
    image.lockFocus()
    layout.drawGlyphs(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs), at: .zero)
    image.unlockFocus()
    XCTAssertTrue(probe.sawEmptyAttributes, "No sentinel attribute should be needed for syntax drawing")
    XCTAssertTrue(probe.sawSyntaxColor)
    XCTAssertNil(layout.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil),
      "Drawing must not populate TextKit's temporary attribute store")
  }

  func testExistingCommentMarkersDrawWithoutCommentEditingAuthority() throws {
    let view = GitSidebarDiffTextView()
    view.update(hunks: [hunk(["commented line"])])
    view.frame.size = view.size(for: 300)
    let comment = DiffCommentProjection(commentID: "comment", fileID: "file", side: .new,
      startLine: 1, endLine: 1, commentText: "Keep visible")
    func raster(comments: [DiffCommentProjection], editable: Bool) throws -> Data {
      view.configureComments(fileID: "file", comments: comments, allowsComments: editable,
        onComment: { _ in XCTFail("Drawing must not invoke comment editing") })
      let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil,
        pixelsWide: 300, pixelsHigh: 100, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
      let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = context
      NSColor.black.setFill()
      NSRect(x: 0, y: 0, width: 300, height: 100).fill()
      view.drawBackground(in: view.bounds)
      NSGraphicsContext.restoreGraphicsState()
      return Data(bytes: try XCTUnwrap(bitmap.bitmapData), count: bitmap.bytesPerRow * bitmap.pixelsHigh)
    }
    let editable = try raster(comments: [comment], editable: true)
    let readOnly = try raster(comments: [comment], editable: false)
    let noComments = try raster(comments: [], editable: false)
    XCTAssertEqual(editable, readOnly, "Existing markers must render identically without edit authority")
    XCTAssertNotEqual(readOnly, noComments, "The retained marker must actually be drawn")
  }

  func testSyntaxDelegateBoundsColorsAndPreservesBackgroundAcrossGaps() {
    let drawing = NativeSyntaxDrawing()
    let layout = NSLayoutManager()
    drawing.update([(NSRange(location: 3, length: 3), "#fb4934"),
      (NSRange(location: 10, length: 2), "#b8bb26")], textLength: 20)
    for (index, expected) in [(0, NSRange(location: 0, length: 3)),
      (7, NSRange(location: 6, length: 4)), (12, NSRange(location: 12, length: 8))] {
      var range = NSRange(location: 0, length: 20)
      let attrs = drawing.layoutManager(layout, shouldUseTemporaryAttributes: [:],
        forDrawingToScreen: true, atCharacterIndex: index, effectiveRange: &range)
      XCTAssertNil(attrs?[.foregroundColor])
      XCTAssertEqual(range, expected)
    }
    var range = NSRange(location: 4, length: 1)
    let attrs = drawing.layoutManager(layout, shouldUseTemporaryAttributes: [.backgroundColor: NSColor.blue],
      forDrawingToScreen: true, atCharacterIndex: 4, effectiveRange: &range)
    XCTAssertEqual(attrs?[.backgroundColor] as? NSColor, .blue)
    XCTAssertEqual(attrs?[.foregroundColor] as? NSColor, NSColor(hex: "#fb4934"))
    XCTAssertEqual(range, NSRange(location: 4, length: 1))
  }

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

  private func drawingAttributes(_ view: GitSidebarDiffTextView, at index: Int) -> [NSAttributedString.Key: Any]? {
    guard let layout = view.layoutManager, let drawing = layout.delegate as? NativeSyntaxDrawing else { return nil }
    var range = NSRange(location: 0, length: (view.string as NSString).length)
    let attrs = layout.temporaryAttributes(atCharacterIndex: index, effectiveRange: &range)
    return drawing.layoutManager(layout, shouldUseTemporaryAttributes: attrs,
      forDrawingToScreen: true, atCharacterIndex: index, effectiveRange: &range)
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

@MainActor
private final class SyntaxDrawingProbe: NSObject, @preconcurrency NSLayoutManagerDelegate {
  let drawing: NativeSyntaxDrawing
  var sawEmptyAttributes = false
  var sawSyntaxColor = false
  init(_ drawing: NativeSyntaxDrawing) { self.drawing = drawing }

  func layoutManager(_ layoutManager: NSLayoutManager,
    shouldUseTemporaryAttributes attrs: [NSAttributedString.Key: Any] = [:],
    forDrawingToScreen toScreen: Bool, atCharacterIndex index: Int,
    effectiveRange: NSRangePointer?) -> [NSAttributedString.Key: Any]? {
    sawEmptyAttributes = sawEmptyAttributes || attrs.isEmpty
    // Bitmap drawing exercises AppKit's callback; request screen colors here.
    let result = drawing.layoutManager(layoutManager, shouldUseTemporaryAttributes: attrs,
      forDrawingToScreen: true, atCharacterIndex: index, effectiveRange: effectiveRange)
    sawSyntaxColor = sawSyntaxColor || result?[.foregroundColor] as? NSColor == NSColor(hex: "#fb4934")
    return result
  }
}

@MainActor
/// Hunk buttons are built on first hover, so hover the changed line at `character` to get one.
private func revealHunkButton(
  in view: GitSidebarDiffTextView, window: HunkHoverTestWindow, character: Int
) throws -> NSButton {
  view.frame.size = view.size(for: window.frame.width)
  view.layout()
  let layout = try XCTUnwrap(view.layoutManager)
  let fragment = layout.lineFragmentRect(
    forGlyphAt: layout.glyphIndexForCharacter(at: character), effectiveRange: nil)
  window.pointer = view.convert(NSPoint(x: 240, y: fragment.midY + view.textContainerOrigin.y), to: nil)
  let event = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: window.pointer,
    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
    eventNumber: 0, clickCount: 0, pressure: 0))
  view.mouseMoved(with: event)
  return try XCTUnwrap(view.subviews.compactMap { $0 as? NSButton }.first)
}

private final class HunkHoverTestWindow: NSWindow {
  var pointer = NSPoint.zero
  override var isKeyWindow: Bool { true }
  override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
}
