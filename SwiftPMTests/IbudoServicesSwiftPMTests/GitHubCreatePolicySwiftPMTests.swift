import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubCreatePolicySwiftPMTests")
struct GitHubCreatePolicySwiftPMTests {
  private let oid = try! GitObjectID(String(repeating: "a", count: 40))
  private let upstreamOID = try! GitObjectID(String(repeating: "b", count: 40))
  private let differingOID = try! GitObjectID(String(repeating: "c", count: 40))
  private let base = try! GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
  private let head = try! GitHubRepositoryID(host: "github.com", nameWithOwner: "alice/repo")

  @Test func rejectsDetachedExistingPullRequestUnsupportedOwnerAndBehindBranch() throws {
    let live = try headObservation(owner: .user, objectID: oid)
    #expect(
      GitHubCreatePolicy.authorize(input(attached: false), liveHead: live)
        == .unavailable(.detachedHead))
    #expect(
      GitHubCreatePolicy.authorize(input(existingPullRequest: true), liveHead: live)
        == .unavailable(.existingPullRequest))
    #expect(
      GitHubCreatePolicy.authorize(
        input(), liveHead: try headObservation(owner: .organization, objectID: oid))
        == .unavailable(.unsupportedHeadOwner))
    #expect(
      GitHubCreatePolicy.authorize(
        input(), liveHead: try headObservation(owner: .unknown, objectID: oid))
        == .unavailable(.unsupportedHeadOwner))
    #expect(
      GitHubCreatePolicy.authorize(input(behind: 1), liveHead: live)
        == .unavailable(.behindUpstream))
    #expect(
      GitHubCreatePolicy.authorize(input(ahead: 1, behind: 1), liveHead: live)
        == .unavailable(.behindUpstream))
  }

  @Test func configuredUpstreamUsesExactLiveAndTrackingMatrix() throws {
    #expect(
      GitHubCreatePolicy.authorize(
        input(), liveHead: try headObservation(owner: .user, objectID: oid)
      ).publishPlan == .none(head: try identity(oid)))
    #expect(
      GitHubCreatePolicy.authorize(
        input(), liveHead: try headObservation(owner: .user, objectID: nil))
        == .unavailable(.liveTrackingMismatch))
    #expect(
      GitHubCreatePolicy.authorize(
        input(), liveHead: try headObservation(owner: .user, objectID: differingOID))
        == .unavailable(.liveTrackingMismatch))
    #expect(
      GitHubCreatePolicy.authorize(
        input(ahead: 2, trackingOID: upstreamOID),
        liveHead: try headObservation(owner: .user, objectID: upstreamOID)
      ).publishPlan == .push(remoteName: "upstream", head: try identity(upstreamOID)))
    #expect(
      GitHubCreatePolicy.authorize(
        input(ahead: 2), liveHead: try headObservation(owner: .user, objectID: upstreamOID))
        == .unavailable(.liveTrackingMismatch))
    #expect(
      GitHubCreatePolicy.authorize(
        input(ahead: 1), liveHead: try headObservation(owner: .user, objectID: nil))
        == .unavailable(.liveTrackingMismatch))
    #expect(
      GitHubCreatePolicy.authorize(
        input(ahead: 1, trackingOID: upstreamOID),
        liveHead: try headObservation(owner: .user, objectID: differingOID))
        == .unavailable(.liveTrackingMismatch))
    #expect(
      GitHubCreatePolicy.authorize(
        input(ahead: 1, trackingOID: oid),
        liveHead: try headObservation(owner: .user, objectID: oid))
        == .unavailable(.invalidUpstream))
    #expect(
      GitHubCreatePolicy.authorize(
        input(ahead: 0, trackingOID: upstreamOID),
        liveHead: try headObservation(owner: .user, objectID: upstreamOID))
        == .unavailable(.invalidUpstream))
  }

  @Test func allowsOrganizationOwnerWhenHeadIsInBaseRepository() throws {
    let repository = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "deelaa-marketplace/eticketing-frontend")
    let input = try GitHubCreatePolicyInput(
      localRepositoryID: GitRepositoryID(root: "/repo"), contextGeneration: 7,
      localFullRef: "refs/heads/topic", localHeadObjectID: oid,
      baseRepositoryID: repository, baseRefName: "develop", headRepositoryID: repository,
      headFullRef: "refs/heads/topic", existingPullRequest: false,
      upstream: GitHubCreateUpstreamObservation(
        remoteName: "origin", repositoryID: repository,
        remoteTrackingFullRef: "refs/remotes/origin/topic",
        objectID: oid, ahead: 0, behind: 0), selectedRemote: nil)
    let live = try GitHubCreateHeadObservation(
      repositoryID: repository, fullRef: "refs/heads/topic", objectID: oid,
      ownerKind: .organization, ownerLogin: "deelaa-marketplace")

    #expect(
      GitHubCreatePolicy.authorize(input, liveHead: live).publishPlan
        == .none(head: live.identity))
  }

  @Test func differentlyNamedTrackedHeadPreservesLocalAndRemoteIdentity() throws {
    let input = try GitHubCreatePolicyInput(
      localRepositoryID: GitRepositoryID(root: "/repo"), contextGeneration: 7,
      localFullRef: "refs/heads/local-topic", localHeadObjectID: oid,
      baseRepositoryID: base, baseRefName: "main", headRepositoryID: head,
      headFullRef: "refs/heads/published-topic", existingPullRequest: false,
      upstream: GitHubCreateUpstreamObservation(
        remoteName: "upstream", repositoryID: head,
        remoteTrackingFullRef: "refs/remotes/upstream/published-topic",
        objectID: upstreamOID, ahead: 2, behind: 0), selectedRemote: nil)
    let live = try GitHubCreateHeadObservation(
      repositoryID: head, fullRef: "refs/heads/published-topic",
      objectID: upstreamOID, ownerKind: .user, ownerLogin: "alice")

    #expect(
      GitHubCreatePolicy.authorize(input, liveHead: live).publishPlan
        == .push(remoteName: "upstream", head: live.identity))
  }

  @Test func noUpstreamRequiresExplicitExactRemoteAndNeverGuessesOrigin() throws {
    #expect(
      GitHubCreatePolicy.authorize(
        input(hasUpstream: false), liveHead: try headObservation(owner: .user, objectID: nil))
        == .unavailable(.remoteSelectionRequired))
    #expect(
      GitHubCreatePolicy.authorize(
        input(hasUpstream: false, selectedRemote: "team", trackingOID: nil),
        liveHead: try headObservation(owner: .user, objectID: nil)
      ).publishPlan == .publish(remoteName: "team", head: try identity(nil)))
    #expect(
      GitHubCreatePolicy.authorize(
        input(hasUpstream: false, selectedRemote: "team", trackingOID: oid),
        liveHead: try headObservation(owner: .user, objectID: oid)
      ).publishPlan == .none(head: try identity(oid)))
    #expect(
      GitHubCreatePolicy.authorize(
        input(hasUpstream: false, selectedRemote: "team", trackingOID: nil),
        liveHead: try headObservation(owner: .user, objectID: oid)
      ).publishPlan == .none(head: try identity(oid)))
    #expect(
      GitHubCreatePolicy.authorize(
        input(hasUpstream: false, selectedRemote: "team", trackingOID: upstreamOID),
        liveHead: try headObservation(owner: .user, objectID: oid))
        == .unavailable(.liveTrackingMismatch))
    #expect(
      GitHubCreatePolicy.authorize(
        input(hasUpstream: false, selectedRemote: "team", trackingOID: nil),
        liveHead: try headObservation(owner: .user, objectID: differingOID))
        == .unavailable(.liveTrackingMismatch))
    #expect(
      GitHubCreatePolicy.authorize(
        input(hasUpstream: false, selectedRemote: "team", trackingOID: oid),
        liveHead: try headObservation(owner: .user, objectID: nil))
        == .unavailable(.liveTrackingMismatch))
  }

  @Test func rejectsMalformedCountsAndMismatchedRepositoryOrRefIdentity() throws {
    let other = try GitHubRepositoryID(host: "github.com", nameWithOwner: "alice/other")
    #expect(
      GitHubCreatePolicy.authorize(
        input(ahead: -1), liveHead: try headObservation(owner: .user, objectID: oid))
        == .unavailable(.invalidUpstream))
    #expect(
      GitHubCreatePolicy.authorize(
        input(upstreamRepository: other),
        liveHead: try headObservation(owner: .user, objectID: oid))
        == .unavailable(.headIdentityMismatch))
    #expect(
      GitHubCreatePolicy.authorize(
        input(hasUpstream: false, selectedRemote: "team", selectedRepository: other),
        liveHead: try headObservation(owner: .user, objectID: nil))
        == .unavailable(.headIdentityMismatch))
    let wrongRef = try GitHubCreateHeadObservation(
      repositoryID: head, fullRef: "refs/heads/other", objectID: oid,
      ownerKind: .user, ownerLogin: "alice")
    #expect(
      GitHubCreatePolicy.authorize(input(), liveHead: wrongRef)
        == .unavailable(.headIdentityMismatch))
  }

  private func input(
    attached: Bool = true, existingPullRequest: Bool = false, hasUpstream: Bool = true,
    ahead: Int = 0, behind: Int = 0, selectedRemote: String? = nil,
    trackingOID: GitObjectID? = nil, upstreamRepository: GitHubRepositoryID? = nil,
    selectedRepository: GitHubRepositoryID? = nil
  ) -> GitHubCreatePolicyInput {
    try! GitHubCreatePolicyInput(
      localRepositoryID: GitRepositoryID(root: "/repo"), contextGeneration: 7,
      localFullRef: attached ? "refs/heads/topic" : nil, localHeadObjectID: oid,
      baseRepositoryID: base, baseRefName: "main", headRepositoryID: head,
      headFullRef: "refs/heads/topic", existingPullRequest: existingPullRequest,
      upstream: hasUpstream
        ? GitHubCreateUpstreamObservation(
          remoteName: "upstream", repositoryID: upstreamRepository ?? head,
          remoteTrackingFullRef: "refs/remotes/upstream/topic",
          objectID: trackingOID ?? oid, ahead: ahead, behind: behind) : nil,
      selectedRemote: selectedRemote.map {
        GitHubCreateRemoteObservation(
          remoteName: $0, repositoryID: selectedRepository ?? head,
          remoteTrackingFullRef: "refs/remotes/\($0)/topic", objectID: trackingOID)
      })
  }

  private func identity(_ objectID: GitObjectID?) throws -> GitHubHeadRefIdentity {
    try GitHubHeadRefIdentity(repositoryID: head, fullRef: "refs/heads/topic", objectID: objectID)
  }

  private func headObservation(
    owner: GitHubRepositoryOwnerKind, objectID: GitObjectID?
  ) throws -> GitHubCreateHeadObservation {
    try GitHubCreateHeadObservation(
      repositoryID: head, fullRef: "refs/heads/topic", objectID: objectID,
      ownerKind: owner, ownerLogin: "alice")
  }
}
