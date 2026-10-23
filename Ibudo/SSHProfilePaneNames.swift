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
    in workspaceStore: WorkspaceStore, readProfile: ProfileReader,
    didUpdate: (WorkspaceTabID, PaneContentRecord) -> Void
  ) {
    for workspace in workspaceStore.workspaces {
      for tab in workspace.tabStore.tabs {
        for pane in tab.paneContents {
          var updated = pane
          if var context = pane.filePreviewContext, let location = context.location.remote {
            let named = resolve(location, readProfile: readProfile)
            guard named.sourceName != location.sourceName else { continue }
            context.location = .remote(named)
            updated.filePreviewContext = context
          } else if var context = pane.sshTerminalContext {
            guard case .profile(let id, _, _) = context.launchIdentity,
              case .valid(let profile) = try? readProfile(id),
              context.resolvedDisplayLabel != profile.displayName
            else { continue }
            context.resolvedDisplayLabel = profile.displayName
            updated.sshTerminalContext = context
          } else if let context = pane.changesContext, case .ssh = context.repositoryID.endpoint {
            didUpdate(tab.id, pane)
            continue
          } else {
            continue
          }
          _ = workspace.tabStore.replacePaneContent(pane.id, with: updated, in: tab.id)
          didUpdate(tab.id, updated)
        }
      }
    }
  }
}
