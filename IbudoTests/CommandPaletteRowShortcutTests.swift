import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class CommandPaletteRowShortcutTests: XCTestCase {
  private func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
        characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: code))
  }

  func testCommandDigitRunsTheZeroBasedRow() throws {
    let field = CommandPaletteNSTextField()
    var ran: [Int] = []
    field.onRunRow = { ran.append($0) }

    XCTAssertTrue(field.performKeyEquivalent(with: try key("1", code: 18, modifiers: .command)))
    XCTAssertTrue(field.performKeyEquivalent(with: try key("9", code: 25, modifiers: .command)))

    XCTAssertEqual(ran, [0, 8])
  }

  func testOtherDigitChordsDoNotRunRows() throws {
    for (modifiers, characters) in [
      (NSEvent.ModifierFlags([]), "3"), ([.command, .shift], "3"), ([.option], "3"), ([.command], "0"),
    ] {
      XCTAssertNil(
        CommandPaletteShortcuts.runRow(for: try key(characters, code: 20, modifiers: modifiers)),
        "\(modifiers) \(characters)")
    }
  }

  func testCommandDigitInHostedPaletteFieldRunsTheThirdRow() throws {
    var dispatched: [ActionID] = []
    let controller = CommandPaletteController(
      searchRows: { _ in
        [
          RootSearchSection(
            title: "Results",
            rows: ["test.one", "test.two", "test.three"].map { RootSearchRowFixture.action(actionID: $0) })
        ]
      },
      dispatch: { request, _ in
        dispatched.append(request.id)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      recordUsage: { _ in }
    )
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(rootView: CommandPaletteOverlay(controller: controller))
    window.contentView = hosting
    controller.open(context: ActionContextSnapshot())
    hosting.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    let field = try XCTUnwrap(Self.firstSubview(of: CommandPaletteNSTextField.self, in: hosting))

    XCTAssertTrue(field.performKeyEquivalent(with: try key("3", code: 20, modifiers: .command)))

    XCTAssertEqual(dispatched, ["test.three"])
  }

  private static func firstSubview<T: NSView>(of type: T.Type, in view: NSView) -> T? {
    if let match = view as? T { return match }
    for subview in view.subviews {
      if let match = firstSubview(of: type, in: subview) { return match }
    }
    return nil
  }

  func testPaletteKeyConsumedByAppShortcutMonitorHidesNumberHints() throws {
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      recordUsage: { _ in }
    )
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let hints = CommandPaletteNumberHints.shared
    hints.reset()
    CommandPaletteNumberHints.configureShared(delayMilliseconds: 0)
    defer {
      CommandPaletteNumberHints.configureShared(
        delayMilliseconds: CommandPaletteNumberHints.defaultDelayMilliseconds)
      controller.close()
      window.contentView = nil
      window.close()
    }
    window.contentView = NSHostingView(rootView: CommandPaletteOverlay(controller: controller))
    controller.open(context: ActionContextSnapshot())
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    hints.modifiersChanged(commandOnly: true)
    XCTAssertTrue(hints.isVisible)
    let event = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))

    XCTAssertNil(AppShortcutMonitor { _, _ in .handled(.commandPalette) }.handle(event))

    XCTAssertFalse(hints.isVisible)
  }

  func testActionListFieldConsumesCommandDigits() throws {
    let field = CommandPaletteActionListNSTextField()
    XCTAssertTrue(field.performKeyEquivalent(with: try key("3", code: 20, modifiers: .command)))
  }
}
