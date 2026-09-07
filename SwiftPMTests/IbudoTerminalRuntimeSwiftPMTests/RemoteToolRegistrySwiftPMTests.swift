import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
@Suite struct RemoteToolRegistrySwiftPMTests {
  @Test func snapshotBeforeReadyIsPublishedWhenCapabilityBecomesReady() throws {
    let (registry, generation, snapshot) = fixture()
    registry.applyRemoteToolSnapshot(snapshot, revision: 1, for: "pane-a", generation: generation)
    #expect(registry.remoteToolSnapshot(for: "pane-a") == nil)
    registry.applySSHRemoteCapabilitySnapshot(try ready(generation))
    #expect(registry.remoteToolSnapshot(for: "pane-a") == snapshot)
  }

  @Test func delayedSnapshotCannotResurrectAfterInvalidation() throws {
    let (registry, generation, snapshot) = fixture()
    registry.applySSHRemoteCapabilitySnapshot(try ready(generation))
    registry.applyRemoteToolSnapshot(snapshot, revision: 1, for: "pane-a", generation: generation)
    registry.applyRemoteToolSnapshot(nil, revision: 3, for: "pane-a", generation: generation)
    registry.applyRemoteToolSnapshot(snapshot, revision: 2, for: "pane-a", generation: generation)
    #expect(registry.remoteToolSnapshot(for: "pane-a") == nil)
  }

  @Test func olderClearCannotDiscardNewerPendingSnapshot() throws {
    let (registry, generation, snapshot) = fixture()
    registry.applyRemoteToolSnapshot(snapshot, revision: 3, for: "pane-a", generation: generation)
    registry.applyRemoteToolSnapshot(nil, revision: 2, for: "pane-a", generation: generation)
    registry.applySSHRemoteCapabilitySnapshot(try ready(generation))
    #expect(registry.remoteToolSnapshot(for: "pane-a") == snapshot)
  }

  @Test func oldGenerationCannotClearReplacementProvider() throws {
    let (registry, generation, snapshot) = fixture()
    registry.applySSHRemoteCapabilitySnapshot(try ready(generation))
    registry.applyRemoteToolSnapshot(snapshot, revision: 1, for: "pane-a", generation: generation)
    registry.applyRemoteToolSnapshot(
      nil, revision: 99, for: "pane-a",
      generation: SSHCapabilityConnectionGeneration())
    #expect(registry.remoteToolSnapshot(for: "pane-a") == snapshot)
  }

  private func fixture() -> (
    TerminalRuntimeRegistry, SSHCapabilityConnectionGeneration, RemoteToolProviderSnapshot
  ) {
    let registry = TerminalRuntimeRegistry(adapter: RecordingTerminalRuntimeAdapter())
    let generation = SSHCapabilityConnectionGeneration()
    registry.sshRemoteCapabilityGenerations["pane-a"] = generation
    registry.sshRemoteCapabilitySnapshots["pane-a"] = SSHRemoteCapabilitySnapshot(
      paneContentID: "pane-a", generation: generation)
    let snapshot = RemoteToolProviderSnapshot(
      address: RemoteToolSessionAddress(
        remoteCapabilitySessionID: "session-a", paneContentID: "pane-a",
        connectionGeneration: "connection-a"), revision: 1, registrations: [], receivedAt: Date())
    return (registry, generation, snapshot)
  }

  private func ready(_ generation: SSHCapabilityConnectionGeneration) throws
    -> SSHRemoteCapabilitySnapshot
  {
    var snapshot = SSHRemoteCapabilitySnapshot(paneContentID: "pane-a", generation: generation)
    let events: [SSHRemoteCapabilityEvent] = [
      .evaluationStarted(paneContentID: "pane-a", generation: generation),
      .probeStarted(paneContentID: "pane-a", generation: generation),
      .bootstrapStarted(paneContentID: "pane-a", generation: generation),
      .helperStartBegan(paneContentID: "pane-a", generation: generation),
      .becameReady(
        paneContentID: "pane-a", generation: generation, sessionID: "session-a",
        summary: try SSHRemoteCapabilitySessionSummary(
          protocolCategory: .version1,
          helperVersionCategory: .bundledCompatible,
          capabilities: [.control, .filesystemTransport, .remoteToolIngress])),
    ]
    for event in events {
      snapshot = try #require(SSHRemoteCapabilityReducer.reduce(snapshot, event: event))
    }
    return snapshot
  }
}
