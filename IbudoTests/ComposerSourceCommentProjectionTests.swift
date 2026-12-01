import AppKit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import Observation
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class ComposerSourceCommentProjectionTests: XCTestCase {
  func testNonselectedComposerProjectionInvalidatesWhenRefreshed() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let tabID = store.selectedTabID
    _ = store.createTab()
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)
    let selectedProjection = projection.selectedComposerProjection
    let invalidated = expectation(description: "nonselected composer projection changes")
    withObservationTracking {
      _ = projection.composerProjection(for: tabID)
    } onChange: {
      invalidated.fulfill()
    }

    let comment = try sourceComment("A")
    XCTAssertEqual(store.addComposerSourceComment(comment, for: tabID), .updated(tabID))
    projection.refresh()

    XCTAssertEqual(projection.selectedComposerProjection, selectedProjection)
    XCTAssertEqual(
      projection.composerProjection(for: tabID)?.composerDraft.sourceComments, [comment])
    wait(for: [invalidated], timeout: 0.1)
  }

  func testRetainedNonselectedPreviewUpdatesCommentsWithoutReplacingEditor() async throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let tabID = store.selectedTabID
    var tab = try XCTUnwrap(store.selectedTab)
    _ = store.createTab()
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)
    let first = try sourceComment("A")
    store.addComposerSourceComment(first, for: tabID)
    projection.refresh()
    let selectedProjection = projection.selectedComposerProjection
    let pane = PaneContentRecord(
      id: "preview", displayIndex: 1, kind: .filePreview,
      filePreviewContext: FilePreviewPaneContext(location: first.location.previewLocation), fallbackTitle: "Source")
    tab.paneContents = [pane]
    let runtimeStore = FilePreviewRuntimeStore(
      loader: { request in
        FilePreviewRuntimeLoadResult(
          request: request, resolution: .text(.complete),
          metadata: FilePreviewPersistedMetadata(displayName: "Source.swift", detectedType: .text),
          content: .text(LocalFilePreviewTextContent(text: "one\ntwo", totalByteCount: 7)))
      }, traceRecorder: nil)
    await runtimeStore.reconcile(workspaces: [
      FilePreviewRuntimeWorkspaceSnapshot(workspaceID: "workspace", tabs: [tab])
    ])
    let request = PaneContentRenderRequest(
      workspaceTabID: tabID, paneContentID: pane.id, displayIndex: 1,
      title: "Source", kind: .filePreview, paneContent: pane, isKeyboardFocused: false)
    let view = FilePreviewRuntimePaneBridge(
      request: request, runtimeStore: runtimeStore,
      composerProjection: { projection.composerProjection(for: $0) },
      sourceCommentActions: FilePreviewSourceCommentActions(
        add: { _ in .stalePreview },
        update: { edit in
          guard
            case .updated = store.updateComposerSourceComment(
              edit.commentID, commentText: edit.commentText, for: edit.workspaceTabID)
          else { return .commentNotFound }
          projection.refresh()
          return .updated
        },
        delete: { _ in .stalePreview }
      ),
      dispatch: { _ in
        .unavailable(ActionUnavailable(reason: "unused", diagnosticCode: "unused"))
      })
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
    let window = NSWindow(
      contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    drain(host)
    let container = try XCTUnwrap(descendants(FilePreviewTextContainerView.self, in: host).first)
    try XCTUnwrap(container.gutterView.markerButtonsForTesting.first).accessibilityPerformPress()
    drain(host)

    store.addComposerSourceComment(try sourceComment("B"), for: tabID)
    projection.refresh()
    drain(host)
    let editor = try XCTUnwrap(descendants(FilePreviewSourceCommentTextView.self, in: host).first)
    editor.string = "saved A"
    editor.didChangeText()
    store.updateComposerSourceComment(
      ComposerSourceCommentID("B"), commentText: "updated B", for: tabID)
    projection.refresh()
    drain(host)
    XCTAssertTrue(descendants(FilePreviewSourceCommentTextView.self, in: host).first === editor)
    XCTAssertEqual(editor.string, "saved A")
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-save-0", in: host))
      .performClick(nil)
    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
    while store.tabs.first(where: { $0.id == tabID })?
      .composerState.composerDraft.sourceComments.first?.commentText != "saved A",
      ContinuousClock.now < deadline
    {
      try await Task.sleep(for: .milliseconds(10))
    }
    drain(host)
    XCTAssertNil(descendants(FilePreviewSourceCommentTextView.self, in: host).first)
    try XCTUnwrap(container.gutterView.markerButtonsForTesting.first).accessibilityPerformPress()
    drain(host)
    XCTAssertEqual(
      descendants(FilePreviewSourceCommentTextView.self, in: host).first?.string, "saved A")
    try XCTUnwrap(descendant(identifier: "file-preview-source-comment-select-1", in: host))
      .performClick(nil)
    drain(host)
    XCTAssertEqual(
      descendants(FilePreviewSourceCommentTextView.self, in: host).first?.string, "updated B")

    store.removeAllComposerSourceComments(for: tabID)
    projection.refresh()
    drain(host)
    XCTAssertTrue(container.gutterView.markerButtonsForTesting.isEmpty)
    XCTAssertNil(descendants(FilePreviewSourceCommentTextView.self, in: host).first)
    XCTAssertEqual(projection.selectedComposerProjection, selectedProjection)
  }

  private func sourceComment(_ text: String) throws -> ComposerSourceComment {
    try ComposerSourceComment(
      id: ComposerSourceCommentID(text),
      location: LocalFileLocation(path: "/repo/Source.swift", rootPath: "/repo"),
      lineRange: ComposerSourceLineRange(startLine: 1, endLine: 2),
      selectedText: "one\ntwo", commentText: text)
  }

  private func drain(_ view: NSView) {
    for _ in 0..<4 {
      RunLoop.main.run(until: Date().addingTimeInterval(0.01))
      view.layoutSubtreeIfNeeded()
    }
  }

  private func descendants<View: NSView>(_ type: View.Type, in view: NSView) -> [View] {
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

  private func descendant(identifier: String, in view: NSView) -> NSButton? {
    descendants(NSButton.self, in: view).first { $0.accessibilityIdentifier() == identifier }
  }
}
