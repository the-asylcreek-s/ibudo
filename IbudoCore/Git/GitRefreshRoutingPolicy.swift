import Foundation

public struct GitRepositoryRefreshEffect: Sendable, Equatable, Hashable {
  public static let none = Self()

  public let repositorySlices: Set<GitRepositoryRefreshSlice>
  public let materializedSliceCandidates: Set<GitRepositoryRefreshSlice>
  public let invalidatedSlices: Set<GitRepositoryRefreshSlice>
  public let invalidatesActiveDiffs: Bool
  public let operationIDs: Set<GitOperationID>
  public let operationFamilies: Set<GitOperationFamily>
  public let triggers: Set<GitRepositoryRefreshTrigger>
  public let eventCount: Int
  public let requestCount: Int
  /// The working tree files a watcher named. Read it through `diffContentPaths`.
  public let changedPaths: GitChangedPaths

  public init(
    repositorySlices: Set<GitRepositoryRefreshSlice> = [],
    materializedSliceCandidates: Set<GitRepositoryRefreshSlice> = [],
    invalidatedSlices: Set<GitRepositoryRefreshSlice> = [],
    invalidatesActiveDiffs: Bool = false,
    operationIDs: Set<GitOperationID> = [],
    operationFamilies: Set<GitOperationFamily> = [],
    triggers: Set<GitRepositoryRefreshTrigger> = [],
    eventCount: Int = 0,
    requestCount: Int = 0,
    changedPaths: GitChangedPaths = .all
  ) {
    self.repositorySlices = repositorySlices
    self.materializedSliceCandidates = materializedSliceCandidates
    self.invalidatedSlices = invalidatedSlices
    self.invalidatesActiveDiffs = invalidatesActiveDiffs
    self.operationIDs = operationIDs
    self.operationFamilies = operationFamilies
    self.triggers = triggers
    self.eventCount = eventCount
    self.requestCount = requestCount
    self.changedPaths = changedPaths
  }

  /// The files whose diffs a refresh must re-read: only a watcher's named files are scoped. Polls,
  /// manual and mutation refreshes, and context changes re-read everything.
  public var diffContentPaths: GitChangedPaths {
    triggers == [.watcher] ? changedPaths : .all
  }

  /// What this effect says about working tree files: an effect that does not refresh the working
  /// tree changed none.
  private var workingTreePaths: GitChangedPaths {
    repositorySlices.contains(.workingTree) ? changedPaths : .paths([])
  }

  public func requestedSlices(
    materializedSlices: Set<GitRepositoryRefreshSlice>
  ) -> Set<GitRepositoryRefreshSlice> {
    repositorySlices.union(materializedSliceCandidates.intersection(materializedSlices))
  }

  public func union(_ other: Self) -> Self {
    Self(
      repositorySlices: repositorySlices.union(other.repositorySlices),
      materializedSliceCandidates: materializedSliceCandidates.union(
        other.materializedSliceCandidates),
      invalidatedSlices: invalidatedSlices.union(other.invalidatedSlices),
      invalidatesActiveDiffs: invalidatesActiveDiffs || other.invalidatesActiveDiffs,
      operationIDs: operationIDs.union(other.operationIDs),
      operationFamilies: operationFamilies.union(other.operationFamilies),
      triggers: triggers.union(other.triggers),
      eventCount: eventCount + other.eventCount,
      requestCount: requestCount + other.requestCount,
      changedPaths: workingTreePaths.union(other.workingTreePaths)
    )
  }
}

