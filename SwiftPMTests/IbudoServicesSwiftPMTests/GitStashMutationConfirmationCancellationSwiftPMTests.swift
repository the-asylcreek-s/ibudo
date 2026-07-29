import IbudoCore
import IbudoServices
import Testing

@Suite("Git stash confirmation cancellation")
struct GitStashMutationConfirmationCancellationSwiftPMTests {
  @Test
  func cancelledConfirmationsDoNotAccumulateOrStartCommands() async throws {
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let runner = StashRecordingCommandRunner()
    let service = GitStashMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue(),
      preflightObserver: StashFixedPreflightObserver(
        observation: GitStashPreflightObservation(
          workingTree: GitWorkingTreeSnapshot(statusBuckets: [.unstaged]),
          supportState: .supported,
          stateGeneration: 1
        )),
      objectResolver: StashFixedObjectResolver(objectID: objectID)
    )
    let request = GitStashActionRequest(
      repoRoot: "/repo",
      action: .apply,
      selector: "stash@{0}",
      objectID: objectID,
      operationID: GitOperationID("cancelled")
    )
    var confirmationIDs: [GitStashConfirmationID] = []

    for _ in 0..<128 {
      let confirmationID = try #require(try await service.prepare(request).confirmationID)
      confirmationIDs.append(confirmationID)
      #expect(await service.cancelConfirmation(confirmationID))
    }

    var counts = await service.confirmationAuthorityCounts()
    #expect(counts.issued == 0)
    #expect(counts.consumed == 0)
    for confirmationID in confirmationIDs {
      let result = await service.perform(request, confirmationID: confirmationID)
      guard case .refused(let error) = result else {
        Issue.record("Expected cancelled confirmation refusal")
        continue
      }
      #expect(error.diagnosticCode == "git_stash_confirmation_required")
    }
    counts = await service.confirmationAuthorityCounts()
    #expect(counts.issued == 0)
    #expect(counts.consumed == 0)
    #expect(await runner.requests.isEmpty)
  }
}
