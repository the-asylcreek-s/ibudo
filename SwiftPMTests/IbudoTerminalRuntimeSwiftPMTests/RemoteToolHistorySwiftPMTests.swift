import Foundation
import IbudoCore
import Testing
@testable import IbudoTerminalRuntime

@Suite struct RemoteToolHistorySwiftPMTests {
  @MainActor @Test func recordsBeforeSinkAndKeepsOnlySafeBoundedHistory() throws {
    var countAtSink = 0
    var registry: TerminalRuntimeRegistry!
    registry = TerminalRuntimeRegistry(adapter: RecordingTerminalRuntimeAdapter(), traceRecorder: { _ in
      countAtSink = registry.remoteToolDiagnostics.count
    })
    for _ in 0..<110 {
      registry.recordRemoteToolDiagnosticTrace(.init(operation: .snapshotRefreshed, result: .accepted,
        requestID: "SECRET_HOST_PATH_TOKEN"))
    }
    registry.recordRemoteToolDiagnosticTrace(.init(operation: .invalidate, result: .invalidated,
      reason: .owningEnded, count: 2))
    #expect(countAtSink == 100)
    #expect(registry.remoteToolDiagnostics.count == 100)
    #expect(registry.remoteToolDiagnostics.last?.reason == .owningEnded)
    #expect(!String(describing: registry.remoteToolDiagnostics).contains("SECRET"))
    registry.recordRemoteToolDiagnosticTrace(.init(operation: .invalidate, result: .invalidated,
      reason: .heartbeatExpired))
    registry.recordRemoteToolDiagnosticTrace(.init(operation: .invalidate, result: .invalidated,
      reason: .transportLost))
    #expect(registry.remoteToolDiagnostics.suffix(3).compactMap(\.reason)
      == [.owningEnded, .heartbeatExpired, .transportLost])
  }

  @MainActor @Test func actualGenerationEndAndReplacementRetainHistoryButClearActiveCounts() async throws {
    let runtime = RecordingSSHRemoteCapabilityRuntime()
    let registry = TerminalRuntimeRegistry(
      adapter: RecordingProcessEvidenceSSHTerminalRuntimeAdapter(), sshRemoteCapabilityRuntime: runtime)
    let request = sshLaunchRequest(paneContentID: "PRIVATE_OWNER")
    _ = registry.prepareSSHTerminal(request)
    let first = try #require(runtime.starts.first)
    runtime.publish(SSHRemoteCapabilitySnapshot(paneContentID: request.paneContentID,
      generation: first.generation), state: .ready)
    for _ in 0..<20 {
      if registry.activeRemoteCapabilityDiagnosticsCounts.helperSessions == 1 { break }
      await Task.yield()
    }
    #expect(registry.activeRemoteCapabilityDiagnosticsCounts.generations == 1)
    #expect(registry.activeRemoteCapabilityDiagnosticsCounts.helperSessions == 1)
    registry.processExited(request.paneContentID, status: .exited(code: 0))
    #expect(registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.state == .ended)
    #expect(registry.activeRemoteCapabilityDiagnosticsCounts.generations == 0)
    #expect(registry.activeRemoteCapabilityDiagnosticsCounts.helperSessions == 0)
    #expect(registry.remoteToolDiagnostics.last?.reason == .owningEnded)
    let history = registry.remoteToolDiagnostics

    _ = registry.prepareSSHTerminal(request)
    let second = try #require(runtime.starts.last)
    #expect(first.generation != second.generation)
    #expect(registry.activeRemoteCapabilityDiagnosticsCounts.generations == 1)
    #expect(registry.activeRemoteCapabilityDiagnosticsCounts.helperSessions == 0)
    #expect(registry.remoteToolDiagnostics.starts(with: history))
    registry.destroy(request.paneContentID)
    #expect(registry.activeRemoteCapabilityDiagnosticsCounts.generations == 0)
    #expect(registry.remoteToolDiagnostics.filter { $0.reason == .owningEnded }.count == 2)
    #expect(!String(describing: registry.remoteToolDiagnostics).contains("PRIVATE_OWNER"))
  }

}
