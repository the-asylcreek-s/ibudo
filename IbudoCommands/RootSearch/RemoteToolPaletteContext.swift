import Foundation
import IbudoCore

public enum RemoteToolPaletteContext {
  public static func owningPaneID(in captured: ActionContextSnapshot) -> PaneContentID? {
    guard let resolved = resolvedContext(in: captured), resolved.paneKind == .sshTerminal,
      let snapshot = resolved.remoteTools,
      snapshot.address.paneContentID == resolved.paneContentID.rawValue
    else { return nil }
    return resolved.paneContentID
  }

  public static func refreshing(
    _ captured: ActionContextSnapshot,
    current: RemoteToolProviderSnapshot?, now: Date = Date()
  ) -> ActionContextSnapshot {
    guard var resolved = resolvedContext(in: captured), resolved.paneKind == .sshTerminal,
      let original = resolved.remoteTools,
      original.address.paneContentID == resolved.paneContentID.rawValue
    else { return captured }
    if let current, current.address == original.address, current.isFresh(at: now) {
      resolved.remoteTools = current
    } else {
      resolved.remoteTools = RemoteToolProviderSnapshot(
        address: original.address,
        revision: original.revision, registrations: [], receivedAt: original.receivedAt)
    }
    resolved.resolvedAt = now
    var refreshed = captured
    if let pane = captured.commandDeliveryTargetPane,
      pane.resolvedTerminalContext != nil
    {
      refreshed.deliveryTargetPane = PaneActionContext(
        id: pane.id, index: pane.index,
        kind: pane.kind, title: pane.title, localCWD: pane.localCWD, remoteCWD: pane.remoteCWD,
        resolvedTerminalContext: resolved)
    } else if let pane = captured.lastTerminalLikePane {
      refreshed.lastTerminalLikePane = TerminalLikeActionContext(
        id: pane.id,
        sourcePaneTitle: pane.sourcePaneTitle, sourcePaneIndex: pane.sourcePaneIndex,
        localCWD: pane.localCWD, remoteCWD: pane.remoteCWD, resolvedTerminalContext: resolved)
    }
    return refreshed
  }

  public static func rowsChanged(
    previous: RemoteToolProviderSnapshot?, current: RemoteToolProviderSnapshot?
  ) -> Bool {
    previous?.address != current?.address || previous?.registrations != current?.registrations
  }

  private static func resolvedContext(in context: ActionContextSnapshot)
    -> ResolvedTerminalContextSnapshot?
  {
    if let pane = context.commandDeliveryTargetPane, let resolved = pane.resolvedTerminalContext {
      return pane.kind == .sshTerminal && pane.id == resolved.paneContentID ? resolved : nil
    }
    guard let pane = context.lastTerminalLikePane, let resolved = pane.resolvedTerminalContext,
      pane.id == resolved.paneContentID
    else { return nil }
    return resolved
  }
}
