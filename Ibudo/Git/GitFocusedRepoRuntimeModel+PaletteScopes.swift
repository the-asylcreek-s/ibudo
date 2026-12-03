import Foundation
import IbudoCore

/// What the palette's git scopes read from a model. A change re-searches the open palette.
struct GitFocusedRepoScopeData: Equatable {
  var revision = 0
  var isLoading = false
  /// True while the palette's Stash or Git history scope is open. Its rows are history targets.
  var historyPresented = false
  var remoteNames: [GitRemoteName] = []
}

@MainActor
extension GitFocusedRepoRuntimeModel {
  /// History and stash targets are valid in the History tab and while a palette scope shows them.
  var isHistoryPresented: Bool {
    selectedPanelTab == .history || scopeData.historyPresented
  }

  func noteScopeSourcesChanged(remotes: [GitRemoteName], targetsChanged: Bool) {
    guard targetsChanged || scopeData.remoteNames != remotes else { return }
    scopeData.remoteNames = remotes
    scopeData.revision += 1
  }

  func setHistoryPresentedByPalette(_ presented: Bool) {
    guard scopeData.historyPresented != presented else { return }
    scopeData.historyPresented = presented
  }

  /// Loads the history and stash slices the History tab would, without changing the visible tab.
  func loadHistoryForPalette() {
    let slices = historyRefreshSlices(repositoryModel)
    guard !slices.isEmpty, !scopeData.isLoading else { return }
    scopeData.isLoading = true
    Task { @MainActor [weak self] in
      _ = await self?.revalidateNativeSlices(slices)
      self?.scopeData.isLoading = false
    }
  }
}
