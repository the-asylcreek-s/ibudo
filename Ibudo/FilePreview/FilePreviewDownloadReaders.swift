import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime

// Readers re-read the full source: a preview holds only partial content.

extension ManagedSSHCopyInventory {
  /// Unlike the preview reader this needs no visible preview and is not capped at one preview page.
  func captureDownload(_ location: RemoteFileLocation) async throws -> SSHFileCopyReader {
    let paneID = location.sourcePaneContentID
    guard
      let pane = workspaceStore.workspace(containingPaneContentID: paneID)?.tabStore.tabs
        .lazy.flatMap(\.paneContents).first(where: { $0.id == paneID }),
      pane.sshTerminalContext?.launchIdentity == location.launchIdentity
    else { throw SSHFileUploadError.staleSession }
    return try await capture(paneID).captureCopyFile(path: location.path).reader
  }
}

extension IbudoRuntime {
  /// Managed SSH reads through the local server. Plain SSH needs its live source pane and otherwise
  /// fails with `staleSession`, as the preview itself reports it.
  func filePreviewDownloadReader(_ location: RemoteFileLocation) async throws -> SSHFileCopyReader {
    let paneID = location.sourcePaneContentID
    if terminalRuntimeRegistry.managedSSHResource(for: paneID) != nil {
      return try await managedSSHCopyInventory.captureDownload(location)
    }
    let registry = terminalRuntimeRegistry
    let session = try registry.captureUploadSession(paneID)
    guard case .profile(let profileID, _, _) = location.launchIdentity,
      session.option.profileID == profileID
    else { throw SSHFileUploadError.staleSession }
    return registry.copyReader(
      .remote(try await registry.captureRemoteCopyFile(location.path, session: session)))
  }
}

extension ForwardedWorkspaceGraph {
  /// SSH panes read through the owner; owner files through its file service. Both land on this Mac.
  func filePreviewDownloadReader(_ location: FilePreviewLocation) async throws -> SSHFileCopyReader {
    switch location {
    case .remote(let remote):
      return try await managedSSHCopyInventory.captureDownload(remote)
    case .local(let local):
      let origin = UploadPickerOrigin(owner: .server(serverID), pane: nil)
      return try await copyPickerServer(
        origin: origin, isCurrent: { [weak self] in self?.servicesAvailable == true }
      ).capture(local.path)
    }
  }
}
