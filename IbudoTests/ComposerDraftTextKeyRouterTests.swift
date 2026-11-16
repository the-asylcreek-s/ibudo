import AppKit
import XCTest

@testable import IbudoAppShell

final class ComposerDraftTextKeyRouterTests: XCTestCase {
  func testMarkedTextKeepsAllReturnVariantsNative() {
    for modifiers: NSEvent.ModifierFlags in [[], .shift, .option, .command] {
      XCTAssertEqual(
        ComposerDraftTextKeyRouter.action(keyCode: 36, modifierFlags: modifiers, hasMarkedText: true),
        .native)
    }
  }

  func testUnmarkedReturnSendsAndModifiedReturnInsertsNewline() {
    XCTAssertEqual(
      ComposerDraftTextKeyRouter.action(keyCode: 36, modifierFlags: [], hasMarkedText: false), .send)
    for modifiers: NSEvent.ModifierFlags in [.shift, .option, [.shift, .option]] {
      XCTAssertEqual(
        ComposerDraftTextKeyRouter.action(keyCode: 36, modifierFlags: modifiers, hasMarkedText: false),
        .insertNewline)
    }
  }

  func testUnmarkedEscapeHidesAndMarkedEscapeStaysNative() {
    XCTAssertEqual(
      ComposerDraftTextKeyRouter.action(keyCode: 53, modifierFlags: [], hasMarkedText: false), .hide)
    XCTAssertEqual(
      ComposerDraftTextKeyRouter.action(keyCode: 53, modifierFlags: [], hasMarkedText: true), .native)
  }
}
