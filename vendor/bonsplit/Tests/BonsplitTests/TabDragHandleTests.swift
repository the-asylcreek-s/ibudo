import AppKit
import SwiftUI
import XCTest

@testable import Bonsplit

@MainActor
final class TabDragHandleTests: XCTestCase {
  private typealias HandleView = TabDragHandle.HandleView

  private struct Fixture {
    let controller: BonsplitController
    let window: NSWindow
    let hostingView: NSView
    let first: TabID
    let second: TabID
    let paneID: PaneID
  }

  private func makeFixture() throws -> Fixture {
    let controller = BonsplitController(
      configuration: BonsplitConfiguration(
        appearance: BonsplitConfiguration.Appearance(showSplitButtons: false)))
    let first = try XCTUnwrap(controller.createTab(title: "First", kind: "terminal"))
    let second = try XCTUnwrap(controller.createTab(title: "Second", kind: "terminal"))
    controller.selectTab(first)
    let paneID = try XCTUnwrap(controller.focusedPaneId)

    let hostingView = NSHostingView(
      rootView: BonsplitView(controller: controller) { tab, _ in
        Text(tab.title).frame(maxWidth: .infinity, maxHeight: .infinity)
      } emptyPane: { _ in
        Color.clear
      })
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
      styleMask: [.titled, .closable], backing: .buffered, defer: false)
    let contentView = try XCTUnwrap(window.contentView)
    hostingView.frame = contentView.bounds
    hostingView.autoresizingMask = [.width, .height]
    contentView.addSubview(hostingView)
    window.makeKeyAndOrderFront(nil)
    settle(contentView)
    return Fixture(
      controller: controller, window: window, hostingView: hostingView,
      first: first, second: second, paneID: paneID)
  }

  private func settle(_ view: NSView) {
    for _ in 0..<2 {
      view.layoutSubtreeIfNeeded()
      RunLoop.current.run(mode: .default, before: .distantPast)
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.002))
    view.layoutSubtreeIfNeeded()
  }

  private func handles(in view: NSView) -> [HandleView] {
    view.subviews.flatMap { subview -> [HandleView] in
      var found = handles(in: subview)
      if let handle = subview as? HandleView { found.append(handle) }
      return found
    }
  }

  private func handle(titled title: String, in fixture: Fixture) throws -> HandleView {
    try XCTUnwrap(handles(in: fixture.hostingView).first { $0.tab?.title == title })
  }

  /// `NSView.hitTest` takes a point in the receiver's superview coordinates.
  private func hitTest(_ fixture: Fixture, at point: NSPoint, in view: NSView) -> NSView? {
    let contentView = fixture.window.contentView!
    return contentView.hitTest(contentView.superview!.convert(point, from: view))
  }

  private func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow)
    -> NSEvent
  {
    NSEvent.mouseEvent(
      with: type, location: point, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
  }

  func testHandleNeverMovesTheWindow() throws {
    let fixture = try makeFixture()
    let handle = try handle(titled: "First", in: fixture)

    XCTAssertFalse(handle.mouseDownCanMoveWindow)
    XCTAssertTrue(handle.acceptsFirstMouse(for: nil))
  }

  /// Moving between neighbouring tabs can deliver the next tab's enter before the last one's exit;
  /// the window must stay still until the pointer leaves every tab.
  func testWindowStaysStillWhilePointerIsOverAnyTab() throws {
    let fixture = try makeFixture()
    let first = try handle(titled: "First", in: fixture)
    let second = try handle(titled: "Second", in: fixture)
    let event = mouseEvent(.mouseMoved, at: .zero, in: fixture.window)
    XCTAssertTrue(fixture.window.isMovable)

    first.mouseEntered(with: event)
    XCTAssertFalse(fixture.window.isMovable)
    second.mouseEntered(with: event)
    first.mouseExited(with: event)
    XCTAssertFalse(fixture.window.isMovable)
    second.mouseExited(with: event)
    XCTAssertTrue(fixture.window.isMovable)
  }

  func testLabelHitTestReturnsNonDraggableView() throws {
    let fixture = try makeFixture()
    let handle = try handle(titled: "Second", in: fixture)
    let label = NSPoint(x: 20, y: handle.bounds.midY)

    let hit = try XCTUnwrap(hitTest(fixture, at: label, in: handle))

    XCTAssertTrue(hit === handle)
    XCTAssertFalse(hit.mouseDownCanMoveWindow)
  }

  func testCloseButtonIsNotCoveredByHandle() throws {
    let fixture = try makeFixture()
    let handle = try handle(titled: "First", in: fixture)
    let close = try XCTUnwrap(
      handle.passthroughRects.first, "selected tab exposes its close button")
    let center = NSPoint(x: close.midX, y: close.midY)

    let hit = hitTest(fixture, at: center, in: handle)

    XCTAssertFalse(hit === handle)
  }

  func testClickSelectsTab() throws {
    let fixture = try makeFixture()
    let handle = try handle(titled: "Second", in: fixture)
    let point = handle.convert(NSPoint(x: 20, y: handle.bounds.midY), to: nil)
    XCTAssertEqual(fixture.controller.selectedTab(inPane: fixture.paneID)?.id, fixture.first)

    handle.mouseDown(with: mouseEvent(.leftMouseDown, at: point, in: fixture.window))
    handle.mouseUp(with: mouseEvent(.leftMouseUp, at: point, in: fixture.window))

    XCTAssertEqual(fixture.controller.selectedTab(inPane: fixture.paneID)?.id, fixture.second)
  }

  func testPressReleasedOutsideTheTabDoesNotSelect() throws {
    let fixture = try makeFixture()
    let handle = try handle(titled: "Second", in: fixture)
    let inside = handle.convert(NSPoint(x: 20, y: handle.bounds.midY), to: nil)
    let outside = handle.convert(NSPoint(x: -50, y: handle.bounds.midY), to: nil)

    handle.mouseDown(with: mouseEvent(.leftMouseDown, at: inside, in: fixture.window))
    handle.mouseUp(with: mouseEvent(.leftMouseUp, at: outside, in: fixture.window))

    XCTAssertEqual(fixture.controller.selectedTab(inPane: fixture.paneID)?.id, fixture.first)
  }

  func testPasteboardPayloadDecodesToTheSameTransfer() throws {
    let tab = TabItem(title: "Dragged", kind: "terminal")
    let source = PaneID()
    let transfer = TabTransferData(tab: tab, sourcePaneId: source.id)
    let item = try XCTUnwrap(TabDragHandle.pasteboardItem(for: transfer))
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("bonsplit.test.\(UUID().uuidString)"))
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    XCTAssertTrue(pasteboard.writeObjects([item]))

    // Same read the drop delegates perform.
    let data = try XCTUnwrap(pasteboard.data(forType: PaneTabDropView.transferType))
    let decoded = try JSONDecoder().decode(TabTransferData.self, from: data)

    XCTAssertEqual(decoded.tab.id, tab.id)
    XCTAssertEqual(decoded.tab.title, "Dragged")
    XCTAssertEqual(decoded.sourcePaneId, source.id)
    XCTAssertTrue(decoded.isFromCurrentProcess)
    XCTAssertTrue(pasteboard.types?.contains(PaneTabDropView.transferType) == true)
  }
}
