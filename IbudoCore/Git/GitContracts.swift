import Foundation

public struct GitRequestID: Sendable, Codable, Equatable, Hashable {
  public let rawValue: String

  public init(_ rawValue: String) {
    self.rawValue = rawValue
  }
}

public struct GitOperationID: Sendable, Codable, Equatable, Hashable {
  public let rawValue: String

  public init(_ rawValue: String) {
    self.rawValue = rawValue
  }
}

public enum GitObjectIDError: Error, Sendable, Equatable {
  case invalidLength
  case invalidHexadecimal
}

public struct GitObjectID: Sendable, Codable, Equatable, Hashable {
  public let rawValue: String

  public init(_ rawValue: String) throws {
    guard rawValue.count == 40 || rawValue.count == 64 else {
      throw GitObjectIDError.invalidLength
    }
    guard
      rawValue.unicodeScalars.allSatisfy({
        (48...57).contains($0.value)
          || (65...70).contains($0.value)
          || (97...102).contains($0.value)
      })
    else {
      throw GitObjectIDError.invalidHexadecimal
    }
    self.rawValue = rawValue.lowercased()
  }

  public init(from decoder: Decoder) throws {
    try self.init(decoder.singleValueContainer().decode(String.self))
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }
}

public enum GitStatusBucket: String, Sendable, Codable, CaseIterable {
  case staged
  case unstaged
  case untracked
  case conflicted
  case renamed
  case deleted
  case ignored
  case partiallyStaged = "partially_staged"
}

public enum GitFileStatus: String, Sendable, Codable, CaseIterable {
  case added
  case modified
  case deleted
  case renamed
  case copied
  case untracked
  case ignored
  case conflicted
}

public enum GitFileChangeState: String, Sendable, Codable, CaseIterable {
  case none
  case added
  case modified
  case deleted
  case renamed
  case copied
  case untracked
  case ignored
  case conflicted
}

public enum GitFileConflictKind: String, Sendable, Codable, CaseIterable {
  case bothAdded = "both_added"
  case bothDeleted = "both_deleted"
  case bothModified = "both_modified"
  case deletedByUs = "deleted_by_us"
  case deletedByThem = "deleted_by_them"
  case addedByUs = "added_by_us"
  case addedByThem = "added_by_them"
}

public struct GitFileConflict: Sendable, Codable, Equatable {
  public let kind: GitFileConflictKind
  public let oursPath: String?
  public let theirsPath: String?

  public init(kind: GitFileConflictKind, oursPath: String? = nil, theirsPath: String? = nil) {
    self.kind = kind
    self.oursPath = oursPath
    self.theirsPath = theirsPath
  }
}

public enum GitOperationFamily: String, Sendable, Codable, CaseIterable {
  case refresh
  case status
  case diff
  case stage
  case unstage
  case discard
  case resolve
  case commit
  case branch
  case history
  case stash
  case remote
}

public enum GitRepositoryAvailabilityState: String, Sendable, Codable, CaseIterable {
  case available
  case unavailable
  case stale
}

public enum GitAvailabilityReason: String, Sendable, Codable, CaseIterable {
  case gitUnavailable = "git_unavailable"
  case pathNotAbsolute = "path_not_absolute"
  case pathMissing = "path_missing"
  case notARepository = "not_a_repository"
  case repoUnavailable = "repo_unavailable"
  case remoteGitUnavailable = "remote_git_unavailable"
  case operationBusy = "operation_busy"
}

public enum GitRetrySuitability: String, Sendable, Codable, CaseIterable {
  case retryable
  case notRetryable = "not_retryable"
  case retryAfterUserAction = "retry_after_user_action"
}

public enum GitErrorCode: String, Sendable, Codable, CaseIterable {
  case gitUnavailable = "git_unavailable"
  case pathNotAbsolute = "path_not_absolute"
  case pathMissing = "path_missing"
  case notARepository = "not_a_repository"
  case repoUnavailable = "repo_unavailable"
  case commandFailed = "command_failed"
  case parseFailed = "parse_failed"
  case timeout
  case cancelled
  case staleResult = "stale_result"
  case remoteGitUnavailable = "remote_git_unavailable"
  case operationBusy = "operation_busy"
}

