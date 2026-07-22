import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite("SSH manual config graph process leases")
struct SSHManualConfigGraphProcessLeaseSwiftPMTests {
  @Test func activeProcessLeaseDefersSnapshotRemovalUntilExecutionReturns() async throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write("active.conf", "Host target\n")
    let snapshot = try fixture.capture(root)
    let directory = snapshot.rootConfigURL.deletingLastPathComponent()
    let prepared = SSHCapabilityPreparedDestination(
      executablePath: "/bin/sleep",
      arguments: ["0.2"],
      environment: fixture.environment,
      identity: SSHCapabilityProcessIdentity(
        paneContentID: "lease-child",
        generation: SSHCapabilityConnectionGeneration(),
        role: .probe
      ),
      deadline: .seconds(1),
      stdoutLimit: 64,
      stderrLimit: 64,
      authorization: SSHCapabilitySpawnAuthorization(
        snapshot: snapshot, environment: fixture.environment)
    )
    let observation = ProcessStartObservation()
    let adapter = SSHCapabilityProcessAdapter(
      terminationGrace: .milliseconds(250),
      onGroupRelinquished: {},
      signalObserver: { _, _ in },
      onDescriptorCreationBoundary: {
        if observation.markFirstBoundary() { observation.allowCreation.wait() }
      }
    )
    let task = Task {
      try await adapter.run(prepared)
    }
    for _ in 0..<200 where !observation.didReachBoundary {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(observation.didReachBoundary)
    defer { observation.allowCreation.signal() }
    try snapshot.cleanup()
    #expect(FileManager.default.fileExists(atPath: directory.path))
    observation.allowCreation.signal()
    _ = try await task.value
    #expect(!FileManager.default.fileExists(atPath: directory.path))
  }
}

private final class ProcessStartObservation: @unchecked Sendable {
  let allowCreation = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var reachedBoundary = false

  var didReachBoundary: Bool { lock.withLock { reachedBoundary } }

  func markFirstBoundary() -> Bool {
    lock.withLock {
      guard !reachedBoundary else { return false }
      reachedBoundary = true
      return true
    }
  }
}
