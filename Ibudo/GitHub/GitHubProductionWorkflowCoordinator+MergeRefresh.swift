import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore

extension GitHubProductionWorkflowCoordinator {
  struct MergeRefreshTiming {
    var tick: Duration
    /// While a blocker can clear by itself, such as running checks.
    var waiting: Duration
    /// While blocked on something a person must do, such as an approving review.
    var blocked: Duration
  }

  static var mergeRefreshTimingForTesting: MergeRefreshTiming?

  /// Re-reads GitHub while the merge sheet is open and idle: when the app becomes active, on ↻,
  /// when the list behind it finds a newer version of the pull request, which the click would
  /// refuse, and on a timer while something blocks the merge. A ready sheet is not polled, since
  /// the click re-checks everything anyway.
  func keepMergeSheetFresh(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMergePresentationInvocation,
    formID: String, context: ActionContextSnapshot
  ) async {
    let timing =
      Self.mergeRefreshTimingForTesting
      ?? MergeRefreshTiming(tick: .milliseconds(250), waiting: .seconds(10), blocked: .seconds(30))
    let activation = NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.modalCoordinator.openMergeState(formID: formID)?.refreshRequested = true
      }
    }
    defer { NotificationCenter.default.removeObserver(activation) }
    var waited = Duration.zero
    var followed: GitHubPullRequestSummary?
    while !Task.isCancelled {
      do { try await Task.sleep(for: timing.tick) } catch { return }
      waited += timing.tick
      guard let state = modalCoordinator.openMergeState(formID: formID) else { return }
      guard !state.isLoading, !state.isPending, state.steps.isEmpty, state.resultDetails == nil
      else { continue }
      if let loaded = mergeSessions[formID]?.summary,
        let shown = workflowProvider()?.shownPullRequest(targetID: invocation.targetID),
        shown != loaded, shown != followed
      {
        // Once per version, so a read that fails is not repeated on every tick.
        followed = shown
        state.refreshRequested = true
      }
      let blockers = state.presentation.blockers
      let interval: Duration? =
        if state.isTerminal || blockers.isEmpty {
          nil
        } else if blockers.contains(where: \.isWaiting) {
          timing.waiting
        } else {
          timing.blocked
        }
      guard state.refreshRequested || interval.map({ waited >= $0 }) == true else { continue }
      state.refreshRequested = false
      waited = .zero
      state.isRefreshing = true
      await refreshMergePresentation(invocation, formID: formID, context: context, isRefresh: true)
      modalCoordinator.openMergeState(formID: formID)?.isRefreshing = false
    }
  }
}