public struct GitRefreshRequest: Sendable, Codable, Equatable {
  public let repositoryID: GitRepositoryID
  public let repoRoot: String
  public let requestID: GitRequestID
  public let refreshGeneration: Int
  public let operationID: GitOperationID?
  public let workspaceID: WorkspaceID?
  public let workspaceTabID: WorkspaceTabID?
  public let paneContentID: PaneContentID?
  public let panelMode: String?
  public let diffSource: String?

  public init(
    repoRoot: String,
    repositoryID: GitRepositoryID? = nil,
    requestID: GitRequestID,
    refreshGeneration: Int,
    operationID: GitOperationID? = nil,
    workspaceID: WorkspaceID? = nil,
    workspaceTabID: WorkspaceTabID? = nil,
    paneContentID: PaneContentID? = nil,
    panelMode: String? = nil,
    diffSource: String? = nil
  ) {
    self.repositoryID = repositoryID ?? GitRepositoryID(root: repoRoot)
    self.repoRoot = self.repositoryID.root
    self.requestID = requestID
    self.refreshGeneration = refreshGeneration
    self.operationID = operationID
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.panelMode = panelMode
    self.diffSource = diffSource
  }

  private enum CodingKeys: String, CodingKey {
    case repoRoot, repositoryID, requestID, refreshGeneration, operationID, workspaceID, workspaceTabID, paneContentID, panelMode, diffSource
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      repoRoot: try values.decode(String.self, forKey: .repoRoot),
      repositoryID: try values.decodeIfPresent(GitRepositoryID.self, forKey: .repositoryID),
      requestID: try values.decode(GitRequestID.self, forKey: .requestID),
      refreshGeneration: try values.decode(Int.self, forKey: .refreshGeneration),
      operationID: try values.decodeIfPresent(GitOperationID.self, forKey: .operationID),
      workspaceID: try values.decodeIfPresent(WorkspaceID.self, forKey: .workspaceID),
      workspaceTabID: try values.decodeIfPresent(WorkspaceTabID.self, forKey: .workspaceTabID),
      paneContentID: try values.decodeIfPresent(PaneContentID.self, forKey: .paneContentID),
      panelMode: try values.decodeIfPresent(String.self, forKey: .panelMode),
      diffSource: try values.decodeIfPresent(String.self, forKey: .diffSource)
    )
  }
}

public struct GitChangedFile: Sendable, Codable, Equatable {
  public let path: String
  public let oldPath: String?
  public let status: GitFileStatus
  public let stagedState: GitFileChangeState
  public let unstagedState: GitFileChangeState
  public let bucket: GitStatusBucket
  public let conflict: GitFileConflict?
  public let additions: Int?
  public let deletions: Int?

  public var partiallyStaged: Bool {
    bucket == .partiallyStaged
  }

  public init(
    path: String,
    oldPath: String? = nil,
    status: GitFileStatus = .modified,
    stagedState: GitFileChangeState = .none,
    unstagedState: GitFileChangeState = .modified,
    bucket: GitStatusBucket = .unstaged,
    conflict: GitFileConflict? = nil,
    additions: Int? = nil,
    deletions: Int? = nil
  ) {
    self.path = path
    self.oldPath = oldPath
    self.status = status
    self.stagedState = stagedState
    self.unstagedState = unstagedState
    self.bucket = bucket
    self.conflict = conflict
    self.additions = additions
    self.deletions = deletions
  }
}

public struct GitBranchSnapshot: Sendable, Codable, Equatable {
  public let latestCommit: GitHistoryEntry?
  public let currentName: String?
  public let upstreamName: String?
  public let upstreamRemoteName: GitRemoteName?
  public let upstreamRemoteFullRef: GitFullRef?
  public let upstreamTrackingFullRef: GitFullRef?
  public let upstreamTrackingObjectID: GitObjectID?
  public let aheadCount: Int
  public let behindCount: Int
  public let isDetached: Bool
  public let detachedHeadOID: String?

  public init(
    currentName: String? = nil,
    upstreamName: String? = nil,
    upstreamRemoteName: GitRemoteName? = nil,
    upstreamRemoteFullRef: GitFullRef? = nil,
    upstreamTrackingFullRef: GitFullRef? = nil,
    upstreamTrackingObjectID: GitObjectID? = nil,
    aheadCount: Int = 0,
    behindCount: Int = 0,
    isDetached: Bool = false,
    detachedHeadOID: String? = nil,
    latestCommit: GitHistoryEntry? = nil
  ) {
    self.latestCommit = latestCommit
    self.currentName = currentName
    self.upstreamName = upstreamName
    self.upstreamRemoteName = upstreamRemoteName
    self.upstreamRemoteFullRef = upstreamRemoteFullRef
    self.upstreamTrackingFullRef = upstreamTrackingFullRef
    self.upstreamTrackingObjectID = upstreamTrackingObjectID
    self.aheadCount = aheadCount
    self.behindCount = behindCount
    self.isDetached = isDetached
    self.detachedHeadOID = detachedHeadOID
  }
}

