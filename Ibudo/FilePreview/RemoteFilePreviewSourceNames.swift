import Foundation
import IbudoCore
import IbudoPaneRuntime

@MainActor
enum RemoteFilePreviewSourceNames {
  typealias ProfileReader = @Sendable (UUID) throws -> SSHProfileReadResult?

  static func resolve(_ location: RemoteFileLocation, readProfile: ProfileReader)
    -> RemoteFileLocation
  {
    guard case .profile(let profileID, _, _) = location.launchIdentity,
      case .valid(let profile) = try? readProfile(profileID)
    else { return location }
    var named = location
    named.sourceName = profile.displayName
    return named
  }

  static func refresh(
    in workspaceStore: WorkspaceStore, readProfile: ProfileReader,
    didUpdate: (WorkspaceTabID, PaneContentRecord) -> Void
  ) {
    for workspace in workspaceStore.workspaces {
      for tab in workspace.tabStore.tabs {
        for pane in tab.paneContents {
          guard var context = pane.filePreviewContext, let location = context.location.remote else {
            continue
          }
          let named = resolve(location, readProfile: readProfile)
          guard named.sourceName != location.sourceName else { continue }
          context.location = .remote(named)
          var updated = pane
          updated.filePreviewContext = context
          _ = workspace.tabStore.replacePaneContent(pane.id, with: updated, in: tab.id)
          didUpdate(tab.id, updated)
        }
      }
    }
  }
}
