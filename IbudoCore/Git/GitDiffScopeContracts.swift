import Foundation

/// One row of the scope menu's Commits submenu.
public struct GitDiffScopeCommit: Sendable, Equatable, Identifiable {
  public let objectID: GitObjectID
  /// The subject, shortened to `subjectLimit` characters for the menu.
  public let subject: String
  public let relativeTime: String?

  public static let subjectLimit = 60

  public var id: GitObjectID { objectID }

  public init(_ entry: GitHistoryEntry, now: Date) {
    objectID = entry.objectID
    subject = entry.subject.count > Self.subjectLimit
      ? entry.subject.prefix(Self.subjectLimit - 1).trimmingCharacters(in: .whitespaces) + "…" : entry.subject
    relativeTime = entry.authoredAt.map { GitDiffScope.relativeTime($0, now: now) }
  }
}

public enum GitDiffScopeCommits: Sendable, Equatable {
  case loading
  case unavailable
  case loaded([GitDiffScopeCommit], isTruncated: Bool)

  /// Recent commits on HEAD, read by the repository's history slice (`git log --max-count`).
  /// Cached commits stay listed while the slice reloads or after a failed refresh.
  public init(
    history: [GitHistoryEntry], phase: GitDiffScopeHistoryPhase,
    limit: Int = GitRepositorySnapshot.recentHistoryLimit, now: Date = .now
  ) {
    if history.isEmpty, phase != .loaded {
      self = phase == .failed ? .unavailable : .loading
      return
    }
    self = .loaded(
      history.map { GitDiffScopeCommit($0, now: now) },
      isTruncated: history.count >= limit)
  }

  public var commits: [GitDiffScopeCommit] {
    if case .loaded(let commits, _) = self { return commits }
    return []
  }

  /// The disabled row that ends (or replaces) the list.
  public var statusTitle: String? {
    switch self {
    case .loading: "Loading commits…"
    case .unavailable: "Commits unavailable"
    case .loaded(let commits, _) where commits.isEmpty: "No commits"
    case .loaded(let commits, true): "Showing latest \(commits.count) commits"
    case .loaded: nil
    }
  }
}

/// What the Commits submenu is built from. Rows are built when the menu opens, so relative
/// times are current.
public struct GitDiffScopeHistory: Sendable, Equatable {
  public let entries: [GitHistoryEntry]
  public let phase: GitDiffScopeHistoryPhase

  public static let loading = GitDiffScopeHistory(entries: [], phase: .loading)
  public static let unavailable = GitDiffScopeHistory(entries: [], phase: .failed)

  public init(entries: [GitHistoryEntry], phase: GitDiffScopeHistoryPhase) {
    self.entries = entries
    self.phase = phase
  }

  public func commits(now: Date = .now) -> GitDiffScopeCommits {
    GitDiffScopeCommits(history: entries, phase: phase, now: now)
  }
}

/// Where the history slice is, independent of whether it holds commits.
public enum GitDiffScopeHistoryPhase: Sendable, Equatable {
  /// Not read yet, or the first read is running.
  case loading
  /// Read at least once.
  case loaded
  /// The last read failed and none succeeded before.
  case failed

  public init(hasSuccessfulValue: Bool, isFailed: Bool) {
    self = hasSuccessfulValue ? .loaded : isFailed ? .failed : .loading
  }
}

/// What a scope can ever do. A toolbar action the scope can never perform is hidden;
/// one that is only unavailable right now is shown disabled.
public struct GitDiffScopeCapabilities: Sendable, Equatable {
  /// Staging, reverting and the row and hunk actions that change the working tree or index.
  public let mutatesWorkingTree: Bool
  /// Whether the scope's content can change, so Refresh is meaningful.
  public let canRefresh: Bool

  public init(mutatesWorkingTree: Bool, canRefresh: Bool) {
    self.mutatesWorkingTree = mutatesWorkingTree
    self.canRefresh = canRefresh
  }
}

extension CapturedDiffSource {
  public var scopeCapabilities: GitDiffScopeCapabilities {
    switch self {
    case .uncommitted: GitDiffScopeCapabilities(mutatesWorkingTree: true, canRefresh: true)
    // A commit is immutable.
    case .commit: GitDiffScopeCapabilities(mutatesWorkingTree: false, canRefresh: false)
    // Stash panes kept Refresh before scopes existed; a dropped stash is detected on refresh.
    case .stash: GitDiffScopeCapabilities(mutatesWorkingTree: false, canRefresh: true)
    // Refresh re-resolves Automatic and the merge base and re-reads uncommitted work.
    case .branch: GitDiffScopeCapabilities(mutatesWorkingTree: false, canRefresh: true)
    }
  }
}

public enum GitDiffScope {
  public static func shortSHA(_ objectID: GitObjectID) -> String {
    String(objectID.rawValue.prefix(7))
  }

  /// "Uncommitted (n)" for the working tree, "abc1234 (n)" for a commit and "Branch (n)" for the
  /// branch diff, where n is the number of changed files; the count is left off while it is unknown
  /// (a captured diff still loading).
  public static func buttonTitle(
    for source: CapturedDiffSource, uncommittedCount: Int?, capturedFileCount: Int? = nil
  ) -> String {
    func counted(_ title: String, _ count: Int?) -> String { count.map { "\(title) (\($0))" } ?? title }
    return switch source {
    case .uncommitted: counted("Uncommitted", uncommittedCount)
    case .commit(let objectID): counted(shortSHA(objectID), capturedFileCount)
    case .stash(let ref, _): ref
    case .branch: counted("Branch", capturedFileCount)
    }
  }

  /// Compact relative time, e.g. "3h ago".
  public static func relativeTime(_ date: Date, now: Date) -> String {
    let age = age(date, now: now)
    return age == "now" ? "just now" : "\(age) ago"
  }

  /// `relativeTime` without the "ago", e.g. "3h".
  public static func age(_ date: Date, now: Date) -> String {
    let seconds = max(0, Int(now.timeIntervalSince(date)))
    let minute = 60, hour = 3_600, day = 86_400
    switch seconds {
    case ..<minute: return "now"
    case ..<hour: return "\(seconds / minute)m"
    case ..<day: return "\(seconds / hour)h"
    case ..<(7 * day): return "\(seconds / day)d"
    case ..<(30 * day): return "\(seconds / (7 * day))w"
    case ..<(365 * day): return "\(seconds / (30 * day))mo"
    default: return "\(seconds / (365 * day))y"
    }
  }
}
