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

  /// The last read got an answer or failed, as opposed to never started, interrupted or cached.
  public var hasEndedRead: Bool {
    refreshState == .failedRetainingData || refreshState == .accepted && source == .runtime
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

  /// Drops the answer of a read in flight and keeps the value.
  func interrupted() -> Self {
    Self(
      value: value, generation: generation + 1, freshness: freshness,
      refreshState: refreshState == .pending ? .idle : refreshState, lastError: lastError,
      source: source)
  }

  /// Keeps the value on screen but lets nothing treat it as read: it needs a new read.
  func outdated() -> Self {
    Self(value: value, generation: generation + 1, source: source)
  }

  /// Also forgets that it was ever read, because the next read asks about something else.
  func unread() -> Self {
    Self(value: value, generation: generation + 1)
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
  /// When GitHub first reported each pull request's merge state as unknown. Reading the same
  /// state again keeps the time, so it cannot keep a pull request unsettled forever.
  private(set) var mergeStateUnknownSince: [GitHubPullRequestID: Date] = [:]

  public var selectedFilter: GitHubPullRequestFilter { selectedList.filter }

  /// How long a freshly pushed head without checks, or an unknown merge state, keeps being
  /// re-read: GitHub may not have registered the check runs or worked out the state yet.
  public static let freshHeadWindow: TimeInterval = 120

  var heldHeads: [GitHubPullRequestID: Set<GitObjectID>] {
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

  /// The current branch's pull request and the selected list; the list wins where both hold one.
  var shownPullRequests: [GitHubPullRequestSummary] {
    let summaries = (current.value.flatMap { $0 }.map { [$0] } ?? [])
      + (lists[selectedList]?.value ?? [])
    return Array(summaries.reduce(into: [:]) { $0[$1.id] = $1 }.values)
  }

  func ofHeldHeads(
    _ checks: [GitHubPullRequestID: GitHubCheckSummary]
  ) -> [GitHubPullRequestID: GitHubCheckSummary] {
    let held = heldHeads
    return checks.filter { id, value in
      value.headObjectID.map { held[id]?.contains($0) == true } ?? false
    }
  }

  /// The checks of the summary's own head; lists read at different times can hold other heads.
  public func checks(for summary: GitHubPullRequestSummary) -> GitHubCheckSummary? {
    checks[summary.id]?.value.flatMap { $0.headObjectID == summary.headObjectID ? $0 : nil }
  }

  /// The same repository under a new binding: what is held stays, and reads in flight are dropped.
  /// `nil` for another repository, which must not see any of it.
  func rebound(to binding: GitHubRepositoryBinding) -> Self? {
    guard binding.repositoryID == self.binding.repositoryID else { return nil }
    // A look reads the list and then its checks; cut off in either, the next look reads both.
    let interruptsChecks = checks.values.contains { $0.refreshState == .pending }
    return Self(
      binding: binding, selectedList: selectedList,
      // Shown until it is read again, but it authorises nothing under the new binding.
      metadata: GitHubProjection(value: metadata.value, source: .cache(.stale)),
      current: current.unread(),
      lists: lists.mapValues { interruptsChecks ? $0.outdated() : $0.interrupted() },
      checks: checks.mapValues { $0.interrupted() }, headsSeenAt: headsSeenAt,
      mergeStateUnknownSince: mergeStateUnknownSince)
  }

  /// Notes heads that are new to a pull request, or new with a pull request that appeared after a
  /// projection's first load (its checks register moments later), and drops checks whose head no
  /// projection holds any more so they are never shown against another commit.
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
      if mismatched {
        reconciled.checks[id] = GitHubProjection(generation: check.generation + 1)
      } else if headChanged, check.refreshState == .failedRetainingData {
        // The failure was the old head's; the new head still needs its first read.
        reconciled.checks[id] = check.outdated()
      }
    }
    reconciled.mergeStateUnknownSince = reconciled.checks
      .filter { $0.value.value?.mergeState == .unknown }
      .reduce(into: [:]) { $0[$1.key] = mergeStateUnknownSince[$1.key] ?? now }
    return reconciled
  }

  /// Shown open pull requests whose checks or merge state can still change by themselves.
  public func unsettledPullRequestIDs(now: Date) -> Set<GitHubPullRequestID> {
    func isRecent(_ since: Date?) -> Bool {
      since.map { now.timeIntervalSince($0) < Self.freshHeadWindow } ?? false
    }
    return Set(
      shownPullRequests.filter { summary in
        guard summary.state == .open else { return false }
        guard let value = checks(for: summary) else {
          return checks[summary.id]?.lastError?.canPassByItself ?? true
        }
        return value.hasPending
          || value.overallStatus == .noChecks && isRecent(headsSeenAt[summary.headObjectID])
          || isRecent(mergeStateUnknownSince[summary.id])
      }.map(\.id))
  }
}
