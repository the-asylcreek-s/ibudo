import AppKit
import IbudoAppShell
import IbudoServices

/// After the merge itself, the sheet stays open with its step list while the owner's
/// cleanup and the refresh after it run. The user can close it at any point.
extension GitHubModalCoordinator {
  func beginMergeProgress(at click: Date) -> (@Sendable (GitHubMergeProgress) async -> Void)? {
    guard let formID = mergeRequest?.formID, let state = mergeStateForTesting else { return nil }
    state.beginProgress(at: click)
    return { [weak self] update in await self?.mergeProgressDidChange(update, formID: formID) }
  }

  /// Closes the sheet, unless a merge's cleanup is still running.
  func finishSucceededSubmission() {
    if let formID = mergeRequest?.formID { mergeFormValues.removeValue(forKey: formID) }
    guard let state = mergeStateForTesting, mergeRequest != nil, state.isFinished(.merge),
      state.hasPendingCleanup
    else { return finish(.succeeded) }
    submissionIsTerminal = true
    state.showMerged()
    setPending(false)
  }

  func afterMergeDismissal(formID: String, _ operation: @escaping () -> Void) {
    if mergeRequest?.formID == formID, isPresenting, mergeStateForTesting?.isMerged != true {
      mergeDidDismiss = operation
    } else {
      operation()
    }
  }

  /// Closes a sheet held open for cleanup once the refresh after it is done.
  func mergeCleanupDidFinish(formID: String) {
    guard mergeRequest?.formID == formID, let state = mergeStateForTesting, state.isMerged,
      state.resultDetails == nil
    else { return }
    state.finishStep(.refresh)
    finish(.succeeded)
  }

  func showMergeCleanupIssues(_ details: String) {
    let title = "Merge completed with cleanup issues"
    if isPresenting, let state = mergeStateForTesting, state.isMerged {
      state.showResult(title: title, details: details)
      return
    }
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = details
    if let window = sheetParentWindow ?? presentationWindow(origin: nil) {
      alert.beginSheetModal(for: window)
    } else {
      alert.runModal()
    }
  }

  private func mergeProgressDidChange(_ progress: GitHubMergeProgress, formID: String) {
    guard mergeRequest?.formID == formID, let state = mergeStateForTesting, progress.merged
    else { return }
    state.finishStep(.merge)
    for row in state.steps {
      guard case .cleanup(let step) = row.step else { continue }
      if progress.completed.contains(step) {
        state.finishStep(row.step)
      } else if progress.failed.contains(step) {
        state.finishStep(row.step, failed: true)
      }
    }
  }
}
