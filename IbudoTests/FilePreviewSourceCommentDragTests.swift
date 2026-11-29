import AppKit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import SwiftUI
import XCTest

@testable import IbudoAppShell

extension FilePreviewSourceCommentTests {
  func testCompactGutterKeepsItsWidthWithSavedAndPendingComments() throws {
    let content = FilePreviewTextContent(text: "one\ntwo\nthree")
    let container = makeContainer(text: content.text)
    let gutter = container.gutterView
    let width = gutter.gutterWidth
    let range = try ComposerSourceLineRange(startLine: 1, endLine: 3)
    let marker = FilePreviewSourceCommentMarkerProjection(
      id: "saved", lineRange: range, displayLabel: "L1-L3")

    XCTAssertLessThanOrEqual(width, 54)
    FilePreviewTextHost.update(
      container, content: content, sourceCommentMarkers: [marker],
      pendingSourceCommentRange: range)
    container.layoutSubtreeIfNeeded()
    XCTAssertEqual(gutter.gutterWidth, width)
    XCTAssertEqual(container.scrollView.frame.minX, width)
    FilePreviewTextHost.update(container, content: content)
    XCTAssertEqual(gutter.gutterWidth, width)
  }

  func testLiveDragUsesDotAndRailGeometryInBothDirections() throws {
    for (start, end) in [(1, 3), (3, 1)] {
      var selections: [FilePreviewSourceCommentSelection] = []
      let container = makeContainer(text: "one\ntwo\nthree") { selections.append($0) }
      let gutter = container.gutterView
      let lines = gutter.lineGeometriesForTesting()
      let x = gutter.regionsForTesting().add.midX
      let startPoint = NSPoint(x: x, y: try XCTUnwrap(lines[start]).midY)
      let endPoint = NSPoint(x: x, y: try XCTUnwrap(lines[end]).midY)

      gutter.handlePointerForTesting(.down, at: startPoint)
      let dot = try XCTUnwrap(gutter.pendingMarkerGeometryForTesting)
      XCTAssertEqual(dot.lineRange, try ComposerSourceLineRange(startLine: start, endLine: start))
      guard case .dot = dot.shape else { return XCTFail("A single line must draw a dot") }
      XCTAssertTrue(gutter.markerButtonsForTesting.isEmpty)

      gutter.handlePointerForTesting(.dragged, at: endPoint)
      let rail = try XCTUnwrap(gutter.pendingMarkerGeometryForTesting)
      XCTAssertEqual(rail.lineRange, try ComposerSourceLineRange(startLine: 1, endLine: 3))
      guard case .rail(let rect) = rail.shape else { return XCTFail("A range must draw a rail") }
      XCTAssertEqual(rect.minY, try XCTUnwrap(lines[1]).minY)
      XCTAssertEqual(rect.maxY, try XCTUnwrap(lines[3]).maxY)
      XCTAssertTrue(selections.isEmpty)

      gutter.handlePointerForTesting(.dragged, at: startPoint)
      XCTAssertEqual(gutter.pendingMarkerGeometryForTesting?.shape, dot.shape)
      gutter.handlePointerForTesting(.dragged, at: endPoint)
      gutter.handlePointerForTesting(.up, at: endPoint)
      XCTAssertEqual(selections.map(\.lineRange), [rail.lineRange])
    }
  }

  func testAbandonedDragRemovesOnlyItsPendingMarker() throws {
    let range = try ComposerSourceLineRange(startLine: 1, endLine: 3)
    let marker = FilePreviewSourceCommentMarkerProjection(
      id: "saved", lineRange: range, displayLabel: "L1-L3")
    var selections = 0
    let container = makeContainer(text: "one\ntwo\nthree", markers: [marker]) { _ in
      selections += 1
    }
    let gutter = container.gutterView
    let point = NSPoint(
      x: gutter.regionsForTesting().add.midX,
      y: try XCTUnwrap(gutter.lineGeometriesForTesting()[2]).midY)
    gutter.handlePointerForTesting(.down, at: point)
    XCTAssertNotNil(gutter.pendingMarkerGeometryForTesting)
    let outside = NSPoint(x: gutter.bounds.maxX + 20, y: point.y)
    gutter.handlePointerForTesting(.dragged, at: outside)
    XCTAssertNil(gutter.pendingMarkerGeometryForTesting)
    gutter.handlePointerForTesting(.up, at: outside)
    XCTAssertNil(gutter.pendingMarkerGeometryForTesting)
    XCTAssertEqual(gutter.markerGeometriesForTesting().map(\.id), ["saved"])
    XCTAssertEqual(selections, 0)
  }

