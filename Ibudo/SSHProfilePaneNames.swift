import Foundation
import IbudoCore
import IbudoPaneRuntime

@MainActor
enum SSHProfilePaneNames {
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
    in workspaceStore: WorkspaceStore, didUpdate: (WorkspaceTabID, PaneContentRecord) -> Void
  ) {
    for workspace in workspaceStore.workspaces {
      for tab in workspace.tabStore.tabs {
        for pane in tab.paneContents {
          if let context = pane.diffContext, case .ssh = context.repositoryID.endpoint {
            didUpdate(tab.id, pane)
          }
        }
      }
    }
  }
}
