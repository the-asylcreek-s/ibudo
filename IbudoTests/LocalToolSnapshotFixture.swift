import Foundation
import IbudoCore

@testable import IbudoAppShell

/// One Neovim as the server's tools snapshot reports it for a local pane.
struct LocalToolFixture {
  var workingDirectory: String?
  var currentFilePath: String?
  var bufferFilePaths: [String] = []
  var instanceID: String?
}

/// Stands in for the server's tools snapshot of a local pane: the tool's folder (and files)
/// reach the pane's context.
extension IbudoRuntime {
  func recordToolCWD(_ tool: LocalToolFixture, for paneID: PaneContentID) {
    let instance = tool.instanceID ?? "nvim"
    let session = RemoteToolSessionAddress(
      remoteCapabilitySessionID: "fixture", paneContentID: paneID.rawValue,
      connectionGeneration: "fixture")
    let registration = RemoteToolRegistration(
      address: .init(session: session, toolKind: .nvim, toolInstanceID: instance, toolGeneration: 1),
      registrationID: "fixture-\(instance)", registrationGeneration: 1,
      capabilityID: "fixture", cwd: tool.workingDirectory, capabilities: ["nvim.open"],
      currentFile: tool.currentFilePath, buffers: tool.bufferFilePaths)
    let snapshot = RemoteToolProviderSnapshot(
      address: session, revision: 1, registrations: [registration], receivedAt: Date(),
      expiresAt: .now + .seconds(3600))
    terminalToolRuntimeCoordinator.recordRemoteToolProvider(snapshot, for: paneID)
    terminalToolRuntimeCoordinator.terminalContextProviderDidMutate()
  }

  func removeToolSnapshot(for paneID: PaneContentID) {
    terminalToolRuntimeCoordinator.recordRemoteToolProvider(nil, for: paneID)
    terminalToolRuntimeCoordinator.terminalContextProviderDidMutate()
  }
}
