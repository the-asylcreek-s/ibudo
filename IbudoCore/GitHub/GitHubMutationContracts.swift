import Foundation

public enum GitHubMergeMethod: String, Codable, CaseIterable, Sendable {
  case mergeCommit = "merge"
  case squash
  case rebase
}

public enum GitHubMergeQueueCapability: String, Codable, Sendable {
  case canEnqueue = "can_enqueue"
  case alreadyQueued = "already_queued"
  case unavailable
  case unknown
}

public enum GitHubMergeQueueEntryStatus: String, Codable, Sendable {
  case awaitingChecks = "awaiting_checks"
  case queued
  case merging
  case blocked
  case unknown
}

public struct GitHubMergeQueueEntry: Codable, Equatable, Hashable, Sendable {
  public static let maximumIDLength = 256
  public let id: String
  public let status: GitHubMergeQueueEntryStatus

  public init(id: String, status: GitHubMergeQueueEntryStatus) throws {
    self.id = try GitHubContractBounds.opaqueID(
      id, field: "mergeQueueEntryID", maximum: Self.maximumIDLength)
    self.status = status
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      id: container.decode(String.self, forKey: .id),
      status: container.decode(GitHubMergeQueueEntryStatus.self, forKey: .status))
  }
}

public struct GitHubAutoMergeRequest: Codable, Equatable, Hashable, Sendable {
  public let method: GitHubMergeMethod

  public init(method: GitHubMergeMethod) {
    self.method = method
  }
}

public enum GitHubPullRequestMergeAuthorityMode: Codable, Equatable, Hashable, Sendable {
  case ordinary(allowedMethods: Set<GitHubMergeMethod>, defaultMethod: GitHubMergeMethod?)
  case queueRequired(
    method: GitHubMergeMethod, capability: GitHubMergeQueueCapability,
    entry: GitHubMergeQueueEntry?, autoMergeRequest: GitHubAutoMergeRequest?)
}

public enum GitHubMergeAuthorization: Equatable, Sendable {
  case ordinary(GitHubMergeMethod)
  case queueRequired(GitHubMergeMethod)
}

public struct GitHubPullRequestMergeAuthority: Codable, Equatable, Hashable, Sendable {
  public let repositoryID: GitHubRepositoryID
  public let pullRequestNumber: Int
  public let baseRefName: String
  public let mode: GitHubPullRequestMergeAuthorityMode

  public init(
    repositoryID: GitHubRepositoryID, pullRequestNumber: Int, baseRefName: String,
    mode: GitHubPullRequestMergeAuthorityMode
  ) throws {
    _ = try GitHubPullRequestID(repositoryID: repositoryID, number: pullRequestNumber)
    let baseRefName = try GitHubContractBounds.ref(baseRefName, field: "baseRefName")
    if case .ordinary(let methods, let defaultMethod) = mode {
      guard !methods.isEmpty, defaultMethod.map(methods.contains) ?? true else {
        throw GitHubContractValidationError.malformed("mergeAuthority")
      }
    } else if case .queueRequired(let method, _, _, let autoMerge) = mode {
      guard autoMerge?.method == method || autoMerge == nil else {
        throw GitHubContractValidationError.malformed("mergeAuthority")
      }
    }
    self.repositoryID = repositoryID
    self.pullRequestNumber = pullRequestNumber
    self.baseRefName = baseRefName
    self.mode = mode
  }

  public func authorization(selectedMethod: GitHubMergeMethod?) -> GitHubMergeAuthorization? {
    switch mode {
    case .ordinary(let allowedMethods, _):
      guard let selectedMethod, allowedMethods.contains(selectedMethod) else { return nil }
      return .ordinary(selectedMethod)
    case .queueRequired(let method, let capability, let entry, let autoMerge):
      guard selectedMethod == nil else { return nil }
      switch capability {
      case .canEnqueue:
        guard entry == nil, autoMerge == nil else { return nil }
      case .alreadyQueued:
        guard entry?.status != .unknown, entry != nil || autoMerge?.method == method else {
          return nil
        }
      case .unavailable, .unknown:
        return nil
      }
      return .queueRequired(method)
    }
  }

