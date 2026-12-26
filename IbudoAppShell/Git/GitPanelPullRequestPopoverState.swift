import AppKit
import IbudoCore
import SwiftUI

/// The status details a panel holds, shown at once and read again on every look.
@MainActor
@Observable
final class GitPanelPullRequestDetails {
  private struct Answer: Equatable {
    let detail: GitHubPullRequestStatusDetail
    /// The row's reviews when the answer was asked for.
    let reviews: [GitHubReview]
  }

  private struct Read {
    var facts: GitPanelPullRequestRow.StatusFacts?
    var startedAt = Date.distantPast
    var number = 0
  }

  private var answers: [GitHubPullRequestID: Answer] = [:]
  private var unanswered: Set<GitHubPullRequestID> = []
  @ObservationIgnored private var reads: [GitHubPullRequestID: Read] = [:]

  /// True while a row without an answer about its commit is read. Later reads leave the answer
  /// that is shown alone.
  func isLoading(_ row: GitPanelPullRequestRow) -> Bool {
    guard !unanswered.contains(row.id) else { return false }
    guard let answer = answers[row.id] else { return true }
    let head = answer.detail.checks.headObjectID
    return head != nil && head != row.summary.headObjectID
  }

  /// Reviews that reached the row after the answer was read replace the answer's, which still
  /// knows more about the ones that did not change and who else was asked.
  func answer(for row: GitPanelPullRequestRow) -> GitHubPullRequestStatusDetail? {
    guard let answer = answers[row.id] else { return nil }
    let detail = answer.detail
    let reviews = row.summary.reviews
    guard reviews != answer.reviews, reviews.verdicts != detail.reviews.verdicts else {
      return detail
    }
    return GitHubPullRequestStatusDetail(
      checks: detail.checks,
      reviews: reviews.map { review in
        detail.reviews.first { $0.verdict == review.verdict } ?? review
      },
      requestedReviewers: detail.requestedReviewers.filter { reviewer in
        guard case .user(let user) = reviewer else { return true }
        // Someone who reviewed before can have been asked again.
        return !reviews.contains {
          $0.author?.login == user.login && !detail.reviews.verdicts.contains($0.verdict)
        }
      },
      commentCount: detail.commentCount)
  }

  /// True when this read brought an answer. A failed one keeps what is held.
  func read(
    _ row: GitPanelPullRequestRow, now: Date = .now,
    load: @escaping @MainActor () async -> GitHubPullRequestStatusDetail?
  ) async -> Bool {
    var read = reads[row.id] ?? Read()
    guard
      read.facts != row.statusFacts
        || now.timeIntervalSince(read.startedAt)
          >= GitPanelPullRequestsProjection.sharedLookInterval
    else { return false }
    read.facts = row.statusFacts
    read.startedAt = now
    read.number += 1
    reads[row.id] = read
    let number = read.number
    unanswered.remove(row.id)
    // Not a child of the caller: closing the popover must not cancel the read.
    let load = Task { await load() }
    let detail = await load.value
    guard reads[row.id]?.number == number else { return false }
    guard let detail else {
      unanswered.insert(row.id)
      return false
    }
    let answer = Answer(detail: detail, reviews: row.summary.reviews)
    // The whole panel reads the answers for its photos, so only a new one redraws it.
    if answers[row.id] != answer { answers[row.id] = answer }
    // The answer can be about a push that the row does not show yet.
    if isLoading(row) { unanswered.insert(row.id) }
    return true
  }

  /// Whether the answer that is held shows that GitHub has moved on from the row.
  func showsOutOfDate(_ row: GitPanelPullRequestRow) -> Bool {
    answers[row.id].map { row.isOutOfDate(comparedWith: $0.detail) } ?? false
  }
}

/// Which row's popover is open, on which tab, and what keeps it open.
@MainActor
@Observable
final class GitPanelPullRequestPopovers {
  struct Selection: Equatable {
    let id: GitHubPullRequestID
    var tab: GitPanelPullRequestTab
    var isPinned: Bool
  }

  private struct Bar: Equatable {
    let id: GitHubPullRequestID
    let tab: GitPanelPullRequestTab
  }

  let details = GitPanelPullRequestDetails()
  private(set) var selection: Selection? {
    // Every row reads this, and SwiftUI can redraw one before the new value is stored.
    didSet { withMutation(keyPath: \.selection) {} }
  }
  /// Stays the same while a popover is open, so a longer tab never moves it from under the pointer.
  @ObservationIgnored private(set) var arrowEdge = Edge.bottom
  @ObservationIgnored private var hoveredBar: Bar?
  @ObservationIgnored private var isCardHovered = false
  @ObservationIgnored private var pending: Task<Void, Never>?

  func pin(_ tab: GitPanelPullRequestTab, of id: GitHubPullRequestID) {
    pending?.cancel()
    // The keyboard can open this one while the pointer rests on another row's bar.
    if hoveredBar?.id != id { hoveredBar = nil }
    open(Selection(id: id, tab: tab, isPinned: true))
  }

  func select(_ tab: GitPanelPullRequestTab) {
    selection?.tab = tab
  }

  func hover(_ tab: GitPanelPullRequestTab, of id: GitHubPullRequestID, isInside: Bool) {
    // While one popover is pinned, hovering other rows does nothing.
    guard selection?.isPinned != true || selection?.id == id else { return }
    let bar = Bar(id: id, tab: tab)
    if isInside {
      hoveredBar = bar
    } else if hoveredBar == bar {
      hoveredBar = nil
    } else {
      // Another bar was entered before this one was left.
      return
    }
    settle()
  }

  func hoverCard(_ isInside: Bool) {
    isCardHovered = isInside
    settle()
  }

  /// The card left the screen, which says nothing about where the pointer went.
  func cardDisappeared() {
    isCardHovered = false
  }

  /// Closes the popover of `id`, or whichever is open.
  func close(_ id: GitHubPullRequestID? = nil) {
    if id == nil || hoveredBar?.id == id {
      hoveredBar = nil
      pending?.cancel()
    }
    guard id == nil || selection?.id == id else { return }
    pending?.cancel()
    isCardHovered = false
    selection = nil
  }

  private func open(_ new: Selection) {
    if new.id != selection?.id { arrowEdge = Self.edgeWithRoom() }
    selection = new
  }

  /// The pointer stands in for the bar, which it is on unless the keyboard opened the popover.
  private static func edgeWithRoom() -> Edge {
    let pointer = NSEvent.mouseLocation
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) else {
      return .bottom
    }
    let below = pointer.y - screen.visibleFrame.minY
    let above = screen.visibleFrame.maxY - pointer.y
    return below < IbudoTheme.scaled(340) && above > below ? .top : .bottom
  }

  private func settle() {
    pending?.cancel()
    if let hoveredBar {
      if selection?.id == hoveredBar.id { return select(hoveredBar.tab) }
      after(.milliseconds(180)) {
        $0.open(Selection(id: hoveredBar.id, tab: hoveredBar.tab, isPinned: false))
      }
    } else if !isCardHovered, selection?.isPinned == false {
      after(.milliseconds(260)) { $0.selection = nil }
    }
  }

  private func after(
    _ delay: Duration, _ change: @escaping @MainActor (GitPanelPullRequestPopovers) -> Void
  ) {
    pending = Task { [weak self] in
      do { try await Task.sleep(for: delay) } catch { return }
      if let self { change(self) }
    }
  }
}
