import XCTest

@testable import IbudoCore

final class TerminalPaneContractsTests: XCTestCase {
  func testTerminalPaneContextUsesRequestedCWDAsEffectiveCWDUntilReportedCWDExists() {
    let context = TerminalPaneContext(requestedCWD: "/tmp/project")

    XCTAssertEqual(context.reportedCWD, nil)
    XCTAssertEqual(context.effectiveCWD, "/tmp/project")
  }

  func testLastPaneExitPolicyDefaultsToNewTerminal() {
    XCTAssertEqual(TerminalLastPaneExitPolicy.default, .newTerminal)
  }
}
