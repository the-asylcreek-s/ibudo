import Foundation
import IbudoCore

/// The folder the Files panel shows for the focused pane. Terminals keep their own working
/// directory logic, so they only report their kind.
public enum FocusedPaneFolder: Equatable, Sendable {
  case terminal
  case sshTerminal
  /// A preview of a file on an SSH host. The tree lists that host's root.
  case remotePreview(RemoteFileLocation)
  /// A folder on the owner's own disk, from a local preview or a local diff.
  case local(path: String, title: String, index: Int)
  /// A diff of a repository on an SSH host. The location is that repository's root, reached
  /// through the SSH pane the diff was opened from.
  case remoteDiff(RemoteFileLocation)
  /// Browser, captured panel, or no focused pane.
  case none

  private static let maximumTitleLength = 80

  public static func resolve(_ pane: PaneContentRecord?) -> Self {
    guard let pane else { return .none }
    switch pane.kind {
    case .terminal:
      return .terminal
    case .sshTerminal:
      return .sshTerminal
    case .filePreview:
      guard let location = pane.filePreviewContext?.location else { return .none }
      switch location {
      case .remote(let remote):
        return .remotePreview(remote)
      case .local(let local):
        return folder(local.rootPath ?? parentFolder(of: local.path), of: pane)
      }
    case .diff:
      guard let diff = pane.diffContext else { return .none }
      switch diff.repositoryID.endpoint {
      case .local: return folder(diff.repoRoot, of: pane)
      case .ssh(let launch):
        guard
          let location = try? RemoteFileLocation(
            sourcePaneContentID: diff.sourcePaneContentID, launchIdentity: launch,
            rootPath: diff.repoRoot, path: diff.repoRoot)
        else { return .none }
        return .remoteDiff(location)
      }
    case .browser, .capturedPanel:
      return .none
    }
  }

  /// Whether content read at `root` through the SSH pane `source` stays on screen while its
  /// connection is down: only with that pane, or a file or diff read through it, still focused.
  public static func holdsRemoteContent(
    focused: PaneContentRecord?, source: PaneContentRecord?,
    launch: SSHPaneLaunchIdentity, root: String
  ) -> Bool {
    guard let focused, let source, let context = source.sshTerminalContext,
      context.launchIdentity == launch, context.holdsRemoteContent
    else { return false }
    switch resolve(focused) {
    case .sshTerminal:
      return focused.id == source.id
    case .remotePreview(let location), .remoteDiff(let location):
      return location.sourcePaneContentID == source.id && location.launchIdentity == launch
        && SSHRemoteFilesRequest.pathsEqual(location.rootPath, root)
    case .terminal, .local, .none:
      return false
    }
  }

  private static func parentFolder(of path: String) -> String {
    (path as NSString).deletingLastPathComponent
  }

  private static func folder(_ path: String, of pane: PaneContentRecord) -> Self {
    guard path.hasPrefix("/") else { return .none }
    let title = pane.effectiveTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    return .local(path: path, title: String(title.prefix(maximumTitleLength)), index: pane.displayIndex)
  }
}
