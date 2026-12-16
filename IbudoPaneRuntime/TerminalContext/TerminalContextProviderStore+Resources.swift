import Foundation
import IbudoCore

extension RemoteToolProviderSnapshot {
  /// A session with no selected tool and no tmux owner supplies no resource; its arrival or
  /// expiry must not invalidate roots that come from the shell's reported cwd.
  var carriedResourceIdentity: RemoteToolResourceIdentity? {
    let identity = resourceIdentity
    return identity.tool == nil && identity.tmuxTool == nil ? nil : identity
  }
}

extension TerminalContextProviderStoreSnapshot {
  func resourceIdentity(for paneID: PaneContentID) -> RemoteToolResourceIdentity? {
    remoteToolProvider(for: paneID)?.carriedResourceIdentity
  }
}