  func testEntryKeepsPendingRailThroughValidationAndRemovesItOnCancel() throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let saved = try sourceComment("saved", location: location, start: 2, end: 2)
    let recorder = FilePreviewSourceCommentActionRecorder()
    let hosted = try hostPane(location: location, comments: [saved], recorder: recorder)
    defer { hosted.window.orderOut(nil) }
    let gutter = hosted.container.gutterView
    let range = try openDraggedEntry(in: hosted)
    let pendingShape = try XCTUnwrap(gutter.pendingMarkerGeometryForTesting).shape
    XCTAssertEqual(gutter.pendingMarkerGeometryForTesting?.lineRange, range)
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-add", in: hosted.host))
      .performClick(nil)
    drain(hosted.host)
    XCTAssertEqual(gutter.pendingMarkerGeometryForTesting?.shape, pendingShape)
    XCTAssertTrue(recorder.addRequests.isEmpty)
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-cancel", in: hosted.host))
      .performClick(nil)
    drain(hosted.host)
    XCTAssertNil(gutter.pendingMarkerGeometryForTesting)
    XCTAssertEqual(gutter.markerGeometriesForTesting().map(\.id), [saved.id.rawValue])
  }

  func testSavingEntryPreservesTheDragMarkerGeometry() async throws {
    let location = try LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo")
    let recorder = FilePreviewSourceCommentActionRecorder()
    let hosted = try hostPane(location: location, recorder: recorder)
    defer { hosted.window.orderOut(nil) }
    _ = try openDraggedEntry(in: hosted)
    let shape = try XCTUnwrap(hosted.container.gutterView.pendingMarkerGeometryForTesting).shape
    let editor = try XCTUnwrap(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    update(editor, text: "keep this range")
    editor.keyDown(with: try keyEvent(keyCode: 36, modifiers: .command))
    try await drainMutation(hosted.host) { !recorder.addRequests.isEmpty }
    let added = try XCTUnwrap(recorder.addRequests.first)
    let comment = try ComposerSourceComment(
      id: ComposerSourceCommentID("saved-drag"),
      location: .init(capturing: added.location), lineRange: added.lineRange,
      selectedText: added.selectedText, commentText: added.commentText)
    let request = hosted.host.rootView.request
    hosted.host.rootView = FilePreviewPaneView(
      request: request,
      state: .ready(.text(FilePreviewTextContent(text: "one\ntwo\nthree"))),
      composerProjection: WorkspaceTabComposerProjection(
        workspaceTabID: request.workspaceTabID,
        composerDraft: ComposerDraft(sourceComments: [comment]),
        presentation: ComposerPresentationState(),
        targetAvailability: .unavailable(.noTerminalLikeTarget)),
      sourceCommentActions: recorder.actions,
      dispatch: { _ in .unavailable(ActionUnavailable(reason: "unused", diagnosticCode: "unused")) }
    )
    drain(hosted.host)
    let gutter = try XCTUnwrap(descendant(FilePreviewTextContainerView.self, in: hosted.host))
      .gutterView
    XCTAssertNil(gutter.pendingMarkerGeometryForTesting)
    XCTAssertEqual(gutter.markerGeometriesForTesting().map(\.shape), [shape])
    XCTAssertEqual(gutter.markerButtonsForTesting.count, 1)
  }

  private func openDraggedEntry(in hosted: HostedSourceCommentPane) throws
    -> ComposerSourceLineRange
  {
    let gutter = hosted.container.gutterView
    let lines = gutter.lineGeometriesForTesting()
    let x = gutter.regionsForTesting().add.midX
    let start = NSPoint(x: x, y: try XCTUnwrap(lines[1]).midY)
    let end = NSPoint(x: x, y: try XCTUnwrap(lines[3]).midY)
    gutter.handlePointerForTesting(.down, at: start)
    gutter.handlePointerForTesting(.dragged, at: end)
    let range = try XCTUnwrap(gutter.pendingMarkerGeometryForTesting).lineRange
    gutter.handlePointerForTesting(.up, at: end)
    drain(hosted.host)
    XCTAssertNotNil(descendant(FilePreviewSourceCommentTextView.self, in: hosted.host))
    return range
  }
}
