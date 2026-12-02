import Foundation
import IbudoCore

extension ChangesPaneRuntimeModel {
  /// Commit and branch panes take no shared refreshes, so they read the scope menu's commits, through
  /// the same execution as its captured diff (local, SSH or forwarded). It reads once on load and
  /// again on manual refresh or, after a failure, when execution startup finishes.
  func loadScopeHistory() {
    switch context.capturedSource {
    case .commit, .branch: break
    case .uncommitted, .stash: return
    }
    guard !isClosed, scopeHistoryTask == nil else { return }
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
