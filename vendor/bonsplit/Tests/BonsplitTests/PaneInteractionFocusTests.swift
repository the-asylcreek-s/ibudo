import AppKit
import SwiftUI
import XCTest

@testable import Bonsplit

@MainActor
final class PaneInteractionFocusTests: XCTestCase {
  func testCancelledScheduledReverificationDoesNotStealFocus() throws {
    let fixture = try makeFixture()
    let anchor = PaneInteractionFocusView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    let coordinator = PaneInteractionFocusBridge.Coordinator()
    coordinator.attach(to: anchor, controller: fixture.controller, paneID: fixture.paneID)
    defer { coordinator.detach() }
    let window = NSWindow(
      contentRect: anchor.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView?.addSubview(anchor)
    let editor = NSTextView(frame: anchor.frame)
    window.contentView?.addSubview(editor)
    XCTAssertTrue(window.makeFirstResponder(editor))
    fixture.controller.requestPaneInteractionFocusReverification(
      fixture.paneID, intendedWindowID: nil, revision: 1)
    coordinator.scheduleFocusReverification(fixture.controller.paneInteractionFocusReverification)

    fixture.controller.cancelPendingPaneInteractionFocus()
    anchor.layout()

    XCTAssertTrue(window.firstResponder === editor)
  }

  func testPendingMouseFocusPreservesClickedNativeEditor() throws {
    let anchor = PaneInteractionFocusView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    anchor.focusClaimEnabled = true
    let window = NSWindow(
      contentRect: anchor.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView?.addSubview(anchor)
    let editor = NSTextView(frame: anchor.frame)
    window.contentView?.addSubview(editor)
    XCTAssertTrue(window.makeFirstResponder(editor))
    let coordinator = PaneInteractionFocusBridge.Coordinator()
    coordinator.view = anchor
    coordinator.isFocused = true
    coordinator.focusAnchorClaimPending = true
    coordinator.clickedView = editor

    coordinator.claimPendingFocusAnchor()

    XCTAssertTrue(window.firstResponder === editor)
    XCTAssertFalse(coordinator.focusAnchorClaimPending)
  }

  func testClickedEditorCompletesPendingFocusBeforeKeyboardOwnershipIsPublished() throws {
    let fixture = try makeFixture()
    let anchor = PaneInteractionFocusView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    let window = NSWindow(
      contentRect: anchor.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView?.addSubview(anchor)
    let editor = NSTextView(frame: anchor.frame)
    window.contentView?.addSubview(editor)
    let coordinator = PaneInteractionFocusBridge.Coordinator()
    coordinator.attach(to: anchor, controller: fixture.controller, paneID: fixture.paneID)
    defer { coordinator.detach() }
    fixture.controller.keyboardFocusedPaneId = nil
    fixture.controller.requestPaneInteractionFocusReverification(
      fixture.paneID,
      intendedWindowID: String(window.windowNumber), revision: 1)
    coordinator.isFocused = false
    coordinator.mouseFocusRequest = fixture.controller.paneInteractionFocusReverification
    coordinator.focusAnchorClaimPending = true
    coordinator.clickedView = editor
    var completedPane: PaneID?
    fixture.controller.onPaneInteractionFocusRealized = { paneID, _ in completedPane = paneID }
    XCTAssertTrue(window.makeFirstResponder(editor))

    coordinator.claimPendingFocusAnchor()

    XCTAssertEqual(completedPane, fixture.paneID)
    XCTAssertTrue(
      fixture.controller.isPaneInteractionFocusRealized(
        fixture.paneID,
        intendedWindowID: String(window.windowNumber)))
    XCTAssertTrue(window.firstResponder === editor)
    XCTAssertFalse(coordinator.focusAnchorClaimPending)
  }

  func testCancelledMouseCompletionDoesNotPublishClickedEditorOwnership() throws {
    let fixture = try makeFixture()
    let anchor = PaneInteractionFocusView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    let window = NSWindow(
      contentRect: anchor.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView?.addSubview(anchor)
    let editor = NSTextView(frame: anchor.frame)
    window.contentView?.addSubview(editor)
    let coordinator = PaneInteractionFocusBridge.Coordinator()
    coordinator.attach(to: anchor, controller: fixture.controller, paneID: fixture.paneID)
    defer { coordinator.detach() }
    fixture.controller.requestPaneInteractionFocusReverification(
      fixture.paneID,
      intendedWindowID: String(window.windowNumber), revision: 1)
    coordinator.mouseFocusRequest = fixture.controller.paneInteractionFocusReverification
    coordinator.focusAnchorClaimPending = true
    coordinator.clickedView = editor
    var completionCount = 0
    fixture.controller.onPaneInteractionFocusRealized = { _, _ in completionCount += 1 }
    XCTAssertTrue(window.makeFirstResponder(editor))
    fixture.controller.cancelPendingPaneInteractionFocus()

    coordinator.claimPendingFocusAnchor()

    XCTAssertEqual(completionCount, 0)
    XCTAssertTrue(window.firstResponder === editor)
    XCTAssertFalse(coordinator.focusAnchorClaimPending)
  }

  func testHiddenAnchorCannotRealizeFocus() {
    let anchor = PaneInteractionFocusView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    let window = NSWindow(
      contentRect: anchor.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView?.addSubview(anchor)
    anchor.isHidden = true

    XCTAssertNil(anchor.realizeFocus(intendedWindowID: nil))
    XCTAssertFalse(window.firstResponder === anchor)
  }

  func testHiddenFocusedAnchorIsNotReportedAsRealized() {
    let anchor = PaneInteractionFocusView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    let window = NSWindow(
      contentRect: anchor.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView?.addSubview(anchor)
    XCTAssertNotNil(anchor.realizeFocus(intendedWindowID: nil))
    anchor.isHidden = true

    XCTAssertNil(anchor.realizedWindowID(intendedWindowID: nil))
  }

  func testReplacingRequestDoesNotFocusOldPaneWhenItAttaches() throws {
    let fixture = try makeFixture()
    let newerPaneID = PaneID()
    fixture.controller.requestPaneInteractionFocusReverification(
      fixture.paneID, intendedWindowID: nil, revision: 1)
    fixture.controller.requestPaneInteractionFocusReverification(
      newerPaneID, intendedWindowID: nil, revision: 2)
    var oldPaneRealizations = 0

    fixture.controller.bindPaneInteractionFocusAnchor(
      .init(
        id: UUID(),
        realize: { _ in
          oldPaneRealizations += 1
          return "window"
        },
        realizedWindowID: { _ in nil }), to: fixture.paneID)

    XCTAssertEqual(oldPaneRealizations, 0)
  }

  func testSamePaneFileSelectionReleasesExistingResponder() throws {
    let fixture = try makeFixture()
    let mounted = try mount(fixture.controller)
    defer { mounted.window.orderOut(nil) }
    let nativeResponder = NSTextView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
    mounted.contentView.addSubview(nativeResponder)
    XCTAssertTrue(mounted.window.makeFirstResponder(nativeResponder))
    fixture.controller.selectTab(fixture.fileTabID)

    _ = fixture.controller.realizePaneInteractionFocus(fixture.paneID)
    mounted.contentView.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))

    XCTAssertFalse(mounted.window.firstResponder === nativeResponder)
    XCTAssertTrue(fixture.controller.isPaneInteractionFocusRealized(fixture.paneID))
  }

  func testPendingFileFocusRealizesOnceWhenAnchorAttaches() throws {
    let fixture = try makeFixture()
    fixture.controller.selectTab(fixture.fileTabID)
    var realizations: [(PaneID, String)] = []
    fixture.controller.onPaneInteractionFocusRealized = {
      realizations.append(($0, $1))
    }

    XCTAssertFalse(fixture.controller.realizePaneInteractionFocus(fixture.paneID))

    let mounted = try mount(fixture.controller)
    defer { mounted.window.orderOut(nil) }

    XCTAssertTrue(fixture.controller.isPaneInteractionFocusRealized(fixture.paneID))
    XCTAssertEqual(realizations.count, 1)
    XCTAssertEqual(realizations.first?.0, fixture.paneID)
  }

  func testNewFocusRevisionReverifiesAfterLayout() throws {
    let fixture = try makeFixture()
    fixture.controller.selectTab(fixture.fileTabID)
    let mounted = try mount(fixture.controller)
    defer { mounted.window.orderOut(nil) }
    XCTAssertTrue(fixture.controller.realizePaneInteractionFocus(fixture.paneID))
    let replacementResponder = NSTextView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
    mounted.contentView.addSubview(replacementResponder)
    XCTAssertTrue(mounted.window.makeFirstResponder(replacementResponder))

    fixture.controller.requestPaneInteractionFocusReverification(
      fixture.paneID,
      intendedWindowID: nil,
      revision: 1
    )
    XCTAssertTrue(mounted.window.firstResponder === replacementResponder)

    mounted.contentView.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))

    XCTAssertTrue(fixture.controller.isPaneInteractionFocusRealized(fixture.paneID))
  }

  private func makeFixture() throws -> (
    controller: BonsplitController,
    paneID: PaneID,
    fileTabID: TabID
  ) {
    let controller = BonsplitController(
      configuration: BonsplitConfiguration(contentViewLifecycle: .keepAllAlive)
    )
    let paneID = try XCTUnwrap(controller.focusedPaneId)
    let terminalTabID = try XCTUnwrap(controller.allTabIds.first)
    controller.updateTab(terminalTabID, kind: .some("terminal"))
    let fileTabID = try XCTUnwrap(
      controller.createTab(title: "README.md", kind: "filePreview", inPane: paneID)
    )
    controller.selectTab(terminalTabID)
    return (controller, paneID, fileTabID)
  }

  private func mount(_ controller: BonsplitController) throws -> (
    window: NSWindow,
    contentView: NSView
  ) {
    let hostingView = NSHostingView(
      rootView: BonsplitView(controller: controller) { _, _ in
        Color.clear
      } emptyPane: { _ in
        Color.clear
      }
    )
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
      styleMask: [.titled],
      backing: .buffered,
      defer: false
    )
    let contentView = try XCTUnwrap(window.contentView)
    hostingView.frame = contentView.bounds
    hostingView.autoresizingMask = [.width, .height]
    contentView.addSubview(hostingView)
    window.makeKeyAndOrderFront(nil)
    contentView.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    return (window, contentView)
  }
}