public struct GitWorkingTreeSnapshot: Sendable, Codable, Equatable {
  public let statusBuckets: [GitStatusBucket]
  public let changedFiles: [GitChangedFile]
  public let isTruncated: Bool

  public var hasChanges: Bool {
    !statusBuckets.isEmpty || !changedFiles.isEmpty
  }

  public var hasStagedChanges: Bool {
    statusBuckets.contains(.staged)
      || statusBuckets.contains(.partiallyStaged)
      || changedFiles.contains { $0.stagedState != .none || $0.partiallyStaged }
  }

  public var hasUnstagedChanges: Bool {
    statusBuckets.contains(.unstaged)
      || statusBuckets.contains(.partiallyStaged)
      || changedFiles.contains(where: \.hasUnstagedChanges)
  }

  public var hasUntrackedChanges: Bool {
    statusBuckets.contains(.untracked)
      || changedFiles.contains { $0.status == .untracked || $0.unstagedState == .untracked }
  }

  public var hasConflicts: Bool {
    statusBuckets.contains(.conflicted)
      || changedFiles.contains {
        $0.status == .conflicted || $0.stagedState == .conflicted
          || $0.unstagedState == .conflicted || $0.conflict != nil
      }
  }

  public var hasTrackedStagedChanges: Bool {
    statusBuckets.contains(.staged)
      || statusBuckets.contains(.partiallyStaged)
      || changedFiles.contains {
        $0.stagedState != .none
          && $0.stagedState != .untracked
          && $0.stagedState != .ignored
          && $0.stagedState != .conflicted
      }
  }

  public var hasTrackedUnstagedChanges: Bool {
    statusBuckets.contains(.unstaged)
      || statusBuckets.contains(.partiallyStaged)
      || changedFiles.contains {
        $0.unstagedState != .none
          && $0.unstagedState != .untracked
          && $0.unstagedState != .ignored
          && $0.unstagedState != .conflicted
      }
  }

  public var hasRenamedOrDeletedChanges: Bool {
    statusBuckets.contains(.renamed)
      || statusBuckets.contains(.deleted)
      || changedFiles.contains {
        $0.status == .renamed
          || $0.status == .deleted
          || $0.stagedState == .renamed
          || $0.stagedState == .deleted
          || $0.unstagedState == .renamed
          || $0.unstagedState == .deleted
      }
  }

  public var isDirtyForStashMutation: Bool {
    hasConflicts
      || hasTrackedStagedChanges
      || hasTrackedUnstagedChanges
      || hasRenamedOrDeletedChanges
      || hasUntrackedChanges
  }

  public init(
    statusBuckets: [GitStatusBucket] = [], changedFiles: [GitChangedFile] = [],
    isTruncated: Bool = false
  ) {
    self.statusBuckets = statusBuckets
    self.changedFiles = changedFiles
    self.isTruncated = isTruncated
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    statusBuckets = try container.decode([GitStatusBucket].self, forKey: .statusBuckets)
    changedFiles = try container.decode([GitChangedFile].self, forKey: .changedFiles)
    isTruncated = try container.decodeIfPresent(Bool.self, forKey: .isTruncated) ?? false
  }
}

public struct GitHistoryEntry: Sendable, Codable, Equatable {
  public let objectID: GitObjectID
  public let parents: [String]
  public let shortHash: String?
  public let authorName: String
  public let authorEmail: String?
  public let authoredAt: Date?
  public let subject: String
  public let body: String?

  public var hash: String { objectID.rawValue }
  public var commitHash: String { objectID.rawValue }
  public var summary: String { subject }
  public var committedAt: Date? { authoredAt }

