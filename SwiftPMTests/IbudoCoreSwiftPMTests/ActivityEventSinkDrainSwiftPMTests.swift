import Foundation
import IbudoCore
import Testing

struct ActivityEventSinkDrainSwiftPMTests {
  @Test
  func boundedDrainReturnsAtTheDeadlineWhenWritesStall() async {
    let started = ContinuousClock.now
    let drained = await DrainSink(drainDelay: .seconds(30)).drain(within: .milliseconds(100))
    #expect(!drained)
    #expect(ContinuousClock.now - started < .seconds(5))
  }

  @Test
  func boundedDrainReportsCompletedWrites() async {
    #expect(await DrainSink(drainDelay: .zero).drain(within: .seconds(5)))
  }
}

private struct DrainSink: ActivityEventSink {
  let drainDelay: Duration
  func submit(_ draft: ActivityEventDraft) throws {}
  func submitReclassification(_ update: ActivityEventReclassification, keepingDisplayName: Bool) throws {}
  func readEvent(id: String) async throws -> ActivityEventRecord? { nil }
  func failedDiagnostics() async throws -> [FailedActivityDiagnosticsReport] { [] }
  func drain() async { try? await Task.sleep(for: drainDelay) }
}