  public var queueEntry: GitHubMergeQueueEntry? {
    guard case .queueRequired(_, _, let entry, _) = mode else { return nil }
    return entry
  }

  public var autoMergeRequest: GitHubAutoMergeRequest? {
    guard case .queueRequired(_, _, _, let autoMergeRequest) = mode else { return nil }
    return autoMergeRequest
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      repositoryID: container.decode(GitHubRepositoryID.self, forKey: .repositoryID),
      pullRequestNumber: container.decode(Int.self, forKey: .pullRequestNumber),
      baseRefName: container.decode(String.self, forKey: .baseRefName),
      mode: container.decode(GitHubPullRequestMergeAuthorityMode.self, forKey: .mode))
  }
}

public enum GitHubCreatePublishPlan: Equatable, Sendable {
  case none(head: GitHubHeadRefIdentity)
  case push(remoteName: String, head: GitHubHeadRefIdentity)
  case publish(remoteName: String, head: GitHubHeadRefIdentity)

  public var requiresPush: Bool {
    switch self {
    case .none: false
    case .push, .publish: true
    }
  }
}

public enum GitHubMutationOutcome: String, Codable, CaseIterable, Sendable {
  case applied
  case notApplied = "not_applied"
  case unresolved

  public var allowsFreshRetry: Bool { self == .notApplied }
  public var blocksRepositoryMutations: Bool { self == .unresolved }

  public func allowsCleanup(for consequence: GitHubMergeConsequence) -> Bool {
    self == .applied && consequence == .immediate
  }
}

public enum GitHubMergeConsequence: String, Codable, Sendable {
  case immediate
  case deferred
}

public enum GitHubCleanupStep: String, Codable, CaseIterable, Sendable {
  case switchBranch = "switch_branch"
  case deleteLocalHead = "delete_local_head"
  case deleteRemoteHead = "delete_remote_head"
}

public enum GitHubMergeCleanupStepStatus: String, Decodable, Equatable, Sendable {
  case completed
  case failed
  case skipped
}

public struct GitHubMergeCleanupStepResult: Equatable, Sendable {
  public let step: GitHubCleanupStep
  public let status: GitHubMergeCleanupStepStatus
  public let message: String?
  public let diagnosticCode: String?

  public init(
    step: GitHubCleanupStep,
    status: GitHubMergeCleanupStepStatus,
    message: String? = nil,
    diagnosticCode: String? = nil
  ) {
    self.step = step
    self.status = status
    self.message = message
    self.diagnosticCode = diagnosticCode
  }
}

public struct GitHubMergeCleanupReport: Equatable, Sendable {
  public let progress: GitHubMergeCleanupProgress
  public let steps: [GitHubMergeCleanupStepResult]

  public init(
    progress: GitHubMergeCleanupProgress,
    steps: [GitHubMergeCleanupStepResult]
  ) {
    self.progress = progress
    self.steps = steps
  }
}

public struct GitHubMergeCleanupProgress: Codable, Equatable, Hashable, Sendable {
  public let requested: [GitHubCleanupStep]
  public let completed: [GitHubCleanupStep]

  public init(requested: [GitHubCleanupStep], completed: [GitHubCleanupStep]) throws {
    let canonicalRequested = GitHubCleanupStep.allCases.filter(requested.contains)
    let canonicalCompleted = requested.filter(completed.contains)
    guard requested == canonicalRequested, completed == canonicalCompleted else {
      throw GitHubContractValidationError.malformed("mergeCleanupProgress")
    }
    self.requested = requested
    self.completed = completed
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      requested: container.decode([GitHubCleanupStep].self, forKey: .requested),
      completed: container.decode([GitHubCleanupStep].self, forKey: .completed))
  }

  public var remaining: [GitHubCleanupStep] {
    requested.filter { !completed.contains($0) }
  }

  public var nextStep: GitHubCleanupStep? { remaining.first }
}

