import Foundation
import IbudoCore
import Testing

@Suite("GitHubDurableReconciliationSwiftPMTests")
struct GitHubDurableReconciliationSwiftPMTests {
  @Test
  func originatingRootSurvivesEncodingAndLegacyRecordsRemainDecodable() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "rooted", kind: .close,
      target: .pullRequest(GitHubPullRequestID(repositoryID: repository, number: 1)),
      intendedConsequence: .close, localRepositoryRoot: "/worktree-a")
    let data = try JSONEncoder().encode(record)
    #expect(try JSONDecoder().decode(GitHubDurableUnresolvedMutation.self, from: data) == record)
    var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    json.removeValue(forKey: "workingRepositoryID")
    let rootedLegacy = try JSONDecoder().decode(
      GitHubDurableUnresolvedMutation.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(rootedLegacy.workingRepositoryID == GitRepositoryID(root: "/worktree-a"))
    json.removeValue(forKey: "localRepositoryRoot")
    let legacy = try JSONDecoder().decode(
      GitHubDurableUnresolvedMutation.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(legacy.localRepositoryRoot == nil)
    #expect(legacy.target == record.target)
    #expect(throws: GitHubContractValidationError.self) {
      try GitHubDurableUnresolvedMutation(
        operationID: "invalid", kind: .close, target: record.target,
        intendedConsequence: .close, localRepositoryRoot: "/..")
    }
  }

  @Test
  func durableRecordRoundTripsOnlyExactReconciliationAuthority() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/repo")
    let pullRequest = try GitHubPullRequestID(repositoryID: repository, number: 42)
    let cleanup = try GitHubMergeCleanupProgress(
      requested: [.switchBranch, .deleteLocalHead, .deleteRemoteHead],
      completed: [.switchBranch])
    let localHead = try GitHubLocalRefIdentity(
      fullRef: "refs/heads/topic", objectID: objectID("a"))
    let switchTarget = try GitHubLocalRefIdentity(
      fullRef: "refs/heads/main", objectID: objectID("b"))
    let remoteHead = try GitHubHeadRefIdentity(
      repositoryID: fork, fullRef: "refs/heads/topic", objectID: objectID("a"))
    let cleanupBindings = try GitHubMergeCleanupBindings(
      progress: cleanup, localRepositoryID: GitRepositoryID(root: "/tmp/../tmp/project"),
      localHead: localHead, switchTarget: switchTarget, remoteHead: remoteHead)
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "operation-42", kind: .merge,
      target: .merge(pullRequest, head: remoteHead),
      intendedConsequence: .merge(.immediate), cleanup: cleanup,
      cleanupBindings: cleanupBindings)

    let encoded = try JSONEncoder().encode(record)
    let decoded = try JSONDecoder().decode(GitHubDurableUnresolvedMutation.self, from: encoded)
    let json = try #require(String(data: encoded, encoding: .utf8))

    #expect(decoded == record)
    #expect(decoded.cleanupBindings?.localRepositoryID == GitRepositoryID(root: "/tmp/project"))
    #expect(
      decoded.cleanupBinding(for: .switchBranch) == nil)
    #expect(
      decoded.cleanupBinding(for: .deleteLocalHead)
        == .deleteLocalHead(
          repositoryID: GitRepositoryID(root: "/tmp/project"), head: localHead))
    #expect(
      decoded.cleanupBinding(for: .deleteRemoteHead)
        == .deleteRemoteHead(remoteHead))
    #expect(json.contains("title") == false)
    #expect(json.contains("body") == false)
    #expect(json.contains("token") == false)
    #expect(json.contains("process") == false)
    #expect(json.contains("confirmation") == false)
    #expect(json.contains("authorization") == false)
    #expect(json.contains("environment") == false)
    #expect(json.contains("stdout") == false)
    #expect(json.contains("stderr") == false)
    #expect(json.contains("rawOutput") == false)
    #expect(json.contains("processHandle") == false)
    #expect(json.contains("modal") == false)
  }

  @Test
  func deferredMergeRoundTripPersistsOnlyTheConfirmedQueueMethod() throws {
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/repo")
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "deferred-merge", kind: .merge,
      target: .merge(
        GitHubPullRequestID(repositoryID: base, number: 42),
        head: GitHubHeadRefIdentity(
          repositoryID: fork, fullRef: "refs/heads/topic", objectID: objectID("a"))),
      intendedConsequence: .merge(.deferred(method: .squash)))
    let data = try JSONEncoder().encode(record)
    let decoded = try JSONDecoder().decode(GitHubDurableUnresolvedMutation.self, from: data)
    let json = try #require(String(data: data, encoding: .utf8))

    #expect(decoded == record)
    #expect(decoded.intendedConsequence == .merge(.deferred(method: .squash)))
    #expect(json.contains("squash"))
    for forbidden in ["title", "body", "token", "authorization", "stdout", "stderr"] {
      #expect(!json.contains(forbidden))
    }
  }

  @Test
  func durableMergeIntentRejectsMissingOrForbiddenQueueMethod() throws {
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(
        GitHubDurableMergeIntent.self,
        from: Data(#"{"kind":"immediate","method":"squash"}"#.utf8))
    }
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(
        GitHubDurableMergeIntent.self, from: Data(#"{"kind":"deferred"}"#.utf8))
    }
    #expect(try JSONDecoder().decode(
      GitHubDurableMergeIntent.self,
      from: Data(#"{"kind":"deferred","method":"squash"}"#.utf8))
      == .deferred(method: .squash))
  }

  @Test
  func cleanupBindingsMustExactlyMatchRequestedStepsAndImmediateMergeTarget() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let pullRequest = try GitHubPullRequestID(repositoryID: repository, number: 42)
    let localHead = try GitHubLocalRefIdentity(
      fullRef: "refs/heads/topic", objectID: objectID("a"))
    let switchCleanup = try GitHubMergeCleanupProgress(
      requested: [.switchBranch], completed: [])
    let remoteCleanup = try GitHubMergeCleanupProgress(
      requested: [.deleteRemoteHead], completed: [])

    #expect(throws: GitHubContractValidationError.self) {
      try GitHubMergeCleanupBindings(
        progress: switchCleanup, localRepositoryID: GitRepositoryID(root: "/tmp/project"),
        localHead: localHead, switchTarget: nil, remoteHead: nil)
    }
    #expect(throws: GitHubContractValidationError.self) {
      try GitHubMergeCleanupBindings(
        progress: remoteCleanup, localRepositoryID: GitRepositoryID(root: "/tmp/project"),
        localHead: localHead, switchTarget: nil,
        remoteHead: GitHubHeadRefIdentity(
          repositoryID: repository, fullRef: "refs/heads/topic", objectID: nil))
    }
    let otherHost = try GitHubRepositoryID(host: "enterprise.example", nameWithOwner: "fork/repo")
    let mismatchedHost = try GitHubMergeCleanupBindings(
      progress: remoteCleanup, localRepositoryID: GitRepositoryID(root: "/tmp/project"),
      localHead: localHead, switchTarget: nil,
      remoteHead: GitHubHeadRefIdentity(
        repositoryID: otherHost, fullRef: "refs/heads/topic", objectID: objectID("a")))
    #expect(throws: GitHubContractValidationError.self) {
      try GitHubDurableUnresolvedMutation(
        operationID: "merge", kind: .merge,
        target: .merge(
          pullRequest,
          head: GitHubHeadRefIdentity(
            repositoryID: repository, fullRef: "refs/heads/topic",
            objectID: objectID("a"))),
        intendedConsequence: .merge(.immediate), cleanup: remoteCleanup,
        cleanupBindings: mismatchedHost)
    }
  }

  @Test
  func cleanupBindingsCannotExistWithoutPreviouslyAuthorizedCleanup() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let pullRequest = try GitHubPullRequestID(repositoryID: repository, number: 42)
    let progress = try GitHubMergeCleanupProgress(
      requested: [.deleteLocalHead], completed: [])
    let bindings = try GitHubMergeCleanupBindings(
      progress: progress, localRepositoryID: GitRepositoryID(root: "/tmp/project"),
      localHead: GitHubLocalRefIdentity(
        fullRef: "refs/heads/topic", objectID: objectID("a")),
      switchTarget: nil, remoteHead: nil)

    #expect(throws: GitHubContractValidationError.self) {
      try GitHubDurableUnresolvedMutation(
        operationID: "merge", kind: .merge,
        target: .merge(
          pullRequest,
          head: GitHubHeadRefIdentity(
            repositoryID: repository, fullRef: "refs/heads/topic",
            objectID: objectID("a"))),
        intendedConsequence: .merge(.deferred(method: .squash)), cleanup: nil,
        cleanupBindings: bindings)
    }
  }

  @Test
  func targetAndKindMustDescribeTheSameRepositoryOperation() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let pullRequest = try GitHubPullRequestID(repositoryID: repository, number: 3)

    #expect(throws: GitHubContractValidationError.self) {
      try GitHubDurableUnresolvedMutation(
        operationID: "operation-3", kind: .create, target: .pullRequest(pullRequest),
        intendedConsequence: .create)
    }
  }

  @Test
  func createTargetKeepsExactBaseAndForkHeadIdentity() throws {
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/repo")
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "create-fork", kind: .create,
      target: .create(
        repositoryID: base,
        baseRefName: "release",
        head: GitHubHeadRefIdentity(
          repositoryID: fork, fullRef: "refs/heads/topic",
          objectID: GitObjectID(String(repeating: "a", count: 40)))),
      intendedConsequence: .create)

    #expect(record.repositoryID == base)
    guard case .create(_, let baseRefName, _) = record.target else {
      Issue.record("Expected Create target")
      return
    }
    #expect(baseRefName == "release")
  }

  private func objectID(_ character: Character) throws -> GitObjectID {
    try GitObjectID(String(repeating: character, count: 40))
  }
}
