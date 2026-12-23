import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime

/// Reaches an SSH pane host's loopback ports from the owner Mac. Plain loopback URLs on the owner
/// stay unchanged; only URLs tied to an SSH pane go through the local server's SSH relay.
extension IbudoRuntime {
  func relayedURL(_ url: URL, sshPaneID: PaneContentID?) -> RelayedURL {
    guard let sshPaneID else { return .notNeeded }
    return relayedHostURL(ownerURL(url, sshPaneID: sshPaneID), sshPaneID: sshPaneID)
  }

  /// `url` names a port on the SSH host itself, never a spare local relay port.
  func relayedHostURL(_ url: URL, sshPaneID: PaneContentID) -> RelayedURL {
    guard BrowserURLPolicy.isLoopbackWebURL(url) else { return .notNeeded }
    guard let target = RelayTarget(url: url, sshPaneID: sshPaneID.rawValue),
      let port = try? loopbackRelay.localPort(for: target),
      let local = url.relayed(toLocalPort: port)
    else { return .failed }
    return .relayed(local)
  }

  /// The URL to use for a port the Ports panel listed.
  func relayedPortURL(_ url: URL, target: PortScanTarget?) -> RelayedURL {
    guard let target else { return .notNeeded }
    let result =
      target.isCurrent(in: workspaceStore)
      ? relayedHostURL(url, sshPaneID: target.paneID) : .failed
    if result == .failed { GestureFailurePresenter.report("relay_unavailable") }
    return result
  }

  /// The URL as the SSH host knows it: a spare local relay port goes back to the host's port.
  func ownerURL(_ url: URL, sshPaneID: PaneContentID?) -> URL {
    guard let local = RelayTarget(url: url)?.port,
      let port = activeLoopbackRelay?.ownerPort(forLocal: local, sshPaneID: sshPaneID?.rawValue)
    else { return url }
    return url.replacingPort(port) ?? url
  }

  func ownerContext(_ context: BrowserPaneContext) -> BrowserPaneContext {
    var context = context
    context.currentURL = context.currentURL.map { ownerURL($0, sshPaneID: context.sshPaneID) }
    context.lastCommittedURL = context.lastCommittedURL.map {
      ownerURL($0, sshPaneID: context.sshPaneID)
    }
    return context
  }

  /// Only an SSH pane's loopback http(s) links. Plain terminal loopback links stay untouched.
  func relayedTerminalLink(_ text: String, in paneID: PaneContentID) -> RelayedURL {
    guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()),
      let owner = workspaceStore.workspace(containingPaneContentID: paneID),
      let tabID = owner.workspaceTabID,
      owner.tabStore.tabs.first(where: { $0.id == tabID })?.paneContents
        .first(where: { $0.id == paneID })?.kind == .sshTerminal
    else { return .notNeeded }
    return relayedURL(url, sshPaneID: paneID)
  }
}

extension LoopbackRelay {
  /// Closes the listeners a removed pane leaves behind. A browser pane that outlives its SSH pane
  /// opens that pane's listener again when it navigates, so its own removal closes it too.
  @MainActor
  func closeListeners(forRemoved pane: PaneContentRecord, in store: WorkspaceStore) {
    if pane.kind == .sshTerminal {
      closeSSHPane(pane.id.rawValue)
    } else if let sshPane = pane.browserContext?.sshPaneID,
      store.workspace(containingPaneContentID: sshPane) == nil
    {
      closeSSHPane(sshPane.rawValue)
    }
  }
}