public struct GitHubLocalRefIdentity: Codable, Equatable, Hashable, Sendable {
  public let fullRef: String
  public let objectID: GitObjectID

  public init(fullRef: String, objectID: GitObjectID) throws {
    let fullRef = try GitHubContractBounds.ref(fullRef, field: "localFullRef")
    guard fullRef.hasPrefix("refs/heads/") else {
      throw GitHubContractValidationError.malformed("localFullRef")
    }
    self.fullRef = fullRef
    self.objectID = objectID
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      fullRef: container.decode(String.self, forKey: .fullRef),
      objectID: container.decode(GitObjectID.self, forKey: .objectID))
  }
}

public struct GitHubMergeSwitchRemote: Codable, Equatable, Hashable, Sendable {
  public let remoteName: String
  public let fullRef: String
  public let repositoryID: GitHubRepositoryID?

  public init(remoteName: String, fullRef: String, repositoryID: GitHubRepositoryID? = nil) throws {
    let remoteName = try GitHubContractBounds.opaqueID(
      remoteName, field: "mergeSwitchRemoteName", maximum: 256)
    let fullRef = try GitHubContractBounds.ref(fullRef, field: "mergeSwitchRemoteFullRef")
    guard fullRef.hasPrefix("refs/heads/") else {
      throw GitHubContractValidationError.malformed("mergeSwitchRemoteFullRef")
    }
    self.remoteName = remoteName
    self.fullRef = fullRef
    self.repositoryID = repositoryID
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      remoteName: container.decode(String.self, forKey: .remoteName),
      fullRef: container.decode(String.self, forKey: .fullRef),
      repositoryID: container.decodeIfPresent(GitHubRepositoryID.self, forKey: .repositoryID))
  }
}

public enum GitHubMergeCleanupStepBinding: Equatable, Sendable {
  case switchBranch(
    repositoryID: GitRepositoryID, target: GitHubLocalRefIdentity,
    remote: GitHubMergeSwitchRemote?
  )
  case deleteLocalHead(repositoryID: GitRepositoryID, head: GitHubLocalRefIdentity)
  case deleteRemoteHead(GitHubHeadRefIdentity)
}

public struct GitHubMergeCleanupBindings: Codable, Equatable, Hashable, Sendable {
  public let localRepositoryID: GitRepositoryID
  public let localHead: GitHubLocalRefIdentity?
  public let switchTarget: GitHubLocalRefIdentity?
  public let switchRemote: GitHubMergeSwitchRemote?
  public let remoteHead: GitHubHeadRefIdentity?

  public init(
    progress: GitHubMergeCleanupProgress, localRepositoryID: GitRepositoryID,
    localHead: GitHubLocalRefIdentity?, switchTarget: GitHubLocalRefIdentity?,
    switchRemote: GitHubMergeSwitchRemote? = nil,
    remoteHead: GitHubHeadRefIdentity?
  ) throws {
    guard !progress.requested.contains(.deleteLocalHead) || localHead != nil
    else { throw GitHubContractValidationError.malformed("mergeCleanupBindings") }
    try Self.validate(
      localHead: localHead, switchTarget: switchTarget, remoteHead: remoteHead)
    guard progress.requested.contains(.switchBranch) == (switchTarget != nil),
      switchRemote == nil || switchTarget != nil,
      progress.requested.contains(.deleteRemoteHead) == (remoteHead != nil)
    else { throw GitHubContractValidationError.malformed("mergeCleanupBindings") }
    self.localRepositoryID = localRepositoryID
    self.localHead = localHead
    self.switchTarget = switchTarget
    self.switchRemote = switchRemote
    self.remoteHead = remoteHead
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let localHead = try container.decodeIfPresent(
      GitHubLocalRefIdentity.self, forKey: .localHead)
    let switchTarget = try container.decodeIfPresent(
      GitHubLocalRefIdentity.self, forKey: .switchTarget)
    let switchRemote = try container.decodeIfPresent(
      GitHubMergeSwitchRemote.self, forKey: .switchRemote)
    let remoteHead = try container.decodeIfPresent(GitHubHeadRefIdentity.self, forKey: .remoteHead)
    try Self.validate(
      localHead: localHead, switchTarget: switchTarget, remoteHead: remoteHead)
    guard switchRemote == nil || switchTarget != nil else {
      throw GitHubContractValidationError.malformed("mergeCleanupBindings")
    }
    self.localRepositoryID = try container.decode(GitRepositoryID.self, forKey: .localRepositoryID)
    self.localHead = localHead
    self.switchTarget = switchTarget
    self.switchRemote = switchRemote
    self.remoteHead = remoteHead
  }

