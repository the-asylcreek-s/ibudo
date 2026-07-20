import Foundation
import IbudoCore

extension TerminalRuntimeRegistry {
  public func supportsSSHSecretDelivery(
    to paneContentID: PaneContentID,
    expectedGeneration: SSHProcessGeneration
  ) -> Bool {
    guard let entry = entries[paneContentID],
      entry.isSSH,
      entry.state == .running,
      let lifecycle = sshProcessLifecycleStore.snapshot(for: paneContentID),
      lifecycle.state == .running,
      lifecycle.generation == expectedGeneration,
      let adapter = adapter as? SSHSecretDeliveringAdapter
    else {
      return false
    }
    return adapter.supportsSSHSecretDelivery(
      to: paneContentID,
      expectedGeneration: expectedGeneration)
  }

  public func deliverSSHSecret(
    _ bytes: Data,
    to paneContentID: PaneContentID,
    expectedGeneration: SSHProcessGeneration
  ) -> SSHSecretDeliveryResult {
    guard let entry = entries[paneContentID],
      entry.isSSH,
      entry.state == .running,
      let lifecycle = sshProcessLifecycleStore.snapshot(for: paneContentID),
      lifecycle.state == .running,
      lifecycle.generation == expectedGeneration,
      let adapter = adapter as? SSHSecretDeliveringAdapter
    else {
      return .unavailable
    }

    return adapter.deliverSSHSecret(
      bytes,
      to: paneContentID,
      expectedGeneration: expectedGeneration
    )
  }
}
