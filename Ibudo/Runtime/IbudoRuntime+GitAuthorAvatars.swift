import IbudoAppShell
import IbudoCore
import IbudoServices

/// Who makes the Git panel's own GitHub reads for a repository.
enum GitHubReadRoute {
  case local(GitHubRemoteBackend?)
  case forwarded(GitHubRemoteBackend, GitAuthorAvatarService)
  /// Forwarded owner stale, offline, or without GitHub support: nothing is read, not even locally.
  case unavailable
}

extension IbudoRuntime {
  var gitAuthorAvatarProvider: GitAuthorAvatarProvider {
    GitAuthorAvatarProvider { [weak self] context, sources in
      guard let self else { return .empty }
      switch await self.gitHubReadRoute(for: context.repositoryID) {
      case .local(let local):
        return await self.gitAuthorAvatarService.images(
          repository: context.repositoryID, sources: sources, backend: local)
      case .forwarded(let forwarded, let service):
        return await service.images(
          repository: context.repositoryID, sources: sources, backend: forwarded)
      case .unavailable:
        return .empty
      }
    }
  }

  func gitHubReadRoute(for repositoryID: GitRepositoryID) async -> GitHubReadRoute {
    switch workspaceServices {
    case .local:
      return .local(await gitHubBackendProvider(repositoryID))
    case .forwarded(let graph):
      guard remoteServers.isCurrent(graph), let github = graph.git?.github,
        let backend = await github.readBackend(repositoryID)
      else { return .unavailable }
      return .forwarded(backend, github.avatarService)
    case .unavailable:
      return .unavailable
    }
  }
}
