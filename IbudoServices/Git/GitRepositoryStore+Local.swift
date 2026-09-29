import Foundation
import IbudoCore

extension GitRepositoryStore {
  public func beginRefresh(
    repoRoot: String,
    slices: Set<GitRepositoryRefreshSlice> = Set(GitRepositoryRefreshSlice.allCases),
    operationID: GitOperationID? = nil,
    workspaceID: WorkspaceID? = nil,
    workspaceTabID: WorkspaceTabID? = nil,
    paneContentID: PaneContentID? = nil,
    panelMode: String? = nil,
    diffSource: String? = nil
  ) -> GitRefreshRequest {
    beginRefresh(
      repositoryID: GitRepositoryID(root: repoRoot), slices: slices, operationID: operationID,
      workspaceID: workspaceID, workspaceTabID: workspaceTabID, paneContentID: paneContentID,
      panelMode: panelMode, diffSource: diffSource)
  }

  public func model(for repoRoot: String) -> GitRepositoryStoreModel? {
    model(for: GitRepositoryID(root: repoRoot))
  }

  public func invalidate(slices: Set<GitRepositoryRefreshSlice>, repoRoot: String) {
    invalidate(slices: slices, repositoryID: GitRepositoryID(root: repoRoot))
  }

  public func materializedSlices(for repoRoot: String) -> Set<GitRepositoryRefreshSlice> {
    materializedSlices(for: GitRepositoryID(root: repoRoot))
  }

  func successfulSnapshotAfterSupersededRefresh(
    repoRoot: String, slice: GitRepositoryRefreshSlice, afterGeneration: Int
  ) async -> GitRepositorySnapshot? {
    await successfulSnapshotAfterSupersededRefresh(
      repositoryID: GitRepositoryID(root: repoRoot), slice: slice, afterGeneration: afterGeneration)
  }
}
