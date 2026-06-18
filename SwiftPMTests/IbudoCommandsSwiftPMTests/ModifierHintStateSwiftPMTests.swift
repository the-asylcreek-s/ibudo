import Testing

@testable import IbudoCommands

struct ModifierHintStateSwiftPMTests {
  @Test
  func commandHoldStartsHiddenAndShowsAfterDelay() {
    var state = ModifierHintState()

    state.update(
      flags: [.command],
      elapsedSinceHoldStart: ModifierHintState.defaultDelay - 0.01,
      routeBlocked: false
    )

    expectEqual(state.flags, [.command])
    expectFalse(state.showHints)

    state.update(
      flags: [.command],
      elapsedSinceHoldStart: ModifierHintState.defaultDelay,
      routeBlocked: false
    )

    expectTrue(state.showHints)
  }

  @Test
  func releasingCommandOrControlHidesHints() {
    var state = ModifierHintState()
    state.update(
      flags: [.command],
      elapsedSinceHoldStart: ModifierHintState.defaultDelay,
      routeBlocked: false
    )

    expectTrue(state.showHints)

    state.update(flags: [], elapsedSinceHoldStart: 0, routeBlocked: false)

    expectEqual(state.flags, [])
    expectFalse(state.showHints)
  }

  @Test
  func blockedRouteSuppressesHints() {
    var state = ModifierHintState()

    state.update(
      flags: [.control],
      elapsedSinceHoldStart: ModifierHintState.defaultDelay,
      routeBlocked: true
    )

    expectEqual(state.flags, [.control])
    expectFalse(state.showHints)
  }
}
