import IbudoCore
import Testing

@Suite("GitHubMutationReconciliationSwiftPMTests")
struct GitHubMutationReconciliationSwiftPMTests {
  @Test
  func durableMergeRetainsOnlyConfirmedCleanupAndConsequence() throws {
    let fixture = try GitHubMutationFixture()
    let progress = try GitHubMergeCleanupProgress(
      requested: [.deleteLocalHead], completed: [])
    let bindings = try GitHubMergeCleanupBindings(
      progress: progress, localRepositoryID: GitRepositoryID(root: "/repo"),
      localHead: GitHubLocalRefIdentity(
        fullRef: "refs/heads/feature", objectID: fixture.localOID),
      switchTarget: nil, remoteHead: nil)
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "merge-7", kind: .merge,
      target: .merge(
        GitHubPullRequestID(repositoryID: fixture.repository, number: 7),
        head: GitHubHeadRefIdentity(
          repositoryID: fixture.headRepository, fullRef: "refs/heads/feature",
          objectID: fixture.headOID)),
      intendedConsequence: .merge(.immediate), cleanup: progress,
      cleanupBindings: bindings)
    #expect(record.cleanupBinding(for: .deleteLocalHead) != nil)
    #expect(record.cleanupBinding(for: .deleteRemoteHead) == nil)
  }
}