public enum GitRefreshRoutingPolicy {
  public static func effect(for signal: GitRepositoryWatchSignal) -> GitRepositoryRefreshEffect {
    switch signal {
    case .worktreeContent(_, let paths):
      watcherEffect(
        repositorySlices: [.workingTree], invalidatesActiveDiffs: true, changedPaths: paths)
    case .indexReplacement:
      watcherEffect(repositorySlices: [.workingTree], invalidatesActiveDiffs: true)
    case .headReplacement, .refsChanged:
      watcherEffect(
        repositorySlices: [.branch, .workingTree],
        materializedSliceCandidates: [.history],
        invalidatedSlices: [.history],
        invalidatesActiveDiffs: true
      )
    case .configChanged:
      watcherEffect(repositorySlices: [.branch, .workingTree], invalidatesActiveDiffs: true)
    case .packedRefsChanged:
      watcherEffect(
        repositorySlices: [.branch, .workingTree],
        materializedSliceCandidates: [.history, .stash],
        invalidatedSlices: [.history, .stash],
        invalidatesActiveDiffs: true
      )
    case .stashRefChanged:
      watcherEffect(
        materializedSliceCandidates: [.stash],
        invalidatedSlices: [.stash]
      )
    case .rootChanged, .droppedDetail, .unknown, .unclassifiable:
      watcherEffect(
        repositorySlices: [.branch, .workingTree],
        materializedSliceCandidates: [.history, .stash],
        invalidatedSlices: [.history, .stash],
        invalidatesActiveDiffs: true
      )
    case .streamFinished, .failure:
      .none
    }
  }

  public static func effect(
    for domains: Set<GitOperationRefreshDomain>,
    operationID: GitOperationID,
    operationFamily: GitOperationFamily? = nil
  ) -> GitRepositoryRefreshEffect {
    var repositorySlices: Set<GitRepositoryRefreshSlice> = []
    var materializedSliceCandidates: Set<GitRepositoryRefreshSlice> = []
    var invalidatedSlices: Set<GitRepositoryRefreshSlice> = []
    var invalidatesActiveDiffs = false

    if !domains.isDisjoint(with: [.branch, .status, .cache]) {
      repositorySlices.insert(.workingTree)
      invalidatesActiveDiffs = true
    }
    if domains.contains(.branch) || domains.contains(.cache) {
      repositorySlices.insert(.branch)
      materializedSliceCandidates.insert(.history)
      invalidatedSlices.insert(.history)
    }
    if domains.contains(.history) || domains.contains(.cache) {
      materializedSliceCandidates.insert(.history)
      invalidatedSlices.insert(.history)
    }
    if domains.contains(.stash) || domains.contains(.cache) {
      materializedSliceCandidates.insert(.stash)
      invalidatedSlices.insert(.stash)
    }

    return GitRepositoryRefreshEffect(
      repositorySlices: repositorySlices,
      materializedSliceCandidates: materializedSliceCandidates,
      invalidatedSlices: invalidatedSlices,
      invalidatesActiveDiffs: invalidatesActiveDiffs,
      operationIDs: [operationID],
      operationFamilies: operationFamily.map { [$0] } ?? [],
      triggers: [.mutation],
      requestCount: 1
    )
  }

  public static func manualFullRefreshEffect() -> GitRepositoryRefreshEffect {
    GitRepositoryRefreshEffect(
      repositorySlices: [.branch, .workingTree],
      materializedSliceCandidates: [.history, .stash],
      invalidatedSlices: [.history, .stash],
      invalidatesActiveDiffs: true,
      triggers: [.manual],
      requestCount: 1
    )
  }

  private static func watcherEffect(
    repositorySlices: Set<GitRepositoryRefreshSlice> = [],
    materializedSliceCandidates: Set<GitRepositoryRefreshSlice> = [],
    invalidatedSlices: Set<GitRepositoryRefreshSlice> = [],
    invalidatesActiveDiffs: Bool = false,
    changedPaths: GitChangedPaths = .all
  ) -> GitRepositoryRefreshEffect {
    GitRepositoryRefreshEffect(
      repositorySlices: repositorySlices,
      materializedSliceCandidates: materializedSliceCandidates,
      invalidatedSlices: invalidatedSlices,
      invalidatesActiveDiffs: invalidatesActiveDiffs,
      triggers: [.watcher],
      eventCount: 1,
      changedPaths: changedPaths
    )
  }
}
