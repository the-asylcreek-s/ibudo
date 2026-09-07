import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

public protocol SSHRemoteToolRuntimeManaging: Sendable {
  func bindRemoteToolTransitionHandler(
    for paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    handler: @escaping @Sendable (UInt64, RemoteToolProviderSnapshot?) -> Void
  )
  func bindRemoteToolDiagnosticHandler(
    for paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    handler: @escaping @Sendable (RemoteToolBridgeDiagnosticEvent) -> Void
  )
  func performRemoteToolAction(_ action: RemoteToolActionRequest) async throws
}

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
    guard let snapshot = remoteToolSnapshots[paneID], snapshot.isFresh(at: Date()),
      snapshot.address == action.address.session,
      let runtime = sshRemoteCapabilityRuntime as? any SSHRemoteToolRuntimeManaging
    else {
      recordRemoteToolDiagnosticTrace(
        .init(
          operation: action.method == .selectTmux ? .selectTmux : .openNvim,
          result: .rejected, reason: .staleRegistration, toolKind: action.address.toolKind,
          durationMilliseconds: 0))
      throw RemoteToolBridgeError.staleRegistration
    }
    let generation = sshRemoteCapabilityGenerations[paneID]
    let started = ContinuousClock.now
    do {
      try await runtime.performRemoteToolAction(action)
    } catch {
      if sshRemoteCapabilityGenerations[paneID] != generation {
        recordRemoteToolDiagnosticTrace(
          .init(
            operation: action.method == .selectTmux ? .selectTmux : .openNvim,
            result: .rejected, reason: .staleRegistration, toolKind: action.address.toolKind,
            durationMilliseconds: SSHRemoteHelperBootstrapCoordinator.elapsedMilliseconds(
              since: started)))
      }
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
          remoteToolTransitionRevisions[paneContentID, default: 0],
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
    remoteToolTransitionRevisions[paneContentID] = revision
    if let snapshot {
      guard snapshot.address.paneContentID == paneContentID.rawValue,
        sshRemoteCapabilitySnapshots[paneContentID]?.state == .ready,
        snapshot.address.remoteCapabilitySessionID
          == sshRemoteCapabilitySnapshots[paneContentID]?.sessionID,
        snapshot.revision > (remoteToolSnapshots[paneContentID]?.revision ?? 0)
          || snapshot.revision == 0 && remoteToolSnapshots[paneContentID] == nil
      else { return }
      remoteToolSnapshots[paneContentID] = snapshot
      remoteToolTransitionHandler?(paneContentID, snapshot)
    } else {
      clearRemoteToolSnapshot(for: paneContentID)
    }
  }

  internal func clearRemoteToolSnapshot(for paneContentID: PaneContentID) {
    pendingRemoteToolSnapshots[paneContentID] = nil
    remoteToolSnapshots[paneContentID] = nil
    remoteToolTransitionHandler?(paneContentID, nil)
  }
}
