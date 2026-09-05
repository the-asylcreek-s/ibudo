import AppKit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
extension FilePreviewSourceCommentTests {
  func testHostedMarkerManagementEditsDeletesAndBlocksMarkedText() throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let comments = try [
      sourceComment("first", location: location, start: 1, end: 2),
      sourceComment("duplicate", location: location, start: 1, end: 2),
      sourceComment("overlap", location: location, start: 2, end: 3),
    ]
    let recorder = FilePreviewSourceCommentActionRecorder()
    let hosted = try hostPane(location: location, comments: comments, recorder: recorder)
    defer { hosted.window.orderOut(nil) }
    let sourceTextView = try XCTUnwrap(
      hosted.container.scrollView.documentView as? NSTextView)
    let markerButton = try XCTUnwrap(hosted.container.gutterView.markerButtonsForTesting.last)

    XCTAssertTrue(hosted.window.makeFirstResponder(markerButton))
    markerButton.keyDown(with: try keyEvent(keyCode: 36))
    drain(hosted.host)
    XCTAssertEqual(
      descendants(NSButton.self, in: hosted.host).filter {
        $0.accessibilityIdentifier().hasPrefix("file-preview-source-comment-edit-")
      }.count, 3)

    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-edit-1", in: hosted.host))
      .performClick(nil)
    drain(hosted.host)
    var editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertTrue(hosted.window.firstResponder === editor)
    update(editor, text: "changed duplicate")
    editor.keyDown(with: try keyEvent(keyCode: 36, modifiers: .command))
    drain(hosted.host)
    XCTAssertEqual(recorder.editRequests.map(\.commentID), [comments[1].id])
    XCTAssertEqual(recorder.editRequests.map(\.commentText), ["changed duplicate"])

    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-edit-0", in: hosted.host))
      .performClick(nil)
    drain(hosted.host)
    editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    editor.setMarkedText(
      "marked",
      selectedRange: NSRange(location: 0, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0)
    )
    editor.keyDown(with: try keyEvent(keyCode: 36, modifiers: .command))
    XCTAssertEqual(recorder.editRequests.count, 1)

