import AppKit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import SwiftUI
import XCTest

@testable import IbudoAppShell

extension FilePreviewSourceCommentTests {
  func testSavedCommentRefreshesOpenManagementRowAndNextEditor() throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let request = try previewRequest(location: location)
    var comments = try ["old A", "B"].map {
      try sourceComment($0, location: location, start: 1, end: 2)
    }
    var host: NSHostingView<FilePreviewPaneView>?
    func pane() -> FilePreviewPaneView {
      FilePreviewPaneView(
        request: request,
        state: .ready(.text(FilePreviewTextContent(text: "one\ntwo\nthree"))),
        composerProjection: WorkspaceTabComposerProjection(
          workspaceTabID: request.workspaceTabID,
          composerDraft: ComposerDraft(sourceComments: comments),
          presentation: ComposerPresentationState(),
          targetAvailability: .unavailable(.noTerminalLikeTarget)
        ),
        sourceCommentActions: FilePreviewSourceCommentActions(
          add: { _ in .stalePreview },
          update: { edit in
            guard let index = comments.firstIndex(where: { $0.id == edit.commentID }) else {
              return .commentNotFound
            }
            let old = comments[index]
            guard
              let updated = try? ComposerSourceComment(
                id: old.id,
                location: old.location,
                lineRange: old.lineRange,
                selectedText: old.selectedText,
                commentText: edit.commentText
              )
            else { return .invalidComment }
            comments[index] = updated
            host?.rootView = pane()
            return .updated
          },
          delete: { _ in .stalePreview }
        ),
        dispatch: { _ in
          .unavailable(ActionUnavailable(reason: "unused", diagnosticCode: "unused"))
        }
      )
    }
    let hostedView = NSHostingView(rootView: pane())
    host = hostedView
    hostedView.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
    let window = hostInWindow(hostedView)
    defer {
      window.orderOut(nil)
      host = nil
    }
    drain(hostedView)
    let container = try XCTUnwrap(descendant(FilePreviewTextContainerView.self, in: hostedView))
    try XCTUnwrap(container.gutterView.markerButtonsForTesting.first).accessibilityPerformPress()
    drain(hostedView)
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-edit-0", in: hostedView))
      .performClick(nil)
    drain(hostedView)
    let editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hostedView))
    update(editor, text: "new A")
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-save-0", in: hostedView))
      .performClick(nil)
    drain(hostedView)
    XCTAssertEqual(comments[0].commentText, "new A")
    XCTAssertNil(descendant(FilePreviewSourceCommentTextView.self, in: hostedView))
    let row = try XCTUnwrap(
      descendant(NSView.self, identifier: "file-preview-source-comment-row-0", in: hostedView))
    XCTAssertEqual(
      row.accessibilityValue() as? String,
      "Comment 1 of 2, /repo/Source.swift, L1-L2, new A")
    let editAgain = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-edit-0", in: hostedView))
    XCTAssertEqual(
      editAgain.accessibilityLabel(),
      "Edit Comment 1 of 2, /repo/Source.swift, L1-L2, new A")
    editAgain.performClick(nil)
    drain(hostedView)
    XCTAssertEqual(
      descendant(FilePreviewSourceCommentTextView.self, in: hostedView)?.string, "new A")
  }

  func testSequentialEntriesAcquireEditorFocusAfterDraftProjectionRefresh() throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let recorder = FilePreviewSourceCommentActionRecorder()
    let hosted = try hostPane(location: location, recorder: recorder)
    defer { hosted.window.orderOut(nil) }
    let request = hosted.host.rootView.request
    var previousEditor: FilePreviewSourceCommentTextView?
    var previousSource: NSTextView?

    for text in ["a", "b"] {
      let container = try XCTUnwrap(descendant(FilePreviewTextContainerView.self, in: hosted.host))
      let source = try XCTUnwrap(container.scrollView.documentView as? NSTextView)
      let gutter = container.gutterView
      let line = try XCTUnwrap(gutter.lineGeometriesForTesting()[1])
      let point = gutter.convert(
        NSPoint(x: gutter.regionsForTesting().add.midX, y: line.midY), to: nil)
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try XCTUnwrap(
          NSEvent.mouseEvent(
            with: type,
            location: point,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: hosted.window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
          ))
        if type == .leftMouseDown {
          gutter.mouseDown(with: event)
        } else {
          gutter.mouseUp(with: event)
        }
      }
      drain(hosted.host)
      let editor = try XCTUnwrap(
        descendant(FilePreviewSourceCommentTextView.self, in: hosted.host),
        "entry=\(text), keyWindow=\(hosted.window.isKeyWindow), hit=\(String(describing: hosted.host.hitTest(hosted.host.convert(point, from: nil)))), gutter=\(gutter), point=\(point)"
      )
      let identities =
        "entry=\(text), editorReused=\(editor === previousEditor), sourceReused=\(source === previousSource), responder=\(String(describing: hosted.window.firstResponder))"
      XCTAssertTrue(hosted.window.firstResponder === editor, identities)
      drain(hosted.host)
      XCTAssertTrue(hosted.window.firstResponder === editor, identities)
      hosted.window.sendEvent(
        try sourceCommentKeyEvent(text, keyCode: text == "a" ? 0 : 11, in: hosted.window))
      drain(hosted.host)
      XCTAssertEqual(editor.string, text, identities)
      hosted.window.sendEvent(
        try sourceCommentKeyEvent("\r", keyCode: 36, modifiers: .command, in: hosted.window))
      drain(hosted.host)
      XCTAssertEqual(recorder.addRequests.map(\.commentText), text == "a" ? ["a"] : ["a", "b"])
      XCTAssertNil(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
      XCTAssertTrue(hosted.window.firstResponder === source, identities)
      previousEditor = editor
      previousSource = source

      let comments = try recorder.addRequests.enumerated().map { index, added in
        try ComposerSourceComment(
          id: ComposerSourceCommentID("added-\(index)"),
          location: added.location,
          lineRange: added.lineRange,
          selectedText: added.selectedText,
          commentText: added.commentText
        )
      }
      hosted.host.rootView = FilePreviewPaneView(
        request: request,
        state: .ready(.text(FilePreviewTextContent(text: "one\ntwo\nthree"))),
        composerProjection: WorkspaceTabComposerProjection(
          workspaceTabID: request.workspaceTabID,
          composerDraft: ComposerDraft(sourceComments: comments),
          presentation: ComposerPresentationState(),
          targetAvailability: .unavailable(.noTerminalLikeTarget)
        ),
        sourceCommentActions: recorder.actions,
        dispatch: { _ in
          .unavailable(ActionUnavailable(reason: "unused", diagnosticCode: "unused"))
        }
      )
      drain(hosted.host)
    }
  }

  private func sourceCommentKeyEvent(
    _ characters: String,
    keyCode: UInt16,
    modifiers: NSEvent.ModifierFlags = [],
    in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber,
        context: nil,
        characters: characters,
        charactersIgnoringModifiers: characters,
        isARepeat: false,
        keyCode: keyCode
      ))
  }

  func testManagementButtonsNavigateBackwardWithShiftTab() throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let comment = try sourceComment("existing", location: location, start: 1, end: 1)
    let hosted = try hostPane(
      location: location, comments: [comment], recorder: FilePreviewSourceCommentActionRecorder())
    defer { hosted.window.orderOut(nil) }
    try XCTUnwrap(hosted.container.gutterView.markerButtonsForTesting.first)
      .accessibilityPerformPress()
    drain(hosted.host)
    let edit = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-edit-0", in: hosted.host))
    let delete = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-delete-0", in: hosted.host))
    let source = try XCTUnwrap(hosted.container.scrollView.documentView as? NSTextView)

    XCTAssertTrue(hosted.window.makeFirstResponder(edit))
    edit.keyDown(with: try keyEvent(keyCode: 48))
    XCTAssertTrue(hosted.window.firstResponder === delete)
    delete.keyDown(with: try keyEvent(keyCode: 48, modifiers: .shift))
    XCTAssertTrue(hosted.window.firstResponder === edit)
    XCTAssertTrue(hosted.window.makeFirstResponder(edit))
    edit.keyDown(with: try keyEvent(keyCode: 48, modifiers: .shift))
    XCTAssertTrue(hosted.window.firstResponder === source)
  }

  func testOverlappingCommentEditPreservesActiveDraftUntilSaveOrCancel() throws {
    for saves in [true, false] {
      let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
      let comments = try ["first", "second"].map {
        try sourceComment($0, location: location, start: 1, end: 2)
      }
      let recorder = FilePreviewSourceCommentActionRecorder()
      let hosted = try hostPane(location: location, comments: comments, recorder: recorder)
      defer { hosted.window.orderOut(nil) }
      try XCTUnwrap(hosted.container.gutterView.markerButtonsForTesting.first)
        .accessibilityPerformPress()
      drain(hosted.host)
      try XCTUnwrap(descendant(identifier: "file-preview-source-comment-edit-0", in: hosted.host))
        .performClick(nil)
      drain(hosted.host)
      let editor = try XCTUnwrap(
        descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
      update(editor, text: "unsaved first edit")
      drain(hosted.host)
      let secondEdit = try XCTUnwrap(
        descendant(identifier: "file-preview-source-comment-edit-1", in: hosted.host))
      XCTAssertFalse(secondEdit.isEnabled)
      secondEdit.performClick(nil)
      drain(hosted.host)
      XCTAssertEqual(
        descendant(FilePreviewSourceCommentTextView.self, in: hosted.host)?.string,
        "unsaved first edit"
      )
      XCTAssertNotNil(
        descendant(identifier: "file-preview-source-comment-save-0", in: hosted.host))
      let finishIdentifier =
        saves
        ? "file-preview-source-comment-save-0" : "file-preview-source-comment-edit-cancel-0"
      try XCTUnwrap(descendant(identifier: finishIdentifier, in: hosted.host)).performClick(nil)
      drain(hosted.host)
      XCTAssertEqual(recorder.editRequests.map(\.commentID), saves ? [comments[0].id] : [])
      XCTAssertEqual(recorder.editRequests.map(\.commentText), saves ? ["unsaved first edit"] : [])
      let availableEdit = try XCTUnwrap(
        descendant(identifier: "file-preview-source-comment-edit-1", in: hosted.host))
      XCTAssertTrue(availableEdit.isEnabled)
      availableEdit.performClick(nil)
      drain(hosted.host)
      XCTAssertEqual(
        descendant(FilePreviewSourceCommentTextView.self, in: hosted.host)?.string, "second")
    }
  }

  func testOverlappingCommentDeleteCannotDiscardActiveEdit() throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let comments = try ["first", "second"].map {
      try sourceComment($0, location: location, start: 1, end: 2)
    }
    let recorder = FilePreviewSourceCommentActionRecorder()
    let hosted = try hostPane(location: location, comments: comments, recorder: recorder)
    defer { hosted.window.orderOut(nil) }
    try XCTUnwrap(hosted.container.gutterView.markerButtonsForTesting.first)
      .accessibilityPerformPress()
    drain(hosted.host)
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-edit-0", in: hosted.host))
      .performClick(nil)
    drain(hosted.host)
    let editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    update(editor, text: "unsaved first edit")
    drain(hosted.host)
    let secondDelete = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-delete-1", in: hosted.host))
    XCTAssertFalse(secondDelete.isEnabled)
    secondDelete.accessibilityPerformPress()
    drain(hosted.host)
    XCTAssertTrue(recorder.deleteRequests.isEmpty)
    XCTAssertEqual(
      descendant(FilePreviewSourceCommentTextView.self, in: hosted.host)?.string,
      "unsaved first edit"
    )
    try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-edit-cancel-0", in: hosted.host)
    )
    .performClick(nil)
    drain(hosted.host)
    let availableDelete = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-delete-1", in: hosted.host))
    XCTAssertTrue(availableDelete.isEnabled)
    availableDelete.performClick(nil)
    XCTAssertEqual(recorder.deleteRequests.map(\.commentID), [comments[1].id])
  }
}
