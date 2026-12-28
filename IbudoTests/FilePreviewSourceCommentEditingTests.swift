import AppKit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import SwiftUI
import XCTest

@testable import IbudoAppShell

extension FilePreviewSourceCommentTests {
  func testUnsentCommentFollowsItsLinesWhenTheFileReloads() async throws {
    let recorder = FilePreviewSourceCommentActionRecorder()
    let hosted = try hostEntry(typing: "unsent", contentID: "before", recorder: recorder)
    defer { hosted.window.orderOut(nil) }

    try show("zero\none\ntwo\nthree", contentID: "after", in: hosted, recorder: recorder)
    let editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertEqual(editor.string, "unsent")
    try await add(in: hosted, recorder: recorder)

    let request = try XCTUnwrap(recorder.addRequests.first)
    XCTAssertEqual(request.commentText, "unsent")
    XCTAssertEqual(request.selectedText, "one")
    XCTAssertEqual(request.lineRange, try ComposerSourceLineRange(startLine: 2, endLine: 2))
    XCTAssertEqual(request.previewContentID, "after")
  }

  func testUnsentCommentOnEditedLinesStaysButKeepsItsOldContent() async throws {
    for edited in ["ONE\ntwo\nthree", "one!\none\none"] {
      let recorder = FilePreviewSourceCommentActionRecorder()
      recorder.addResult = .stalePreview
      let hosted = try hostEntry(typing: "unsent", contentID: "before", recorder: recorder)
      defer { hosted.window.orderOut(nil) }

      try show(edited, contentID: "after", in: hosted, recorder: recorder)
      try await add(in: hosted, recorder: recorder)

      XCTAssertEqual(
        recorder.addRequests.first?.previewContentID, "before", "The owner refuses old content")
      let editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
      XCTAssertEqual(editor.string, "unsent")
    }
  }

  func testARepeatedLineIsFollowedOnlyWhenNothingAboveItChanged() throws {
    let earlier = FilePreviewTextContent(text: "a\n}\n}\nb")
    let line = try ComposerSourceLineRange(startLine: 3, endLine: 3)

    let below = FilePreviewTextContent(text: "a\n}\n}\nb\nnew")
    XCTAssertEqual(below.lineRange(of: line, in: earlier), line)
    let above = FilePreviewTextContent(text: "new\na\n}\n}\nb")
    XCTAssertNil(above.lineRange(of: line, in: earlier))
    let deleted = FilePreviewTextContent(text: "a\n}\nb")
    XCTAssertNil(deleted.lineRange(of: line, in: earlier))
  }

  private func hostEntry(
    typing text: String, contentID: String, recorder: FilePreviewSourceCommentActionRecorder
  ) throws -> HostedSourceCommentPane {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let hosted = try hostPane(location: location, recorder: recorder)
    try show("one\ntwo\nthree", contentID: contentID, in: hosted, recorder: recorder)
    try openEntry(in: hosted)
    let editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    update(editor, text: text)
    drain(hosted.host)
    return hosted
  }