  fileprivate func binding(for step: GitHubCleanupStep) -> GitHubMergeCleanupStepBinding? {
    switch step {
    case .switchBranch:
      switchTarget.map {
        .switchBranch(
          repositoryID: localRepositoryID, target: $0, remote: switchRemote)
      }
    case .deleteLocalHead:
      localHead.map { .deleteLocalHead(repositoryID: localRepositoryID, head: $0) }
    case .deleteRemoteHead:
      remoteHead.map(GitHubMergeCleanupStepBinding.deleteRemoteHead)
    }
  }

  fileprivate func validate(progress: GitHubMergeCleanupProgress) throws {
    guard !progress.requested.contains(.deleteLocalHead) || localHead != nil,
      progress.requested.contains(.switchBranch) == (switchTarget != nil),
      progress.requested.contains(.deleteRemoteHead) == (remoteHead != nil)
    else { throw GitHubContractValidationError.malformed("mergeCleanupBindings") }
  }

  private static func validate(
    localHead: GitHubLocalRefIdentity?, switchTarget: GitHubLocalRefIdentity?,
    remoteHead: GitHubHeadRefIdentity?
  ) throws {
    if let localHead, let switchTarget, localHead.fullRef == switchTarget.fullRef {
      throw GitHubContractValidationError.malformed("mergeCleanupBindings")
    }
    guard remoteHead?.fullRef.hasPrefix("refs/heads/") ?? true,
      remoteHead.map({ $0.objectID != nil }) ?? true
    else { throw GitHubContractValidationError.malformed("mergeCleanupBindings") }
  }
}

public enum GitHubOperationKind: String, Codable, Sendable {
  case create
  case close
  case merge
}

public enum GitHubOperationState: String, Codable, Sendable {
  case active
  case persistingUnresolved = "persisting_unresolved"
  case deletingUnresolved = "deleting_unresolved"
  case applied
  case notApplied = "not_applied"
  case unresolved
}

public enum GitHubDurableOperationTarget: Codable, Equatable, Hashable, Sendable {
  case create(
    repositoryID: GitHubRepositoryID, baseRefName: String,
    head: GitHubHeadRefIdentity)
  case pullRequest(GitHubPullRequestID)
  case merge(GitHubPullRequestID, head: GitHubHeadRefIdentity)

  public var repositoryID: GitHubRepositoryID {
    switch self {
    case .create(let repositoryID, _, _): repositoryID
    case .pullRequest(let id): id.repositoryID
    case .merge(let id, _): id.repositoryID
    }
  }
}

public enum GitHubDurableIntendedConsequence: Codable, Equatable, Hashable, Sendable {
  case create
  case close
  case merge(GitHubDurableMergeIntent)
}

public enum GitHubDurableMergeIntent: Codable, Equatable, Hashable, Sendable {
  case immediate
  case deferred(method: GitHubMergeMethod)

  private enum CodingKeys: String, CodingKey {
    case kind
    case method
  }

  private enum Kind: String, Codable {
    case immediate
    case deferred
  }

  public var consequence: GitHubMergeConsequence {
    switch self {
    case .immediate: .immediate
    case .deferred: .deferred
    }
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(Kind.self, forKey: .kind) {
    case .immediate:
      guard !container.contains(.method) else {
        throw GitHubContractValidationError.malformed("durableMergeIntent")
      }
      self = .immediate
    case .deferred:
      self = .deferred(method: try container.decode(GitHubMergeMethod.self, forKey: .method))
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .immediate:
      try container.encode(Kind.immediate, forKey: .kind)
    case .deferred(let method):
      try container.encode(Kind.deferred, forKey: .kind)
      try container.encode(method, forKey: .method)
    }
  }
}

