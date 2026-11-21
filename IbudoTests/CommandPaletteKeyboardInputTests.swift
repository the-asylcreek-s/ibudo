import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class CommandPaletteKeyboardInputTests: XCTestCase {
  func testOverlayRegistersActualHostBeforeOpeningFromAnotherWindow() {
    let hostWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let originWindow = NSWindow()
    let controller = CommandPaletteController(searchRows: { _ in [] },
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      recordUsage: { _ in })
    let hosting = NSHostingView(rootView: CommandPaletteOverlay(controller: controller))
    hostWindow.contentView = hosting
    hosting.layoutSubtreeIfNeeded()
    XCTAssertFalse(CommandPaletteKeyboardInput.owns(hostWindow))
    controller.open(context: ActionContextSnapshot(focusedWindowID: String(originWindow.windowNumber)))
    // No render or queued focus callback runs between opening and this assertion.
    XCTAssertTrue(CommandPaletteKeyboardInput.owns(hostWindow))
    XCTAssertFalse(CommandPaletteKeyboardInput.owns(originWindow))
    controller.close()
    XCTAssertFalse(CommandPaletteKeyboardInput.owns(hostWindow))
  }

  func testOnlyClicksMissingThePaletteSurfaceInItsWindowAreOutside() {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let content = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    let surface = CommandPaletteSurfaceView(frame: NSRect(x: 100, y: 100, width: 200, height: 100))
    content.addSubview(surface)
    window.contentView = content
    XCTAssertFalse(CommandPaletteOutsideInteraction.isOutside(NSPoint(x: 150, y: 150), in: window))
    XCTAssertTrue(CommandPaletteOutsideInteraction.isOutside(NSPoint(x: 20, y: 380), in: window))
    XCTAssertTrue(CommandPaletteOutsideInteraction.isOutside(NSPoint(x: 150, y: 150), in: NSWindow()))
    surface.isHidden = true
    XCTAssertTrue(CommandPaletteOutsideInteraction.isOutside(NSPoint(x: 150, y: 150), in: window))
  }

  func testHostOwnsFocusGapButNotOtherWindowOrClosedPalette() throws {
    let window = NSWindow()
    let otherWindow = NSWindow()
    let host = CommandPaletteKeyboardHostView()
    var open = true
    host.isOpen = { open }
    window.contentView = host
    let event = try key("x", code: 7, in: window)
    XCTAssertTrue(CommandPaletteKeyboardInput.owns(window))
    XCTAssertFalse(CommandPaletteKeyboardInput.owns(otherWindow))
    XCTAssertFalse(CommandPaletteKeyboardInput.hasActiveEditor(in: window))
    XCTAssertTrue(AppShellRouteContextProvider.routeContext(for: event).commandPaletteOpen)
    XCTAssertFalse(AppShellRouteContextProvider.routeContext(
      for: try key("x", code: 7, in: otherWindow)).commandPaletteOpen)
    open = false
    XCTAssertFalse(CommandPaletteKeyboardInput.owns(window))
  }

  func testOnlyActiveRootOrChildEditorReceivesTextAndSelection() throws {
    for field in [CommandPaletteNSTextField(), CommandPaletteActionListNSTextField()] {
      let window = NSWindow()
      let host = CommandPaletteKeyboardHostView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
      host.isOpen = { true }
      window.contentView = host
      field.frame = NSRect(x: 0, y: 0, width: 200, height: 24)
      host.addSubview(field)
      XCTAssertTrue(window.makeFirstResponder(field))
      let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
      XCTAssertTrue(CommandPaletteKeyboardInput.hasActiveEditor(in: window))
      CommandPaletteKeyboardInput.deliver(try key("x", code: 7, in: window))
      XCTAssertEqual(editor.string, "x")
      CommandPaletteKeyboardInput.deliver(try key("a", code: 0, modifiers: .command, in: window))
      XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 1))
      var navigationCount = 0
      if let root = field as? CommandPaletteNSTextField {
        root.onNavigation = { _ in navigationCount += 1 }
      }
      if let child = field as? CommandPaletteActionListNSTextField {
        child.onNavigation = { _ in navigationCount += 1 }
      }
      for modifiers: NSEvent.ModifierFlags in [.option, .command] {
        for (characters, code) in [("\u{F700}", UInt16(126)), ("\u{F701}", UInt16(125))] {
          let event = try key(characters, code: code, modifiers: modifiers, in: window)
          CommandPaletteKeyboardInput.deliver(event)
          CommandPaletteKeyboardInput.deliver(event)
        }
      }
      XCTAssertEqual(navigationCount, 4)
      let otherWindow = NSWindow()
      CommandPaletteKeyboardInput.deliver(try key("y", code: 16, in: otherWindow))
      XCTAssertEqual(editor.string, "x")
      field.isFocusActive = false
      XCTAssertFalse(CommandPaletteKeyboardInput.hasActiveEditor(in: window))
      CommandPaletteKeyboardInput.deliver(try key("y", code: 16, in: window))
      XCTAssertEqual(editor.string, "x")
    }
  }

  func testPRFormMonitorCannotClaimPaletteTabDuringFocusGap() throws {
    let window = NSWindow()
    let host = CommandPaletteKeyboardHostView()
    host.isOpen = { true }
    window.contentView = host
    let monitor = GitHubCreatePullRequestTabFocusMonitor()
    monitor.window = window
    var movements = 0
    monitor.onMoveFocus = { _, _ in movements += 1; return true }
    for modifiers: NSEvent.ModifierFlags in [[], .shift] {
      let event = try key("\t", code: 48, modifiers: modifiers, in: window)
      XCTAssertIdentical(monitor.handle(event), event)
    }
    XCTAssertEqual(movements, 0)
  }

  func testUnadaptableEventIsConsumedDuringFocusGap() throws {
    let window = NSWindow()
    let host = CommandPaletteKeyboardHostView()
    host.isOpen = { true }
    window.contentView = host
    let event = try key("", code: 255, in: window)
    XCTAssertNil(ShortcutEventAdapter.keyEvent(from: event))
    let monitor = AppShortcutMonitor { _, _ in XCTFail("Unadaptable event routed"); return .appKitPassthrough }
    XCTAssertNil(monitor.handle(event))
    host.isOpen = { false }
    XCTAssertIdentical(monitor.handle(event), event)
  }

  func testClipboardStaysInPaletteEditorWithoutUsingGeneralPasteboard() throws {
    let window = PaletteEditingWindow()
    let host = CommandPaletteKeyboardHostView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
    host.isOpen = { true }
    window.contentView = host
    let field = CommandPaletteNSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
    host.addSubview(field)
    XCTAssertTrue(window.makeFirstResponder(field))
    for (characters, code) in [("c", UInt16(8)), ("x", UInt16(7)), ("v", UInt16(9))] {
      CommandPaletteKeyboardInput.deliver(try key(characters, code: code, modifiers: .command, in: window))
    }
    XCTAssertEqual(window.editor.edits, ["copy", "cut", "paste"])
    XCTAssertIdentical(window.firstResponder, window.editor)
  }

  func testMarkedTextKeepsRootAndChildCommandsWithInputMethod() {
    let editor = NSTextView()
    editor.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(editor.hasMarkedText())
    let root = CommandPaletteSearchField(text: .constant(""), onTextChange: { _ in },
      onSubmit: { XCTFail("IME submit escaped") }, onEscape: { XCTFail("IME escape escaped") },
      onNavigation: { _ in XCTFail("IME navigation escaped") }, onActions: {})
    let child = CommandPaletteActionListSearchField(text: .constant(""), onTextChange: { _ in },
      onSubmit: { XCTFail("IME submit escaped") }, onEscape: { XCTFail("IME escape escaped") },
      onNavigation: { _ in XCTFail("IME navigation escaped") })
    let rootCoordinator = root.makeCoordinator()
    let childCoordinator = child.makeCoordinator()
    for selector in [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:)),
      #selector(NSResponder.moveDown(_:))] {
      XCTAssertFalse(rootCoordinator.control(NSControl(), textView: editor, doCommandBy: selector))
      XCTAssertFalse(childCoordinator.control(NSControl(), textView: editor, doCommandBy: selector))
    }
  }

  private func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [],
    in window: NSWindow) throws -> NSEvent {
    try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, characters: characters, charactersIgnoringModifiers: characters,
      isARepeat: false, keyCode: code))
  }
}

@MainActor
private final class PaletteEditingWindow: NSWindow {
  let editor = PaletteRecordingEditor()
  override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
    editor.isFieldEditor = true
    return editor
  }
}

@MainActor
private final class PaletteRecordingEditor: NSTextView {
  var edits: [String] = []
  override func copy(_ sender: Any?) { edits.append("copy") }
  override func cut(_ sender: Any?) { edits.append("cut") }
  override func paste(_ sender: Any?) { edits.append("paste") }
}
