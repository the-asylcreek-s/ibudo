import AppKit
import IbudoCore
import SwiftUI

/// The status details a panel holds, shown at once and read again on every look.
@MainActor
@Observable
final class GitPanelPullRequestDetails {
  private struct RowVersion: Equatable {
    let head: GitObjectID
    let checks: GitHubCheckSummary?
    let reviews: [GitHubReview]
  }

  private struct Entry {
    var answer: GitHubPullRequestStatusDetail?
    /// The row's reviews when the answer was asked for.
    var reviews: [GitHubReview] = []
    var checks: GitHubCheckSummary?
    var readAt = Date.distantPast
    var readNumber = 0
    var caughtUp: RowVersion?
  }

  private var entries: [GitHubPullRequestID: Entry] = [:]

  /// Reviews that reached the row after the answer was read replace the answer's.
  func answer(for row: GitPanelPullRequestRow) -> GitHubPullRequestStatusDetail? {
    guard let entry = entries[row.id], let answer = entry.answer else { return nil }
    let reviews = row.summary.reviews
    guard reviews != entry.reviews, reviews.verdicts != answer.reviews.verdicts else {
      return answer
    }
    return GitHubPullRequestStatusDetail(
      checks: answer.checks, reviews: reviews, requestedReviewers: [],
      commentCount: answer.commentCount)
  }

  /// True when this read brought an answer. A failed one keeps what is held.
  func read(
    _ row: GitPanelPullRequestRow, now: Date = .now,
    load: @escaping @MainActor () async -> GitHubPullRequestStatusDetail?
  ) async -> Bool {
    var entry = entries[row.id] ?? Entry()
    guard
      entry.checks != row.checks
        || now.timeIntervalSince(entry.readAt) >= GitPanelPullRequestsProjection.sharedLookInterval
    else { return false }
    entry.checks = row.checks
    entry.readAt = now
    entry.readNumber += 1
    entries[row.id] = entry
    let number = entry.readNumber
    // Not a child of the caller: closing the popover must not cancel the read.
    let read = Task { await load() }
    guard let answer = await read.value, entries[row.id]?.readNumber == number else {
      return false
    }
    entries[row.id]?.answer = answer
    entries[row.id]?.reviews = row.summary.reviews
    return true
  }

  /// True the first time this version of the row is found to be out of date.
  func shouldCatchUp(_ row: GitPanelPullRequestRow) -> Bool {
    guard let answer = entries[row.id]?.answer, row.isOutOfDate(comparedWith: answer) else {
      return false
    }
    let version = RowVersion(
      head: row.summary.headObjectID, checks: row.checks, reviews: row.summary.reviews)
    guard entries[row.id]?.caughtUp != version else { return false }
    entries[row.id]?.caughtUp = version
    return true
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

  /// The pointer is on the bar that opens the popover.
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
