import Foundation

public enum GitRemoteSyncContractError: Error, Sendable, Equatable {
  case emptyRemoteName
  case emptyFullRef
  case invalidFullRef
}

public struct GitRemoteName: Sendable, Codable, Equatable, Hashable {
  public let rawValue: String

  public init(_ rawValue: String) throws {
    guard !rawValue.isEmpty else {
      throw GitRemoteSyncContractError.emptyRemoteName
    }
    self.rawValue = rawValue
  }

  public init(from decoder: Decoder) throws {
    try self.init(decoder.singleValueContainer().decode(String.self))
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }
}

public struct GitFullRef: Sendable, Codable, Equatable, Hashable {
  public let rawValue: String

  public init(_ rawValue: String) throws {
    guard !rawValue.isEmpty else {
      throw GitRemoteSyncContractError.emptyFullRef
    }
    guard rawValue.hasPrefix("refs/") else {
      throw GitRemoteSyncContractError.invalidFullRef
    }
    self.rawValue = rawValue
  }

  public init(from decoder: Decoder) throws {
    try self.init(decoder.singleValueContainer().decode(String.self))
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }
}

public enum GitRemoteSyncAction: Sendable, Codable, Equatable, Hashable {
  case fetch(GitRemoteName)
  case fetchPrune(GitRemoteName)
  case fetchAll
  case pull
  case pullMerge
  case pullRebase
  case push
  case publish(GitRemoteName)
  /// Deletes `refs/heads/<x>` on the remote, only while it still points at the confirmed object.
  case deleteRemoteBranch(GitRemoteName, GitFullRef, GitObjectID)

  public var remoteName: GitRemoteName? {
    switch self {
    case .fetch(let remoteName), .fetchPrune(let remoteName), .publish(let remoteName),
      .deleteRemoteBranch(let remoteName, _, _):
      remoteName
    case .fetchAll, .pull, .pullMerge, .pullRebase, .push:
      nil
    }
  }

  public var isFetch: Bool {
    switch self {
    case .fetch, .fetchPrune, .fetchAll: true
    default: false
    }
  }

  public var isPull: Bool {
    switch self {
    case .pull, .pullMerge, .pullRebase: true
    default: false
    }
  }
}

public struct GitRemoteSyncExecutionContext: Sendable, Codable, Equatable, Hashable {
  public let workspaceID: WorkspaceID
  public let workspaceTabID: WorkspaceTabID
  public let sourcePaneContentID: PaneContentID
  public let contextGeneration: Int

  public init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    sourcePaneContentID: PaneContentID,
    contextGeneration: Int
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.sourcePaneContentID = sourcePaneContentID
    self.contextGeneration = contextGeneration
  }
}

public struct GitRemoteSyncUpstream: Sendable, Codable, Equatable, Hashable {
  public let remoteName: GitRemoteName
  public let remoteFullRef: GitFullRef
  public let remoteTrackingFullRef: GitFullRef?
  public let remoteTrackingObjectID: GitObjectID?

  public init(
    remoteName: GitRemoteName,
    remoteFullRef: GitFullRef,
    remoteTrackingFullRef: GitFullRef?,
    remoteTrackingObjectID: GitObjectID?
  ) {
    self.remoteName = remoteName
    self.remoteFullRef = remoteFullRef
    self.remoteTrackingFullRef = remoteTrackingFullRef
    self.remoteTrackingObjectID = remoteTrackingObjectID
  }

  public var hasTrackingAuthority: Bool {
    remoteTrackingFullRef != nil && remoteTrackingObjectID != nil
  }
}

public enum GitRemoteRefObservation: Sendable, Codable, Equatable, Hashable {
  case absent
  case object(GitObjectID)
}

public struct GitRemoteSyncAuthority: Sendable, Codable, Equatable {
  public let repositoryID: GitRepositoryID
  public let contextGeneration: Int
  public let localFullRef: GitFullRef?
  public let localObjectID: GitObjectID?
  public let configuredRemoteNames: [GitRemoteName]
  public let upstream: GitRemoteSyncUpstream?
  public let preCommandRemoteObservation: GitRemoteRefObservation?