public struct GitHubDurableUnresolvedMutation: Codable, Equatable, Hashable, Sendable {
  public let localRepositoryRoot: String?
  public let workingRepositoryID: GitRepositoryID?
  public let operationID: String
  public let kind: GitHubOperationKind
  public let target: GitHubDurableOperationTarget
  public let intendedConsequence: GitHubDurableIntendedConsequence
  public let cleanup: GitHubMergeCleanupProgress?
  public let cleanupBindings: GitHubMergeCleanupBindings?

  public var repositoryID: GitHubRepositoryID { target.repositoryID }

  public func cleanupBinding(for step: GitHubCleanupStep) -> GitHubMergeCleanupStepBinding? {
    guard cleanup?.remaining.contains(step) == true else { return nil }
    return cleanupBindings?.binding(for: step)
  }

  public func updatingCleanup(_ progress: GitHubMergeCleanupProgress) throws -> Self {
    try Self(
      operationID: operationID, kind: kind, target: target,
      intendedConsequence: intendedConsequence, cleanup: progress,
      cleanupBindings: cleanupBindings, workingRepositoryID: workingRepositoryID)
  }

  public init(
    operationID: String, kind: GitHubOperationKind, target: GitHubDurableOperationTarget,
    intendedConsequence: GitHubDurableIntendedConsequence,
    cleanup: GitHubMergeCleanupProgress? = nil,
    cleanupBindings: GitHubMergeCleanupBindings? = nil, localRepositoryRoot: String? = nil,
    workingRepositoryID: GitRepositoryID? = nil
  ) throws {
    let operationID = try GitHubContractBounds.opaqueID(
      operationID, field: "operationID", maximum: GitHubOperationOwnership.maximumIDLength)
    switch (kind, target, intendedConsequence) {
    case (.create, .create(let repositoryID, let baseRefName, let head), .create):
      guard repositoryID.host == head.repositoryID.host, cleanup == nil,
        cleanupBindings == nil,
        (try? GitHubMetadataValidator.refName(baseRefName, field: "baseRefName")) != nil
      else {
        throw GitHubContractValidationError.malformed("durableUnresolvedMutation")
      }
    case (.close, .pullRequest, .close):
      guard cleanup == nil, cleanupBindings == nil else {
        throw GitHubContractValidationError.malformed("durableUnresolvedMutation")
      }
    case (.merge, .merge(let pullRequestID, let head), .merge(let intent)):
      guard head.repositoryID.host == pullRequestID.repositoryID.host,
        head.objectID != nil, cleanup == nil || intent.consequence == .immediate
      else {
        throw GitHubContractValidationError.malformed("durableUnresolvedMutation")
      }
      if let cleanup, !cleanup.requested.isEmpty {
        guard intent.consequence == .immediate, let cleanupBindings,
          cleanupBindings.remoteHead.map({ $0 == head }) ?? true
        else { throw GitHubContractValidationError.malformed("durableUnresolvedMutation") }
        try cleanupBindings.validate(progress: cleanup)
      } else if cleanupBindings != nil {
        throw GitHubContractValidationError.malformed("durableUnresolvedMutation")
      }
    default:
      throw GitHubContractValidationError.malformed("durableUnresolvedMutation")
    }
    if let localRepositoryRoot {
      guard localRepositoryRoot.hasPrefix("/"),
        GitRepositoryPath.canonicalRoot(localRepositoryRoot) != "/",
        !localRepositoryRoot.utf8.contains(0)
      else { throw GitHubContractValidationError.malformed("localRepositoryRoot") }
    }
    let workingRepositoryID = workingRepositoryID ?? localRepositoryRoot.map { GitRepositoryID(root: $0) }
    if let workingRepositoryID {
      guard workingRepositoryID.root.hasPrefix("/"), workingRepositoryID.root != "/",
        !workingRepositoryID.root.utf8.contains(0),
        cleanupBindings.map({ $0.localRepositoryID == workingRepositoryID }) ?? true,
        localRepositoryRoot.map({ GitRepositoryID(root: $0) == workingRepositoryID }) ?? true
      else { throw GitHubContractValidationError.malformed("workingRepositoryID") }
    }
    self.workingRepositoryID = workingRepositoryID
    self.localRepositoryRoot = workingRepositoryID.flatMap { $0.endpoint == .local ? $0.root : nil }
    self.operationID = operationID
    self.kind = kind
    self.target = target
    self.intendedConsequence = intendedConsequence
    self.cleanup = cleanup
    self.cleanupBindings = cleanupBindings
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      operationID: container.decode(String.self, forKey: .operationID),
      kind: container.decode(GitHubOperationKind.self, forKey: .kind),
      target: container.decode(GitHubDurableOperationTarget.self, forKey: .target),
      intendedConsequence: container.decode(
        GitHubDurableIntendedConsequence.self, forKey: .intendedConsequence),
      cleanup: container.decodeIfPresent(GitHubMergeCleanupProgress.self, forKey: .cleanup),
      cleanupBindings: container.decodeIfPresent(
        GitHubMergeCleanupBindings.self, forKey: .cleanupBindings),
      localRepositoryRoot: container.decodeIfPresent(String.self, forKey: .localRepositoryRoot),
      workingRepositoryID: container.decodeIfPresent(GitRepositoryID.self, forKey: .workingRepositoryID))
  }
}

