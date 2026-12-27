import Foundation
import IbudoCore

public enum ServerGitHubMutation: Equatable, Sendable {
  case create(Create)
  case close(number: Int, PullRequest)
  case merge(number: Int, Merge)

  public struct Ref: Encodable, Equatable, Sendable {
    public let fullRef: String
    public let objectID: String

    public init(fullRef: String, objectID: String) {
      self.fullRef = fullRef
      self.objectID = objectID
    }
  }

  public struct PullRequest: Encodable, Equatable, Sendable {
    public let baseRef: String
    public let headRepository: String?
    public let head: Ref

    public init(baseRef: String, headRepository: String?, head: Ref) {
      self.baseRef = baseRef
      self.headRepository = headRepository
      self.head = head
    }
  }

  public struct Create: Encodable, Equatable, Sendable {
    public let baseRef: String
    public let headRepository: String
    public let headRemote: String?
    public let head: Ref
    public let localRef: String
    public let sourceRef: String?
    public let title: String
    public let body: String
    public let draft: Bool
    public let metadata: Metadata
    public let publish: Publish

    public init(
      baseRef: String, headRepository: String, headRemote: String?,
      head: Ref, localRef: String, sourceRef: String? = nil, title: String, body: String,
      draft: Bool,
      metadata: GitHubCreatePullRequestMetadata, publish: Publish
    ) {
      self.baseRef = baseRef
      self.headRepository = headRepository
      self.headRemote = headRemote
      self.head = head
      self.localRef = localRef
      self.sourceRef = sourceRef
      self.title = title
      self.body = body
      self.draft = draft
      self.publish = publish
      self.metadata = Metadata(
        assignees: metadata.assigneeLogins, labels: metadata.labelNames,
        reviewers: metadata.reviewerHandles)
    }

    public struct Publish: Encodable, Equatable, Sendable {
      public enum Plan: String, Encodable, Sendable { case none, push, publish }

      public let plan: Plan
      public let expectedRemoteHead: String

      public init(plan: Plan, expectedRemoteHead: GitObjectID?) {
        self.plan = plan
        self.expectedRemoteHead = expectedRemoteHead?.rawValue ?? ""
      }
    }

    public struct Metadata: Encodable, Equatable, Sendable {
      let assignees: [String]
      let labels: [String]
      let reviewers: [String]
    }
  }

  public struct Merge: Encodable, Equatable, Sendable {
    public let pullRequest: PullRequest
    public let mode: GitHubMergeConsequence
    public let method: GitHubMergeMethod
    public let switchTarget: Ref?
    public let switchRemote: String?
    public let switchRemoteRef: String?
    public let deleteLocalHead: Ref?
    public let deleteRemoteHead: Bool

    public init(
      pullRequest: PullRequest, mode: GitHubMergeConsequence, method: GitHubMergeMethod,
      switchTarget: Ref?, switchRemote: String?, switchRemoteRef: String?,
      deleteLocalHead: Ref?, deleteRemoteHead: Bool
    ) {
      self.pullRequest = pullRequest
      self.mode = mode
      self.method = method
      self.switchTarget = switchTarget
      self.switchRemote = switchRemote
      self.switchRemoteRef = switchRemoteRef
      self.deleteLocalHead = deleteLocalHead
      self.deleteRemoteHead = deleteRemoteHead
    }

    private enum CodingKeys: String, CodingKey {
      case baseRef, headRepository, head, mode, method, switchTarget, switchRemote
      case switchRemoteRef, deleteLocalHead, deleteRemoteHead
    }

    public func encode(to encoder: Encoder) throws {
      try pullRequest.encode(to: encoder)
      var fields = encoder.container(keyedBy: CodingKeys.self)
      try fields.encode(mode, forKey: .mode)
      try fields.encode(method, forKey: .method)
      try fields.encodeIfPresent(switchTarget, forKey: .switchTarget)
      try fields.encodeIfPresent(switchRemote, forKey: .switchRemote)
      try fields.encodeIfPresent(switchRemoteRef, forKey: .switchRemoteRef)
      try fields.encodeIfPresent(deleteLocalHead, forKey: .deleteLocalHead)
      try fields.encode(deleteRemoteHead, forKey: .deleteRemoteHead)
    }
  }
}

