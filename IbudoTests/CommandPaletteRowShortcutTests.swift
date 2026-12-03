import AppKit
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

  func testActionListFieldConsumesCommandDigits() throws {
    let field = CommandPaletteActionListNSTextField()
    XCTAssertTrue(field.performKeyEquivalent(with: try key("3", code: 20, modifiers: .command)))
  }
}
