import AppKit
import SwiftUI
import XCTest

@testable import Bonsplit

@MainActor
final class PaneInteractionFocusTests: XCTestCase {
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