  public init(
    repositoryID: GitRepositoryID,
    contextGeneration: Int,
    localFullRef: GitFullRef?,
    localObjectID: GitObjectID?,
    configuredRemoteNames: [GitRemoteName],
    upstream: GitRemoteSyncUpstream?,
    preCommandRemoteObservation: GitRemoteRefObservation?
  ) {
    self.repositoryID = repositoryID
    self.contextGeneration = contextGeneration
    self.localFullRef = localFullRef
    self.localObjectID = localObjectID
    self.configuredRemoteNames = configuredRemoteNames
    self.upstream = upstream
    self.preCommandRemoteObservation = preCommandRemoteObservation
  }
}

public enum GitRemoteSyncCommandStartDisposition: String, Sendable, Codable, Equatable, Hashable {
  case notStarted = "not_started"
  case possiblyDispatched = "possibly_dispatched"
  case started
}

public enum GitRemoteSyncNotAppliedReason: String, Sendable, Codable, Equatable, Hashable {
  case rejected
}

public enum GitRemoteSyncOutcome: Sendable, Codable, Equatable, Hashable {
  case succeeded
  case notApplied(GitRemoteSyncNotAppliedReason)
  case authenticationRequired
  case needsUserAction
  case cancelled
  case timedOut
  case stale
  case unresolved
}

public enum GitRemoteSyncPickerAction: String, Sendable, Codable, Equatable, Hashable {
  case fetch
  case publish
}

public struct GitRemoteSyncPendingOperation: Sendable, Codable, Equatable, Hashable {
  public let operationID: GitOperationID
  public let action: GitRemoteSyncAction

  public init(operationID: GitOperationID, action: GitRemoteSyncAction) {
    self.operationID = operationID
    self.action = action
  }
}

public enum GitRemoteSyncBlockedAction: String, Sendable, Codable, Equatable, Hashable {
  case push
  case publish
  case deleteRemoteBranch = "delete_remote_branch"
}

public struct GitRemoteSyncUnresolvedBlock: Sendable, Codable, Equatable, Hashable {
  public let repositoryID: GitRepositoryID
  public let remoteName: GitRemoteName
  public let action: GitRemoteSyncBlockedAction

  public init(
    repositoryID: GitRepositoryID,
    remoteName: GitRemoteName,
    action: GitRemoteSyncBlockedAction
  ) {
    self.repositoryID = repositoryID
    self.remoteName = remoteName
    self.action = action
  }
}

public struct GitRemoteSyncProjection: Sendable, Codable, Equatable {
  public let repositoryID: GitRepositoryID
  public let selectedPickerAction: GitRemoteSyncPickerAction?
  public let pending: GitRemoteSyncPendingOperation?
  public let lastInlineOutcome: GitRemoteSyncOutcome?
  public let lastInlineAction: GitRemoteSyncAction?
  public let lastInlineDiagnosticCode: String?
  public let lastInlineDiagnosticMessage: String?
  public let unresolvedBlock: GitRemoteSyncUnresolvedBlock?

  public init(
    repositoryID: GitRepositoryID,
    selectedPickerAction: GitRemoteSyncPickerAction? = nil,
    pending: GitRemoteSyncPendingOperation? = nil,
    lastInlineOutcome: GitRemoteSyncOutcome? = nil,
    lastInlineAction: GitRemoteSyncAction? = nil,
    lastInlineDiagnosticCode: String? = nil,
    lastInlineDiagnosticMessage: String? = nil,
    unresolvedBlock: GitRemoteSyncUnresolvedBlock? = nil
  ) {
    self.repositoryID = repositoryID
    self.selectedPickerAction = selectedPickerAction
    self.pending = pending
    self.lastInlineOutcome = lastInlineOutcome
    self.lastInlineAction = lastInlineAction
    self.lastInlineDiagnosticCode = lastInlineDiagnosticCode
    self.lastInlineDiagnosticMessage = lastInlineDiagnosticMessage.map {
      String($0.prefix(512))
    }
    self.unresolvedBlock = unresolvedBlock
  }
}
