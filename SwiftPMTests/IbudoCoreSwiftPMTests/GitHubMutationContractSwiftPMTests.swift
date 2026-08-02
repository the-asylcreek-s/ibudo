import Foundation
import Testing

@testable import IbudoCore

@Suite("GitHubMutationContract")
struct GitHubMutationContractSwiftPMTests {
  @Test
  func ordinaryAuthorityRequiresAnAllowedSelectedMethod() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/project")
    let authority = try GitHubPullRequestMergeAuthority(
      repositoryID: repository, pullRequestNumber: 3, baseRefName: "main",
      mode: .ordinary(allowedMethods: [.mergeCommit, .squash], defaultMethod: .squash))

    #expect(authority.authorization(selectedMethod: .squash) == .ordinary(.squash))
    #expect(authority.authorization(selectedMethod: .rebase) == nil)
    #expect(authority.authorization(selectedMethod: nil) == nil)
  }

  @Test
  func queueAuthorityOwnsMethodCapabilityAndEntryWithoutUserStrategy() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/project")
    let entry = try GitHubMergeQueueEntry(id: "MQE_123", status: .queued)
    let authority = try GitHubPullRequestMergeAuthority(
      repositoryID: repository, pullRequestNumber: 3, baseRefName: "main",
      mode: .queueRequired(
        method: .squash, capability: .alreadyQueued, entry: entry,
        autoMergeRequest: nil))

    #expect(authority.authorization(selectedMethod: nil) == .queueRequired(.squash))
    #expect(authority.authorization(selectedMethod: .squash) == nil)
    #expect(authority.queueEntry == entry)
  }

  @Test
  func queueAuthorityRejectsMissingOrUnknownEntryState() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/project")
    let unknownEntry = try GitHubMergeQueueEntry(id: "MQE_123", status: .unknown)
    let missingEntry = try GitHubPullRequestMergeAuthority(
      repositoryID: repository, pullRequestNumber: 3, baseRefName: "main",
      mode: .queueRequired(
        method: .squash, capability: .alreadyQueued, entry: nil,
        autoMergeRequest: nil))
    let unknownStatus = try GitHubPullRequestMergeAuthority(
      repositoryID: repository, pullRequestNumber: 3, baseRefName: "main",
      mode: .queueRequired(
        method: .squash, capability: .alreadyQueued, entry: unknownEntry,
        autoMergeRequest: nil))
    let unknownCapability = try GitHubPullRequestMergeAuthority(
      repositoryID: repository, pullRequestNumber: 3, baseRefName: "main",
      mode: .queueRequired(
        method: .squash, capability: .unknown,
        entry: try GitHubMergeQueueEntry(id: "MQE_456", status: .queued),
        autoMergeRequest: nil))
    let unavailableCapability = try GitHubPullRequestMergeAuthority(
      repositoryID: repository, pullRequestNumber: 3, baseRefName: "main",
      mode: .queueRequired(
        method: .squash, capability: .unavailable, entry: nil,
        autoMergeRequest: nil))
    let unknownCanEnqueueEntry = try GitHubPullRequestMergeAuthority(
      repositoryID: repository, pullRequestNumber: 3, baseRefName: "main",
      mode: .queueRequired(
        method: .squash, capability: .canEnqueue, entry: unknownEntry,
        autoMergeRequest: nil))

    #expect(missingEntry.authorization(selectedMethod: nil) == nil)
    #expect(unknownStatus.authorization(selectedMethod: nil) == nil)
    #expect(unknownCapability.authorization(selectedMethod: nil) == nil)
    #expect(unavailableCapability.authorization(selectedMethod: nil) == nil)
    #expect(unknownCanEnqueueEntry.authorization(selectedMethod: nil) == nil)
  }

  @Test
  func createPublishPlansAreExplicit() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/project")
    let head = try GitHubHeadRefIdentity(
      repositoryID: repository, fullRef: "refs/heads/feature", objectID: nil)
    #expect(GitHubCreatePublishPlan.none(head: head).requiresPush == false)
    #expect(
      GitHubCreatePublishPlan.publish(remoteName: "fork", head: head).requiresPush == true)
  }

  @Test
  func mutationOutcomeControlsRetryCleanupAndOwnership() throws {
    #expect(GitHubMutationOutcome.applied.allowsFreshRetry == false)
    #expect(GitHubMutationOutcome.notApplied.allowsFreshRetry)
    #expect(GitHubMutationOutcome.unresolved.blocksRepositoryMutations)
    #expect(GitHubMutationOutcome.applied.allowsCleanup(for: .immediate))
    #expect(!GitHubMutationOutcome.applied.allowsCleanup(for: .deferred))
    #expect(!GitHubMutationOutcome.unresolved.allowsCleanup(for: .immediate))

    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/project")
    let operation = try GitHubOperationOwnership(
      repositoryID: repository, operationID: "operation-1", kind: .merge,
      state: .unresolved)
    #expect(operation.excludesMutations)
    #expect(operation.processResourcesHeld == false)
  }

  @Test
  func cleanupProgressPreservesOrderAndRemainingSteps() throws {
    let progress = try GitHubMergeCleanupProgress(
      requested: [.switchBranch, .deleteLocalHead, .deleteRemoteHead],
      completed: [.switchBranch])
    #expect(progress.nextStep == .deleteLocalHead)
    #expect(progress.remaining == [.deleteLocalHead, .deleteRemoteHead])
  }

  @Test
  func exactQueueAndOperationIDsRejectEmptyOrUnboundedValues() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/project")
    for id in [
      "", "MQE 123", " MQE_123",
      String(repeating: "q", count: GitHubMergeQueueEntry.maximumIDLength + 1),
    ] {
      #expect(throws: GitHubContractValidationError.self) {
        try GitHubMergeQueueEntry(id: id, status: .queued)
      }
    }
    for id in [
      "", "operation 1", "operation-1 ",
      String(repeating: "o", count: GitHubOperationOwnership.maximumIDLength + 1),
    ] {
      #expect(throws: GitHubContractValidationError.self) {
        try GitHubOperationOwnership(
          repositoryID: repository, operationID: id, kind: .merge, state: .active)
      }
    }
  }

  @Test
  func decodingCannotBypassIdentityOrCleanupOrderingValidation() throws {
    let invalidQueue = Data(#"{"id":"","status":"queued"}"#.utf8)
    let whitespaceQueue = Data(#"{"id":"MQE 123","status":"queued"}"#.utf8)
    let invalidCleanup = Data(
      #"{"requested":["delete_remote_head","delete_local_head"],"completed":["delete_remote_head"]}"#
        .utf8)
    let invalidOperation = Data(
      #"{"repositoryID":{"host":"github.com","nameWithOwner":"base/project"},"operationID":"","kind":"merge","state":"active"}"#
        .utf8)
    let whitespaceOperation = Data(
      #"{"repositoryID":{"host":"github.com","nameWithOwner":"base/project"},"operationID":"operation 1","kind":"merge","state":"active"}"#
        .utf8)

    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(GitHubMergeQueueEntry.self, from: invalidQueue)
    }
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(GitHubMergeQueueEntry.self, from: whitespaceQueue)
    }
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(GitHubMergeCleanupProgress.self, from: invalidCleanup)
    }
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(GitHubOperationOwnership.self, from: invalidOperation)
    }
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(GitHubOperationOwnership.self, from: whitespaceOperation)
    }
  }

  @Test
  func confirmationBindingsRejectInvalidGenerationQueueAuthorityAndCleanup() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/project")
    let pullRequestID = try GitHubPullRequestID(repositoryID: repository, number: 3)
    let head = try GitObjectID(String(repeating: "f", count: 40))
    let unknownEntry = try GitHubMergeQueueEntry(id: "MQE_123", status: .unknown)
    let missingEntryAuthority = try GitHubPullRequestMergeAuthority(
      repositoryID: repository, pullRequestNumber: 3, baseRefName: "main",
      mode: .queueRequired(
        method: .squash, capability: .alreadyQueued, entry: nil,
        autoMergeRequest: nil))
    let unknownEntryAuthority = try GitHubPullRequestMergeAuthority(
      repositoryID: repository, pullRequestNumber: 3, baseRefName: "main",
      mode: .queueRequired(
        method: .squash, capability: .alreadyQueued, entry: unknownEntry,
        autoMergeRequest: nil))

    #expect(throws: GitHubContractValidationError.self) {
      try GitHubConfirmationBinding.close(
        pullRequestID: pullRequestID, headObjectID: head, contextGeneration: -1)
    }
    #expect(throws: GitHubContractValidationError.self) {
      try GitHubMergeAuthorizationBinding(
        authority: missingEntryAuthority, selectedMethod: nil)
    }
    #expect(throws: GitHubContractValidationError.self) {
      try GitHubMergeAuthorizationBinding(
        authority: unknownEntryAuthority, selectedMethod: nil)
    }
    #expect(throws: GitHubContractValidationError.self) {
      try GitHubMergeCleanupProgress(
        requested: [.deleteLocalHead, .deleteLocalHead], completed: [])
    }
  }

  @Test
  func mergeConfirmationBindsExactAuthorityAndCanonicalCleanup() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/project")
    let pullRequestID = try GitHubPullRequestID(repositoryID: repository, number: 3)
    let head = try GitObjectID(String(repeating: "a", count: 40))
    let authority = try GitHubPullRequestMergeAuthority(
      repositoryID: repository, pullRequestNumber: 3, baseRefName: "main",
      mode: .ordinary(allowedMethods: [.squash], defaultMethod: .squash))
    let authorization = try GitHubMergeAuthorizationBinding(
      authority: authority, selectedMethod: .squash)
    let cleanup = try GitHubMergeCleanupProgress(
      requested: [.deleteLocalHead, .deleteRemoteHead], completed: [])
    let binding = try GitHubConfirmationBinding.merge(
      pullRequestID: pullRequestID, headObjectID: head, authorization: authorization,
      consequence: .immediate, cleanup: cleanup, contextGeneration: 8)

    let decoded = try JSONDecoder().decode(
      GitHubConfirmationBinding.self, from: JSONEncoder().encode(binding))
    #expect(decoded == binding)
    let otherPullRequestID = try GitHubPullRequestID(repositoryID: repository, number: 4)
    #expect(throws: GitHubContractValidationError.self) {
      try GitHubConfirmationBinding.merge(
        pullRequestID: otherPullRequestID, headObjectID: head, authorization: authorization,
        consequence: .immediate, cleanup: cleanup, contextGeneration: 8)
    }
  }

  @Test
  func queueConfirmationRequiresDeferredConsequenceWithoutCleanup() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/project")
    let pullRequestID = try GitHubPullRequestID(repositoryID: repository, number: 3)
    let head = try GitObjectID(String(repeating: "b", count: 40))
    let authority = try GitHubPullRequestMergeAuthority(
      repositoryID: repository, pullRequestNumber: 3, baseRefName: "main",
      mode: .queueRequired(
        method: .squash, capability: .canEnqueue, entry: nil,
        autoMergeRequest: nil))
    let authorization = try GitHubMergeAuthorizationBinding(
      authority: authority, selectedMethod: nil)
    let noCleanup = try GitHubMergeCleanupProgress(requested: [], completed: [])
    let cleanup = try GitHubMergeCleanupProgress(
      requested: [.deleteLocalHead], completed: [])

    #expect(throws: GitHubContractValidationError.self) {
      try GitHubConfirmationBinding.merge(
        pullRequestID: pullRequestID, headObjectID: head, authorization: authorization,
        consequence: .immediate, cleanup: noCleanup, contextGeneration: 1)
    }
    #expect(throws: GitHubContractValidationError.self) {
      try GitHubConfirmationBinding.merge(
        pullRequestID: pullRequestID, headObjectID: head, authorization: authorization,
        consequence: .deferred, cleanup: cleanup, contextGeneration: 1)
    }
  }

  @Test
  func decodedConfirmationCannotBypassSemanticValidation() {
    let invalid = Data(
      #"{"kind":"close","pullRequestID":{"repositoryID":{"host":"github.com","nameWithOwner":"base/project"},"number":3},"headObjectID":"ffffffffffffffffffffffffffffffffffffffff","contextGeneration":-1}"#
        .utf8)

    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(GitHubConfirmationBinding.self, from: invalid)
    }
    let unexpectedCleanup = Data(
      #"{"kind":"close","pullRequestID":{"repositoryID":{"host":"github.com","nameWithOwner":"base/project"},"number":3},"headObjectID":"ffffffffffffffffffffffffffffffffffffffff","contextGeneration":1,"cleanup":{"requested":[],"completed":[]}}"#
        .utf8)
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(GitHubConfirmationBinding.self, from: unexpectedCleanup)
    }
  }

  @Test
  func decodedConfirmationRejectsForbiddenKeysEvenWhenNull() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/project")
    let pullRequestID = try GitHubPullRequestID(repositoryID: repository, number: 3)
    let head = try GitObjectID(String(repeating: "c", count: 40))
    let close = try GitHubConfirmationBinding.close(
      pullRequestID: pullRequestID, headObjectID: head, contextGeneration: 1)
    let authority = try GitHubPullRequestMergeAuthority(
      repositoryID: repository, pullRequestNumber: 3, baseRefName: "main",
      mode: .ordinary(allowedMethods: [.squash], defaultMethod: .squash))
    let authorization = try GitHubMergeAuthorizationBinding(
      authority: authority, selectedMethod: .squash)
    let merge = try GitHubConfirmationBinding.merge(
      pullRequestID: pullRequestID, headObjectID: head, authorization: authorization,
      consequence: .immediate,
      cleanup: GitHubMergeCleanupProgress(requested: [], completed: []), contextGeneration: 1)

    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(
        GitHubConfirmationBinding.self,
        from: addingNullField("cleanup", to: JSONEncoder().encode(close)))
    }
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(
        GitHubConfirmationBinding.self,
        from: addingNullField("dirtyWorkingTree", to: JSONEncoder().encode(merge)))
    }
  }

  private func addingNullField(_ key: String, to data: Data) throws -> Data {
    var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    object[key] = NSNull()
    return try JSONSerialization.data(withJSONObject: object)
  }

  @Test
  func confirmationsAreOneUseEvenWhenTheBindingIsMismatched() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/project")
    let pullRequestID = try GitHubPullRequestID(repositoryID: repository, number: 3)
    let head = try GitObjectID(String(repeating: "e", count: 40))
    let binding = try GitHubConfirmationBinding.close(
      pullRequestID: pullRequestID, headObjectID: head, contextGeneration: 4)
    let mismatched = try GitHubConfirmationBinding.close(
      pullRequestID: pullRequestID, headObjectID: head, contextGeneration: 5)
    var authority = GitHubConfirmationAuthority()
    let id = authority.issue(binding)

    #expect(authority.consume(id, matching: mismatched) == .mismatched)
    #expect(authority.consume(id, matching: binding) == .replayed)
  }

  @Test
  func failureClassesContainNoRawOutputOrPrivateContent() {
    #expect(GitHubFailureClass.allCases.contains(.authenticationRequired))
    #expect(GitHubFailureClass.allCases.contains(.unresolvedMutation))
    #expect(GitHubFailureClass.allCases.contains(.divergedUpstream))
    #expect(GitHubFailureClass.allCases.contains(.liveHeadIdentityUnavailable))
    #expect(GitHubFailureClass.allCases.map(\.rawValue).allSatisfy { $0.count <= 64 })
  }
}