  public init(
    objectID: GitObjectID,
    parents: [String] = [],
    shortHash: String? = nil,
    authorName: String,
    authorEmail: String? = nil,
    authoredAt: Date? = nil,
    subject: String,
    body: String? = nil
  ) {
    self.objectID = objectID
    self.parents = parents
    self.shortHash = shortHash
    self.authorName = authorName
    self.authorEmail = authorEmail
    self.authoredAt = authoredAt
    self.subject = subject
    self.body = body
  }

}

public struct GitStashEntry: Sendable, Codable, Equatable {
  public let ref: String
  public let index: Int
  public let objectID: GitObjectID
  public let subject: String
  public let branchName: String?
  public let createdAt: Date?

  public var identifier: String { ref }
  public var message: String { subject }
  public var hash: String { objectID.rawValue }

  public init(
    ref: String,
    index: Int,
    objectID: GitObjectID,
    subject: String,
    branchName: String? = nil,
    createdAt: Date? = nil
  ) {
    self.ref = ref
    self.index = index
    self.objectID = objectID
    self.subject = subject
    self.branchName = branchName
    self.createdAt = createdAt
  }
}

public struct GitCacheFreshness: Sendable, Codable, Equatable {
  public let updatedAt: Date
  public let staleAfter: TimeInterval

  public init(updatedAt: Date, staleAfter: TimeInterval) {
    self.updatedAt = updatedAt
    self.staleAfter = staleAfter
  }

  public func isStale(at date: Date) -> Bool {
    date.timeIntervalSince(updatedAt) > staleAfter
  }
}

public struct GitPendingOperation: Sendable, Codable, Equatable {
  public let id: GitOperationID
  public let family: GitOperationFamily
  public let requestID: GitRequestID?
  public let repositoryID: GitRepositoryID?
  public let repoRoot: String?
  public let startedAt: Date?
  public let retrySuitability: GitRetrySuitability

  public init(
    id: GitOperationID,
    family: GitOperationFamily,
    requestID: GitRequestID? = nil,
    repoRoot: String? = nil,
    repositoryID: GitRepositoryID? = nil,
    startedAt: Date? = nil,
    retrySuitability: GitRetrySuitability = .retryable
  ) {
    self.id = id
    self.family = family
    self.requestID = requestID
    self.repositoryID = repositoryID ?? repoRoot.map { GitRepositoryID(root: $0) }
    self.repoRoot = self.repositoryID?.root
    self.startedAt = startedAt
    self.retrySuitability = retrySuitability
  }

  private enum CodingKeys: String, CodingKey {
    case id, family, requestID, repoRoot, repositoryID, startedAt, retrySuitability
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      id: try values.decode(GitOperationID.self, forKey: .id),
      family: try values.decode(GitOperationFamily.self, forKey: .family),
      requestID: try values.decodeIfPresent(GitRequestID.self, forKey: .requestID),
      repoRoot: try values.decodeIfPresent(String.self, forKey: .repoRoot),
      repositoryID: try values.decodeIfPresent(GitRepositoryID.self, forKey: .repositoryID),
      startedAt: try values.decodeIfPresent(Date.self, forKey: .startedAt),
      retrySuitability: try values.decode(GitRetrySuitability.self, forKey: .retrySuitability)
    )
  }
}

public struct GitRepositoryAvailability: Sendable, Codable, Equatable {
  public let state: GitRepositoryAvailabilityState
  public let reason: GitAvailabilityReason?

  public init(state: GitRepositoryAvailabilityState, reason: GitAvailabilityReason? = nil) {
    self.state = state
    self.reason = reason
  }
}

public struct GitRepositorySnapshot: Sendable, Codable, Equatable {
  /// `recentHistory` holds at most this many commits from HEAD.
  public static let recentHistoryLimit = 50

  public let repositoryID: GitRepositoryID
  public let displayName: String
  public let branch: GitBranchSnapshot
  public let branches: [GitBranchEntry]
  public let configuredRemoteNames: [GitRemoteName]
  public let workingTree: GitWorkingTreeSnapshot
  public let recentHistory: [GitHistoryEntry]
  public let stashes: [GitStashEntry]
  public let availability: GitRepositoryAvailability
  public let cacheFreshness: GitCacheFreshness?
  public let pendingOperations: [GitPendingOperation]

