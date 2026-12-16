import Testing

@testable import IbudoCore

struct CommandsFinishedTrackerSwiftPMTests {
  private func observe(_ steps: [(count: UInt64?, pane: PaneContentID)]) -> [Bool] {
    var tracker = CommandsFinishedTracker()
    return steps.map { tracker.didFinishCommand(count: $0.count, in: $0.pane) }
  }

  @Test func reportsOnlyRisesAfterTheFirstObservation() {
    let steps: [(UInt64?, PaneContentID)] = [(5, "a"), (5, "a"), (6, "a"), (9, "a"), (9, "a")]
    #expect(observe(steps) == [false, false, true, true, false])
  }

  @Test func aMissingCounterIsZeroSoTheFirstCommandCounts() {
    let steps: [(UInt64?, PaneContentID)] = [(nil, "a"), (nil, "a"), (1, "a")]
    #expect(observe(steps) == [false, false, true])
  }

  @Test func aServerRestartLowersTheCounterWithoutReporting() {
    let steps: [(UInt64?, PaneContentID)] = [(7, "a"), (1, "a"), (2, "a")]
    #expect(observe(steps) == [false, false, true])
  }

  @Test func panesAreTrackedSeparately() {
    let steps: [(UInt64?, PaneContentID)] = [(1, "a"), (4, "b"), (2, "a")]
    #expect(observe(steps) == [false, false, true])
  }
}
