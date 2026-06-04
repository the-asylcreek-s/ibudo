import XCTest

@testable import IbudoCommands

final class ModifierHintStateTests: XCTestCase {
  func testCommandHoldStartsHiddenAndShowsAfterDelay() {
    var state = ModifierHintState()

    state.update(
      flags: [.command],
      elapsedSinceHoldStart: ModifierHintState.defaultDelay - 0.01,
      routeBlocked: false
    )

    XCTAssertEqual(state.flags, [.command])
    XCTAssertFalse(state.showHints)

    state.update(
      flags: [.command],
      elapsedSinceHoldStart: ModifierHintState.defaultDelay,
      routeBlocked: false
    )

    XCTAssertTrue(state.showHints)
  }

  func testReleasingCommandOrControlHidesHints() {
    var state = ModifierHintState()
    state.update(
      flags: [.command],
      elapsedSinceHoldStart: ModifierHintState.defaultDelay,
      routeBlocked: false
    )

    XCTAssertTrue(state.showHints)

    state.update(flags: [], elapsedSinceHoldStart: 0, routeBlocked: false)

    XCTAssertEqual(state.flags, [])
    XCTAssertFalse(state.showHints)
  }

  func testBlockedRouteSuppressesHints() {
    var state = ModifierHintState()

    state.update(
      flags: [.control],
      elapsedSinceHoldStart: ModifierHintState.defaultDelay,
      routeBlocked: true
    )

    XCTAssertEqual(state.flags, [.control])
    XCTAssertFalse(state.showHints)
  }
}