public struct GitHubOperationOwnership: Codable, Equatable, Sendable {
  public static let maximumIDLength = 128
  public let repositoryID: GitHubRepositoryID
  public let operationID: String
  public let kind: GitHubOperationKind
  public let state: GitHubOperationState

  public init(
    repositoryID: GitHubRepositoryID, operationID: String, kind: GitHubOperationKind,
    state: GitHubOperationState
  ) throws {
    self.repositoryID = repositoryID
    self.operationID = try GitHubContractBounds.opaqueID(
      operationID, field: "operationID", maximum: Self.maximumIDLength)
    self.kind = kind
    self.state = state
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      repositoryID: container.decode(GitHubRepositoryID.self, forKey: .repositoryID),
      operationID: container.decode(String.self, forKey: .operationID),
      kind: container.decode(GitHubOperationKind.self, forKey: .kind),
      state: container.decode(GitHubOperationState.self, forKey: .state))
  }

  public var excludesMutations: Bool {
    state == .active || state == .persistingUnresolved || state == .deletingUnresolved
      || state == .unresolved
  }
  public var processResourcesHeld: Bool { state == .active || state == .persistingUnresolved }
}

public struct GitHubConfirmationID: RawRepresentable, Codable, Equatable, Hashable, Sendable {
  public let rawValue: UUID

  public init(rawValue: UUID) { self.rawValue = rawValue }
  public init() { rawValue = UUID() }
}

public struct GitHubMergeAuthorizationBinding: Codable, Equatable, Hashable, Sendable {
  public let authority: GitHubPullRequestMergeAuthority
  public let selectedMethod: GitHubMergeMethod?

  public init(authority: GitHubPullRequestMergeAuthority, selectedMethod: GitHubMergeMethod?)
    throws
  {
    guard authority.authorization(selectedMethod: selectedMethod) != nil else {
      throw GitHubContractValidationError.malformed("mergeAuthorization")
    }
    self.authority = authority
    self.selectedMethod = selectedMethod
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      authority: container.decode(GitHubPullRequestMergeAuthority.self, forKey: .authority),
      selectedMethod: container.decodeIfPresent(GitHubMergeMethod.self, forKey: .selectedMethod))
  }
}

public enum GitHubConfirmationDecision: String, Codable, Sendable {
  case authorized
  case missing
  case mismatched
  case replayed
}
