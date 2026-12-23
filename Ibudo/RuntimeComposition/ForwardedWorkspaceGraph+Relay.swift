import Foundation
import IbudoCore
import IbudoTerminalRuntime

/// Reaches the owner's loopback ports from this Mac: `localhost:3000` in an owner workspace is
/// rewritten to a local listener that relays to the owner's port 3000.
extension ForwardedWorkspaceGraph {
  /// The URL to use on this Mac. A loopback URL fails on a retired graph, with an old server
  /// that cannot relay, and when no listener could be created.
  func relayedURL(_ url: URL, sshPaneID: PaneContentID? = nil) -> RelayedURL {
    relayedHostURL(ownerURL(url, sshPaneID: sshPaneID), sshPaneID: sshPaneID)
  }

  /// A page loading through the relay also forwards its host's other ports.
  func relayedPageURL(_ url: URL, sshPaneID: PaneContentID?) -> RelayedURL {
    let result = relayedURL(url, sshPaneID: sshPaneID)
    if case .relayed = result { pagePorts.pageLoaded(through: sshPaneID) }
    return result
  }

  /// `url` names a port on the owner or SSH host itself, never a spare local relay port.
  func relayedHostURL(_ url: URL, sshPaneID: PaneContentID?) -> RelayedURL {
    guard BrowserURLPolicy.isLoopbackWebURL(url) else { return .notNeeded }
    if let sshPaneID, workspaceStore.workspace(containingPaneContentID: sshPaneID) == nil {
      return .sshPaneClosed
    }
    guard !retired, let relay, handshake.info.methods.contains("relay.open"),
      let target = RelayTarget(url: url, sshPaneID: sshPaneID?.rawValue),
      let port = try? relay.localPort(for: target),
      let local = url.relayed(toLocalPort: port)
    else { return .failed }
    return .relayed(local)
  }

  /// The URL to use on this Mac for a port the Ports panel listed.
  func relayedPortURL(_ url: URL, target: PortScanTarget?) -> RelayedURL {
    let result =
      target?.isCurrent(in: workspaceStore) == false
      ? .failed : relayedHostURL(url, sshPaneID: target?.paneID)
    if result == .failed { GestureFailurePresenter.report("relay_unavailable") }
    return result
  }

  /// The URL as the owner (or SSH host) knows it: a spare local port goes back to the target's port.
  func ownerURL(_ url: URL, sshPaneID: PaneContentID?) -> URL {
    relay?.ownerURL(url, sshPaneID: sshPaneID?.rawValue) ?? url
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
  func relayedTerminalLink(_ text: String, in paneID: PaneContentID) -> RelayedURL {
    guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased())
    else { return .notNeeded }
    let owner = workspaceStore.workspace(containingPaneContentID: paneID)
    let kind = owner?.tabStore.tabs.first(where: { $0.id == owner?.workspaceTabID })?.paneContents
      .first(where: { $0.id == paneID })?.kind
    switch kind {
    case .terminal:
      return relayedURL(url)
    case .sshTerminal:
      return relayedURL(url, sshPaneID: paneID)
    default:
      // Whose port it names is unknown.
      return BrowserURLPolicy.isLoopbackWebURL(url) ? .failed : .notNeeded
    }
  }
}
