import Foundation
import IbudoCore

extension TerminalRuntimeRegistry {
  public func managedSSHSecretResource(
    to paneContentID: PaneContentID, expectedGeneration: SSHProcessGeneration,
    purpose: SSHCredentialPurpose
  ) -> ServerSSHConnectionResource? {
    guard let entry = entries[paneContentID], entry.isSSH, entry.state == .running,
      let lifecycle = sshProcessLifecycleStore.snapshot(for: paneContentID),
      lifecycle.generation == expectedGeneration,
      let binding = sshRemoteCWDBindings[paneContentID],
      binding.processGeneration == expectedGeneration,
      let progress = sshStartupProgressSnapshots[paneContentID], progress.isManaged,
      progress.processGeneration == expectedGeneration,
      progress.managedState == purpose.managedConnectionState
    else { return nil }
    return binding.managedResource
  }
}
