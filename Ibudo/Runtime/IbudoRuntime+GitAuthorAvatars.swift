import IbudoAppShell
import IbudoCore
import IbudoServices

enum GitAuthorAvatarRoute {
  case local(GitHubRemoteBackend?)
  case forwarded(GitHubRemoteBackend, GitAuthorAvatarService)
  /// Forwarded owner stale, offline, or without GitHub support: no avatars rather than a local fetch.
  case unavailable
}

extension IbudoRuntime {
  var gitAuthorAvatarProvider: GitAuthorAvatarProvider {
    GitAuthorAvatarProvider { [weak self] context, sources in
      guard let self else { return .empty }
      switch await self.gitAuthorAvatarRoute(for: context.repositoryID) {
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

  func gitAuthorAvatarRoute(for repositoryID: GitRepositoryID) async -> GitAuthorAvatarRoute {
    switch workspaceServices {
    case .local:
      return .local(await gitHubBackendProvider(repositoryID))
    case .forwarded(let graph):
      guard remoteServers.isCurrent(graph), let github = graph.git?.github,
        let backend = await github.avatarBackend(repositoryID)
      else { return .unavailable }
      return .forwarded(backend, github.avatarService)
    case .unavailable:
      return .unavailable
    }
  }
}
