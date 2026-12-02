import Foundation
import IbudoCore

extension ChangesPaneRuntimeModel {
  /// A commit pane takes no shared refreshes, so it reads its scope menu's commits itself, through
  /// the same execution as its captured diff (local, SSH or forwarded). It reads once on load and
  /// again on manual refresh or, after a failure, when execution startup finishes.
  func loadScopeHistory() {
    guard case .commit = context.capturedSource, !isClosed, scopeHistoryTask == nil else { return }
    if scopeHistory == nil || scopeHistory?.phase == .failed { scopeHistory = .loading }
    let read = dependencies.readRecentHistory
    let repoRoot = context.repoRoot
    scopeHistoryTask = Task { @MainActor [weak self] in
      let result: GitDiffScopeHistory
      do {
        result = GitDiffScopeHistory(
          entries: try await read(repoRoot, GitRequestID(UUID().uuidString)), phase: .loaded)
      } catch {
        result = .unavailable
      }
      guard let self, !Task.isCancelled, !self.isClosed else { return }
      self.scopeHistoryTask = nil
      // A failed retry keeps commits that were already listed.
      if result.phase == .loaded || self.scopeHistory?.phase != .loaded { self.scopeHistory = result }
    }
  }
}
