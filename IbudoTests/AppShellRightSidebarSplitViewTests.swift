import AppKit
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class AppShellRightSidebarSplitViewTests: XCTestCase {
  func testSidebarTogglePreservesLeadingEditorIdentityAndSelection() throws {
    let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
    editor.string = "123456"
    let leading = SidebarFocusTestEditor(editor: editor)
    let container = AppShellRightSidebarSplitView<SidebarFocusTestEditor, Color>.SplitContainerView(
      leading: leading, sidebar: Color.clear)
    let coordinator = AppShellRightSidebarSplitView<SidebarFocusTestEditor, Color>.Coordinator(
      controller: AppShellRightSidebarSplitController())
    coordinator.container = container
    container.splitView.delegate = coordinator
    defer { withExtendedLifetime(coordinator) {} }
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = container
    window.makeKeyAndOrderFront(nil)
    container.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    XCTAssertTrue(window.makeFirstResponder(editor))
    editor.setSelectedRange(NSRange(location: 1, length: 2))

    let leadingHost = try XCTUnwrap(container.splitView.arrangedSubviews.first)
    let sidebarHost = try XCTUnwrap(container.splitView.arrangedSubviews.last)
    for isPresented in [false, false, true, true, false, true, false] {
      container.configure(
        leading: leading, sidebar: Color.clear,
        minimumSidebarWidth: 150, idealSidebarWidth: 200, maximumSidebarWidth: 300,
        isSidebarPresented: isPresented)
      container.layoutSubtreeIfNeeded()
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))

      XCTAssertTrue(window.firstResponder === editor)
      XCTAssertTrue(container.leadingContentOwnsKeyboardFocus)
      XCTAssertEqual(editor.selectedRange(), NSRange(location: 1, length: 2))
      XCTAssertEqual(editor.string, "123456")
      XCTAssertTrue(container.splitView.arrangedSubviews.first === leadingHost)
      XCTAssertEqual(container.splitView.arrangedSubviews.count, isPresented ? 2 : 1)
      if isPresented {
        XCTAssertTrue(container.splitView.arrangedSubviews.last === sidebarHost)
        XCTAssertEqual(sidebarHost.frame.width, 200, accuracy: 1)
      } else {
        XCTAssertNil(sidebarHost.superview)
        XCTAssertEqual(leadingHost.frame.width, container.splitView.bounds.width, accuracy: 0.5)
      }
    }
  }

  func testImperativeCollapseAndRestoreRetainsHostsAndRestoresPreviousWidth() throws {
    let container = AppShellRightSidebarSplitView<Color, Text>.SplitContainerView(
      leading: .clear, sidebar: Text("Original"))
    let coordinator = AppShellRightSidebarSplitView<Color, Text>.Coordinator(
      controller: AppShellRightSidebarSplitController())
    coordinator.container = container
    container.splitView.delegate = coordinator
    defer { withExtendedLifetime(coordinator) {} }
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = container
    container.configure(
      leading: .clear, sidebar: Text("Original"),
      minimumSidebarWidth: 150, idealSidebarWidth: 200, maximumSidebarWidth: 300)
    container.layoutSubtreeIfNeeded()
    let leadingHost = try XCTUnwrap(container.splitView.arrangedSubviews.first)
    weak var sidebarHost = container.splitView.arrangedSubviews.last as? NSHostingView<Text>
    container.splitView.setPosition(549, ofDividerAt: 0)
    container.layoutSubtreeIfNeeded()
    let userWidth = try XCTUnwrap(sidebarHost).frame.width
    XCTAssertNotEqual(userWidth, 200, accuracy: 1)

    XCTAssertTrue(container.collapseSidebar())
    XCTAssertFalse(container.collapseSidebar())
    XCTAssertNotNil(sidebarHost)
    XCTAssertNil(sidebarHost?.superview)
    XCTAssertEqual(container.splitView.arrangedSubviews.count, 1)
    window.setContentSize(NSSize(width: 1000, height: 500))
    container.layoutSubtreeIfNeeded()
    XCTAssertEqual(leadingHost.frame.width, container.splitView.bounds.width, accuracy: 0.5)

    container.configure(
      leading: .clear, sidebar: Text("Updated while closed"),
      minimumSidebarWidth: 150, idealSidebarWidth: 220, maximumSidebarWidth: 300,
      isSidebarPresented: false)
    XCTAssertEqual(sidebarHost?.rootView, Text("Updated while closed"))
    XCTAssertTrue(container.restoreSidebar())
    XCTAssertFalse(container.restoreSidebar())
    container.layoutSubtreeIfNeeded()
    XCTAssertTrue(container.splitView.arrangedSubviews.first === leadingHost)
    XCTAssertTrue(container.splitView.arrangedSubviews.last === sidebarHost)
    XCTAssertEqual(container.splitView.arrangedSubviews.count, 2)
    XCTAssertEqual(try XCTUnwrap(sidebarHost).frame.width, userWidth, accuracy: 1)
    XCTAssertEqual(container.splitView.holdingPriorityForSubview(at: 1), .defaultHigh)
  }

  func testInitiallyClosedAtZeroSizeCanRestoreAfterLayout() throws {
    let container = AppShellRightSidebarSplitView<Color, Color>.SplitContainerView(
      leading: .clear, sidebar: .clear)
    let coordinator = AppShellRightSidebarSplitView<Color, Color>.Coordinator(
      controller: AppShellRightSidebarSplitController())
    coordinator.container = container
    container.splitView.delegate = coordinator
    defer { withExtendedLifetime(coordinator) {} }
    container.configure(
      leading: .clear, sidebar: .clear,
      minimumSidebarWidth: 150, idealSidebarWidth: 200, maximumSidebarWidth: 300,
      isSidebarPresented: false)
    XCTAssertEqual(container.splitView.arrangedSubviews.count, 1)
    XCTAssertTrue(container.isImmediatelyCollapsed)
    container.frame = NSRect(x: 0, y: 0, width: 800, height: 500)
    container.layoutSubtreeIfNeeded()
    XCTAssertEqual(container.splitView.arrangedSubviews.first?.frame.width, 800)
    XCTAssertTrue(container.restoreSidebar())
    container.layoutSubtreeIfNeeded()
    XCTAssertEqual(container.splitView.arrangedSubviews.count, 2)
    XCTAssertEqual(try XCTUnwrap(container.splitView.arrangedSubviews.last).frame.width, 200, accuracy: 1)
  }

}

private struct SidebarFocusTestEditor: NSViewRepresentable {
  let editor: NSTextView

  func makeNSView(context: Context) -> NSTextView { editor }
  func updateNSView(_ nsView: NSTextView, context: Context) {}
}
