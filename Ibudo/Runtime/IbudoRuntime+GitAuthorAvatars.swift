import IbudoAppShell
import IbudoCore
import IbudoServices

extension IbudoRuntime {
  var gitAuthorAvatarProvider: GitAuthorAvatarProvider {
    GitAuthorAvatarProvider { [weak self] context, sources in
      guard let self else { return [:] }
      let backend = await self.gitHubBackendProvider(context.repositoryID)
      return await self.gitAuthorAvatarService.images(
        repository: context.repositoryID, sources: sources, backend: backend)
    }
  }
}
