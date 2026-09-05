import AppKit
import IbudoCore
import IbudoPaneRuntime
import SwiftUI
import XCTest

@testable import IbudoAppShell

extension FilePreviewSourceCommentTests {
  func testExistingCommentOpensFocusedEditorAndSaveCloses() throws {
    let recorder = FilePreviewSourceCommentActionRecorder()
    var closed = false
    let hosted = try hostCommentForm(texts: ["existing"], recorder: recorder) { _ in closed = true }
    defer { hosted.window.orderOut(nil) }
    let editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertEqual(editor.string, "existing")
    XCTAssertTrue(hosted.window.firstResponder === editor)
    XCTAssertNil(descendant(identifier: "file-preview-source-comment-edit-0", in: hosted.host))
    update(editor, text: "revised")
    drain(hosted.host)
    editor.keyDown(with: try keyEvent(keyCode: 36, modifiers: .command))
    XCTAssertEqual(recorder.editRequests.map(\.commentText), ["revised"])
    XCTAssertTrue(closed)
  }

  func testOverlappingNavigationPreservesUnsavedEditAndSelectsCorrectComment() throws {
    let recorder = FilePreviewSourceCommentActionRecorder()
    let hosted = try hostCommentForm(texts: ["first", "second"], recorder: recorder)
    defer { hosted.window.orderOut(nil) }
    let editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    let next = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-next", in: hosted.host))
    XCTAssertTrue(next.isEnabled)
    update(editor, text: "unsaved")
    drain(hosted.host)
    let disabledNext = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-next", in: hosted.host))
    XCTAssertFalse(disabledNext.isEnabled)
    disabledNext.performClick(nil)
    drain(hosted.host)
    XCTAssertEqual(editor.string, "unsaved")
    XCTAssertTrue(recorder.editRequests.isEmpty)
    update(editor, text: "first")
    drain(hosted.host)
    let availableNext = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-next", in: hosted.host))
    XCTAssertTrue(availableNext.isEnabled)
    availableNext.performClick(nil)
    drain(hosted.host)
    XCTAssertEqual(editor.string, "second")
    XCTAssertEqual(editor.accessibilityIdentifier(), "file-preview-source-comment-edit-editor-1")
    update(editor, text: "second revised")
    drain(hosted.host)
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-save-1", in: hosted.host))
      .performClick(nil)
    XCTAssertEqual(recorder.editRequests.map(\.commentID), [hosted.comments[1].id])
    XCTAssertEqual(recorder.editRequests.map(\.commentText), ["second revised"])
  }

  func testCancelDiscardsLocalEditAndDeleteTargetsSelectedComment() throws {
    for deletes in [false, true] {
      let recorder = FilePreviewSourceCommentActionRecorder()
      var closed = false
      let hosted = try hostCommentForm(texts: ["first", "second"], recorder: recorder) { _ in
        closed = true
      }
      defer { hosted.window.orderOut(nil) }
      try XCTUnwrap(descendant(identifier: "file-preview-source-comment-next", in: hosted.host))
        .performClick(nil)
      drain(hosted.host)
      let editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
      update(editor, text: "unsaved second")
      drain(hosted.host)
      let identifier =
        deletes
        ? "file-preview-source-comment-delete-1" : "file-preview-source-comment-edit-cancel-1"
      try XCTUnwrap(descendant(identifier: identifier, in: hosted.host)).performClick(nil)
      XCTAssertTrue(closed)
      XCTAssertTrue(recorder.editRequests.isEmpty)
      XCTAssertEqual(
        recorder.deleteRequests.map(\.commentID), deletes ? [hosted.comments[1].id] : [])
    }
  }

