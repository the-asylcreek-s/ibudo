import Foundation
import IbudoAppShell
import IbudoCore
import IbudoServices

extension GitFocusedRepoRuntimeStore {
  var sidebarDiffProvider: GitSidebarDiffProvider {
    GitSidebarDiffProvider(
      statistics: { [weak self] context, mode in
        guard let self else { throw CancellationError() }
        let bundle = try self.sidebarBundle(context)
        let result = try await bundle.changesDiff.acquireSidebarStatistics(self.sidebarRequest(context, mode: mode))
        guard try self.sidebarBundle(context) === bundle else { throw CancellationError() }
        return result
      },
      file: { [weak self] context, path, mode in
        guard let self else { throw CancellationError() }
        let bundle = try self.sidebarBundle(context)
        let result = try await bundle.changesDiff.acquireSidebarFile(self.sidebarRequest(context, mode: mode), path: path)
        guard try self.sidebarBundle(context) === bundle else { throw CancellationError() }
        return result
      })
  }

  private func sidebarBundle(_ context: GitFocusedRepoContext) throws -> GitRepositoryServiceBundle {
    guard let model = model(for: context.workspaceTabID), !model.isClosed, !model.isRetargeting,
      let current = model.state.resolvedContext,
      current.repositoryID == context.repositoryID,
      current.sourcePaneContentID == context.sourcePaneContentID,
      current.contextGeneration == context.contextGeneration,
      let bundle = model.executionBundle, bundle.repositoryID == context.repositoryID,
      executionRuntime?.isCurrent(bundle) != false
    else { throw CancellationError() }
    return bundle
  }

  private func sidebarRequest(_ context: GitFocusedRepoContext, mode: DiffLaneIdentity) -> GitChangesDiffRequest {
    GitChangesDiffRequest(repoRoot: context.repoRoot, repositoryID: context.repositoryID,
      paneContentID: context.sourcePaneContentID, requestID: GitRequestID(UUID().uuidString),
      documentID: "git-sidebar", generation: context.contextGeneration, sourceMode: mode == .staged ? .staged : .workingTree,
      workingTree: context.snapshot?.workingTree ?? GitWorkingTreeSnapshot(),
      statusIdentity: GitChangesStatusIdentity(context.requestID.rawValue))
  }
}
