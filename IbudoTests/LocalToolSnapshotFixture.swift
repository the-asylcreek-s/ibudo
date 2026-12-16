import Foundation
import IbudoCore

@testable import IbudoAppShell

/// Stands in for the server's tools snapshot of a local pane, the way tests used to register a
/// Neovim or tmux provider: the tool's folder (and files) reach the pane's context.
extension IbudoRuntime {
  func recordToolCWD(_ provider: NvimTerminalContextProviderSnapshot, for paneID: PaneContentID) {
    recordToolRegistration(
      .nvim, cwd: provider.workingDirectory, currentFile: provider.currentFilePath,
      buffers: provider.bufferFilePaths, isLive: provider.status == .available,
      instanceID: provider.instanceID, for: paneID)
  }

  func recordToolCWD(_ provider: TmuxTerminalContextProviderSnapshot, for paneID: PaneContentID) {
    recordToolRegistration(
      .tmux, cwd: provider.activePaneCWD, currentFile: nil, buffers: [],
      isLive: provider.status == .available, for: paneID)
  }

  func removeToolSnapshot(for paneID: PaneContentID) {
    terminalToolRuntimeCoordinator.terminalContextProviders.recordRemoteToolProvider(nil, for: paneID)
    terminalToolRuntimeCoordinator.terminalContextProviderDidMutate()
  }

  private func recordToolRegistration(
    _ kind: RemoteToolKind, cwd: String?, currentFile: String?, buffers: [String], isLive: Bool,
    instanceID: String? = nil, for paneID: PaneContentID
  ) {
    let instance = instanceID ?? kind.rawValue
    guard isLive else { return removeToolSnapshot(for: paneID) }
    let session = RemoteToolSessionAddress(
      remoteCapabilitySessionID: "fixture", paneContentID: paneID.rawValue,
      connectionGeneration: "fixture")
    let registration = RemoteToolRegistration(
      address: .init(session: session, toolKind: kind, toolInstanceID: instance, toolGeneration: 1),
      registrationID: "fixture-\(instance)", registrationGeneration: 1,
      capabilityID: "fixture", cwd: cwd, capabilities: kind == .nvim ? ["nvim.open"] : [],
      currentFile: currentFile, buffers: buffers)
    let snapshot = RemoteToolProviderSnapshot(
      address: session, revision: 1, registrations: [registration], receivedAt: Date(),
      expiresAt: .now + .seconds(3600))
    terminalToolRuntimeCoordinator.terminalContextProviders.recordRemoteToolProvider(
      snapshot, for: paneID)
    terminalToolRuntimeCoordinator.terminalContextProviderDidMutate()
  }
}
