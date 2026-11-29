import AppKit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
extension FilePreviewSourceCommentTests {
  func testHostedMarkerManagementEditsDeletesAndBlocksMarkedText() async throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let comments = try [
      sourceComment("first", location: location, start: 1, end: 2),
      sourceComment("duplicate", location: location, start: 1, end: 2),
      sourceComment("overlap", location: location, start: 2, end: 3),
    ]
    let recorder = FilePreviewSourceCommentActionRecorder()
    let hosted = try hostPane(location: location, comments: comments, recorder: recorder)
    defer { hosted.window.orderOut(nil) }
    let marker = try XCTUnwrap(hosted.container.gutterView.markerButtonsForTesting.last)
    marker.accessibilityPerformPress()
    drain(hosted.host)
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-select-1", in: hosted.host))
      .performClick(nil)
    drain(hosted.host)
    var editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertTrue(editor.window?.firstResponder === editor)
    XCTAssertEqual(editor.string, "duplicate")
    update(editor, text: "changed duplicate")
    editor.keyDown(with: try keyEvent(keyCode: 36, modifiers: .command))
    try await drainMutation(hosted.host) { !recorder.editRequests.isEmpty }
    XCTAssertEqual(recorder.editRequests.map(\.commentID), [comments[1].id])
    XCTAssertEqual(recorder.editRequests.map(\.commentText), ["changed duplicate"])
    XCTAssertNil(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))

    marker.accessibilityPerformPress()
    drain(hosted.host)
    editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    editor.setMarkedText(
      "marked", selectedRange: NSRange(location: 0, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    editor.keyDown(with: try keyEvent(keyCode: 36, modifiers: .command))
    XCTAssertEqual(recorder.editRequests.count, 1)
    try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-edit-cancel-0", in: hosted.host)
    )
    .performClick(nil)
    drain(hosted.host)
    marker.accessibilityPerformPress()
    drain(hosted.host)
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-select-2", in: hosted.host))
      .performClick(nil)
    drain(hosted.host)
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-delete-2", in: hosted.host))
      .performClick(nil)
    try await drainMutation(hosted.host) { !recorder.deleteRequests.isEmpty }
    XCTAssertEqual(recorder.deleteRequests.map(\.commentID), [comments[2].id])
    XCTAssertNil(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
  }

  func testHostedTruncatedPreviewAddCapsDisplayedMultibyteSelection() async throws {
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
          location: .init(capturing: addRequest.location),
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
    try await drainMutation(host) { capturedRequest != nil }

    let submitted = try XCTUnwrap(capturedRequest)
    let stored = try XCTUnwrap(storedComment)
    XCTAssertEqual(submitted.selectedText, selectedLine)
    XCTAssertEqual(submitted.location, .local(location))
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
    XCTAssertEqual(stored.location, .ownerFile(location))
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

  func testHostedAddAndSaveButtonsRespectLiveMarkedText() async throws {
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
    try await drainMutation(addPane.host) { !addRecorder.addRequests.isEmpty }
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
    try await drainMutation(savePane.host) { !saveRecorder.editRequests.isEmpty }
    XCTAssertEqual(saveRecorder.editRequests.map(\.commentID), [comment.id])
    XCTAssertNil(descendant(FilePreviewSourceCommentTextView.self, in: savePane.host))
  }

  func testHostedMarkerKeyboardAndAccessibilityActivationTransferEditorFocus() async throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let comment = try sourceComment("existing", location: location, start: 1, end: 2)
    for usesAccessibility in [false, true] {
      let recorder = FilePreviewSourceCommentActionRecorder()
      let hosted = try hostPane(location: location, comments: [comment], recorder: recorder)
      defer { hosted.window.orderOut(nil) }
      let marker = try XCTUnwrap(hosted.container.gutterView.markerButtonsForTesting.first)
      if usesAccessibility {
        XCTAssertTrue(marker.accessibilityPerformPress())
      } else {
        XCTAssertTrue(hosted.window.makeFirstResponder(marker))
        marker.keyDown(with: try keyEvent(keyCode: 36))
      }
      drain(hosted.host)
      let editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
      XCTAssertTrue(editor.window?.firstResponder === editor)
      XCTAssertEqual(editor.string, "existing")
      try XCTUnwrap(descendant(identifier: "file-preview-source-comment-delete-0", in: hosted.host))
        .accessibilityPerformPress()
      try await drainMutation(hosted.host) { !recorder.deleteRequests.isEmpty }
      XCTAssertEqual(recorder.deleteRequests.map(\.commentID), [comment.id])
      XCTAssertNil(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    }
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

  func testHostedDuplicateCommentsExposeDistinctSpokenActionsAndExactIDs() async throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let comments = try ["duplicate-a", "duplicate-b"].map { id in
      try ComposerSourceComment(
        id: ComposerSourceCommentID(id), location: location,
        lineRange: lineRange(1, 2), selectedText: "same source", commentText: "same comment")
    }
    let recorder = FilePreviewSourceCommentActionRecorder()
    let hosted = try hostPane(location: location, comments: comments, recorder: recorder)
    defer { hosted.window.orderOut(nil) }
    try XCTUnwrap(hosted.container.gutterView.markerButtonsForTesting.first)
      .accessibilityPerformPress()
    drain(hosted.host)
    let firstDelete = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-delete-0", in: hosted.host))
    XCTAssertEqual(
      firstDelete.accessibilityLabel(),
      "Delete Comment 1 of 2, /repo/Source.swift, L1-L2, same comment")
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-select-1", in: hosted.host))
      .performClick(nil)
    drain(hosted.host)
    let secondDelete = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-delete-1", in: hosted.host))
    XCTAssertEqual(
      secondDelete.accessibilityLabel(),
      "Delete Comment 2 of 2, /repo/Source.swift, L1-L2, same comment")
    XCTAssertTrue(secondDelete.accessibilityPerformPress())
    try await drainMutation(hosted.host) { !recorder.deleteRequests.isEmpty }
    XCTAssertEqual(recorder.deleteRequests.map(\.commentID), [comments[1].id])
  }

  func testHostedEntryPopoversFitScreenAcrossLayoutCases() throws {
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
      assertSourceCommentPopoverFitsScreen(hosted, context: name)
    }
  }

  func testHostedManyCommentsUseOneCompactEditorWithVisibleSelectionRows() throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let comments = try (1...30).map {
      try sourceComment("comment-\($0)", location: location, start: 1, end: 1)
    }
    let recorder = FilePreviewSourceCommentActionRecorder()
    let hosted = try hostPane(location: location, comments: comments, recorder: recorder)
    defer { hosted.window.orderOut(nil) }
    try XCTUnwrap(hosted.container.gutterView.markerButtonsForTesting.first)
      .accessibilityPerformPress()
    drain(hosted.host)
    assertSourceCommentPopoverFitsScreen(hosted, context: "many comments")
    for index in 0..<comments.count {
      let selection = try XCTUnwrap(
        descendant(identifier: "file-preview-source-comment-select-\(index)", in: hosted.host))
      XCTAssertTrue(selection.isEnabled)
      selection.performClick(nil)
      drain(hosted.host)
      let editors = descendants(FilePreviewSourceCommentTextView.self, in: hosted.host)
      XCTAssertEqual(editors.count, 1)
      XCTAssertEqual(editors.first?.string, comments[index].commentText)
      XCTAssertEqual(selection.accessibilityValue() as? String, "Selected")
    }
    XCTAssertTrue(recorder.editRequests.isEmpty)
  }

  func testHostedEntryPreservesUnsavedTextAcrossProgrammaticScrollAndResize() throws {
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
    assertSourceCommentPopoverFitsScreen(hosted)

    hosted.window.setContentSize(CGSize(width: 330, height: 220))
    drain(hosted.host)
    editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertEqual(editor.string, "unsaved entry")
    XCTAssertTrue(recorder.addRequests.isEmpty)
    assertSourceCommentPopoverFitsScreen(hosted)
  }

  func testHostedManagementPreservesUnsavedEditAcrossProgrammaticScrollAndResize() throws {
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
    var editor = try XCTUnwrap(
      descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    update(editor, text: "unsaved edit")

    let clipView = hosted.container.scrollView.contentView
    clipView.scroll(to: NSPoint(x: 0, y: 800))
    hosted.container.scrollView.reflectScrolledClipView(clipView)
    drain(hosted.host)
    editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertEqual(editor.string, "unsaved edit")
    assertSourceCommentPopoverFitsScreen(hosted)

    hosted.window.setContentSize(CGSize(width: 330, height: 220))
    drain(hosted.host)
    editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertEqual(editor.string, "unsaved edit")
    XCTAssertTrue(recorder.editRequests.isEmpty)
    assertSourceCommentPopoverFitsScreen(hosted)
  }

  func testHostedEntryPreservesUnsavedTextAcrossWindowDirectedWrapChange() throws {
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
    let editor = try XCTUnwrap(
      descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    update(editor, text: "unsaved wrapped entry")
    try toggleTextWrappingInWindow(in: hosted)

    let refreshedEditor = try XCTUnwrap(
      descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertTrue(refreshedEditor === editor)
    XCTAssertEqual(refreshedEditor.string, "unsaved wrapped entry")
    XCTAssertTrue(recorder.addRequests.isEmpty)
  }

  func testHostedEditPreservesUnsavedTextAcrossWindowDirectedWrapChange() throws {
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
    let editor = try XCTUnwrap(
      descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    update(editor, text: "unsaved wrapped edit")
    try toggleTextWrappingInWindow(in: hosted)

    let refreshedEditor = try XCTUnwrap(
      descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertTrue(refreshedEditor === editor)
    XCTAssertEqual(refreshedEditor.string, "unsaved wrapped edit")
    XCTAssertTrue(recorder.editRequests.isEmpty)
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

  func toggleTextWrappingInWindow(in hosted: HostedSourceCommentPane) throws {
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

  func assertSourceCommentPopoverFitsScreen(
    _ hosted: HostedSourceCommentPane,
    context: String = "",
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    guard let editor = descendant(FilePreviewSourceCommentTextView.self, in: hosted.host),
      let popover = editor.window, let screen = popover.screen
    else {
      XCTFail("Expected source comment popover", file: file, line: line)
      return
    }
    XCTAssertFalse(popover === hosted.window, context, file: file, line: line)
    XCTAssertTrue(
      screen.visibleFrame.insetBy(dx: -1, dy: -1).contains(popover.frame),
      context, file: file, line: line)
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
