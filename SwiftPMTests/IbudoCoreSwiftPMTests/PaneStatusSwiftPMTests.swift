import Testing

@testable import IbudoCore

struct PaneStatusSwiftPMTests {
  @Test(
    arguments: [
      (TerminalMetadataProgressState.none, 50, PaneStatus.none),
      (
        .set, 40,
        PaneStatus(
          indicator: .ring(percent: 40, tone: .accent), bar: .init(percent: 40, tone: .accent))
      ),
      (.set, nil, PaneStatus(indicator: .spinner)),
      (.indeterminate, nil, PaneStatus(indicator: .spinner)),
      (
        .paused, 30,
        PaneStatus(
          indicator: .ring(percent: 30, tone: .warning), bar: .init(percent: 30, tone: .warning))
      ),
      (
        .paused, nil,
        PaneStatus(
          indicator: .ring(percent: 100, tone: .warning), bar: .init(percent: 100, tone: .warning))
      ),
      (.error, 70, PaneStatus(indicator: .failed, bar: .init(percent: 70, tone: .error))),
      (.error, nil, PaneStatus(indicator: .failed)),
    ] as [(TerminalMetadataProgressState, Int?, PaneStatus)])
  func mapsProgressReports(
    state: TerminalMetadataProgressState, percent: Int?, expected: PaneStatus
  ) {
    #expect(
      PaneStatus(progress: TerminalProgressMetadata(state: state, percent: percent)) == expected)
  }
}
