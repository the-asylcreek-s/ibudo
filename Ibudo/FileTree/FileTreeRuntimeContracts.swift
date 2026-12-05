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
  var rootPath: String
  /// The shared resource revision; presentation updates do not retarget a directory.
  var providerGeneration: UInt64?
  var remoteContext: TerminalContextTarget?
  var launchIdentity: SSHPaneLaunchIdentity?

  static func ssh(
    _ resolved: ResolvedTerminalContextSnapshot, launchIdentity: SSHPaneLaunchIdentity,
    sourcePaneIndex: Int?, preview: RemoteFileLocation?
  ) -> Self? {
    let remote = resolved.contextTarget
    guard let root = preview?.rootPath ?? remote.path, SSHRemoteFilesRequest.isValidPath(root),
      remote.remoteCapabilitySessionID != nil, remote.remoteConnectionGeneration != nil,
      remote.remoteTool != nil || resolved.remoteCWD?.trust == .reported
    else { return nil }
    return Self(
      workspaceID: resolved.workspaceID, workspaceTabID: resolved.workspaceTabID,
      sourcePaneContentID: resolved.paneContentID, sourcePaneTitle: "SSH",
      sourcePaneIndex: sourcePaneIndex, rootPath: root,
      providerGeneration: preview == nil ? resolved.resourceGeneration : nil,
      remoteContext: remote, launchIdentity: launchIdentity)
  }

  /// A local folder is the same tree whichever pane shows it; a remote root belongs to its pane.
  func hasSameRetargetIdentity(as other: FileTreeRuntimeTarget) -> Bool {
    guard workspaceID == other.workspaceID,
      workspaceTabID == other.workspaceTabID,
      SSHRemoteFilesRequest.pathsEqual(rootPath, other.rootPath),
      remoteContext == other.remoteContext,
      launchIdentity == other.launchIdentity
    else { return false }
    return remoteContext == nil
      || (sourcePaneContentID == other.sourcePaneContentID
        && providerGeneration == other.providerGeneration)
  }
}

typealias RemoteFileTreeRuntimeLoader =
  @MainActor @Sendable (TerminalContextTarget, LocalFileTreeListRequest) async -> LocalFileTreeListResult

/// Reads a `resolve` request through the tree's source pane, with the same authority as a listing.
typealias RemoteFileTreeRuntimeResolver =
  @MainActor @Sendable (TerminalContextTarget, SSHRemoteFilesRequest) async throws
  -> SSHRemoteFilesResponse
