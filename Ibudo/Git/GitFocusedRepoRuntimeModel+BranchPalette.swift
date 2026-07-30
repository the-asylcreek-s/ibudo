import Foundation
import IbudoCore
import IbudoServices

struct GitBranchPaletteValue: Equatable {
  var workspaceID: WorkspaceID?
  var workspaceTabID: WorkspaceTabID?
  var sourcePaneContentID: PaneContentID?
  var repositoryID: GitRepositoryID?
  var repoRoot: String?
  var contextGeneration: Int?
  var currentBranch: GitBranchSnapshot?
  var branches: [GitBranchEntry] = []
  var acceptedBranchValueAt: Date?
  var isMutationPending = false
}

@MainActor
extension GitFocusedRepoRuntimeModel {
  func invalidatePanelPresentation() {
    panelPresentationRevision += 1
    reconcileBranchPaletteRevision()
  }

  func reconcileBranchPaletteRevision() {
    let context = state.resolvedContext
    let acceptedModel: GitRepositoryStoreModel? =
      repositoryModel.flatMap { model in
        guard
          model.repoRoot == context?.repoRoot,
          model.branchRefresh.hasSuccessfulValue
        else {
          return nil
        }
        return model
      }
    let value = GitBranchPaletteValue(
      workspaceID: context?.workspaceID,
      workspaceTabID: context?.workspaceTabID,
      sourcePaneContentID: context?.sourcePaneContentID,
      repositoryID: context?.repositoryID,
      repoRoot: context?.repoRoot,
      contextGeneration: context?.contextGeneration,
      currentBranch: acceptedModel?.currentSnapshot.branch,
      branches: acceptedModel?.currentSnapshot.branches ?? [],
      acceptedBranchValueAt: acceptedModel?.branchRefresh.freshness.lastKnownGoodUpdatedAt,
      isMutationPending: branchOperationState.activeOperationID != nil
    )
    guard value != branchPaletteValue else { return }
    branchPaletteValue = value
    branchPaletteRevision += 1
  }
}
