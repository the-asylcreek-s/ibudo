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

  private static func showsProfileName(_ pane: PaneContentRecord) -> Bool {
    if pane.sshTerminalContext != nil || pane.filePreviewContext?.location.remote != nil
      || pane.browserContext?.sshLaunchIdentity != nil
    {
      return true
    }
    if case .ssh = pane.diffContext?.repositoryID.endpoint { return true }
    return false
  }

  static func refresh(
    in workspaceStore: WorkspaceStore, didUpdate: (WorkspaceTabID, PaneContentRecord) -> Void
  ) {
    for workspace in workspaceStore.workspaces {
      for tab in workspace.tabStore.tabs {
        // These badges prefer the current profile name. A renamed pane row can arrive before
        // the profile list has reloaded, so the badge is drawn again here.
        for pane in tab.paneContents where showsProfileName(pane) { didUpdate(tab.id, pane) }
      }
    }
  }
}
