import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

extension TerminalRuntimeRegistry {
  public func bindRemoteToolTransitionHandler(
    _ handler: (@MainActor (PaneContentID, RemoteToolProviderSnapshot?) -> Void)?
  ) {
    remoteToolTransitionHandler = handler
  }

  public func remoteToolSnapshot(for paneContentID: PaneContentID) -> RemoteToolProviderSnapshot? {
    remoteToolSnapshots[paneContentID]
  }

  public func performRemoteToolAction(_ action: RemoteToolActionRequest) async throws {
    let paneID = PaneContentID(action.address.paneContentID)
    guard managedSSHResource(for: paneID) != nil else {
      recordRemoteToolDiagnosticTrace(
        .init(
          operation: action.method == .selectTmux ? .selectTmux : .openNvim,
          result: .rejected, reason: .staleRegistration, toolKind: action.address.toolKind,
          durationMilliseconds: 0))
      throw RemoteToolBridgeError.staleRegistration
    }
    let started = ContinuousClock.now
    do {
      try await performManagedSSHRemoteToolAction(action)
      recordManagedRemoteToolAction(action, started: started, error: nil)
    } catch {
      recordManagedRemoteToolAction(action, started: started, error: error)
      throw error
    }
  }

  internal func applyRemoteToolSnapshot(
    _ snapshot: RemoteToolProviderSnapshot?,
    revision: UInt64,
    for paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) {
    guard sshRemoteCapabilityGenerations[paneContentID] == generation, !generation.isEnded,
      revision
        > max(
          remoteToolPublicationRevisions[paneContentID, default: 0],
          pendingRemoteToolSnapshots[paneContentID]?.revision ?? 0)
    else {
      return
    }
    if let snapshot,
      let state = sshRemoteCapabilitySnapshots[paneContentID]?.state,
      [.notStarted, .evaluating, .probing, .bootstrapping, .startingHelper].contains(state)
    {
      if revision > (pendingRemoteToolSnapshots[paneContentID]?.revision ?? 0) {
        pendingRemoteToolSnapshots[paneContentID] = (snapshot, revision, generation)
      }
      return
    }
    pendingRemoteToolSnapshots[paneContentID] = nil
    remoteToolPublicationRevisions[paneContentID] = revision
    if let snapshot {
      guard snapshot.address.paneContentID == paneContentID.rawValue,
        sshRemoteCapabilitySnapshots[paneContentID]?.state == .ready,
        snapshot.address.remoteCapabilitySessionID
          == sshRemoteCapabilitySnapshots[paneContentID]?.sessionID,
        snapshot.revision > (remoteToolSnapshots[paneContentID]?.revision ?? 0)
          || snapshot.revision == 0 && remoteToolSnapshots[paneContentID] == nil
      else { return }
      let previous = remoteToolSnapshots[paneContentID]
      if previous?.resourceIdentity != snapshot.resourceIdentity
        || previous?.isFresh(at: snapshot.receivedAt) != true
      {
        remoteToolTransitionRevisions[paneContentID, default: 0] &+= 1
      }
      remoteToolSnapshots[paneContentID] = snapshot
      remoteToolTransitionHandler?(paneContentID, snapshot)
    } else {
      clearRemoteToolSnapshot(for: paneContentID)
    }
  }

  internal func clearRemoteToolSnapshot(for paneContentID: PaneContentID) {
    pendingRemoteToolSnapshots[paneContentID] = nil
    guard remoteToolSnapshots.removeValue(forKey: paneContentID) != nil else { return }
    remoteToolTransitionRevisions[paneContentID, default: 0] &+= 1
    remoteToolTransitionHandler?(paneContentID, nil)
  }
}
