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

    for isPresented in [false, true, false] {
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
      XCTAssertEqual(container.splitView.arrangedSubviews.last?.isHidden, !isPresented)
    }
  }
}

private struct SidebarFocusTestEditor: NSViewRepresentable {
  let editor: NSTextView

  func makeNSView(context: Context) -> NSTextView { editor }
  func updateNSView(_ nsView: NSTextView, context: Context) {}
}
