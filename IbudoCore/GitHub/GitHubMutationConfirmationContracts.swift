import Foundation

public struct GitHubPullRequestPresentationIdentity: Codable, Equatable, Hashable, Sendable {
  public let pullRequestID: GitHubPullRequestID
  public let title: String
  public let baseRefName: String
  public let headRefName: String
  public let headRepositoryID: GitHubRepositoryID?
  public let headObjectID: GitObjectID
  public let acceptedTargetID: String
  public let contextGeneration: Int

  public init(summary: GitHubPullRequestSummary, acceptedTargetID: String, contextGeneration: Int)
    throws
  {
    guard contextGeneration >= 0 else {
      throw GitHubContractValidationError.outOfRange("contextGeneration")
    }
    self.pullRequestID = summary.id
    self.title = summary.title
    self.baseRefName = summary.baseRefName
    self.headRefName = summary.headRefName
    self.headRepositoryID = summary.headRepositoryID
    self.headObjectID = summary.headObjectID
    self.acceptedTargetID = try GitHubContractBounds.opaqueID(
      acceptedTargetID, field: "acceptedTargetID", maximum: 256)
    self.contextGeneration = contextGeneration
  }

  /// Whether `summary` is still the pull request that was shown. Comments, reviews and checks may
  /// have changed since.
  public func matches(_ summary: GitHubPullRequestSummary) -> Bool {
    summary.id == pullRequestID && summary.title == title
      && summary.baseRefName == baseRefName && summary.headRefName == headRefName
      && summary.headRepositoryID == headRepositoryID && summary.headObjectID == headObjectID
  }
}

public enum GitHubCheckoutProgress: Equatable, Sendable {
  case running
  case cancelling
}

public struct GitHubCheckoutConfirmationBinding: Codable, Equatable, Hashable, Sendable {
  public let presentation: GitHubPullRequestPresentationIdentity
  public let localRepositoryID: GitRepositoryID
  public let localFullRef: String?
  public let localHeadObjectID: GitObjectID
  public let workingTreeDirty: Bool

  public init(
    presentation: GitHubPullRequestPresentationIdentity,
    localRepositoryID: GitRepositoryID, localFullRef: String?,
    localHeadObjectID: GitObjectID, workingTreeDirty: Bool
  ) throws {
    if let localFullRef {
      guard localFullRef.hasPrefix("refs/heads/"),
        (try? GitHubContractBounds.ref(localFullRef, field: "localFullRef")) != nil
      else { throw GitHubContractValidationError.malformed("localFullRef") }
    }
    self.presentation = presentation
    self.localRepositoryID = localRepositoryID
    self.localFullRef = localFullRef
    self.localHeadObjectID = localHeadObjectID
    self.workingTreeDirty = workingTreeDirty
  }
}

public struct GitHubCloseConfirmationBinding: Codable, Equatable, Hashable, Sendable {
  public let presentation: GitHubPullRequestPresentationIdentity

  public init(presentation: GitHubPullRequestPresentationIdentity) {
    self.presentation = presentation
  }
}

public struct GitHubMergeConfirmationBinding: Codable, Equatable, Hashable, Sendable {
  public let presentation: GitHubPullRequestPresentationIdentity
  public let checks: GitHubCheckSummary
  public let authorization: GitHubMergeAuthorizationBinding
  public let consequence: GitHubMergeConsequence
  public let cleanup: GitHubMergeCleanupProgress
  public let cleanupBindings: GitHubMergeCleanupBindings?

  public init(
    presentation: GitHubPullRequestPresentationIdentity, checks: GitHubCheckSummary,
    authorization: GitHubMergeAuthorizationBinding, consequence: GitHubMergeConsequence,
    cleanup: GitHubMergeCleanupProgress, cleanupBindings: GitHubMergeCleanupBindings?
  ) throws {
    guard authorization.authority.repositoryID == presentation.pullRequestID.repositoryID,
      authorization.authority.pullRequestNumber == presentation.pullRequestID.number,
      authorization.authority.baseRefName == presentation.baseRefName,
      cleanup.requested.isEmpty == (cleanupBindings == nil),
      let headRepositoryID = presentation.headRepositoryID
    else { throw GitHubContractValidationError.malformed("mergeConfirmationBinding") }
    let presentedHead = try GitHubHeadRefIdentity(
      repositoryID: headRepositoryID, fullRef: "refs/heads/\(presentation.headRefName)",
      objectID: presentation.headObjectID)
    guard cleanupBindings?.remoteHead.map({ $0 == presentedHead }) ?? true else {
      throw GitHubContractValidationError.malformed("mergeConfirmationBinding")
    }
    if case .queueRequired = authorization.authority.mode {
      guard consequence == .deferred, cleanup.requested.isEmpty else {
        throw GitHubContractValidationError.malformed("queueConfirmationBinding")
      }
    } else if consequence != .immediate {
      throw GitHubContractValidationError.malformed("ordinaryConfirmationBinding")
    }
    self.presentation = presentation
    self.checks = checks
    self.authorization = authorization
    self.consequence = consequence
    self.cleanup = cleanup
    self.cleanupBindings = cleanupBindings
  }
}

public enum GitHubMutationConfirmationBinding: Codable, Equatable, Hashable, Sendable {
  case checkout(GitHubCheckoutConfirmationBinding)
  case close(GitHubCloseConfirmationBinding)
  case merge(GitHubMergeConfirmationBinding)
}

public actor GitHubMutationConfirmationAuthority {
  private var issued: [GitHubConfirmationID: GitHubMutationConfirmationBinding] = [:]
  private var consumed: Set<GitHubConfirmationID> = []

  public init() {}

  public func issue(_ binding: GitHubMutationConfirmationBinding) -> GitHubConfirmationID {
    let id = GitHubConfirmationID()
    issued[id] = binding
    return id
  }

  public func consume(
    _ id: GitHubConfirmationID, matching binding: GitHubMutationConfirmationBinding
  ) -> GitHubConfirmationDecision {
    if consumed.contains(id) { return .replayed }
    guard let expected = issued.removeValue(forKey: id) else { return .missing }
    consumed.insert(id)
    return expected == binding ? .authorized : .mismatched
  }
}
