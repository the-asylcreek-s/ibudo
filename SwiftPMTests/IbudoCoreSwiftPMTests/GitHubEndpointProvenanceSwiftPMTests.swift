import Foundation
import IbudoCore
import Testing

@Suite("GitHubEndpointProvenanceSwiftPMTests")
struct GitHubEndpointProvenanceSwiftPMTests {
  @Test func durableRemoteIdentityRoundTripsWithoutLocalRoot() throws {
    let profile = try SSHProfile(displayName: "Remote", address: "host.test",
      createdAt: .distantPast, updatedAt: .distantPast)
    let remote = GitRepositoryID(root: "/repo", endpoint: .ssh(try .init(profile: profile)))
    let hosted = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo")
    let record = try GitHubDurableUnresolvedMutation(operationID: "remote", kind: .close,
      target: .pullRequest(GitHubPullRequestID(repositoryID: hosted, number: 1)),
      intendedConsequence: .close, workingRepositoryID: remote)
    let data = try JSONEncoder().encode(record)
    let decoded = try JSONDecoder().decode(GitHubDurableUnresolvedMutation.self, from: data)
    #expect(decoded == record)
    #expect(decoded.localRepositoryRoot == nil)
    #expect(decoded.workingRepositoryID != GitRepositoryID(root: "/repo"))
    let revised = try SSHProfile(id: profile.id, profileRevision: 2,
      displayName: "Remote", address: "changed.test", createdAt: .distantPast, updatedAt: .distantPast)
    #expect(decoded.workingRepositoryID != GitRepositoryID(root: "/repo", endpoint: .ssh(try .init(profile: revised))))
    #expect(throws: GitHubContractValidationError.self) {
      try GitHubDurableUnresolvedMutation(operationID: "mismatch", kind: .close,
        target: record.target, intendedConsequence: .close,
        localRepositoryRoot: "/repo", workingRepositoryID: remote)
    }
  }
  @Test func cleanupBindingKeepsRemoteEndpointAfterRestart() throws {
    let profile = try SSHProfile(displayName: "Remote", address: "host.test",
      createdAt: .distantPast, updatedAt: .distantPast)
    let repository = GitRepositoryID(root: "/repo", endpoint: .ssh(try .init(profile: profile)))
    let progress = try GitHubMergeCleanupProgress(requested: [.deleteLocalHead], completed: [])
    let head = try GitHubLocalRefIdentity(fullRef: "refs/heads/topic",
      objectID: GitObjectID(String(repeating: "a", count: 40)))
    let binding = try GitHubMergeCleanupBindings(progress: progress,
      localRepositoryID: repository, localHead: head, switchTarget: nil, remoteHead: nil)
    let decoded = try JSONDecoder().decode(GitHubMergeCleanupBindings.self,
      from: JSONEncoder().encode(binding))
    #expect(decoded.localRepositoryID == repository)
    #expect(decoded.localHead == head)
    #expect(decoded == binding)
  }

}
