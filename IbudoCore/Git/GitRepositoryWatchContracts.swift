import Foundation

public enum GitRepositoryRefreshSlice: String, Sendable, Codable, Equatable, Hashable, CaseIterable
{
  case branch
  case workingTree = "working_tree"
  case history
  case stash
}

public enum GitOperationRefreshDomain: String, Sendable, Codable, Equatable, Hashable, CaseIterable
{
  case branch
  case status
  case history
  case stash
  case cache
}

public enum GitRepositoryWatchContractError: Error, Sendable, Equatable {
  case repositoryMismatch
  case missingMutationOperationID
  case unexpectedOperationID
}

public enum GitWorktreeContentEvent: String, Sendable, Equatable, Hashable, CaseIterable {
  case created
  case changed
  case removed
  case renamed
}

public enum GitRepositoryWatchSignal: Sendable, Equatable, Hashable {
  case worktreeContent(GitWorktreeContentEvent, paths: GitChangedPaths = .all)
  case indexReplacement
  case headReplacement
  case refsChanged
  case packedRefsChanged
  case configChanged
  case stashRefChanged
  case rootChanged
  case droppedDetail
  case unknown
  case unclassifiable
  case streamFinished
  case failure(String)
}

public enum GitRepositoryRefreshTrigger: String, Sendable, Equatable, Hashable, CaseIterable {
  case context
  case discovery
  case watcher
  case manual
  case mutation
}

public struct GitRepositoryDemandID: Sendable, Equatable, Hashable, RawRepresentable {
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  public init(_ rawValue: String) {
    self.rawValue = rawValue
  }
}

public struct GitSidebarRefreshReceipt: Sendable, Equatable, Hashable {
  public let workspaceID: WorkspaceID
  public let workspaceTabID: WorkspaceTabID
  public let sourcePaneContentID: PaneContentID
  public let resolvedContextGeneration: Int
  public let terminalProviderGeneration: UInt64?
  public let repositoryID: GitRepositoryID
  public let repoRoot: String

  public init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    sourcePaneContentID: PaneContentID,
    resolvedContextGeneration: Int,
    terminalProviderGeneration: UInt64?,
    repositoryID: GitRepositoryID,
    repoRoot: String
  ) throws {
    guard repoRoot.hasPrefix("/"), !repoRoot.contains("\0"),
      GitRepositoryPath.lexicalRoot(repoRoot) == repositoryID.root
        || GitRepositoryPath.normalizedRoot(repoRoot, endpoint: repositoryID.endpoint)
          == repositoryID.root
    else {
      throw GitRepositoryWatchContractError.repositoryMismatch
    }
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.sourcePaneContentID = sourcePaneContentID
    self.resolvedContextGeneration = resolvedContextGeneration
    self.terminalProviderGeneration = terminalProviderGeneration
    self.repositoryID = repositoryID
    self.repoRoot = repositoryID.root
  }
}

public struct GitDiffPaneRefreshReceipt: Sendable, Equatable, Hashable {
  public let paneContentID: PaneContentID
  public let capturedRepositoryID: GitRepositoryID
  public let paneAcquisitionGeneration: Int
  public let capturedSourceIdentity: CapturedDiffSourceIdentity
  public let acceptedSlices: Set<GitRepositoryRefreshSlice>

  public init(
    paneContentID: PaneContentID,
    capturedRepositoryID: GitRepositoryID,
    paneAcquisitionGeneration: Int,
    capturedSource: CapturedDiffSource,
    acceptedSlices: Set<GitRepositoryRefreshSlice>? = nil
  ) {
    self.paneContentID = paneContentID
    self.capturedRepositoryID = capturedRepositoryID
    self.paneAcquisitionGeneration = paneAcquisitionGeneration
    capturedSourceIdentity = capturedSource.acquisitionIdentity
    self.acceptedSlices = acceptedSlices ?? capturedSource.requiredRefreshSlices
  }
}

public enum GitRefreshConsumerReceipt: Sendable, Equatable, Hashable {
  case sidebar(GitSidebarRefreshReceipt)
  case diffPane(GitDiffPaneRefreshReceipt)

  public var repositoryID: GitRepositoryID {
    switch self {
    case .sidebar(let receipt):
      receipt.repositoryID
    case .diffPane(let receipt):
      receipt.capturedRepositoryID
    }
  }
}

public enum GitRepositoryDemandSource: Sendable, Equatable, Hashable {
  case sidebar(GitSidebarRefreshReceipt)
  case diffPane(GitDiffPaneRefreshReceipt)

  public var repositoryID: GitRepositoryID {
    switch self {
    case .sidebar(let receipt):
      receipt.repositoryID
    case .diffPane(let receipt):
      receipt.capturedRepositoryID
    }
  }
}

/// What a `git.watch` covers. `metadata` leaves the working tree out, so build output and
/// dependency installs never wake it.
public enum GitRepositoryWatchScope: String, Sendable, Equatable, Hashable {
  case metadata
  case all
}

public struct GitRepositoryDemand: Sendable, Equatable, Hashable {
  public let id: GitRepositoryDemandID
  public let repositoryID: GitRepositoryID
  public let source: GitRepositoryDemandSource
  /// False keeps only branches, history, stash and remotes live; something on screen turns it on.
  public let needsWorkingTree: Bool

  public init(
    id: GitRepositoryDemandID,
    repositoryID: GitRepositoryID,
    source: GitRepositoryDemandSource,
    needsWorkingTree: Bool = true
  ) throws {
    guard source.repositoryID == repositoryID else {
      throw GitRepositoryWatchContractError.repositoryMismatch
    }
    self.id = id
    self.repositoryID = repositoryID
    self.source = source
    self.needsWorkingTree = needsWorkingTree
  }
}

public struct GitRepositoryRefreshAcquisitionIdentity: Sendable, Equatable, Hashable {
  public let repositoryID: GitRepositoryID
  public let generation: Int

  public init(repositoryID: GitRepositoryID, generation: Int) {
    self.repositoryID = repositoryID
    self.generation = generation
  }
}

public struct GitCoordinatedRefreshRequest: Sendable, Equatable, Hashable {
  public let acquisition: GitRepositoryRefreshAcquisitionIdentity
  public let trigger: GitRepositoryRefreshTrigger
  public let requestedSlices: Set<GitRepositoryRefreshSlice>
  public let invalidatesActiveDiffs: Bool
  public let operationID: GitOperationID?
  public let consumerReceipts: Set<GitRefreshConsumerReceipt>
  public let createdAt: Date

  public init(
    acquisition: GitRepositoryRefreshAcquisitionIdentity,
    trigger: GitRepositoryRefreshTrigger,
    requestedSlices: Set<GitRepositoryRefreshSlice>,
    invalidatesActiveDiffs: Bool,
    operationID: GitOperationID?,
    consumerReceipts: Set<GitRefreshConsumerReceipt>,
    createdAt: Date
  ) throws {
    if trigger == .mutation {
      guard operationID != nil else {
        throw GitRepositoryWatchContractError.missingMutationOperationID
      }
    } else if operationID != nil {
      throw GitRepositoryWatchContractError.unexpectedOperationID
    }
    guard consumerReceipts.allSatisfy({ $0.repositoryID == acquisition.repositoryID }) else {
      throw GitRepositoryWatchContractError.repositoryMismatch
    }
    self.acquisition = acquisition
    self.trigger = trigger
    self.requestedSlices = requestedSlices
    self.invalidatesActiveDiffs = invalidatesActiveDiffs
    self.operationID = operationID
    self.consumerReceipts = consumerReceipts
    self.createdAt = createdAt
  }
}
