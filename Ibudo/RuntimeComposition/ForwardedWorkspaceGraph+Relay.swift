import Foundation
import IbudoCore
import IbudoTerminalRuntime

/// Reaches the owner's loopback ports from this Mac: `localhost:3000` in an owner workspace is
/// rewritten to a local listener that relays to the owner's port 3000.
extension ForwardedWorkspaceGraph {
  /// The URL to use on this Mac, or nil when the owner cannot relay it: not a loopback URL,
  /// an old server, a retired graph or a listener that could not be created.
  func relayedURL(_ url: URL) -> URL? {
    guard !retired, let relay, handshake.info.methods.contains("relay.open"),
      let target = RelayTarget(url: url), let port = try? relay.localPort(for: target)
    else { return nil }
    return url.relayed(toLocalPort: port)
  }

  /// The URL as the owner knows it: a spare local port goes back to the owner's port.
  func ownerURL(_ url: URL) -> URL {
    guard let relay, let local = RelayTarget(url: url)?.port,
      let port = relay.ownerPort(forLocal: local)
    else { return url }
    return url.replacingPort(port) ?? url
  }

  /// The pane context is saved to the owner's session, which must never see a spare local port.
  func ownerContext(_ context: BrowserPaneContext) -> BrowserPaneContext {
    var context = context
    context.currentURL = context.currentURL.map(ownerURL)
    context.lastCommittedURL = context.lastCommittedURL.map(ownerURL)
    return context
  }

  /// Only an owner terminal's http(s) links. An SSH pane's host is another machine.
  func relayedTerminalLink(_ text: String, in paneID: PaneContentID) -> String? {
    guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()),
      let owner = workspaceStore.workspace(containingPaneContentID: paneID),
      let tabID = owner.workspaceTabID,
      owner.tabStore.tabs.first(where: { $0.id == tabID })?.paneContents
        .first(where: { $0.id == paneID })?.kind == .terminal
    else { return nil }
    return relayedURL(url)?.absoluteString
  }
}