  func testProjectionRefreshPreservesActiveEditorAndUnsavedText() throws {
    let recorder = FilePreviewSourceCommentActionRecorder()
    let hosted = try hostCommentForm(texts: ["first", "second"], recorder: recorder)
    defer { hosted.window.orderOut(nil) }
    let editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    update(editor, text: "unsaved first")
    drain(hosted.host)
    let old = hosted.comments[1]
    let changed = try ComposerSourceComment(
      id: old.id, location: old.location, lineRange: old.lineRange,
      selectedText: old.selectedText, commentText: "updated elsewhere")
    hosted.host.rootView = FilePreviewSourceCommentsView(
      workspaceTabID: hosted.host.rootView.workspaceTabID,
      paneContentID: hosted.host.rootView.paneContentID,
      presentation: hosted.host.rootView.presentation,
      comments: [hosted.comments[0], changed],
      actions: recorder.actions,
      close: { _ in }
    )
    drain(hosted.host)
    XCTAssertTrue(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host) === editor)
    XCTAssertEqual(editor.string, "unsaved first")
    XCTAssertFalse(
      try XCTUnwrap(
        descendant(identifier: "file-preview-source-comment-next", in: hosted.host)
      ).isEnabled)
  }

  func testRemovingSelectedCommentClosesEditorWithoutSavingDraft() throws {
    let recorder = FilePreviewSourceCommentActionRecorder()
    var closeRequests: [Bool] = []
    let hosted = try hostCommentForm(texts: ["first", "second"], recorder: recorder) {
      closeRequests.append($0)
    }
    defer { hosted.window.orderOut(nil) }
    let editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    update(editor, text: "unsaved first")
    drain(hosted.host)
    hosted.host.rootView = FilePreviewSourceCommentsView(
      workspaceTabID: hosted.host.rootView.workspaceTabID,
      paneContentID: hosted.host.rootView.paneContentID,
      presentation: hosted.host.rootView.presentation,
      comments: [hosted.comments[1]],
      actions: recorder.actions,
      close: { closeRequests.append($0) }
    )
    drain(hosted.host)
    XCTAssertEqual(closeRequests, [false])
    XCTAssertTrue(recorder.editRequests.isEmpty)
  }

  func testEditorActionsKeepIntrinsicSizeAndSupportBackwardNavigation() throws {
    let hosted = try hostCommentForm(
      texts: ["first"], recorder: FilePreviewSourceCommentActionRecorder())
    defer { hosted.window.orderOut(nil) }
    let cancel = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-edit-cancel-0", in: hosted.host))
    let save = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-save-0", in: hosted.host))
    XCTAssertLessThan(cancel.frame.width, 100)
    XCTAssertLessThan(save.frame.width, 100)
    XCTAssertLessThan(cancel.frame.height, 40)
    XCTAssertTrue(hosted.window.makeFirstResponder(cancel))
    cancel.keyDown(with: try keyEvent(keyCode: 48))
    XCTAssertTrue(hosted.window.firstResponder === save)
    save.keyDown(with: try keyEvent(keyCode: 48, modifiers: .shift))
    XCTAssertTrue(hosted.window.firstResponder === cancel)
  }

  private func hostCommentForm(
    texts: [String],
    recorder: FilePreviewSourceCommentActionRecorder,
    close: @escaping (Bool) -> Void = { _ in }
  ) throws -> (
    host: NSHostingView<FilePreviewSourceCommentsView>, window: NSWindow,
    comments: [ComposerSourceComment]
  ) {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let request = try previewRequest(location: location)
    let comments = try texts.map { try sourceComment($0, location: location, start: 1, end: 2) }
    let host = NSHostingView(
      rootView: FilePreviewSourceCommentsView(
        workspaceTabID: request.workspaceTabID,
        paneContentID: request.paneContentID,
        presentation: .management(location: location, logicalLine: 1),
        comments: comments,
        actions: recorder.actions,
        close: close
      ))
    host.frame = NSRect(x: 0, y: 0, width: 360, height: 180)
    let window = hostInWindow(host)
    drain(host)
    return (host, window, comments)
  }
}
