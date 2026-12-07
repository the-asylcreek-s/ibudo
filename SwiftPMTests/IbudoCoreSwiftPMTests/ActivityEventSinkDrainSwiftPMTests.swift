import Foundation
import IbudoCore
import Testing

struct ActivityEventSinkDrainSwiftPMTests {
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
