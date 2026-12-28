import Foundation
import IbudoCommands
import IbudoCore
import SwiftUI

/// What the popover on a row's bars needs from the app, routed to whoever owns the repository.
public struct GitPullRequestDetailProvider: Sendable {
  /// `nil` when the read fails or nobody can make it.
  public var load:
    @MainActor @Sendable (GitRepositoryID, GitHubPullRequestID) async
      -> GitHubPullRequestStatusDetail?
  public var openCheckLink: @MainActor @Sendable (URL, WorkspaceTabID) -> Void

  public init(
    load:
      @escaping @MainActor @Sendable (GitRepositoryID, GitHubPullRequestID) async
      -> GitHubPullRequestStatusDetail?,
    openCheckLink: @escaping @MainActor @Sendable (URL, WorkspaceTabID) -> Void
  ) {
    self.load = load
    self.openCheckLink = openCheckLink
  }

  public static let unavailable = Self(load: { _, _ in nil }, openCheckLink: { _, _ in })
}

extension EnvironmentValues {
  @Entry public var gitPullRequestDetailProvider = GitPullRequestDetailProvider.unavailable
}

/// The popover's tabs, one for each bar and in the bars' order.
enum GitPanelPullRequestTab: CaseIterable, Sendable {
  case checks
  case review
  case merge

  var title: String {
    switch self {
    case .checks: "Checks"
    case .review: "Review"
    case .merge: "Merge"
    }
  }
}

enum GitPanelPullRequestLine: Equatable, Sendable {
  /// `awaitsLink` while the link of a failed check is being read.
  case check(
    name: String, outcome: GitHubCheck.Outcome, note: String?, url: URL?, awaitsLink: Bool = false)
  /// The checks that need nothing; `isEverything` when there are no others.
  case rest(String, isEverything: Bool)
  case message(String, detail: String? = nil, action: ActionID? = nil)
  case person(
    name: String, avatarURL: URL?, verdict: String, requestsChanges: Bool = false,
    age: String? = nil, body: String? = nil)
  case loading(String)
}

/// One tab of the popover. The row decides every state; `answer` adds links, times and texts.
struct GitPanelPullRequestPage: Equatable, Sendable {
  let lines: [GitPanelPullRequestLine]
  var footer: String?

  init(
    _ tab: GitPanelPullRequestTab, row: GitPanelPullRequestRow,
    answer: GitHubPullRequestStatusDetail?, isLoading: Bool = false, now: Date = .now
  ) {
    switch tab {
    case .checks:
      // A push can leave an answer about the commit before it.
      let answered = answer.flatMap {
        $0.checks.headObjectID == row.summary.headObjectID ? $0.checks : nil
      }
      lines = Self.checks(
        row.checks ?? answered, answer: answered, isLoading: isLoading, now: now)
    case .review:
      // Reviews outlive a push, so the held answer still counts here.
      lines = Self.review(
        row.summary, answer: answer, isLoading: isLoading && answer == nil, now: now)
      let comments = answer?.commentCount ?? 0
      if comments > 0 { footer = comments == 1 ? "1 comment" : "\(comments) comments" }
    case .merge:
      lines = [Self.merge(row, isLoading: isLoading)]
    }
  }

  private static func checks(
    _ checks: GitHubCheckSummary?, answer: GitHubCheckSummary?, isLoading: Bool, now: Date
  ) -> [GitPanelPullRequestLine] {
    guard let checks else {
      return [isLoading ? .loading("Loading checks…") : .message("Checks not loaded yet")]
    }
    let counts = checks.counts
    let attention = counts.fail + counts.cancelled + counts.pending + counts.unknown
    let passed = counts.pass
    let skipped = counts.skipping
    guard attention + passed + skipped > 0 else { return [.message("No checks")] }
    var lines = linked(checks.attentionChecks, with: answer?.attentionChecks ?? []).map { check in
      let note: String? =
        switch check.outcome {
        case .failed: nil
        case .cancelled: "cancelled"
        case .running:
          check.startedAt.map { "running \(GitDiffScope.age($0, now: now))" } ?? "running"
        }
      return GitPanelPullRequestLine.check(
        name: check.name, outcome: check.outcome, note: note,
        url: check.outcome == .failed ? check.url : nil,
        awaitsLink: check.outcome == .failed && check.url == nil && isLoading)
    }
    let rest: String? =
      if skipped > 0 {
        passed > 0 ? "\(passed) passed, \(skipped) skipped" : "\(skipped) skipped"
      } else if passed == 0 {
        nil
      } else if attention > 0 {
        passed == 1 ? "1 other passed" : "\(passed) others passed"
      } else {
        passed == 1 ? "1 passed" : "All \(passed) passed"
      }
    if let rest { lines.append(.rest(rest, isEverything: attention == 0)) }
    return lines
  }

  /// The row's checks with the answer's links and start times, matched by name. Workflows can
  /// share a name, so each answered check is used once.
  private static func linked(
    _ checks: [GitHubCheck], with answer: [GitHubCheck]
  ) -> [GitHubCheck] {
    var unused = answer
    return checks.map { check in
      guard
        let index = unused.firstIndex(where: {
          $0.name == check.name && $0.outcome == check.outcome
        }) ?? unused.firstIndex(where: { $0.name == check.name })
      else { return check }
      let match = unused.remove(at: index)
      return GitHubCheck(
        name: check.name, outcome: check.outcome,
        startedAt: match.startedAt ?? check.startedAt, url: match.url ?? check.url)
    }
  }

