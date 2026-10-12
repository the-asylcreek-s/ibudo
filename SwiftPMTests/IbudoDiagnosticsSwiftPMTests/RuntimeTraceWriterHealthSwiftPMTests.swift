import Foundation
import IbudoDiagnostics
import Testing

@Suite struct RuntimeTraceWriterHealthSwiftPMTests {
  @Test func dropCountSurvivesFlushAndFailureCanRecover() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data().write(to: root)
    let writer = RuntimeTraceFileWriter(traceURL: root.appendingPathComponent("trace"),
      limits: .init(activeFileMaxBytes: 1024, pendingLineLimit: 2, rotatedFileHardLimit: 2))
    #expect(writer.healthSnapshot().writeState == .unknown)
    writer.setFlushSuspendedForTesting(true)
    for _ in 0..<5 { writer.enqueue("safe") }
    #expect(writer.healthSnapshot().pendingLineCount == 2)
    #expect(writer.healthSnapshot().cumulativeDroppedLineCount == 3)
    writer.setFlushSuspendedForTesting(false)
    writer.flushForTesting()
    #expect(writer.healthSnapshot().writeState == .failed)
    #expect(writer.healthSnapshot().lastFailure == .write)
    #expect(writer.healthSnapshot().cumulativeDroppedLineCount == 3)
    try FileManager.default.removeItem(at: root)
    writer.enqueue("recovered")
    writer.flushForTesting()
    #expect(writer.healthSnapshot().writeState == .available)
    #expect(writer.healthSnapshot().lastFailure == .write)
    #expect(writer.healthSnapshot().pendingLineCount == 0)
  }
}
