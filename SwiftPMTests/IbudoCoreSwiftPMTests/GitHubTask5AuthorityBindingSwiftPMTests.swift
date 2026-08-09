import Foundation
import IbudoCore
import Testing

@Suite("GitHub Task 5 exact authority bindings")
struct GitHubTask5AuthorityBindingSwiftPMTests {
  @Test
  func queueAuthorityBindsTypedAutoMergeMethodWithoutAnEntry() throws {
    let fixture = try Fixture()
    let autoMerge = GitHubAutoMergeRequest(method: .squash)
    let authority = try GitHubPullRequestMergeAuthority(
      repositoryID: fixture.base, pullRequestNumber: 7, baseRefName: "main",
      mode: .queueRequired(
        method: .squash, capability: .alreadyQueued, entry: nil,
        autoMergeRequest: autoMerge))

    #expect(authority.authorization(selectedMethod: nil) == .queueRequired(.squash))
    #expect(authority.autoMergeRequest == autoMerge)
  }

  @Test
  func mergeDurableTargetRoundTripsExactConfirmedHead() throws {
    let fixture = try Fixture()
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "merge-7", kind: .merge,
      target: .merge(fixture.pullRequest, head: fixture.head),
      intendedConsequence: .merge(.deferred(method: .squash)))
    let decoded = try JSONDecoder().decode(
      GitHubDurableUnresolvedMutation.self, from: JSONEncoder().encode(record))

    #expect(decoded == record)
    guard case .merge(let pullRequest, let head) = decoded.target else {
      Issue.record("Expected exact durable merge target")
      return
    }
    #expect(pullRequest == fixture.pullRequest)
    #expect(head == fixture.head)
    #expect(decoded.intendedConsequence == .merge(.deferred(method: .squash)))
  }

  @Test(arguments: ["base", "other", "ref", "oid"])
  func confirmationRejectsRemoteCleanupThatIsNotPresentedHead(_ mismatch: String) throws {
    let fixture = try Fixture()
    let presentation = try fixture.presentation()
    let cleanup = try GitHubMergeCleanupProgress(
      requested: [.deleteRemoteHead], completed: [])
    let repository = switch mismatch {
    case "base": fixture.base
    case "other": try GitHubRepositoryID(host: "github.com", nameWithOwner: "other/repo")
    default: fixture.fork
    }
    let remote = try GitHubHeadRefIdentity(
      repositoryID: repository,
      fullRef: mismatch == "ref" ? "refs/heads/unrelated" : fixture.head.fullRef,
      objectID: mismatch == "oid" ? fixture.otherOID : fixture.head.objectID)
    let bindings = try GitHubMergeCleanupBindings(
      progress: cleanup, localRepositoryID: GitRepositoryID(root: "/repo"),
      localHead: GitHubLocalRefIdentity(
        fullRef: fixture.head.fullRef, objectID: fixture.headOID),
      switchTarget: nil, remoteHead: remote)

    #expect(throws: GitHubContractValidationError.self) {
      try GitHubMergeConfirmationBinding(
        presentation: presentation, checks: GitHubCheckSummary(counts: GitHubCheckCounts()),
        authorization: GitHubMergeAuthorizationBinding(
          authority: fixture.ordinaryAuthority(), selectedMethod: .squash),
        consequence: .immediate, cleanup: cleanup, cleanupBindings: bindings)
    }
  }

  @Test(arguments: ["base", "other", "ref", "oid"])
  func durableCleanupRequiresExactDurableMergeHead(_ mismatch: String) throws {
    let fixture = try Fixture()
    let cleanup = try GitHubMergeCleanupProgress(
      requested: [.deleteRemoteHead], completed: [])
    let repository = switch mismatch {
    case "base": fixture.base
    case "other": try GitHubRepositoryID(host: "github.com", nameWithOwner: "other/repo")
    default: fixture.fork
    }
    let wrongRemote = try GitHubHeadRefIdentity(
      repositoryID: repository,
      fullRef: mismatch == "ref" ? "refs/heads/unrelated" : fixture.head.fullRef,
      objectID: mismatch == "oid" ? fixture.otherOID : fixture.head.objectID)
    let bindings = try GitHubMergeCleanupBindings(
      progress: cleanup, localRepositoryID: GitRepositoryID(root: "/repo"),
      localHead: GitHubLocalRefIdentity(
        fullRef: fixture.head.fullRef, objectID: fixture.headOID),
      switchTarget: nil, remoteHead: wrongRemote)

    #expect(throws: GitHubContractValidationError.self) {
      try GitHubDurableUnresolvedMutation(
        operationID: "merge-7", kind: .merge,
        target: .merge(fixture.pullRequest, head: fixture.head),
        intendedConsequence: .merge(.immediate), cleanup: cleanup,
        cleanupBindings: bindings)
    }
  }
}

private struct Fixture {
  let base: GitHubRepositoryID
  let fork: GitHubRepositoryID
  let pullRequest: GitHubPullRequestID
  let headOID: GitObjectID
  let otherOID: GitObjectID
  let head: GitHubHeadRefIdentity

  init() throws {
    base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/repo")
    pullRequest = try GitHubPullRequestID(repositoryID: base, number: 7)
    headOID = try GitObjectID(String(repeating: "a", count: 40))
    otherOID = try GitObjectID(String(repeating: "b", count: 40))
    head = try GitHubHeadRefIdentity(
      repositoryID: fork, fullRef: "refs/heads/topic", objectID: headOID)
  }

  func presentation() throws -> GitHubPullRequestPresentationIdentity {
    let summary = try GitHubPullRequestSummary(
      id: pullRequest, title: "Exact", state: .open, isDraft: false,
      baseRefName: "main", headRefName: "topic", headObjectID: headOID,
      headRepositoryID: fork, crossRepository: .yes, mergeability: .mergeable,
      mergeState: .clean, url: URL(string: "https://github.com/base/repo/pull/7")!,
      updatedAt: Date(timeIntervalSince1970: 1))
    return try GitHubPullRequestPresentationIdentity(
      summary: summary, acceptedTargetID: "accepted", contextGeneration: 1)
  }

  func ordinaryAuthority() throws -> GitHubPullRequestMergeAuthority {
    try GitHubPullRequestMergeAuthority(
      repositoryID: base, pullRequestNumber: 7, baseRefName: "main",
      mode: .ordinary(allowedMethods: [.squash], defaultMethod: .squash))
  }
}