public struct ServerGitHubMutationStatus: Decodable, Sendable {
  public struct Result: Decodable, Sendable {
    public enum Outcome: String, Decodable, Sendable {
      case applied, queued
      case notApplied = "not_applied"
    }
    public struct CleanupIssue: Decodable, Sendable {
      public let step: GitHubCleanupStep
      public let status: GitHubMergeCleanupStepStatus
      public let code: String
      public let message: String
    }
    public let outcome: Outcome
    public let pullRequestNumber: Int?
    public let failure: String?
    public let message: String?
    public let metadataIncomplete: Bool?
    public let cleanupIncomplete: Bool?
    public let cleanupIssues: [CleanupIssue]?
  }

  public let operationID: String
  public let kind: GitHubOperationKind
  public let phase: String
  public let revision: UInt64
  public let running: Bool
  public let published: Bool
  public let cleanupCompleted: UInt8
  public let result: Result?

  /// GitHub's own reason, only when GitHub refused the request.
  var gitHubRefusal: String? {
    guard result?.failure == "github_rejected", let message = result?.message, !message.isEmpty
    else { return nil }
    return message
  }

  /// Why the server itself stopped before asking GitHub.
  var serverRefusal: String? {
    // Once the branch is pushed, that is what the user needs to hear.
    guard result?.outcome == .notApplied, !published else { return nil }
    return switch result?.failure {
    case "push_failed":
      result?.message.map { "The branch could not be pushed: \($0)." }
        ?? "The branch could not be pushed."
    case "existing_pull_request": "This branch already has an open pull request."
    case "behind_upstream": "The branch is behind its upstream. Pull first."
    case "push_address":
      "The remote pushes to another address. Push the branch to GitHub first."
    case "merge_not_authorized":
      "GitHub does not allow this merge right now. Check the pull request on GitHub."
    case "stale_context":
      "The branch or pull request may have changed since this dialog opened."
    case "authenticationRequired", "http_status", "malformedOutput", "notFound",
      "repositoryUnresolved", "transport", "timeout", "credentialExecutableMissing",
      "unsupportedNetworkConfiguration", "mergeQueueAuthorityUnavailable":
      "Could not read the latest state from GitHub, so nothing was changed."
    default: nil
    }
  }

  func validating(_ operationID: String) throws -> Self {
    guard self.operationID == operationID else { throw ServerServiceError.requestMismatch }
    return self
  }
}

struct ServerGitHubScope: Encodable, Sendable {
  let root: String
  let repository: String
  let operationID: String?
}

struct ServerGitHubBeginPayload: Encodable, Sendable {
  let scope: ServerGitHubScope
  let repository: GitHubRepositoryID
  let intent: ServerGitHubMutation

  private enum CodingKeys: String, CodingKey {
    case kind, expectedHost, expectedRepository, number, create, close, merge
  }

  func encode(to encoder: Encoder) throws {
    try scope.encode(to: encoder)
    var fields = encoder.container(keyedBy: CodingKeys.self)
    try fields.encode(repository.host, forKey: .expectedHost)
    try fields.encode(repository.nameWithOwner, forKey: .expectedRepository)
    switch intent {
    case .create(let input):
      try fields.encode("create", forKey: .kind)
      try fields.encode(input, forKey: .create)
    case .close(let number, let input):
      try fields.encode("close", forKey: .kind)
      try fields.encode(number, forKey: .number)
      try fields.encode(input, forKey: .close)
    case .merge(let number, let input):
      try fields.encode("merge", forKey: .kind)
      try fields.encode(number, forKey: .number)
      try fields.encode(input, forKey: .merge)
    }
  }
}