  private func show(
    _ text: String, contentID: String, in hosted: HostedSourceCommentPane,
    recorder: FilePreviewSourceCommentActionRecorder
  ) throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    hosted.host.rootView = FilePreviewPaneView(
      request: try previewRequest(location: location),
      state: .ready(.text(FilePreviewTextContent(text: text))),
      sourceCommentActions: recorder.actions, previewContentID: contentID,
      dispatch: { _ in
        .unavailable(ActionUnavailable(reason: "unused", diagnosticCode: "unused"))
      })
    drain(hosted.host)
  }

  private func add(
    in hosted: HostedSourceCommentPane, recorder: FilePreviewSourceCommentActionRecorder
  ) async throws {
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-add", in: hosted.host))
      .performClick(nil)
    try await drainMutation(hosted.host) { !recorder.addRequests.isEmpty }
  }

  func testExistingCommentOpensFocusedEditorAndSaveCloses() async throws {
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
    try await drainMutation(hosted.host) { !recorder.editRequests.isEmpty }
    XCTAssertEqual(recorder.editRequests.map(\.commentText), ["revised"])
    XCTAssertTrue(closed)
  }

  func testOverlappingNavigationPreservesUnsavedEditAndSelectsCorrectComment() async throws {
    let recorder = FilePreviewSourceCommentActionRecorder()
    let hosted = try hostCommentForm(texts: ["first", "second"], recorder: recorder)
    defer { hosted.window.orderOut(nil) }
    let editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    let next = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-select-1", in: hosted.host))
    XCTAssertTrue(next.isEnabled)
    update(editor, text: "unsaved")
    drain(hosted.host)
    let disabledNext = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-select-1", in: hosted.host))
    XCTAssertFalse(disabledNext.isEnabled)
    disabledNext.performClick(nil)
    drain(hosted.host)
    XCTAssertEqual(editor.string, "unsaved")
    XCTAssertTrue(recorder.editRequests.isEmpty)
    update(editor, text: "first")
    drain(hosted.host)
    let availableNext = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-select-1", in: hosted.host))
    XCTAssertTrue(availableNext.isEnabled)
    availableNext.performClick(nil)
    drain(hosted.host)
    XCTAssertEqual(editor.string, "second")
    XCTAssertEqual(editor.accessibilityIdentifier(), "file-preview-source-comment-edit-editor-1")
    update(editor, text: "second revised")
    drain(hosted.host)
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-save-1", in: hosted.host))
      .performClick(nil)
    try await drainMutation(hosted.host) { !recorder.editRequests.isEmpty }
    XCTAssertEqual(recorder.editRequests.map(\.commentID), [hosted.comments[1].id])
    XCTAssertEqual(recorder.editRequests.map(\.commentText), ["second revised"])
  }

  func testOverlappingDotAndRailShowBothRangesAndOpenSelectedComment() async throws {
    let recorder = FilePreviewSourceCommentActionRecorder()
    let hosted = try hostCommentForm(
      texts: ["range comment", "single line comment"], recorder: recorder,
      ranges: [(1, 3), (2, 2)])
    defer { hosted.window.orderOut(nil) }
    let rail = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-select-0", in: hosted.host))
    let dot = try XCTUnwrap(
      descendant(identifier: "file-preview-source-comment-select-1", in: hosted.host))
    XCTAssertEqual(rail.accessibilityLabel(), "Comment 1 of 2, L1-L3, range comment")
    XCTAssertEqual(dot.accessibilityLabel(), "Comment 2 of 2, L2, single line comment")
    XCTAssertEqual(rail.accessibilityValue() as? String, "Selected")
    XCTAssertNil(dot.accessibilityValue())
    XCTAssertTrue(hosted.window.makeFirstResponder(rail))
    rail.keyDown(with: try keyEvent(keyCode: 48))
    XCTAssertTrue(hosted.window.firstResponder === dot)
    dot.keyDown(with: try keyEvent(keyCode: 36))
    drain(hosted.host)
    let editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    XCTAssertEqual(editor.string, "single line comment")
    XCTAssertTrue(hosted.window.firstResponder === editor)
    XCTAssertEqual(dot.accessibilityValue() as? String, "Selected")
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-delete-1", in: hosted.host))
      .performClick(nil)
    try await drainMutation(hosted.host) { !recorder.deleteRequests.isEmpty }
    XCTAssertEqual(recorder.deleteRequests.map(\.commentID), [hosted.comments[1].id])
  }

  func testCancelDiscardsLocalEditAndDeleteTargetsSelectedComment() async throws {
    for deletes in [false, true] {
      let recorder = FilePreviewSourceCommentActionRecorder()
      var closed = false
      let hosted = try hostCommentForm(texts: ["first", "second"], recorder: recorder) { _ in
        closed = true
      }
      defer { hosted.window.orderOut(nil) }
      try XCTUnwrap(descendant(identifier: "file-preview-source-comment-select-1", in: hosted.host))
        .performClick(nil)
      drain(hosted.host)
      let editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
      update(editor, text: "unsaved second")
      drain(hosted.host)
      let identifier =
        deletes
        ? "file-preview-source-comment-delete-1" : "file-preview-source-comment-edit-cancel-1"
      try XCTUnwrap(descendant(identifier: identifier, in: hosted.host)).performClick(nil)
      if deletes { try await drainMutation(hosted.host) { closed } }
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
        descendant(identifier: "file-preview-source-comment-select-1", in: hosted.host)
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
    ranges: [(Int, Int)]? = nil,
    close: @escaping (Bool) -> Void = { _ in }
  ) throws -> (
    host: NSHostingView<FilePreviewSourceCommentsView>, window: NSWindow,
    comments: [ComposerSourceComment]
  ) {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let request = try previewRequest(location: location)
    let comments = try texts.enumerated().map { index, text in
      let range = ranges?[index] ?? (1, 2)
      return try sourceComment(text, location: location, start: range.0, end: range.1)
    }
    let host = NSHostingView(
      rootView: FilePreviewSourceCommentsView(
        workspaceTabID: request.workspaceTabID,
        paneContentID: request.paneContentID,
        presentation: .management(location: location, logicalLine: 1),
        comments: comments,
        actions: recorder.actions,
        close: close
      ))
    host.frame = NSRect(x: 0, y: 0, width: 360, height: 300)
    let window = hostInWindow(host)
    drain(host)
    return (host, window, comments)
  }
}
