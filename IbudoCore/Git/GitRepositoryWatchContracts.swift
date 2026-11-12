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
  case invalidLocalPath(String)
  case repositoryMismatch
  case missingMutationOperationID
  case unexpectedOperationID
}

public enum GitRepositoryWatchSourceRole: String, Sendable, Equatable, Hashable, CaseIterable {
  case worktree
  case index
  case head
  case refs
  case packedRefs = "packed_refs"
  case stashRef = "stash_ref"
}

public struct GitRepositoryWatchSource: Sendable, Equatable, Hashable {
  public let path: String
  public let roles: Set<GitRepositoryWatchSourceRole>

  public init(path: String, roles: Set<GitRepositoryWatchSourceRole>) {
    self.path = path
    self.roles = roles
  }
}

public struct GitRepositoryWatchLayout: Sendable, Equatable, Hashable {
  public let repositoryID: GitRepositoryID
  public let worktreeRoot: String
  public let worktreeGitDirectory: String
  public let commonGitDirectory: String
  public let indexPath: String
  public let headPath: String
  public let refsDirectory: String
  public let packedRefsPath: String
  public let stashRefPath: String
  public let watchSources: [GitRepositoryWatchSource]

  public init(
    repositoryID: GitRepositoryID,
    worktreeRoot: String,
    worktreeGitDirectory: String,
    commonGitDirectory: String,
    indexPath: String,
    headPath: String,
    refsDirectory: String,
    packedRefsPath: String,
    stashRefPath: String
  ) throws {
    let worktreeRoot = try Self.validate(worktreeRoot)
    guard worktreeRoot == repositoryID.root else {
      throw GitRepositoryWatchContractError.repositoryMismatch
    }

    self.repositoryID = repositoryID
    self.worktreeRoot = repositoryID.root
    self.worktreeGitDirectory = try Self.validate(worktreeGitDirectory)
    self.commonGitDirectory = try Self.validate(commonGitDirectory)
    self.indexPath = try Self.validate(indexPath)
    self.headPath = try Self.validate(headPath)
    self.refsDirectory = try Self.validate(refsDirectory)
    self.packedRefsPath = try Self.validate(packedRefsPath)
    self.stashRefPath = try Self.validate(stashRefPath)
    watchSources = Self.makeWatchSources([
      (worktreeRoot, .worktree),
      (self.indexPath, .index),
      (self.headPath, .head),
      (self.refsDirectory, .refs),
      (self.packedRefsPath, .packedRefs),
      (self.stashRefPath, .stashRef),
    ])
  }

  private static func validate(_ path: String) throws -> String {
    do {
      return try FileTreePolicy.validateLocalAbsolutePath(path)
    } catch {
      throw GitRepositoryWatchContractError.invalidLocalPath(path)
    }
  }

  private static func makeWatchSources(
    _ entries: [(String, GitRepositoryWatchSourceRole)]
  ) -> [GitRepositoryWatchSource] {
    var rolesByPath: [String: Set<GitRepositoryWatchSourceRole>] = [:]
    var orderedPaths: [String] = []

    for (path, role) in entries {
      if rolesByPath[path] == nil {
        orderedPaths.append(path)
      }
      rolesByPath[path, default: []].insert(role)
    }

    return orderedPaths.map {
      GitRepositoryWatchSource(path: $0, roles: rolesByPath[$0] ?? [])
    }
  }
}

public enum GitWorktreeContentEvent: String, Sendable, Equatable, Hashable, CaseIterable {
  case created
  case changed
  case removed
  case renamed
}

public enum GitRepositoryWatchSignal: Sendable, Equatable, Hashable {
  case worktreeContent(GitWorktreeContentEvent)
  case indexReplacement
  case headReplacement
  case refsChanged
  case packedRefsChanged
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

public struct GitChangesPaneRefreshReceipt: Sendable, Equatable, Hashable {
  public let paneContentID: PaneContentID
  public let capturedRepositoryID: GitRepositoryID
  public let paneAcquisitionGeneration: Int
  public let activeSourceMode: ChangesPaneDiffMode
  public let capturedSourceIdentity: CapturedDiffSourceIdentity
  public let acceptedSlices: Set<GitRepositoryRefreshSlice>

  public init(
    paneContentID: PaneContentID,
    capturedRepositoryID: GitRepositoryID,
    paneAcquisitionGeneration: Int,
    activeSourceMode: ChangesPaneDiffMode
  ) {
    self.paneContentID = paneContentID
    self.capturedRepositoryID = capturedRepositoryID
    self.paneAcquisitionGeneration = paneAcquisitionGeneration
    self.activeSourceMode = activeSourceMode
    capturedSourceIdentity = .workingTree(activeSourceMode)
    acceptedSlices = [.workingTree]
  }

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
    if case .workingTree(let mode) = capturedSource {
      activeSourceMode = mode
    } else {
      activeSourceMode = .workingTree
    }
  }
}

public enum GitRefreshConsumerReceipt: Sendable, Equatable, Hashable {
  case sidebar(GitSidebarRefreshReceipt)
  case changesPane(GitChangesPaneRefreshReceipt)

  public var repositoryID: GitRepositoryID {
    switch self {
    case .sidebar(let receipt):
      receipt.repositoryID
    case .changesPane(let receipt):
      receipt.capturedRepositoryID
    }
  }
}

public enum GitRepositoryDemandSource: Sendable, Equatable, Hashable {
  case sidebar(GitSidebarRefreshReceipt)
  case changesPane(GitChangesPaneRefreshReceipt)

  public var repositoryID: GitRepositoryID {
    switch self {
    case .sidebar(let receipt):
      receipt.repositoryID
    case .changesPane(let receipt):
      receipt.capturedRepositoryID
    }
  }
}

public struct GitRepositoryDemand: Sendable, Equatable, Hashable {
  public let id: GitRepositoryDemandID
  public let repositoryID: GitRepositoryID
  public let source: GitRepositoryDemandSource

  public init(
    id: GitRepositoryDemandID,
    repositoryID: GitRepositoryID,
    source: GitRepositoryDemandSource
  ) throws {
    guard source.repositoryID == repositoryID else {
      throw GitRepositoryWatchContractError.repositoryMismatch
    }
    self.id = id
    self.repositoryID = repositoryID
    self.source = source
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

extension GitRepositoryWatchLayout {
  fileprivate static func validateRepositoryRoot(_ path: String) throws -> String {
    try validate(path)
  }
}
