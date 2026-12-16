import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

extension TerminalRuntimeRegistry {
  public func bindSSHRemoteCapabilityTransitionHandler(
    _ handler: (@MainActor (PaneContentID, SSHRemoteCapabilitySnapshot) -> Void)?
  ) {
    sshRemoteCapabilityTransitionHandler = handler
  }

  public func sshRemoteCapabilitySnapshot(
    for paneContentID: PaneContentID
  ) -> SSHRemoteCapabilitySnapshot? {
    sshRemoteCapabilitySnapshots[paneContentID]
  }

  public func bindSSHRemoteCWDTransitionHandler(
    _ handler: (@MainActor (PaneContentID, SSHRemoteCWDSnapshot?, RemoteLocation?) -> Void)?
  ) {
    sshRemoteCWDTransitionHandler = handler
  }

  public func sshRemoteCWDSnapshot(for paneContentID: PaneContentID) -> SSHRemoteCWDSnapshot? {
    sshRemoteCWDSnapshots[paneContentID]
  }

  /// The kernel directory of the shell in front of the pane, when it is not the reporting shell.
  public func sshRemoteFallbackCWD(for paneContentID: PaneContentID) -> RemoteLocation? {
    sshRemoteFallbackCWDs[paneContentID]
  }

  /// The directory the helper vouches for: the fallback while a non-reporting shell is in front,
  /// else the last authenticated report. Matches `SSHTerminalPaneContext.trustedReportedRemoteCWD`.
  public func sshTrustedRemoteCWD(for paneContentID: PaneContentID) -> RemoteLocation? {
    if let fallback = sshRemoteFallbackCWDs[paneContentID], fallback.trust == .reported {
      return fallback
    }
    return sshRemoteCWDSnapshots[paneContentID]?.location
  }

  internal func endSSHRemoteCapability(for paneContentID: PaneContentID) {
    if sshRemoteCapabilityGenerations[paneContentID] != nil {
      recordRemoteToolDiagnosticTrace(
        .init(
          operation: .invalidate, result: .invalidated,
          reason: .owningEnded, count: remoteToolSnapshots[paneContentID]?.registrations.count ?? 0)
      )
    }
    clearSSHRemoteCWD(for: paneContentID)
    clearRemoteToolSnapshot(for: paneContentID)
    guard let generation = sshRemoteCapabilityGenerations.removeValue(forKey: paneContentID) else {
      return
    }
    let current = SSHRemoteCapabilitySnapshot(paneContentID: paneContentID, generation: generation)
    let ended =
      SSHRemoteCapabilityReducer.reduce(
        current, event: .owningEnded(paneContentID: paneContentID, generation: generation)
      ) ?? current
    generation.markEnded()
    sshRemoteCapabilitySnapshots[paneContentID] = ended
    sshRemoteCapabilityTransitionHandler?(paneContentID, ended)
    recordOwnedSSHRemoteCapabilityEnd(paneContentID: paneContentID)
  }

  internal func applySSHRemoteCapabilitySnapshot(_ snapshot: SSHRemoteCapabilitySnapshot) {
    guard sshRemoteCapabilityGenerations[snapshot.paneContentID] == snapshot.generation else {
      return
    }
    if snapshot.state == .degraded || snapshot.state == .ended || snapshot.state == .unavailable {
      clearSSHRemoteCWD(for: snapshot.paneContentID)
      clearRemoteToolSnapshot(for: snapshot.paneContentID)
    }
    sshRemoteCapabilitySnapshots[snapshot.paneContentID] = snapshot
    sshRemoteCapabilityTransitionHandler?(snapshot.paneContentID, snapshot)
    if snapshot.state == .ready,
      let pending = pendingRemoteToolSnapshots.removeValue(forKey: snapshot.paneContentID)
    {
      applyRemoteToolSnapshot(
        pending.snapshot, revision: pending.revision,
        for: snapshot.paneContentID, generation: pending.generation)
    }
  }

  internal func clearSSHRemoteCWD(for paneContentID: PaneContentID) {
    let hadSnapshot = sshRemoteCWDSnapshots[paneContentID] != nil
    sshRemoteCWDSnapshots[paneContentID] = nil
    sshRemoteFallbackCWDs[paneContentID] = nil
    sshRemoteCWDTransitionRevisions[paneContentID] = nil
    sshRemoteCWDTransitionHandler?(paneContentID, nil, nil)
    if hadSnapshot {
      recordSSHRemoteCWDTransition(
        paneContentID: paneContentID,
        result: .unavailable,
        diagnostic: .cleared
      )
    }
  }
}
