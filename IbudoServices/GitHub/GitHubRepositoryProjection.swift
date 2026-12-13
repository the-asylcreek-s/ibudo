import IbudoCore

public enum GitHubProjectionSource: Equatable, Sendable {
  case runtime
  case cache(GitHubDataFreshness)

  fileprivate var freshness: GitHubDataFreshness {
    switch self {
    case .runtime: .fresh
    case .cache(let freshness): freshness
    }
  }
}

public struct GitHubRepositoryBinding: Equatable, Sendable {
  public let localRepositoryID: GitRepositoryID
  public let repositoryID: GitHubRepositoryID
  public let contextGeneration: Int

  public init(
    localRepositoryID: GitRepositoryID, repositoryID: GitHubRepositoryID,
    contextGeneration: Int
  ) throws {
    guard contextGeneration >= 0 else {
      throw GitHubContractValidationError.outOfRange("contextGeneration")
    }
    self.localRepositoryID = localRepositoryID
    self.repositoryID = repositoryID
    self.contextGeneration = contextGeneration
  }
}

public struct GitHubProjection<Value: Sendable>: Sendable {
  public let value: Value?
  public let generation: Int
  public let freshness: GitHubDataFreshness
  public let refreshState: GitHubRefreshState
  public let lastError: GitHubFailureClass?
  public let source: GitHubProjectionSource?

  public init(
    value: Value? = nil, generation: Int = 0, freshness: GitHubDataFreshness = .stale,
    refreshState: GitHubRefreshState = .idle, lastError: GitHubFailureClass? = nil,
    source: GitHubProjectionSource? = nil
  ) {
    self.value = value
    self.generation = generation
    self.freshness = freshness
    self.refreshState = refreshState
    self.lastError = lastError
    self.source = source
  }

  func beginning(refreshing: Bool = true) -> Self {
    Self(
      value: value, generation: generation + 1, freshness: freshness,
      refreshState: refreshing ? .pending : refreshState, lastError: lastError, source: source)
  }

  func pending() -> Self {
    Self(
      value: value, generation: generation, freshness: freshness,
      refreshState: .pending, lastError: lastError, source: source)
  }

  func accepting(_ value: Value, source: GitHubProjectionSource) -> Self {
    Self(
      value: value, generation: generation, freshness: source.freshness,
      refreshState: .accepted, lastError: nil, source: source)
  }

  /// A correction to the held data that leaves its freshness and refresh state as they were.
  func replacingValue(_ value: Value) -> Self {
    Self(
      value: value, generation: generation, freshness: freshness, refreshState: refreshState,
      lastError: lastError, source: source)
  }

  func failing(_ error: GitHubFailureClass) -> Self {
    Self(
      value: value, generation: generation, freshness: .stale,
      refreshState: .failedRetainingData, lastError: error, source: source)
  }
}

public struct GitHubRepositoryModel: Sendable {
  public let binding: GitHubRepositoryBinding
  public let selectedList: GitHubPullRequestListSelection
  public let metadata: GitHubProjection<GitHubRepositoryMetadata>
  public let current: GitHubProjection<GitHubPullRequestSummary?>
  public let lists: [GitHubPullRequestListSelection: GitHubProjection<[GitHubPullRequestSummary]>]
  public let checks: [GitHubPullRequestID: GitHubProjection<GitHubCheckSummary>]

  public var selectedFilter: GitHubPullRequestFilter { selectedList.filter }
}
