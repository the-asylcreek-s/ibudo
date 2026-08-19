import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitRemoteSyncServicePublishVerificationSwiftPMTests")
struct GitRemoteSyncServicePublishVerificationSwiftPMTests {
  @Test
  func appliedPublishVerificationDoesNotDependOnInitiatingPanelGeneration() async throws {
    let fixture = try RemoteSyncServiceFixture(
      hasUpstream: false, contextGenerations: [7, 7, 7, 7, nil])
    let destination = try GitFullRef("refs/heads/topic")
    await configureAppliedPublish(fixture, destination: destination)
    await fixture.runner.setResults([
      .succeeded(stdout: Data(), stderr: Data()),
      .succeeded(
        stdout: Data("*\trefs/heads/topic:refs/heads/topic\t[new branch]\n".utf8),
        stderr: Data()),
      remote(fixture.localOID, destination: destination),
    ])

    let result = await fixture.service.execute(
      action: .publish(fixture.remote), capturedAuthority: fixture.authority,
      operationID: GitOperationID("publish-retarget"),
      requestID: GitRequestID("publish-retarget"))

    #expect(result.outcome == .succeeded)
  }

  @Test
  func appliedPublishRunsFinalVerificationOutsideCancellation() async throws {
    let fixture = try RemoteSyncServiceFixture(hasUpstream: false)
    let destination = try GitFullRef("refs/heads/topic")
    await configureAppliedPublish(fixture, destination: destination)
    await fixture.authorities.rejectCancelledAcquisitions()
    await fixture.runner.setResults([
      .succeeded(stdout: Data(), stderr: Data()),
      remote(fixture.localOID, destination: destination),
    ])
    let consequenceGate = RemoteSyncQueueStartGate()
    await fixture.runner.setConsequenceCancellationGate(consequenceGate)
    let task = Task {
      await fixture.service.execute(
        action: .publish(fixture.remote), capturedAuthority: fixture.authority,
        operationID: GitOperationID("publish-cancelled-panel"),
        requestID: GitRequestID("publish-cancelled-panel"))
    }
    await consequenceGate.waitUntilEntered()

    task.cancel()
    await consequenceGate.release()
    let result = await task.value

    #expect(result.outcome == .succeeded)
  }

  private func configureAppliedPublish(
    _ fixture: RemoteSyncServiceFixture,
    destination: GitFullRef
  ) async {
    await fixture.authorities.setPostPublishUpstream(
      GitRemoteSyncUpstream(
        remoteName: fixture.remote, remoteFullRef: destination,
        remoteTrackingFullRef: try! GitFullRef("refs/remotes/upstream/topic"),
        remoteTrackingObjectID: fixture.localOID))
  }

  private func remote(_ objectID: GitObjectID, destination: GitFullRef) -> GitCommandResult {
    .succeeded(
      stdout: Data("\(objectID.rawValue)\t\(destination.rawValue)\n".utf8), stderr: Data())
  }
}
