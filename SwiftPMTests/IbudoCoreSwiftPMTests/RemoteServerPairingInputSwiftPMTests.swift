import IbudoCore
import XCTest

final class RemoteServerPairingInputSwiftPMTests: XCTestCase {
  func testTypedCodesAreGroupedAndTheCaretStaysAfterItsCharacter() {
    XCTAssertEqual(PairingCode.grouped("k7qf 3mxd-9htr"), "K7QF-3MXD-9HTR")
    XCTAssertEqual(PairingCode.grouped("--  "), "")
    XCTAssertEqual(PairingCode.grouped("k7qf3mxd9htrz"), "K7QF-3MXD-9HTR-Z")

    for (typed, caret, text, moved) in [
      // The fifth character brings a dash in front of it.
      ("k7qf3", 5, "K7QF-3", 6),
      // Backspace over a dash leaves the caret before it.
      ("K7QF3MXD", 4, "K7QF-3MXD", 4),
      // Typed before a dash, in the middle.
      ("K7QFa-3MXD", 5, "K7QF-A3MX-D", 6),
      ("-k7", 1, "K7", 0),
      // Upper case can be longer than what was typed.
      ("abcß", 4, "ABCS-S", 6),
      ("k7", 9, "K7", 2),
    ] {
      let result = PairingCode.regrouped(typed, caret: caret)
      XCTAssertEqual(result.text, text, typed)
      XCTAssertEqual(result.caret, moved, typed)
    }

    XCTAssertFalse(PairingCode.isComplete("K7QF-3MXD-9HT"))
    XCTAssertTrue(PairingCode.isComplete("k7qf 3mxd 9htr"))
    XCTAssertFalse(PairingCode.isComplete("K7QF-3MXD-9HTR-Z"))
  }

  func testOnlyTheAppsOwnLinkIsReadAsOne() {
    let link = PairingLink("  ibudo://pair?address=mini.local&code=K7QF3MXD9HTR\n")
    XCTAssertEqual(link?.address, "mini.local")
    XCTAssertEqual(link?.code, "K7QF3MXD9HTR")
    XCTAssertEqual(
      PairingLink("ibudo://pair?address=%5Bfd00::1%5D:2704&code=K7QF")?.address, "[fd00::1]:2704")

    for text in [
      "https://pair?address=mini.local&code=K7QF3MXD9HTR",
      "ibudo://open?address=mini.local&code=K7QF3MXD9HTR",
      "ibudo://pair?address=mini.local",
      "ibudo://pair?address=&code=K7QF3MXD9HTR",
      "use ibudo://pair?address=mini.local&code=K7QF3MXD9HTR",
      "ibudo://pair?address=mini.local&code=K7QF3MXD9HTR to add it",
      "mini.local",
    ] {
      XCTAssertNil(PairingLink(text), text)
    }
  }
}
