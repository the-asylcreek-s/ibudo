import Foundation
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
  public private(set) var checks: [GitHubPullRequestID: GitHubProjection<GitHubCheckSummary>]
  /// When each held head was first seen on a pull request that was already known, or on one that
  /// appeared in a projection that had loaded before.
  public private(set) var headsSeenAt: [GitObjectID: Date] = [:]

  public var selectedFilter: GitHubPullRequestFilter { selectedList.filter }

  /// How long a freshly pushed head without checks keeps being re-read: GitHub may not have
  /// registered its check runs yet.
  public static let freshHeadWindow: TimeInterval = 120

  private var heldHeads: [GitHubPullRequestID: Set<GitObjectID>] {
    var heads: [GitHubPullRequestID: Set<GitObjectID>] = [:]
    let summaries = (current.value.flatMap { $0 }.map { [$0] } ?? [])
      + lists.values.flatMap { $0.value ?? [] }
    for summary in summaries { heads[summary.id, default: []].insert(summary.headObjectID) }
    return heads
  }

  /// Pull requests that appeared in the current branch or a list that had loaded before without
  /// them. A projection's first load holds every pull request, so none of them is new then. A
  /// projection's source outlives a mutation's invalidation, which empties its value.
  private func appearedPullRequests(
    after previous: GitHubRepositoryModel
  ) -> Set<GitHubPullRequestID> {
    var appeared: Set<GitHubPullRequestID> = []
    if previous.current.source != nil, let summary = current.value.flatMap({ $0 }) {
      appeared.insert(summary.id)
    }
    for (selection, list) in lists where previous.lists[selection]?.source != nil {
      appeared.formUnion((list.value ?? []).map(\.id))
    }
    return appeared
  }

  /// Notes heads that are new to a pull request, or new with a pull request that appeared after a
  /// projection's first load (its checks register moments later), and resets the checks of a pull
  /// request that gained a head so they are never shown against the new commit.
  func reconcilingChecks(after previous: GitHubRepositoryModel, now: Date) -> Self {
    let held = heldHeads
    let before = previous.heldHeads
    let appeared = appearedPullRequests(after: previous)
    let allHeads = Set(held.values.joined())
    var seen = headsSeenAt.filter { allHeads.contains($0.key) }
    for (id, heads) in held {
      let old = before[id] ?? (appeared.contains(id) ? [] : heads)
      for head in heads.subtracting(old) where seen[head] == nil { seen[head] = now }
    }
    var reconciled = self
    reconciled.headsSeenAt = seen
    for (id, check) in checks {
      guard let heads = held[id] else { continue }
      let headChanged = before[id].map { !heads.subtracting($0).isEmpty } ?? false
      let mismatched = check.value?.headObjectID.map { !heads.contains($0) } ?? false
      guard headChanged || mismatched else { continue }
      reconciled.checks[id] = GitHubProjection(generation: check.generation + 1)
    }
    return reconciled
  }

  /// Open pull requests whose newest head has no checks yet but was pushed moments ago.
  public func awaitingCheckIDs(now: Date) -> Set<GitHubPullRequestID> {
    Set(
      checks.compactMap { id, check in
        guard let value = check.value, value.overallStatus == .noChecks,
          let head = value.headObjectID, let seen = headsSeenAt[head],
          now.timeIntervalSince(seen) < Self.freshHeadWindow
        else { return nil }
        return id
      })
  }
}
