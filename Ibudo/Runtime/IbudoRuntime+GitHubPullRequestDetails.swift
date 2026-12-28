import Foundation
import IbudoAppShell
import IbudoCore
import IbudoServices

extension IbudoRuntime {
  var gitPullRequestDetailProvider: GitPullRequestDetailProvider {
    GitPullRequestDetailProvider(
      load: { [weak self] repositoryID, id in
        guard let self else { return nil }
        return await self.pullRequestStatusDetail(
          id, in: repositoryID, executor: self.gitHubHTTPExecutor)
      },
      openCheckLink: { [weak self] url, workspaceTabID in
        self?.openCheckLink(url, workspaceTabID: workspaceTabID)
      })
  }

  func pullRequestStatusDetail(
    _ id: GitHubPullRequestID, in repositoryID: GitRepositoryID,
    executor: any GitHubHTTPExecuting
  ) async -> GitHubPullRequestStatusDetail? {
    let backend: GitHubRemoteBackend?
    switch await gitHubReadRoute(for: repositoryID) {
    case .local(let local): backend = local
    case .forwarded(let forwarded, _): backend = forwarded
    case .unavailable: return nil
    }
    return await GitHubEnvironmentScope.withRepository(
      repositoryID, backend: backend, fresh: true, leasePurpose: .read
    ) {
      try? await GitHubService(executor: executor).pullRequestStatusDetail(id)
    }
  }

  /// Opens on this Mac, also for a forwarded workspace.
  private func openCheckLink(_ url: URL, workspaceTabID: WorkspaceTabID) {
    switch workspaceServices {
    case .local:
      _ = gitHubWorkflowCoordinator.openCheckLink(url, workspaceTabID: workspaceTabID)
    case .forwarded(let graph):
      guard remoteServers.isCurrent(graph) else { return }
      graph.git?.github?.openCheckLink(url, workspaceTabID: workspaceTabID)
    case .unavailable:
      return
    }
  }
}