  public init(
    repositoryID: GitRepositoryID,
    displayName: String,
    branch: GitBranchSnapshot = GitBranchSnapshot(),
    branches: [GitBranchEntry] = [],
    configuredRemoteNames: [GitRemoteName] = [],
    workingTree: GitWorkingTreeSnapshot = GitWorkingTreeSnapshot(),
    recentHistory: [GitHistoryEntry] = [],
    stashes: [GitStashEntry] = [],
    availability: GitRepositoryAvailability = GitRepositoryAvailability(state: .unavailable),
    cacheFreshness: GitCacheFreshness? = nil,
    pendingOperations: [GitPendingOperation] = []
  ) {
    self.repositoryID = repositoryID
    self.displayName = displayName
    self.branch = branch
    self.branches = branches
    self.configuredRemoteNames = configuredRemoteNames
    self.workingTree = workingTree
    self.recentHistory = recentHistory
    self.stashes = stashes
    self.availability = availability
    self.cacheFreshness = cacheFreshness
    self.pendingOperations = pendingOperations
  }
}

public struct GitContractError: Error, Sendable, Codable, Equatable {
  public static let maxMessageLength = 240

  public let code: GitErrorCode
  public let repoRoot: String?
  public let originalPath: String?
  public let operationFamily: GitOperationFamily?
  public let diagnosticCode: String
  public let retrySuitability: GitRetrySuitability
  public let message: String
  public let redactedCommandSummary: String?

  public init(
    code: GitErrorCode,
    repoRoot: String? = nil,
    originalPath: String? = nil,
    operationFamily: GitOperationFamily? = nil,
    diagnosticCode: String,
    retrySuitability: GitRetrySuitability,
    message: String,
    redactedCommandSummary: String? = nil
  ) {
    self.code = code
    self.repoRoot = repoRoot
    self.originalPath = originalPath
    self.operationFamily = operationFamily
    self.diagnosticCode = diagnosticCode
    self.retrySuitability = retrySuitability
    self.message = String(message.prefix(Self.maxMessageLength))
    self.redactedCommandSummary = redactedCommandSummary
  }
}

extension GitAvailabilityReason {
  public var focusedRepoUnavailableReason: GitFocusedRepoUnavailableReason {
    switch self {
    case .gitUnavailable:
      .gitUnavailable
    case .pathNotAbsolute:
      .pathNotAbsolute
    case .pathMissing:
      .pathMissing
    case .notARepository:
      .notARepository
    case .repoUnavailable, .operationBusy:
      .repoUnavailable
    case .remoteGitUnavailable:
      .remoteGitUnavailable
    }
  }
}

extension GitErrorCode {
  public var focusedRepoUnavailableReason: GitFocusedRepoUnavailableReason {
    switch self {
    case .gitUnavailable:
      .gitUnavailable
    case .pathNotAbsolute:
      .pathNotAbsolute
    case .pathMissing:
      .pathMissing
    case .notARepository:
      .notARepository
    case .repoUnavailable, .commandFailed, .parseFailed, .timeout, .cancelled, .operationBusy:
      .repoUnavailable
    case .staleResult:
      .staleResult
    case .remoteGitUnavailable:
      .remoteGitUnavailable
    }
  }
}

extension GitContractError: LocalizedError {
  public var errorDescription: String? { message }
}

extension GitContractError {
  public var focusedRepoUnavailableReason: GitFocusedRepoUnavailableReason {
    if operationFamily == .refresh && code.isGenericRefreshFailure {
      return .refreshFailed
    }
    return code.focusedRepoUnavailableReason
  }

  public var focusedRepoUnavailableReasonForRefreshContext: GitFocusedRepoUnavailableReason {
    if code.isGenericRefreshFailure && operationFamily.isRefreshReadFamily {
      return .refreshFailed
    }
    return focusedRepoUnavailableReason
  }
}

extension GitErrorCode {
  fileprivate var isGenericRefreshFailure: Bool {
    switch self {
    case .repoUnavailable, .commandFailed, .parseFailed, .timeout, .cancelled:
      true
    case .gitUnavailable, .pathNotAbsolute, .pathMissing, .notARepository, .staleResult,
      .remoteGitUnavailable, .operationBusy:
      false
    }
  }
}

extension Optional where Wrapped == GitOperationFamily {
  fileprivate var isRefreshReadFamily: Bool {
    switch self {
    case .some(.refresh), .some(.status), .some(.history), .some(.stash), .none:
      true
    case .some(.diff), .some(.stage), .some(.unstage), .some(.discard), .some(.commit),
      .some(.branch), .some(.remote), .some(.resolve):
      false
    }
  }
}
