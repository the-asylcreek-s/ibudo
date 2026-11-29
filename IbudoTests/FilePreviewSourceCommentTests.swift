import AppKit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class FilePreviewSourceCommentTests: XCTestCase {
  func testGutterClickEmitsOneLogicalLine() throws {
    var selections: [FilePreviewSourceCommentSelection] = []
    let container = makeContainer(text: "one\ntwo\nthree") { selections.append($0) }
    let gutter = container.gutterView
    let line = try XCTUnwrap(gutter.lineGeometriesForTesting()[2])
    let point = NSPoint(x: gutter.regionsForTesting().add.midX, y: line.midY)

    gutter.handlePointerForTesting(.down, at: point)
    gutter.handlePointerForTesting(.up, at: point)

    XCTAssertEqual(selections.map(\.lineRange), [try lineRange(2, 2)])
    XCTAssertEqual(selections.first?.anchorY, line.maxY)
  }

  func testForwardAndReverseDragsEmitTheSameInclusiveRange() throws {
    var selections: [FilePreviewSourceCommentSelection] = []
    let container = makeContainer(text: "one\ntwo\nthree\nfour") { selections.append($0) }
    let gutter = container.gutterView
    let lines = gutter.lineGeometriesForTesting()
    let addX = gutter.regionsForTesting().add.midX
    let first = NSPoint(x: addX, y: try XCTUnwrap(lines[1]).midY)
    let third = NSPoint(x: addX, y: try XCTUnwrap(lines[3]).midY)

    drag(gutter, from: first, to: third)
    drag(gutter, from: third, to: first)

    XCTAssertEqual(selections.map(\.lineRange), [try lineRange(1, 3), try lineRange(1, 3)])
    XCTAssertEqual(selections[0].anchorY, selections[1].anchorY)
    XCTAssertEqual(selections[0].anchorY, try XCTUnwrap(lines[3]).maxY)
  }

  func testWrappedFragmentsMapToOneLogicalLineAndAnchorBelowIt() throws {
    var selections: [FilePreviewSourceCommentSelection] = []
    let text = String(repeating: "wrapped ", count: 160) + "\nnext"
    let container = makeContainer(text: text, wrapsLines: true, width: 190, height: 260) {
      selections.append($0)
    }
    let gutter = container.gutterView
    let firstLine = try XCTUnwrap(gutter.lineGeometriesForTesting()[1])
    let point = NSPoint(
      x: gutter.regionsForTesting().add.midX,
      y: min(firstLine.maxY - 2, gutter.bounds.maxY - 2)
    )

    XCTAssertGreaterThan(firstLine.height, 30)
    gutter.handlePointerForTesting(.down, at: point)
    gutter.handlePointerForTesting(.up, at: point)

    XCTAssertEqual(selections.first?.lineRange, try lineRange(1, 1))
    XCTAssertEqual(selections.first?.anchorY, gutter.anchorYForTesting(below: 1))
    XCTAssertGreaterThan(selections.first?.anchorY ?? 0, gutter.bounds.maxY)
  }

  func testTrailingEmptyLogicalLineProjectsSelectionLineNumberDotAndRail() throws {
    var selections: [FilePreviewSourceCommentSelection] = []
    let container = makeContainer(
      text: "one\n",
      markers: [try marker("dot", 2, 2), try marker("rail", 1, 2)]
    ) { selections.append($0) }
    let gutter = container.gutterView
    let trailingLine = try XCTUnwrap(gutter.lineGeometriesForTesting()[2])
    let point = NSPoint(x: gutter.regionsForTesting().add.midX, y: trailingLine.midY)

    gutter.updateHoverForTesting(at: point)
    gutter.handlePointerForTesting(.down, at: point)
    gutter.handlePointerForTesting(.up, at: point)

    XCTAssertEqual(gutter.visibleLogicalLineNumbersForTesting(), [1, 2])
    XCTAssertEqual(gutter.hoveredLineForTesting, 2)
    XCTAssertEqual(selections.map(\.lineRange), [try lineRange(2, 2)])
    XCTAssertEqual(selections.first?.anchorY, trailingLine.maxY)
    XCTAssertEqual(
      gutter.markerGeometriesForTesting().filter {
        if case .dot = $0.shape { true } else { false }
      }.map(\.id),
      ["dot"]
    )
    XCTAssertEqual(
      try railRect(id: "rail", in: gutter.markerGeometriesForTesting()).maxY, trailingLine.maxY)
  }

  func testSourceTextPointerDragChangesNativeSelectionWithoutCommentSelection() throws {
    var selectionCount = 0
    let container = makeContainer(text: "select this source text") { _ in selectionCount += 1 }
    let gutter = container.gutterView
    let textView = try XCTUnwrap(container.scrollView.documentView as? NSTextView)
    let sourcePoint = NSPoint(x: gutter.gutterWidth + 30, y: 20)

    XCTAssertFalse(gutter.frame.contains(sourcePoint))
    XCTAssertNotEqual(container.hitTest(sourcePoint), gutter)
    try dragNativeSelection(in: textView, fromCharacter: 0, toCharacter: 6)

    XCTAssertGreaterThan(textView.selectedRange().length, 0)
    XCTAssertEqual(selectionCount, 0)
  }

  func testMarkerAndAddHitRegionsDoNotOverlapAndMarkerTargetExceedsShape() {
    let container = makeContainer(text: "one")
    let regions = container.gutterView.regionsForTesting()

    XCTAssertTrue(regions.marker.intersection(regions.add).isEmpty)
    XCTAssertLessThan(regions.markerShapeWidth, regions.marker.width)
    XCTAssertLessThanOrEqual(regions.marker.maxX, regions.add.minX)
    XCTAssertLessThanOrEqual(regions.add.maxX, regions.lineNumbers.minX)
  }

  func testMarkerProjectionDrawsDotsRailsDuplicatesAndOverlaps() throws {
    let markers = try [
      marker("dot", 2, 2),
      marker("rail", 1, 3),
      marker("duplicate", 1, 3),
      marker("overlap", 2, 4),
    ]
    let container = makeContainer(text: "one\ntwo\nthree\nfour", markers: markers)
    let geometries = container.gutterView.markerGeometriesForTesting()

    XCTAssertEqual(geometries.count, 4)
    XCTAssertEqual(geometries.filter { if case .dot = $0.shape { true } else { false } }.count, 1)
    XCTAssertEqual(geometries.filter { if case .rail = $0.shape { true } else { false } }.count, 3)
    XCTAssertEqual(
      geometries.first { $0.id == "rail" }?.shape,
      geometries.first { $0.id == "duplicate" }?.shape
    )
    XCTAssertNotEqual(
      geometries.first { $0.id == "rail" }?.shape,
      geometries.first { $0.id == "overlap" }?.shape
    )
  }

  func testMarkerActivationEmitsCoveredLogicalLine() throws {
    var activatedLines: [Int] = []
    let marker = try marker("rail", 1, 3)
    let container = makeContainer(
      text: "one\ntwo\nthree",
      markers: [marker],
      onMarkerActivation: { activatedLines.append($0) }
    )
    let gutter = container.gutterView
    let secondLine = try XCTUnwrap(gutter.lineGeometriesForTesting()[2])
    let point = NSPoint(x: gutter.regionsForTesting().marker.midX, y: secondLine.midY)

    gutter.handlePointerForTesting(.down, at: point)
    gutter.handlePointerForTesting(.up, at: point)

    XCTAssertEqual(activatedLines, [2])
  }

  func testRealMarkerHitTestingPreservesClickedLogicalLineAcrossRails() throws {
    var activatedLines: [Int] = []
    let container = makeContainer(
      text: "one\ntwo\nthree\nfour",
      markers: [try marker("rail", 1, 4), try marker("overlap", 2, 3)],
      onMarkerActivation: { activatedLines.append($0) }
    )
    let window = hostInWindow(container)
    defer { window.orderOut(nil) }
    let gutter = container.gutterView
    let fourthLine = try XCTUnwrap(gutter.lineGeometriesForTesting()[4])
    let gutterPoint = NSPoint(x: gutter.regionsForTesting().marker.midX, y: fourthLine.midY)
    let windowPoint = gutter.convert(gutterPoint, to: nil)
    let contentView = try XCTUnwrap(window.contentView)
    let hitView = contentView.hitTest(contentView.convert(windowPoint, from: nil))

    XCTAssertTrue(hitView === gutter)
    hitView?.mouseDown(with: try mouseEvent(.leftMouseDown, at: windowPoint, in: window))
    hitView?.mouseUp(with: try mouseEvent(.leftMouseUp, at: windowPoint, in: window))

    XCTAssertEqual(activatedLines, [4])
  }

  func testStoredMarkersAreIndividuallyAccessibleAndKeyboardActivatable() throws {
    var activatedLines: [Int] = []
    var selectionCount = 0
    let markers = [
      FilePreviewSourceCommentMarkerProjection(
        id: "first",
        lineRange: try lineRange(1, 2),
        displayLabel: "Sources/App.swift:L1-L2"
      ),
      FilePreviewSourceCommentMarkerProjection(
        id: "duplicate",
        lineRange: try lineRange(1, 2),
        displayLabel: "Sources/App.swift:L1-L2"
      ),
    ]
    let container = makeContainer(
      text: "one\ntwo",
      markers: markers,
      onSelection: { _ in selectionCount += 1 },
      onMarkerActivation: { activatedLines.append($0) }
    )
    let window = hostInWindow(container)
    defer { window.orderOut(nil) }
    let buttons = container.gutterView.markerButtonsForTesting

    XCTAssertEqual(buttons.count, 2)
    XCTAssertEqual(buttons[0].accessibilityLabel(), "Source comment 1, Sources/App.swift:L1-L2")
    XCTAssertEqual(buttons[1].accessibilityLabel(), "Source comment 2, Sources/App.swift:L1-L2")
    XCTAssertNotEqual(buttons[0].accessibilityIdentifier(), buttons[1].accessibilityIdentifier())
    XCTAssertTrue(buttons[0].accessibilityPerformPress())
    XCTAssertTrue(window.makeFirstResponder(buttons[1]))
    buttons[1].keyDown(with: try keyEvent(keyCode: 36))
    buttons[1].keyDown(with: try keyEvent(keyCode: 49))

    XCTAssertEqual(activatedLines, [1, 1, 1])
    XCTAssertEqual(selectionCount, 0)
    XCTAssertFalse(container.gutterView.acceptsFirstResponder)
  }

  func testEachProjectionTriggerInvalidatesTheGutter() throws {
    let longFirstLine = String(repeating: "wide ", count: 90)
    let text = ([longFirstLine] + (2...80).map { "line \($0)" }).joined(separator: "\n")
    let firstMarker = try marker("first", 1, 2)
    let distantMarker = try marker("distant", 40, 40)
    let container = makeContainer(
      text: text,
      width: 300,
      height: 120,
      markers: [firstMarker, distantMarker]
    )
    let gutter = container.gutterView
    var invalidations = gutter.projectionInvalidationCountForTesting

    FilePreviewTextHost.update(
      container,
      content: FilePreviewTextContent(text: text),
      sourceCommentMarkers: [distantMarker]
    )
    XCTAssertGreaterThan(gutter.projectionInvalidationCountForTesting, invalidations)
    invalidations = gutter.projectionInvalidationCountForTesting

    FilePreviewTextHost.update(
      container,
      content: FilePreviewTextContent(text: text + "\nchanged"),
      sourceCommentMarkers: [distantMarker]
    )
    XCTAssertGreaterThan(gutter.projectionInvalidationCountForTesting, invalidations)
    invalidations = gutter.projectionInvalidationCountForTesting

    FilePreviewTextHost.update(
      container,
      content: FilePreviewTextContent(text: text + "\nchanged"),
      wrapsLines: true,
      sourceCommentMarkers: [distantMarker]
    )
    XCTAssertGreaterThan(gutter.projectionInvalidationCountForTesting, invalidations)
    invalidations = gutter.projectionInvalidationCountForTesting

    container.frame.size.width = 190
    container.layoutSubtreeIfNeeded()
    XCTAssertGreaterThan(gutter.projectionInvalidationCountForTesting, invalidations)
    invalidations = gutter.projectionInvalidationCountForTesting

    let textView = try XCTUnwrap(container.scrollView.documentView as? NSTextView)
    let layoutManager = try XCTUnwrap(textView.layoutManager)
    let textContainer = try XCTUnwrap(textView.textContainer)
    let characterRange = (textView.string as NSString).range(of: "line 40")
    let glyphRange = layoutManager.glyphRange(
      forCharacterRange: characterRange,
      actualCharacterRange: nil
    )
    let distantY = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer).minY
    container.scrollView.contentView.scroll(to: NSPoint(x: 0, y: distantY))
    container.scrollView.reflectScrolledClipView(container.scrollView.contentView)

    XCTAssertGreaterThan(gutter.projectionInvalidationCountForTesting, invalidations)
    XCTAssertTrue(gutter.markerGeometriesForTesting().contains { $0.id == "distant" })
  }

  func testStationaryPointerHoverReprojectsAfterScroll() throws {
    let text = (1...80).map { "line \($0)" }.joined(separator: "\n")
    let container = makeContainer(text: text, height: 120)
    let gutter = container.gutterView
    let initialLine = try XCTUnwrap(gutter.lineGeometriesForTesting()[2])
    let point = NSPoint(x: gutter.regionsForTesting().add.midX, y: initialLine.midY)
    gutter.updateHoverForTesting(at: point)

    let textView = try XCTUnwrap(container.scrollView.documentView as? NSTextView)
    let layoutManager = try XCTUnwrap(textView.layoutManager)
    let textContainer = try XCTUnwrap(textView.textContainer)
    let characterRange = (textView.string as NSString).range(of: "line 30")
    let glyphRange = layoutManager.glyphRange(
      forCharacterRange: characterRange,
      actualCharacterRange: nil
    )
    let targetY = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer).minY
    container.scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
    container.scrollView.reflectScrolledClipView(container.scrollView.contentView)

    let expectedLine = try XCTUnwrap(
      gutter.lineGeometriesForTesting().first {
        $0.value.minY <= point.y && point.y <= $0.value.maxY
      }?.key
    )
    XCTAssertNotEqual(expectedLine, 2)
    XCTAssertEqual(gutter.hoveredLineForTesting, expectedLine)
  }

  func testMarkerProjectionReprojectsAfterWrapContentAndLayout() throws {
    let longFirstLine = String(repeating: "wide ", count: 25)
    let text = longFirstLine + "\nsecond"
    let marker = try marker("first", 1, 2)
    let container = makeContainer(text: text, width: 300, markers: [marker])
    let gutter = container.gutterView
    let initialRail = try railRect(id: "first", in: gutter.markerGeometriesForTesting())

    FilePreviewTextHost.update(
      container,
      content: FilePreviewTextContent(text: text),
      wrapsLines: true,
      sourceCommentMarkers: [marker]
    )
    container.layoutSubtreeIfNeeded()
    let wrappedRail = try railRect(id: "first", in: gutter.markerGeometriesForTesting())
    XCTAssertGreaterThan(wrappedRail.height, initialRail.height)

    container.frame.size.width = 190
    container.layoutSubtreeIfNeeded()
    let narrowRail = try railRect(id: "first", in: gutter.markerGeometriesForTesting())
    XCTAssertGreaterThan(narrowRail.height, wrappedRail.height)

    FilePreviewTextHost.update(
      container,
      content: FilePreviewTextContent(text: "short"),
      sourceCommentMarkers: [marker]
    )
    container.layoutSubtreeIfNeeded()
    XCTAssertTrue(gutter.markerGeometriesForTesting().isEmpty)
  }

  func testNonexistentStoredLinesDrawNoMarkerAndAreNotClamped() throws {
    let container = makeContainer(
      text: "one\ntwo\nthree",
      markers: [try marker("missing", 99, 99), try marker("past-end", 2, 99)]
    )

    XCTAssertTrue(container.gutterView.markerGeometriesForTesting().isEmpty)
  }

  func testKeyboardAndAccessibilityCannotInitiateCommentSelection() {
    var selectionCount = 0
    let container = makeContainer(text: "one") { _ in selectionCount += 1 }
    let gutter = container.gutterView

    XCTAssertFalse(gutter.acceptsFirstResponder)
    XCTAssertFalse(gutter.isAccessibilityElement())
    XCTAssertFalse(gutter.accessibilityPerformPress())
    XCTAssertEqual(selectionCount, 0)
  }

  func testSourceCopySelectionAndFindRemainUsable() throws {
    let container = makeContainer(text: "copy me\nfind me")
    let textView = try XCTUnwrap(container.scrollView.documentView as? NSTextView)
    textView.setSelectedRange(NSRange(location: 0, length: 7))

    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    textView.copy(nil)

    XCTAssertEqual(pasteboard.string(forType: .string), "copy me")
    XCTAssertTrue(textView.usesFindPanel)
    let findItem = NSMenuItem()
    findItem.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
    XCTAssertTrue(
      textView.tryToPerform(#selector(NSTextView.performFindPanelAction(_:)), with: findItem))
    XCTAssertTrue(textView.isSelectable)
    XCTAssertFalse(textView.isEditable)
  }

  func testDisplayedSourceCapturePreservesInternalSeparatorsAndExcludesFinalSeparator() throws {
    let content = FilePreviewTextContent(text: "one\r\ntwo\nthree\n")

    XCTAssertEqual(content.selectedText(in: try lineRange(1, 1)), "one")
    XCTAssertEqual(content.selectedText(in: try lineRange(1, 2)), "one\r\ntwo")
    XCTAssertEqual(content.selectedText(in: try lineRange(2, 4)), "two\nthree\n")
    XCTAssertEqual(content.selectedText(in: try lineRange(4, 4)), "")
  }

  func testTruncatedDisplayedSourceCaptureUsesOnlyAvailableContent() throws {
    let content = FilePreviewTextContent(
      text: "available\nsource",
      availability: .truncated(availableBytes: 16, totalBytes: 10_000)
    )

    XCTAssertEqual(content.selectedText(in: try lineRange(1, 2)), "available\nsource")
    XCTAssertNil(content.selectedText(in: try lineRange(1, 3)))
  }

  func testPaneProjectsOnlyExactTabPathCommentsAndPreservesDuplicateOverlapRows() throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let comments = try [
      sourceComment("first", location: location, start: 1, end: 3),
      sourceComment("duplicate", location: location, start: 1, end: 3),
      sourceComment("overlap", location: location, start: 2, end: 4),
      sourceComment(
        "other-file",
        location: LocalFileLocation(path: "/repo/Other.swift", rootPath: "/repo"),
        start: 2,
        end: 2
      ),
    ]
    let projection = WorkspaceTabComposerProjection(
      workspaceTabID: "tab-1",
      composerDraft: ComposerDraft(sourceComments: comments),
      presentation: ComposerPresentationState(),
      targetAvailability: .unavailable(.noTerminalLikeTarget)
    )
    let view = FilePreviewPaneView(
      request: try previewRequest(location: location),
      state: .ready(.text(FilePreviewTextContent(text: "one\ntwo\nthree\nfour"))),
      composerProjection: projection,
      dispatch: { _ in
        .unavailable(ActionUnavailable(reason: "unused", diagnosticCode: "unused"))
      }
    )

    XCTAssertEqual(view.sourceCommentMarkersForTesting.count, 3)
    XCTAssertEqual(
      view.sourceCommentsForTesting(logicalLine: 2).map(\.commentText),
      [
        "first", "duplicate", "overlap",
      ])
    XCTAssertTrue(view.sourceCommentsAreEligibleForTesting(mode: .source))
    XCTAssertFalse(view.sourceCommentsAreEligibleForTesting(mode: .renderedMarkdown))
  }

  func testSavedRenderedModeKeepsCommentsWhenMarkdownCanOnlyShowAsSource() throws {
    let location = try LocalFileLocation(path: "/repo/README.md", rootPath: "/repo")
    let view = FilePreviewPaneView(
      request: try previewRequest(location: location),
      state: .ready(
        .text(
          FilePreviewTextContent(
            text: "# Heading\nbody",
            availability: .truncated(availableBytes: 15, totalBytes: 10_000)))),
      composerProjection: WorkspaceTabComposerProjection(
        workspaceTabID: "tab-1",
        composerDraft: ComposerDraft(
          sourceComments: [try sourceComment("note", location: location, start: 1, end: 1)]),
        presentation: ComposerPresentationState(),
        targetAvailability: .unavailable(.noTerminalLikeTarget)
      ),
      textPresentationMode: .renderedMarkdown,
      dispatch: { _ in
        .unavailable(ActionUnavailable(reason: "unused", diagnosticCode: "unused"))
      }
    )

    XCTAssertEqual(view.sourceCommentMarkersForTesting.count, 1)
  }

  func testPaneExposesNoSourceCommentsForNonTextPresentation() throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift")
    let view = FilePreviewPaneView(
      request: try previewRequest(location: location),
      state: .ready(.metadata(title: "Binary", message: "Unavailable")),
      dispatch: { _ in
        .unavailable(ActionUnavailable(reason: "unused", diagnosticCode: "unused"))
      }
    )

    XCTAssertFalse(view.sourceCommentsAreEligibleForTesting(mode: .source))
    XCTAssertTrue(view.sourceCommentMarkersForTesting.isEmpty)
  }

  func testSourceFocusRequestMakesCurrentTextViewFirstResponder() throws {
    let container = makeContainer(text: "source")
    let textView = try XCTUnwrap(container.scrollView.documentView as? NSTextView)
    let window = hostInWindow(container)
    defer { window.orderOut(nil) }
    let other = NSTextField()
    container.addSubview(other)
    XCTAssertTrue(window.makeFirstResponder(other))

    container.requestSourceFocus(1)

    XCTAssertTrue(window.firstResponder === textView)
  }

  func testCommentEditorFocusRequestAndIMEAwareCommit() throws {
    let editor = FilePreviewSourceCommentTextView()
    let window = hostInWindow(editor)
    defer { window.orderOut(nil) }
    var markedTextStates: [Bool] = []
    editor.onCommit = { markedTextStates.append($0) }

    editor.requestFocus(1)
    XCTAssertTrue(window.firstResponder === editor)

    editor.keyDown(with: try keyEvent(keyCode: 36))
    XCTAssertEqual(markedTextStates, [false])
    editor.keyDown(with: try keyEvent(keyCode: 36, modifiers: .shift))
    XCTAssertEqual(markedTextStates, [false])
    XCTAssertEqual(editor.string, "\n")
    editor.keyDown(with: try keyEvent(keyCode: 36, modifiers: .command))
    editor.setMarkedText(
      "marked",
      selectedRange: NSRange(location: 0, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0)
    )
    editor.keyDown(with: try keyEvent(keyCode: 36, modifiers: .command))

    XCTAssertEqual(markedTextStates, [false, false, true])
  }

  func testCommentEditorEscapeClosesWithoutCommit() throws {
    let editor = FilePreviewSourceCommentTextView()
    var escapeCount = 0
    var commitCount = 0
    editor.onEscape = { escapeCount += 1 }
    editor.onCommit = { _ in commitCount += 1 }

    editor.keyDown(with: try keyEvent(keyCode: 53))

    XCTAssertEqual(escapeCount, 1)
    XCTAssertEqual(commitCount, 0)
  }

  func testHostedEntryValidationAndExplicitDismissalRestoreFocus() async throws {
    let recorder = FilePreviewSourceCommentActionRecorder()
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let hosted = try hostPane(location: location, recorder: recorder)
    defer { hosted.window.orderOut(nil) }
    let sourceTextView = try XCTUnwrap(hosted.container.scrollView.documentView as? NSTextView)

    try openEntry(in: hosted)
    var editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertTrue(editor.window?.firstResponder === editor)
    update(editor, text: " \n ")
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-add", in: hosted.host))
      .performClick(nil)
    drain(hosted.host)

    XCTAssertTrue(recorder.addRequests.isEmpty)
    XCTAssertNotNil(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertEqual(
      descendant(
        NSTextField.self, identifier: "file-preview-source-comment-validation", in: hosted.host)?
        .stringValue,
      "Enter a comment."
    )

    update(editor, text: "typed comment")
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-add", in: hosted.host))
      .performClick(nil)
    try await drainMutation(hosted.host) { !recorder.addRequests.isEmpty }
    XCTAssertEqual(recorder.addRequests.map(\.commentText), ["typed comment"])
    XCTAssertNil(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertTrue(hosted.window.firstResponder === sourceTextView)

    try openEntry(in: hosted)
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-cancel", in: hosted.host))
      .performClick(nil)
    drain(hosted.host)
    XCTAssertTrue(hosted.window.firstResponder === sourceTextView)

    try openEntry(in: hosted)
    editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    editor.keyDown(with: try keyEvent(keyCode: 53))
    drain(hosted.host)
    XCTAssertNil(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertTrue(hosted.window.firstResponder === sourceTextView)

    try openEntry(in: hosted)
    editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    update(editor, text: "should not add")
    editor.setMarkedText(
      "marked",
      selectedRange: NSRange(location: 0, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0)
    )
    editor.keyDown(with: try keyEvent(keyCode: 36, modifiers: .command))
    XCTAssertEqual(recorder.addRequests.count, 1)
    XCTAssertNotNil(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
  }

  func testHostedStaleMutationAndSourceReplacementDoNotRestoreOldSourceFocus() async throws {
    let recorder = FilePreviewSourceCommentActionRecorder()
    recorder.addResult = .stalePreview
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let hosted = try hostPane(location: location, recorder: recorder)
    defer { hosted.window.orderOut(nil) }
    let oldSource = try XCTUnwrap(hosted.container.scrollView.documentView as? NSTextView)

    try openEntry(in: hosted)
    let editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    update(editor, text: "stale comment")
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-add", in: hosted.host))
      .performClick(nil)
    try await drainMutation(hosted.host) { !recorder.addRequests.isEmpty }
    XCTAssertTrue(editor.window?.firstResponder === editor)
    XCTAssertFalse(hosted.window.firstResponder === oldSource)
    XCTAssertNotNil(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))

    let replacement = try LocalFileLocation(path: "/repo/Replacement.swift", rootPath: "/repo")
    hosted.host.rootView = FilePreviewPaneView(
      request: try previewRequest(location: replacement),
      state: .ready(.text(FilePreviewTextContent(text: "replacement"))),
      dispatch: { _ in
        .unavailable(ActionUnavailable(reason: "unused", diagnosticCode: "unused"))
      }
    )
    drain(hosted.host)
    XCTAssertNil(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))

    hosted.window.contentView = nil
    XCTAssertNil(hosted.host.window)
  }

  func testHostedProhibitedPresentationsExposeNoCommentsOrEntry() throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let localRequest = try previewRequest(location: location)
    let remoteRequest = previewRequestWithoutLocalContext()
    let comment = try sourceComment("stored", location: location, start: 1, end: 1)
    let projection = WorkspaceTabComposerProjection(
      workspaceTabID: localRequest.workspaceTabID,
      composerDraft: ComposerDraft(sourceComments: [comment]),
      presentation: ComposerPresentationState(),
      targetAvailability: .unavailable(.noTerminalLikeTarget)
    )
    let fixtures: [(String, PaneContentRenderRequest, FilePreviewPaneState)] = [
      (
        "image", localRequest, .ready(.image(FilePreviewImageContent(image: nil, displayName: "x")))
      ),
      (
        "quick-look",
        localRequest,
        .ready(
          .native(FilePreviewNativeContent(url: URL(fileURLWithPath: "/tmp/x"), fallbackTitle: "x"))
        )
      ),
      ("metadata", localRequest, .ready(.metadata(title: "Metadata", message: "x"))),
      ("idle", localRequest, .idle),
      ("loading", localRequest, .loading),
      ("failed", localRequest, .failed(title: "Failed", message: "x")),
      ("missing", localRequest, .ready(.metadata(title: "File missing", message: "x"))),
      ("directory", localRequest, .ready(.metadata(title: "Directory", message: "x"))),
      ("binary", localRequest, .ready(.metadata(title: "Binary", message: "x"))),
      (
        "remote",
        remoteRequest,
        .ready(.text(FilePreviewTextContent(text: "remote source")))
      ),
    ]

    for (name, request, state) in fixtures {
      let recorder = FilePreviewSourceCommentActionRecorder()
      let view = FilePreviewPaneView(
        request: request,
        state: state,
        composerProjection: projection,
        sourceCommentActions: recorder.actions,
        nativeSessionProvider: { _ in .unsupported },
        dispatch: { _ in
          .unavailable(ActionUnavailable(reason: "unused", diagnosticCode: "unused"))
        }
      )
      let host = NSHostingView(rootView: view)
      host.frame = NSRect(x: 0, y: 0, width: 600, height: 360)
      let window = hostInWindow(host)
      window.setContentSize(host.frame.size)
      drain(host)
      defer { window.orderOut(nil) }

      if let container = descendant(FilePreviewTextContainerView.self, in: host) {
        XCTAssertTrue(container.gutterView.markerButtonsForTesting.isEmpty, name)
        let line = try XCTUnwrap(container.gutterView.lineGeometriesForTesting()[1], name)
        let point = NSPoint(
          x: container.gutterView.regionsForTesting().add.midX,
          y: line.midY
        )
        container.gutterView.updateHoverForTesting(at: point)
        container.gutterView.handlePointerForTesting(.down, at: point)
        container.gutterView.handlePointerForTesting(.up, at: point)
        XCTAssertNil(container.gutterView.hoveredLineForTesting, name)
      }
      drain(host)
      XCTAssertNil(descendant(FilePreviewSourceCommentTextView.self, in: host), name)
      XCTAssertTrue(recorder.addRequests.isEmpty, name)
    }
  }

  func testHostedRenderedMarkdownModeRemovesMarkersAndEntry() throws {
    let location = try LocalFileLocation(path: "/repo/README.md", rootPath: "/repo")
    let comment = try sourceComment("stored", location: location, start: 1, end: 1)
    let recorder = FilePreviewSourceCommentActionRecorder()
    let request = try previewRequest(location: location)
    let projection = WorkspaceTabComposerProjection(
      workspaceTabID: request.workspaceTabID,
      composerDraft: ComposerDraft(sourceComments: [comment]),
      presentation: ComposerPresentationState(),
      targetAvailability: .unavailable(.noTerminalLikeTarget)
    )
    let view = FilePreviewPaneView(
      request: request,
      state: .ready(.text(FilePreviewTextContent(text: "# Heading"))),
      composerProjection: projection,
      sourceCommentActions: recorder.actions,
      textPresentationMode: .renderedMarkdown,
      dispatch: { _ in
        .unavailable(ActionUnavailable(reason: "unused", diagnosticCode: "unused"))
      }
    )
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(x: 0, y: 0, width: 600, height: 360)
    let window = hostInWindow(host)
    defer { window.orderOut(nil) }
    drain(host)

    XCTAssertNil(descendant(FilePreviewTextContainerView.self, in: host))
    XCTAssertNil(descendant(FilePreviewSourceCommentTextView.self, in: host))
    XCTAssertTrue(recorder.addRequests.isEmpty)
  }

  func testHostedEmptyRenderedMarkdownFallbackExposesNoSourceComments() throws {
    let location = try LocalFileLocation(path: "/repo/README.md", rootPath: "/repo")
    let comment = try sourceComment("stored", location: location, start: 1, end: 1)
    let recorder = FilePreviewSourceCommentActionRecorder()
    let request = try previewRequest(location: location)
    let projection = WorkspaceTabComposerProjection(
      workspaceTabID: request.workspaceTabID,
      composerDraft: ComposerDraft(sourceComments: [comment]),
      presentation: ComposerPresentationState(),
      targetAvailability: .unavailable(.noTerminalLikeTarget)
    )
    let view = FilePreviewPaneView(
      request: request,
      state: .ready(.text(FilePreviewTextContent(text: ""))),
      composerProjection: projection,
      sourceCommentActions: recorder.actions,
      textPresentationMode: .renderedMarkdown,
      dispatch: { _ in
        .unavailable(ActionUnavailable(reason: "unused", diagnosticCode: "unused"))
      }
    )
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(x: 0, y: 0, width: 600, height: 360)
    let window = hostInWindow(host)
    defer { window.orderOut(nil) }
    drain(host)

    let container = try XCTUnwrap(descendant(FilePreviewTextContainerView.self, in: host))
    XCTAssertTrue(container.gutterView.markerButtonsForTesting.isEmpty)
    let line = try XCTUnwrap(container.gutterView.lineGeometriesForTesting()[1])
    let point = NSPoint(x: container.gutterView.regionsForTesting().add.midX, y: line.midY)
    container.gutterView.updateHoverForTesting(at: point)
    container.gutterView.handlePointerForTesting(.down, at: point)
    container.gutterView.handlePointerForTesting(.up, at: point)
    drain(host)

    XCTAssertNil(container.gutterView.hoveredLineForTesting)
    XCTAssertNil(descendant(FilePreviewSourceCommentTextView.self, in: host))
    XCTAssertTrue(recorder.addRequests.isEmpty)
  }

  func hostPane(
    location: LocalFileLocation,
    comments: [ComposerSourceComment] = [],
    recorder: FilePreviewSourceCommentActionRecorder
  ) throws -> HostedSourceCommentPane {
    let request = try previewRequest(location: location)
    let projection = WorkspaceTabComposerProjection(
      workspaceTabID: request.workspaceTabID,
      composerDraft: ComposerDraft(sourceComments: comments),
      presentation: ComposerPresentationState(),
      targetAvailability: .unavailable(.noTerminalLikeTarget)
    )
    let view = FilePreviewPaneView(
      request: request,
      state: .ready(.text(FilePreviewTextContent(text: "one\ntwo\nthree"))),
      composerProjection: projection,
      sourceCommentActions: recorder.actions,
      dispatch: { _ in
        .unavailable(ActionUnavailable(reason: "unused", diagnosticCode: "unused"))
      }
    )
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
    let window = hostInWindow(host)
    window.setContentSize(host.frame.size)
    drain(host)
    return HostedSourceCommentPane(
      window: window,
      host: host,
      container: try XCTUnwrap(descendant(FilePreviewTextContainerView.self, in: host))
    )
  }

  func openEntry(in hosted: HostedSourceCommentPane, lineNumber: Int = 1) throws {
    let gutter = hosted.container.gutterView
    let line = try XCTUnwrap(gutter.lineGeometriesForTesting()[lineNumber])
    let point = NSPoint(x: gutter.regionsForTesting().add.midX, y: line.midY)
    gutter.handlePointerForTesting(.down, at: point)
    gutter.handlePointerForTesting(.up, at: point)
    drain(hosted.host)
  }

  func update(_ editor: NSTextView, text: String) {
    editor.string = text
    editor.didChangeText()
  }

  func drain(_ view: NSView) {
    for _ in 0..<4 {
      RunLoop.main.run(until: Date().addingTimeInterval(0.01))
      view.layoutSubtreeIfNeeded()
    }
  }

  func drainMutation(_ view: NSView, until submitted: @escaping () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
    while !submitted(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    drain(view)
  }

  func descendant<View: NSView>(
    _ type: View.Type,
    in view: NSView
  ) -> View? {
    descendants(type, in: view).first
  }

  func descendants<View: NSView>(
    _ type: View.Type,
    in view: NSView
  ) -> [View] {
    func collect(_ root: NSView) -> [View] {
      let current = (root as? View).map { [$0] } ?? []
      return current + root.subviews.flatMap { collect($0) }
    }
    func childContentViews(_ window: NSWindow) -> [NSView] {
      (window.childWindows ?? []).filter(\.isVisible).flatMap { child in
        (child.contentView.map { [$0] } ?? []) + childContentViews(child)
      }
    }
    return collect(view) + (view.window.map(childContentViews) ?? []).flatMap(collect)
  }

  func descendant(identifier: String, in view: NSView) -> NSButton? {
    descendants(NSButton.self, in: view).first {
      $0.accessibilityIdentifier() == identifier
    }
  }

  func descendant<View: NSView>(
    _ type: View.Type,
    identifier: String,
    in view: NSView
  ) -> View? {
    descendants(type, in: view).first { $0.accessibilityIdentifier() == identifier }
  }

  func makeContainer(
    text: String,
    wrapsLines: Bool = false,
    width: CGFloat = 320,
    height: CGFloat = 180,
    markers: [FilePreviewSourceCommentMarkerProjection] = [],
    onSelection: @escaping (FilePreviewSourceCommentSelection) -> Void = { _ in },
    onMarkerActivation: @escaping (Int) -> Void = { _ in }
  ) -> FilePreviewTextContainerView {
    let container = FilePreviewTextHost.makeContainer(
      content: FilePreviewTextContent(text: text),
      wrapsLines: wrapsLines,
      sourceCommentMarkers: markers,
      onSourceCommentSelection: onSelection,
      onSourceCommentMarkerActivation: onMarkerActivation
    )
    container.frame = NSRect(x: 0, y: 0, width: width, height: height)
    container.layoutSubtreeIfNeeded()
    return container
  }

  func hostInWindow(_ view: NSView) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: 220),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.contentView = view
    window.orderFront(nil)
    view.layoutSubtreeIfNeeded()
    return window
  }

  func keyEvent(
    keyCode: UInt16,
    modifiers: NSEvent.ModifierFlags = []
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: 0,
        context: nil,
        characters: "\r",
        charactersIgnoringModifiers: "\r",
        isARepeat: false,
        keyCode: keyCode
      ))
  }

  private func drag(
    _ gutter: FilePreviewLineNumberGutterView,
    from start: NSPoint,
    to end: NSPoint
  ) {
    gutter.handlePointerForTesting(.down, at: start)
    gutter.handlePointerForTesting(.dragged, at: end)
    gutter.handlePointerForTesting(.up, at: end)
  }

  private func dragNativeSelection(
    in textView: NSTextView,
    fromCharacter start: Int,
    toCharacter end: Int
  ) throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: 220),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.contentView = textView.enclosingScrollView?.superview
    window.orderFront(nil)
    defer { window.orderOut(nil) }

    let startPoint = try textPoint(forCharacter: start, in: textView)
    let endPoint = try textPoint(forCharacter: end, in: textView)
    let startWindowPoint = textView.convert(startPoint, to: nil)
    let endWindowPoint = textView.convert(endPoint, to: nil)
    let dragEvent = try mouseEvent(.leftMouseDragged, at: endWindowPoint, in: window)
    let upEvent = try mouseEvent(.leftMouseUp, at: endWindowPoint, in: window)
    NSApp.postEvent(dragEvent, atStart: false)
    NSApp.postEvent(upEvent, atStart: false)
    textView.mouseDown(with: try mouseEvent(.leftMouseDown, at: startWindowPoint, in: window))
  }

  private func textPoint(forCharacter index: Int, in textView: NSTextView) throws -> NSPoint {
    let layoutManager = try XCTUnwrap(textView.layoutManager)
    let textContainer = try XCTUnwrap(textView.textContainer)
    let glyphIndex = layoutManager.glyphIndexForCharacter(at: index)
    var rect = layoutManager.boundingRect(
      forGlyphRange: NSRange(location: glyphIndex, length: 1),
      in: textContainer
    )
    rect.origin.x += textView.textContainerOrigin.x
    rect.origin.y += textView.textContainerOrigin.y
    return NSPoint(x: rect.minX + 1, y: rect.midY)
  }

  func mouseEvent(
    _ type: NSEvent.EventType,
    at point: NSPoint,
    in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type,
        location: point,
        modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber,
        context: nil,
        eventNumber: 1,
        clickCount: 1,
        pressure: 1
      ))
  }

}
