import IbudoCore
import IbudoServices

typealias FileTreeRuntimeLoader =
  @Sendable (LocalFileTreeListRequest) async -> LocalFileTreeListResult
typealias FileTreeRuntimeListingFailureObserver =
  @MainActor @Sendable (LocalFileTreeListResult) -> Void

struct FileTreeRuntimeTarget: Equatable, Sendable {
  var workspaceID: WorkspaceID
  var workspaceTabID: WorkspaceTabID
  var sourcePaneContentID: PaneContentID
  var sourcePaneTitle: String?
  var sourcePaneIndex: Int?
  var sourcePaneHasNvimContext = false
  var rootPath: String
  /// The shared resource revision; presentation updates do not retarget a directory.
  var providerGeneration: UInt64?
  var remoteContext: TerminalContextTarget?
  var launchIdentity: SSHPaneLaunchIdentity?

  func hasSameRetargetIdentity(as other: FileTreeRuntimeTarget) -> Bool {
    workspaceID == other.workspaceID
      && workspaceTabID == other.workspaceTabID
      && sourcePaneContentID == other.sourcePaneContentID
      && SSHRemoteFilesRequest.pathsEqual(rootPath, other.rootPath)
      && remoteContext == other.remoteContext
      && launchIdentity == other.launchIdentity
      && providerGeneration == other.providerGeneration
  }
}

typealias RemoteFileTreeRuntimeLoader =
  @MainActor @Sendable (TerminalContextTarget, LocalFileTreeListRequest) async -> LocalFileTreeListResult