    try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-edit-cancel-0", in: hosted.host)
    ).performClick(nil)
    drain(hosted.host)
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-delete-2", in: hosted.host))
      .performClick(nil)
    drain(hosted.host)
    XCTAssertEqual(recorder.deleteRequests.map(\.commentID), [comments[2].id])
    XCTAssertNil(
      descendant(
        NSView.self,
        identifier: "file-preview-source-comments-panel",
        in: hosted.host
      )
    )
    XCTAssertTrue(hosted.window.firstResponder === sourceTextView)
  }

  func testHostedTruncatedPreviewAddCapsDisplayedMultibyteSelection() throws {
    let location = try LocalFileLocation(path: "/repo/Large.swift", rootPath: "/repo")
    let selectedLine = String(repeating: "a", count: 65_535) + "🙂"
    let displayedText = selectedLine + "\nvisible tail"
    let content = FilePreviewTextContent(
      text: displayedText,
      availability: .truncated(
        availableBytes: displayedText.utf8.count,
        totalBytes: displayedText.utf8.count + 50_000
      )
    )
    let request = try previewRequest(location: location)
    let projection = WorkspaceTabComposerProjection(
      workspaceTabID: request.workspaceTabID,
      composerDraft: ComposerDraft(),
      presentation: ComposerPresentationState(),
      targetAvailability: .unavailable(.noTerminalLikeTarget)
    )
    var capturedRequest: FilePreviewSourceCommentAddRequest?
    var storedComment: ComposerSourceComment?
    var dispatchRequestCount = 0
    var nativeSessionRequestCount = 0
    let actions = FilePreviewSourceCommentActions(
      add: { addRequest in
        capturedRequest = addRequest
        storedComment = try? ComposerSourceComment(
          id: ComposerSourceCommentID("stored-comment"),
          location: addRequest.location,
          lineRange: addRequest.lineRange,
          selectedText: addRequest.selectedText,
          commentText: addRequest.commentText
        )
        return storedComment == nil ? .invalidComment : .updated
      },
      update: { _ in .stalePreview },
      delete: { _ in .stalePreview }
    )
    let view = FilePreviewPaneView(
      request: request,
      state: .ready(.text(content)),
      composerProjection: projection,
      sourceCommentActions: actions,
      nativeSessionProvider: { _ in
        nativeSessionRequestCount += 1
        return .unsupported
      },
      dispatch: { _ in
        dispatchRequestCount += 1
        return .unavailable(ActionUnavailable(reason: "unused", diagnosticCode: "unused"))
      }
    )
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
    let window = hostInWindow(host)
    defer { window.orderOut(nil) }
    drain(host)
    let container = try XCTUnwrap(descendant(FilePreviewTextContainerView.self, in: host))
    let gutter = container.gutterView
    let firstLine = try XCTUnwrap(gutter.lineGeometriesForTesting()[1])
    let selectionPoint = NSPoint(x: gutter.regionsForTesting().add.midX, y: firstLine.midY)

    gutter.handlePointerForTesting(.down, at: selectionPoint)
    gutter.handlePointerForTesting(.up, at: selectionPoint)
    drain(host)

    XCTAssertEqual(
      descendant(
        NSTextField.self,
        identifier: "file-preview-source-comment-truncation-warning",
        in: host
      )?.stringValue,
      "Selected source truncated to 65,536 UTF-8 bytes"
    )
    let editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: host))
    update(editor, text: "Review this boundary")
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-add", in: host))
      .performClick(nil)
    drain(host)

    let submitted = try XCTUnwrap(capturedRequest)
    let stored = try XCTUnwrap(storedComment)
    XCTAssertEqual(submitted.selectedText, selectedLine)
    XCTAssertEqual(submitted.location, location)
    XCTAssertEqual(submitted.lineRange, try lineRange(1, 1))
    XCTAssertEqual(submitted.commentText, "Review this boundary")
    XCTAssertLessThanOrEqual(
      stored.selectedText.utf8.count,
      ComposerSourceComment.selectedTextUTF8ByteLimit
    )
    XCTAssertEqual(
      String(data: Data(stored.selectedText.utf8), encoding: .utf8),
      stored.selectedText
    )
    XCTAssertTrue(stored.selectedTextWasTruncated)
    XCTAssertEqual(stored.commentText, "Review this boundary")
    XCTAssertEqual(stored.location, location)
    XCTAssertEqual(stored.lineRange, try lineRange(1, 1))
    XCTAssertEqual(dispatchRequestCount, 0)
    XCTAssertEqual(nativeSessionRequestCount, 0)
  }

  func testMarkerProjectionKeepsSurvivingStableControlAfterEarlierDeletion() throws {
    let content = FilePreviewTextContent(text: "one\ntwo\nthree")
    var activatedLines: [Int] = []
    let container = makeContainer(
      text: content.text,
      markers: [
        try marker("comment-a", 1, 2),
        try marker("comment-b", 1, 2),
      ],
      onMarkerActivation: { activatedLines.append($0) }
    )
    let window = hostInWindow(container)
    defer { window.orderOut(nil) }
    let originalButtons = container.gutterView.markerButtonsForTesting
    let firstButton = try XCTUnwrap(originalButtons.first)
    let secondButton = try XCTUnwrap(originalButtons.last)
    XCTAssertFalse(firstButton === secondButton)
    XCTAssertTrue(window.makeFirstResponder(secondButton))

    container.gutterView.update(
      content: content,
      markers: [
        FilePreviewSourceCommentMarkerProjection(
          id: "comment-b",
          lineRange: try lineRange(2, 3),
          displayLabel: "updated label"
        )
      ],
      onMarkerActivation: { activatedLines.append($0) }
    )

    let survivingButton = try XCTUnwrap(
      container.gutterView.markerButtonsForTesting.first)
    XCTAssertTrue(survivingButton === secondButton)
    XCTAssertTrue(window.firstResponder === survivingButton)
    XCTAssertNil(firstButton.superview)
    XCTAssertEqual(
      survivingButton.accessibilityLabel(),
      "Source comment 1, updated label"
    )
    XCTAssertTrue(survivingButton.accessibilityPerformPress())
    XCTAssertEqual(activatedLines, [2])
  }

  func testHostedAddAndSaveButtonsRespectLiveMarkedText() throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let addRecorder = FilePreviewSourceCommentActionRecorder()
    let addPane = try hostPane(location: location, recorder: addRecorder)
    defer { addPane.window.orderOut(nil) }

    try openEntry(in: addPane)
    var editor = try XCTUnwrap(
      descendant(FilePreviewSourceCommentTextView.self, in: addPane.host))
    update(editor, text: "composing add")
    editor.setMarkedText(
      "marked",
      selectedRange: NSRange(location: 0, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0)
    )
    drain(addPane.host)
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-add", in: addPane.host))
      .performClick(nil)
    drain(addPane.host)

    XCTAssertTrue(addRecorder.addRequests.isEmpty)
    XCTAssertNotNil(descendant(FilePreviewSourceCommentTextView.self, in: addPane.host))
    editor.unmarkText()
    drain(addPane.host)
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-add", in: addPane.host))
      .performClick(nil)
    drain(addPane.host)
    XCTAssertEqual(addRecorder.addRequests.count, 1)
    XCTAssertNil(descendant(FilePreviewSourceCommentTextView.self, in: addPane.host))

    let comment = try sourceComment("existing", location: location, start: 1, end: 1)
    let saveRecorder = FilePreviewSourceCommentActionRecorder()
    let savePane = try hostPane(
      location: location,
      comments: [comment],
      recorder: saveRecorder
    )
    defer { savePane.window.orderOut(nil) }
    let marker = try XCTUnwrap(savePane.container.gutterView.markerButtonsForTesting.first)
    XCTAssertTrue(savePane.window.makeFirstResponder(marker))
    marker.keyDown(with: try keyEvent(keyCode: 36))
    drain(savePane.host)
    let editButton = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-edit-0", in: savePane.host))
    editButton.keyDown(with: try keyEvent(keyCode: 36))
    drain(savePane.host)

    editor = try XCTUnwrap(
      descendant(FilePreviewSourceCommentTextView.self, in: savePane.host))
    update(editor, text: "composing save")
    editor.setMarkedText(
      "marked",
      selectedRange: NSRange(location: 0, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0)
    )
    drain(savePane.host)
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-save-0", in: savePane.host))
      .performClick(nil)
    drain(savePane.host)

    XCTAssertTrue(saveRecorder.editRequests.isEmpty)
    XCTAssertNotNil(descendant(FilePreviewSourceCommentTextView.self, in: savePane.host))
    editor.unmarkText()
    drain(savePane.host)
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-save-0", in: savePane.host))
      .performClick(nil)
    drain(savePane.host)
    XCTAssertEqual(saveRecorder.editRequests.map(\.commentID), [comment.id])
    XCTAssertNil(descendant(FilePreviewSourceCommentTextView.self, in: savePane.host))
  }

  func testHostedMarkerKeyboardAndAccessibilityActivationTransferManagementFocus() throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let comments = try [
      sourceComment("first", location: location, start: 1, end: 2),
      sourceComment("second", location: location, start: 2, end: 3),
    ]
    let keyboardRecorder = FilePreviewSourceCommentActionRecorder()
    let keyboardPane = try hostPane(
      location: location,
      comments: comments,
      recorder: keyboardRecorder
    )
    defer { keyboardPane.window.orderOut(nil) }
    let keyboardMarker = try XCTUnwrap(
      keyboardPane.container.gutterView.markerButtonsForTesting.first)
    XCTAssertTrue(keyboardPane.window.makeFirstResponder(keyboardMarker))
    keyboardMarker.keyDown(with: try keyEvent(keyCode: 36))
    drain(keyboardPane.host)

    XCTAssertTrue(
      keyboardPane.container.gutterView.markerButtonsForTesting.first === keyboardMarker)
    let editButton = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-edit-0", in: keyboardPane.host))
    XCTAssertTrue(keyboardPane.window.firstResponder === editButton)
    editButton.keyDown(with: try keyEvent(keyCode: 48))
    let deleteButton = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-delete-0", in: keyboardPane.host))
    XCTAssertTrue(keyboardPane.window.firstResponder === deleteButton)
    deleteButton.keyDown(with: try keyEvent(keyCode: 36))
    XCTAssertEqual(keyboardRecorder.deleteRequests.map(\.commentID), [comments[0].id])

    let accessibilityRecorder = FilePreviewSourceCommentActionRecorder()
    let accessibilityPane = try hostPane(
      location: location,
      comments: comments,
      recorder: accessibilityRecorder
    )
    defer { accessibilityPane.window.orderOut(nil) }
    let accessibilityMarker = try XCTUnwrap(
      accessibilityPane.container.gutterView.markerButtonsForTesting.last)
    XCTAssertTrue(accessibilityPane.window.makeFirstResponder(accessibilityMarker))
    XCTAssertTrue(accessibilityMarker.accessibilityPerformPress())
    drain(accessibilityPane.host)

    let accessibilityEditButton = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-edit-0", in: accessibilityPane.host))
    XCTAssertTrue(accessibilityPane.window.firstResponder === accessibilityEditButton)
    accessibilityEditButton.keyDown(with: try keyEvent(keyCode: 36))
    drain(accessibilityPane.host)
    XCTAssertTrue(
      accessibilityPane.window.firstResponder
        === descendant(FilePreviewSourceCommentTextView.self, in: accessibilityPane.host))
    XCTAssertTrue(accessibilityRecorder.addRequests.isEmpty)
  }

  func testHostedEntryDisplaysRootRelativePath() throws {
    let location = try LocalFileLocation(path: "/Sources/App.swift", rootPath: "/")
    let recorder = FilePreviewSourceCommentActionRecorder()
    let view = FilePreviewSourceCommentsView(
      workspaceTabID: "tab-1",
      paneContentID: "pane-1",
      presentation: .entry(
        location: location,
        entry: FilePreviewSourceCommentEntry(
          lineRange: try lineRange(1, 1),
          anchorY: 0,
          selectedText: "source"
        )
      ),
      comments: [],
      actions: recorder.actions,
      close: { _ in }
    )

    XCTAssertEqual(view.displayPath, "Sources/App.swift")
  }

  func testGutterSelectionReleaseOutsideAddRegionCancelsNativeDrag() throws {
    var selections: [FilePreviewSourceCommentSelection] = []
    let container = makeContainer(
      text: "one\ntwo\nthree",
      onSelection: { selections.append($0) }
    )
    let window = hostInWindow(container)
    defer { window.orderOut(nil) }
    let gutter = container.gutterView
    let regions = gutter.regionsForTesting()
    let line = try XCTUnwrap(gutter.lineGeometriesForTesting()[2])
    let start = NSPoint(x: regions.add.midX, y: line.midY)
    let releasePoints = [
      NSPoint(x: regions.marker.midX, y: line.midY),
      NSPoint(x: regions.lineNumbers.midX, y: line.midY),
      NSPoint(x: gutter.bounds.maxX + 20, y: line.midY),
    ]

    for releasePoint in releasePoints {
      gutter.mouseDown(
        with: try mouseEvent(.leftMouseDown, at: gutter.convert(start, to: nil), in: window))
      gutter.mouseDragged(
        with: try mouseEvent(
          .leftMouseDragged,
          at: gutter.convert(releasePoint, to: nil),
          in: window
        ))
      gutter.mouseUp(
        with: try mouseEvent(
          .leftMouseUp,
          at: gutter.convert(releasePoint, to: nil),
          in: window
        ))
    }

    XCTAssertTrue(selections.isEmpty)
  }

  func testHostedDuplicateManagementRowsExposeDistinctSpokenActionsAndExactIDs() throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let comments = try ["duplicate-a", "duplicate-b"].map { id in
      try ComposerSourceComment(
        id: ComposerSourceCommentID(id),
        location: location,
        lineRange: lineRange(1, 2),
        selectedText: "same source",
        commentText: "same comment"
      )
    }
    let recorder = FilePreviewSourceCommentActionRecorder()
    let hosted = try hostPane(location: location, comments: comments, recorder: recorder)
    defer { hosted.window.orderOut(nil) }
    let marker = try XCTUnwrap(hosted.container.gutterView.markerButtonsForTesting.first)
    XCTAssertTrue(marker.accessibilityPerformPress())
    drain(hosted.host)

    let firstRow = try XCTUnwrap(
      descendant(NSView.self, identifier: "file-preview-source-comment-row-0", in: hosted.host))
    let secondRow = try XCTUnwrap(
      descendant(NSView.self, identifier: "file-preview-source-comment-row-1", in: hosted.host))
    XCTAssertEqual(
      firstRow.accessibilityLabel(),
      "Comment 1 of 2, /repo/Source.swift, L1-L2, same comment"
    )
    XCTAssertEqual(
      secondRow.accessibilityLabel(),
      "Comment 2 of 2, /repo/Source.swift, L1-L2, same comment"
    )
    XCTAssertEqual(
      firstRow.accessibilityValue() as? String,
      "Comment 1 of 2, /repo/Source.swift, L1-L2, same comment"
    )
    XCTAssertEqual(
      secondRow.accessibilityValue() as? String,
      "Comment 2 of 2, /repo/Source.swift, L1-L2, same comment"
    )

    let firstEdit = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-edit-0", in: hosted.host))
    let secondDelete = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-delete-1", in: hosted.host))
    XCTAssertEqual(
      firstEdit.accessibilityLabel(),
      "Edit Comment 1 of 2, /repo/Source.swift, L1-L2, same comment"
    )
    XCTAssertEqual(
      secondDelete.accessibilityLabel(),
      "Delete Comment 2 of 2, /repo/Source.swift, L1-L2, same comment"
    )
    XCTAssertEqual(
      secondDelete.accessibilityValue() as? String,
      "Comment 2 of 2, /repo/Source.swift, L1-L2, same comment"
    )
    XCTAssertTrue(secondDelete.accessibilityPerformPress())
    XCTAssertEqual(recorder.deleteRequests.map(\.commentID), [comments[1].id])
  }

  func testHostedEntryPanelsStayInsideTextViewportAcrossLayoutCases() throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let longLine = String(repeating: "wrapped source ", count: 30)
    let text = (1...24).map { "line \($0) \(longLine)" }.joined(separator: "\n")
    let fixtures: [(String, CGSize, Bool, FilePreviewTextAvailability, Int, Bool)] = [
      ("complete", CGSize(width: 700, height: 500), false, .complete, 1, false),
      (
        "truncated",
        CGSize(width: 700, height: 500),
        false,
        .truncated(availableBytes: 120, totalBytes: 400),
        1,
        false
      ),
      ("narrow", CGSize(width: 230, height: 360), false, .complete, 1, false),
      ("wrapped-bottom", CGSize(width: 320, height: 300), true, .complete, 24, true),
      ("scrolled-bottom", CGSize(width: 700, height: 300), false, .complete, 24, true),
    ]

    for (name, size, wraps, availability, lineNumber, scrolls) in fixtures {
      let recorder = FilePreviewSourceCommentActionRecorder()
      let hosted = try hostLayoutPane(
        location: location,
        recorder: recorder,
        content: FilePreviewTextContent(text: text, availability: availability),
        size: size,
        wrapsTextLines: wraps
      )
      defer { hosted.window.orderOut(nil) }
      if scrolls {
        let clipView = hosted.container.scrollView.contentView
        let documentHeight = hosted.container.scrollView.documentView?.bounds.height ?? 0
        clipView.scroll(
          to: NSPoint(
            x: 0,
            y: max(0, documentHeight - hosted.container.scrollView.contentSize.height)
          )
        )
        hosted.container.scrollView.reflectScrolledClipView(clipView)
        drain(hosted.host)
      }
      try openEntry(in: hosted, lineNumber: lineNumber)
      let panel = try XCTUnwrap(
        descendant(NSView.self, identifier: "file-preview-source-comments-panel", in: hosted.host),
        name
      )
      let panelFrame = panel.convert(panel.bounds, to: hosted.host)
      XCTAssertGreaterThanOrEqual(panelFrame.minX, hosted.host.bounds.minX, name)
      XCTAssertGreaterThanOrEqual(panelFrame.minY, hosted.host.bounds.minY, name)
      XCTAssertLessThanOrEqual(panelFrame.maxX, hosted.host.bounds.maxX + 0.5, name)
      XCTAssertLessThanOrEqual(panelFrame.maxY, hosted.host.bounds.maxY + 0.5, name)
    }
  }

  func testHostedManyCommentManagementPanelIsBoundedAndScrollable() throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let comments = try (1...30).map {
      try sourceComment("comment-\($0)", location: location, start: 1, end: 1)
    }
    let recorder = FilePreviewSourceCommentActionRecorder()
    let hosted = try hostLayoutPane(
      location: location,
      comments: comments,
      recorder: recorder,
      size: CGSize(width: 420, height: 300)
    )
    defer { hosted.window.orderOut(nil) }
    XCTAssertTrue(
      try XCTUnwrap(hosted.container.gutterView.markerButtonsForTesting.first)
        .accessibilityPerformPress()
    )
    drain(hosted.host)

    let panel = try XCTUnwrap(
      descendant(NSView.self, identifier: "file-preview-source-comments-panel", in: hosted.host))
    let panelFrame = panel.convert(panel.bounds, to: hosted.container)
    XCTAssertLessThanOrEqual(panelFrame.maxY, hosted.container.bounds.maxY + 0.5)
    let managementScroll = try XCTUnwrap(
      descendants(NSScrollView.self, in: hosted.host).first {
        $0 !== hosted.container.scrollView
          && ($0.documentView?.bounds.height ?? 0) > $0.contentSize.height
      }
    )
    let oldY = managementScroll.contentView.bounds.minY
    let maximumY = max(
      0,
      (managementScroll.documentView?.bounds.height ?? 0) - managementScroll.contentSize.height
    )
    managementScroll.contentView.scroll(to: NSPoint(x: 0, y: maximumY))
    managementScroll.reflectScrolledClipView(managementScroll.contentView)
    XCTAssertGreaterThan(managementScroll.contentView.bounds.minY, oldY)
  }

  func testHostedEntryPreservesUnsavedTextAndClampsAcrossScrollAndResize() throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let text = (1...80).map { "line \($0)" }.joined(separator: "\n")
    let recorder = FilePreviewSourceCommentActionRecorder()
    let hosted = try hostLayoutPane(
      location: location,
      recorder: recorder,
      content: FilePreviewTextContent(text: text),
      size: CGSize(width: 500, height: 300)
    )
    defer { hosted.window.orderOut(nil) }

    try openEntry(in: hosted)
    var editor = try XCTUnwrap(
      descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    update(editor, text: "unsaved entry")
    let clipView = hosted.container.scrollView.contentView
    clipView.scroll(to: NSPoint(x: 0, y: 800))
    hosted.container.scrollView.reflectScrolledClipView(clipView)
    drain(hosted.host)
    editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertEqual(editor.string, "unsaved entry")
    assertSourceCommentPanelInsidePane(hosted)

    hosted.window.setContentSize(CGSize(width: 330, height: 220))
    drain(hosted.host)
    editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertEqual(editor.string, "unsaved entry")
    XCTAssertTrue(recorder.addRequests.isEmpty)
    assertSourceCommentPanelInsidePane(hosted)
  }

  func testHostedManagementPreservesUnsavedEditAndClampsAcrossScrollAndResize() throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let text = (1...80).map { "line \($0)" }.joined(separator: "\n")
    let comment = try sourceComment("existing", location: location, start: 2, end: 2)
    let recorder = FilePreviewSourceCommentActionRecorder()
    let hosted = try hostLayoutPane(
      location: location,
      comments: [comment],
      recorder: recorder,
      content: FilePreviewTextContent(text: text),
      size: CGSize(width: 500, height: 300)
    )
    defer { hosted.window.orderOut(nil) }

    XCTAssertTrue(
      try XCTUnwrap(hosted.container.gutterView.markerButtonsForTesting.first)
        .accessibilityPerformPress()
    )
    drain(hosted.host)
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-edit-0", in: hosted.host))
      .performClick(nil)
    drain(hosted.host)
    var editor = try XCTUnwrap(
      descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    update(editor, text: "unsaved edit")

    let clipView = hosted.container.scrollView.contentView
    clipView.scroll(to: NSPoint(x: 0, y: 800))
    hosted.container.scrollView.reflectScrolledClipView(clipView)
    drain(hosted.host)
    editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertEqual(editor.string, "unsaved edit")
    assertSourceCommentPanelInsidePane(hosted)

    hosted.window.setContentSize(CGSize(width: 330, height: 220))
    drain(hosted.host)
    editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertEqual(editor.string, "unsaved edit")
    XCTAssertTrue(recorder.editRequests.isEmpty)
    assertSourceCommentPanelInsidePane(hosted)
  }

  func testHostedEntryPreservesUnsavedTextAcrossWrapToggle() throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let content = FilePreviewTextContent(
      text: String(repeating: "wide source ", count: 40) + "\nsecond line"
    )
    let recorder = FilePreviewSourceCommentActionRecorder()
    let hosted = try hostLayoutPane(
      location: location,
      recorder: recorder,
      content: content,
      size: CGSize(width: 360, height: 280)
    )
    defer { hosted.window.orderOut(nil) }

    try openEntry(in: hosted)
    var editor = try XCTUnwrap(
      descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    update(editor, text: "unsaved wrapped entry")
    try toggleTextWrapping(in: hosted)

    editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertEqual(editor.string, "unsaved wrapped entry")
    XCTAssertTrue(recorder.addRequests.isEmpty)
    assertSourceCommentPanelInsidePane(hosted)
  }

  func testHostedManagementPreservesUnsavedEditAcrossWrapToggle() throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let content = FilePreviewTextContent(
      text: String(repeating: "wide source ", count: 40) + "\nsecond line"
    )
    let comment = try sourceComment("existing", location: location, start: 1, end: 1)
    let recorder = FilePreviewSourceCommentActionRecorder()
    let hosted = try hostLayoutPane(
      location: location,
      comments: [comment],
      recorder: recorder,
      content: content,
      size: CGSize(width: 360, height: 280)
    )
    defer { hosted.window.orderOut(nil) }

    XCTAssertTrue(
      try XCTUnwrap(hosted.container.gutterView.markerButtonsForTesting.first)
        .accessibilityPerformPress()
    )
    drain(hosted.host)
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-edit-0", in: hosted.host))
      .performClick(nil)
    drain(hosted.host)
    var editor = try XCTUnwrap(
      descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    update(editor, text: "unsaved wrapped edit")
    try toggleTextWrapping(in: hosted)

    editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertEqual(editor.string, "unsaved wrapped edit")
    XCTAssertTrue(recorder.editRequests.isEmpty)
    assertSourceCommentPanelInsidePane(hosted)
  }

  func testHostedInPlaceSourceReplacementClosesCapturedEntryWithoutRebindingPath() throws {
    let oldLocation = try LocalFileLocation(path: "/repo/Old.swift", rootPath: "/repo")
    let replacementLocation = try LocalFileLocation(
      path: "/repo/Replacement.swift",
      rootPath: "/repo"
    )
    let recorder = FilePreviewSourceCommentActionRecorder()
    let hosted = try hostPane(location: oldLocation, recorder: recorder)
    defer { hosted.window.orderOut(nil) }

    try openEntry(in: hosted)
    let editor = try XCTUnwrap(
      descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    update(editor, text: "must not rebind")
    let replacementRequest = try previewRequest(location: replacementLocation)
    hosted.host.rootView = FilePreviewPaneView(
      request: replacementRequest,
      state: .ready(.text(FilePreviewTextContent(text: "replacement"))),
      composerProjection: WorkspaceTabComposerProjection(
        workspaceTabID: replacementRequest.workspaceTabID,
        composerDraft: ComposerDraft(),
        presentation: ComposerPresentationState(),
        targetAvailability: .unavailable(.noTerminalLikeTarget)
      ),
      sourceCommentActions: recorder.actions,
      dispatch: { _ in
        .unavailable(ActionUnavailable(reason: "unused", diagnosticCode: "unused"))
      }
    )
    drain(hosted.host)

    XCTAssertNil(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertTrue(recorder.addRequests.isEmpty)
  }

  func toggleTextWrapping(in hosted: HostedSourceCommentPane) throws {
    let initialValue = hosted.container.scrollView.hasHorizontalScroller
    let headerY = hosted.host.isFlipped ? 18.0 : hosted.host.bounds.height - 18.0
    for x in stride(
      from: hosted.host.bounds.width - 210, through: hosted.host.bounds.width - 130, by: 4)
    {
      let windowPoint = hosted.host.convert(NSPoint(x: x, y: headerY), to: nil)
      for eventType in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try XCTUnwrap(
          NSEvent.mouseEvent(
            with: eventType,
            location: windowPoint,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: hosted.window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
          )
        )
        hosted.window.sendEvent(event)
      }
      drain(hosted.host)
      if hosted.container.scrollView.hasHorizontalScroller != initialValue {
        return
      }
    }
    XCTFail("Expected hosted Wrap text control to change wrapping")
  }

  func assertSourceCommentPanelInsidePane(
    _ hosted: HostedSourceCommentPane,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    guard
      let panel = descendant(
        NSView.self,
        identifier: "file-preview-source-comments-panel",
        in: hosted.host
      )
    else {
      XCTFail("Expected source comment panel", file: file, line: line)
      return
    }
    let frame = panel.convert(panel.bounds, to: hosted.container)
    XCTAssertGreaterThanOrEqual(
      frame.minX, hosted.container.bounds.minX - 0.5, file: file, line: line)
    XCTAssertGreaterThanOrEqual(
      frame.minY, hosted.container.bounds.minY - 0.5, file: file, line: line)
    XCTAssertLessThanOrEqual(frame.maxX, hosted.container.bounds.maxX + 0.5, file: file, line: line)
    XCTAssertLessThanOrEqual(frame.maxY, hosted.container.bounds.maxY + 0.5, file: file, line: line)
  }

  func lineRange(_ start: Int, _ end: Int) throws -> ComposerSourceLineRange {
    try ComposerSourceLineRange(startLine: start, endLine: end)
  }

  func hostLayoutPane(
    location: LocalFileLocation,
    comments: [ComposerSourceComment] = [],
    recorder: FilePreviewSourceCommentActionRecorder,
    content: FilePreviewTextContent = FilePreviewTextContent(text: "one\ntwo\nthree"),
    size: CGSize,
    wrapsTextLines: Bool = false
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
      state: .ready(.text(content)),
      composerProjection: projection,
      sourceCommentActions: recorder.actions,
      wrapsTextLines: wrapsTextLines,
      dispatch: { _ in
        .unavailable(ActionUnavailable(reason: "unused", diagnosticCode: "unused"))
      }
    )
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(origin: .zero, size: size)
    let window = hostInWindow(host)
    window.setContentSize(size)
    host.frame = NSRect(origin: .zero, size: size)
    drain(host)
    return HostedSourceCommentPane(
      window: window,
      host: host,
      container: try XCTUnwrap(descendant(FilePreviewTextContainerView.self, in: host))
    )
  }

  func marker(
    _ id: String,
    _ start: Int,
    _ end: Int
  ) throws -> FilePreviewSourceCommentMarkerProjection {
    FilePreviewSourceCommentMarkerProjection(
      id: id,
      lineRange: try lineRange(start, end),
      displayLabel: id
    )
  }

  func sourceComment(
    _ id: String,
    location: LocalFileLocation,
    start: Int,
    end: Int
  ) throws -> ComposerSourceComment {
    try ComposerSourceComment(
      id: ComposerSourceCommentID(id),
      location: location,
      lineRange: lineRange(start, end),
      selectedText: id + " source",
      commentText: id
    )
  }

  func previewRequest(location: LocalFileLocation) throws -> PaneContentRenderRequest {
    let context = FilePreviewPaneContext(
      location: location,
      metadata: FilePreviewPersistedMetadata(
        displayName: URL(fileURLWithPath: location.path).lastPathComponent,
        detectedType: .text
      )
    )
    let pane = PaneContentRecord(
      id: "pane-1",
      displayIndex: 1,
      kind: .filePreview,
      filePreviewContext: context,
      fallbackTitle: "Preview"
    )
    return PaneContentRenderRequest(
      workspaceTabID: "tab-1",
      paneContentID: pane.id,
      displayIndex: pane.displayIndex,
      title: pane.effectiveTitle,
      kind: pane.kind,
      paneContent: pane,
      isKeyboardFocused: true
    )
  }

  func previewRequestWithoutLocalContext() -> PaneContentRenderRequest {
    let pane = PaneContentRecord(
      id: "pane-remote",
      displayIndex: 1,
      kind: .filePreview,
      fallbackTitle: "Remote preview"
    )
    return PaneContentRenderRequest(
      workspaceTabID: "tab-1",
      paneContentID: pane.id,
      displayIndex: pane.displayIndex,
      title: pane.effectiveTitle,
      kind: pane.kind,
      paneContent: pane,
      isKeyboardFocused: true
    )
  }

  func railRect(
    id: String,
    in geometries: [FilePreviewSourceCommentMarkerGeometry]
  ) throws -> NSRect {
    let geometry = try XCTUnwrap(geometries.first { $0.id == id })
    guard case .rail(let rect) = geometry.shape else {
      throw MarkerGeometryError.expectedRail
    }
    return rect
  }

}

@MainActor
struct HostedSourceCommentPane {
  let window: NSWindow
  let host: NSHostingView<FilePreviewPaneView>
  let container: FilePreviewTextContainerView
}

@MainActor
final class FilePreviewSourceCommentActionRecorder {
  var addRequests: [FilePreviewSourceCommentAddRequest] = []
  var editRequests: [FilePreviewSourceCommentEditRequest] = []
  var deleteRequests: [FilePreviewSourceCommentDeleteRequest] = []
  var addResult = FilePreviewSourceCommentMutationResult.updated
  var editResult = FilePreviewSourceCommentMutationResult.updated
  var deleteResult = FilePreviewSourceCommentMutationResult.updated

  var actions: FilePreviewSourceCommentActions {
    FilePreviewSourceCommentActions(
      add: { [weak self] request in
        self?.addRequests.append(request)
        return self?.addResult ?? .stalePreview
      },
      update: { [weak self] request in
        self?.editRequests.append(request)
        return self?.editResult ?? .stalePreview
      },
      delete: { [weak self] request in
        self?.deleteRequests.append(request)
        return self?.deleteResult ?? .stalePreview
      }
    )
  }
}

enum MarkerGeometryError: Error {
  case expectedRail
}
