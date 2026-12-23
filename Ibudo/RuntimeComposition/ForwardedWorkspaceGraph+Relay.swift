import Foundation
import IbudoCore
import IbudoTerminalRuntime

/// Reaches the owner's loopback ports from this Mac: `localhost:3000` in an owner workspace is
/// rewritten to a local listener that relays to the owner's port 3000.
extension ForwardedWorkspaceGraph {
  /// The URL to use on this Mac, or nil when the owner cannot relay it: not a loopback URL,
  /// an old server, a retired graph or a listener that could not be created.
  func relayedURL(_ url: URL, sshPaneID: PaneContentID? = nil) -> URL? {
    let url = ownerURL(url, sshPaneID: sshPaneID)
    guard !retired, let relay, handshake.info.methods.contains("relay.open"),
      let target = RelayTarget(url: url, sshPaneID: sshPaneID?.rawValue),
      let port = try? relay.localPort(for: target)
    else { return nil }
    return url.relayed(toLocalPort: port)
  }

  /// The URL as the owner (or SSH host) knows it: a spare local port goes back to the target's port.
  func ownerURL(_ url: URL, sshPaneID: PaneContentID?) -> URL {
    guard let relay, let local = RelayTarget(url: url)?.port,
      let port = relay.ownerPort(forLocal: local, sshPaneID: sshPaneID?.rawValue)
    else { return url }
    return url.replacingPort(port) ?? url
  }

  /// The pane context is saved to the owner's session, which must never see a spare local port.
  func ownerContext(_ context: BrowserPaneContext) -> BrowserPaneContext {
    var context = context
    context.currentURL = context.currentURL.map { ownerURL($0, sshPaneID: context.sshPaneID) }
    context.lastCommittedURL = context.lastCommittedURL.map {
      ownerURL($0, sshPaneID: context.sshPaneID)
    }
    return context
  }

  /// Local terminals relay to the owner's loopback; SSH panes relay to their SSH host's loopback.
  func relayedTerminalLink(_ text: String, in paneID: PaneContentID) -> String? {
    guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()),
      let owner = workspaceStore.workspace(containingPaneContentID: paneID),
      let tabID = owner.workspaceTabID,
      let kind = owner.tabStore.tabs.first(where: { $0.id == tabID })?.paneContents
        .first(where: { $0.id == paneID })?.kind
    else { return nil }
    switch kind {
    case .terminal:
      return relayedURL(url)?.absoluteString
    case .sshTerminal:
      return relayedURL(url, sshPaneID: paneID)?.absoluteString
    default:
      return nil
    }
  }
}