  private static func review(
    _ summary: GitHubPullRequestSummary, answer: GitHubPullRequestStatusDetail?, isLoading: Bool,
    now: Date
  ) -> [GitPanelPullRequestLine] {
    let reviews = (answer?.reviews ?? summary.reviews).filter { $0.outcome != .dismissed }
    let requested = answer?.requestedReviewers ?? []
    let isEmpty = reviews.isEmpty && requested.isEmpty
    var lines: [GitPanelPullRequestLine] = []
    if summary.isDraft {
      // Only the answer knows that nobody was asked.
      lines.append(
        .message(
          "Still a draft", detail: answer != nil && isEmpty ? "No review asked for yet" : nil))
    } else if isEmpty, !isLoading {
      lines.append(
        .message(
          "No approvals yet",
          detail: summary.reviewDecision == .reviewRequired
            ? "\(summary.baseRefName) needs an approval" : nil))
    }
    lines += reviews.map { review in
      .person(
        // GitHub's own name for a deleted account.
        name: review.author?.login ?? "ghost", avatarURL: review.author?.avatarURL,
        verdict: review.outcome == .approved ? "approved" : "asked for changes",
        requestsChanges: review.outcome == .changesRequested,
        age: review.submittedAt.map { GitDiffScope.age($0, now: now) }, body: review.body)
    }
    lines += requested.map { reviewer in
      let author: GitHubAuthor? = if case .user(let user) = reviewer { user } else { nil }
      let name =
        switch reviewer {
        case .user(let user): user.login
        case .team(let team): team
        case .unnamed: "Someone"
        }
      return .person(name: name, avatarURL: author?.avatarURL, verdict: "waiting for a review")
    }
    if isLoading { lines.append(.loading("Loading reviews…")) }
    return lines
  }

  private static func merge(
    _ row: GitPanelPullRequestRow, isLoading: Bool
  ) -> GitPanelPullRequestLine {
    let base = row.summary.baseRefName
    let blockers = row.blockers ?? [.checkingMergeability]
    func offered(_ action: ActionID) -> ActionID? {
      row.actionIDs.contains(action) ? action : nil
    }
    if row.summary.isDraft || blockers.contains(.draft) {
      return .message("Still a draft", detail: "Mark it ready on GitHub first")
    }
    if blockers.isEmpty {
      return .message(
        "Nothing in the way", detail: "\(row.branchTitle) into \(base)",
        action: offered("github.open_merge_pull_request_modal"))
    }
    if blockers.contains(.conflicts) {
      return .message(
        "Conflicts with \(base)",
        detail: row.isCurrent ? "Fix them in this checkout" : "Check it out here to fix them",
        action: offered("github.checkout_pull_request"))
    }
    if blockers.contains(.checkingMergeability) {
      // The merge status comes with the checks.
      guard row.checks != nil else {
        return isLoading ? .loading("Loading merge status…") : .message("Merge status not loaded yet")
      }
      return .message("GitHub is checking for conflicts")
    }
    if blockers.contains(.behind) {
      return .message("Behind \(base)", detail: "Update the branch first")
    }
    let waits: [String] = blockers.compactMap { blocker in
      switch blocker {
      case .checksRunning, .checksFailing: "checks"
      case .reviewRequired: "the review"
      case .changesRequested: "the requested changes"
      case .draft, .conflicts, .checkingMergeability, .behind, .blockedByRules: nil
      }
    }
    // The policy lists checks after the review; they read first.
    let ordered = waits.filter { $0 == "checks" } + waits.filter { $0 != "checks" }
    guard !ordered.isEmpty else { return .message("Blocked by \(base)'s rules") }
    return .message(
      "No conflicts with \(base)",
      detail: "Waiting for \(ordered.joined(separator: " and "))")
  }
}

extension GitPanelPullRequestRow {
  /// What the list knows of the status; a change means the held answer is old.
  struct StatusFacts: Equatable {
    let checks: GitHubCheckSummary?
    let reviews: [GitHubReview]
  }

  var statusFacts: StatusFacts { StatusFacts(checks: checks, reviews: summary.reviews) }

  /// Whether `answer` shows that GitHub has moved on from what the row holds.
  func isOutOfDate(comparedWith answer: GitHubPullRequestStatusDetail) -> Bool {
    let head = answer.checks.headObjectID
    let mergeState = answer.checks.mergeState
    return checks?.counts != answer.checks.counts
      || (head != nil && head != summary.headObjectID)
      // GitHub works the merge state out late, so an unknown one says nothing.
      || (mergeState != nil && mergeState != .unknown && mergeState != checks?.mergeState)
      || summary.reviews.verdicts != answer.reviews.verdicts
  }
}

extension GitHubReview {
  /// Who decided what, without the time and text that only the status detail has.
  var verdict: String { "\(author?.login ?? "") \(outcome.rawValue)" }
}

extension [GitHubReview] {
  var verdicts: [String] { map(\.verdict).sorted() }
}
