import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

extension TerminalRuntimeRegistry {
  public func bindManagedSSHTools(_ operations: ManagedSSHRemoteToolOperations) {
    managedSSHRemoteTools.operations = operations
  }

  public func clearManagedSSHRemoteTools(for paneID: PaneContentID) {
    managedSSHRemoteTools.states.removeValue(forKey: paneID)
    clearRemoteToolSnapshot(for: paneID)
  }

  /// Called by the existing managed connection refresh loop after helper projection.
  public func refreshManagedSSHTools(for paneID: PaneContentID) async {
    guard let resource = managedSSHResource(for: paneID),
      let capability = sshRemoteCapabilitySnapshots[paneID], capability.state == .ready,
      let sessionID = capability.sessionID,
      let operations = managedSSHRemoteTools.operations,
      let generation = sshRemoteCapabilityGenerations[paneID]
    else {
      clearManagedSSHRemoteTools(for: paneID)
      return
    }
    if managedSSHRemoteTools.states[paneID]?.resource != resource
      || managedSSHRemoteTools.states[paneID]?.sessionID != sessionID
    {
      clearManagedSSHRemoteTools(for: paneID)
      managedSSHRemoteTools.states[paneID] = .init(
        resource: resource, sessionID: sessionID,
        bridge: ManagedSSHRemoteToolBridge(resource: resource, sessionID: sessionID, paneID: paneID)
      )
    }
    guard managedSSHRemoteTools.states[paneID]?.refreshing == false,
      let stateID = managedSSHRemoteTools.states[paneID]?.id
    else { return }
    managedSSHRemoteTools.states[paneID]?.refreshing = true
    defer {
      if currentManagedToolResource(
        resource, sessionID: sessionID, paneID: paneID, stateID: stateID)
      {
        managedSSHRemoteTools.states[paneID]?.refreshing = false
      }
    }
    do {
      let started = ContinuousClock.now
      let read = try await operations.read(resource, sessionID)
      guard !Task.isCancelled,
        currentManagedToolResource(resource, sessionID: sessionID, paneID: paneID, stateID: stateID)
      else { return }
      try managedSSHRemoteTools.states[paneID]?.bridge.accept(
        read,
        elapsed: Double(SSHRemoteHelperBootstrapCoordinator.elapsedMilliseconds(since: started))
          / 1_000)
      let snapshot = managedSSHRemoteTools.states[paneID]?.bridge.viewerBridge.snapshot
      if let snapshot, managedSSHRemoteTools.states[paneID]?.bridge.isFresh() == true {
        if remoteToolSnapshots[paneID] != snapshot {
          applyRemoteToolSnapshot(
            snapshot, revision: remoteToolPublicationRevisions[paneID, default: 0] &+ 1,
            for: paneID, generation: generation)
        }
      } else {
        clearRemoteToolSnapshot(for: paneID)
      }
    } catch {
      if currentManagedToolResource(
        resource, sessionID: sessionID, paneID: paneID, stateID: stateID)
      {
        clearRemoteToolSnapshot(for: paneID)
      }
    }
  }

  internal func performManagedSSHRemoteToolAction(_ action: RemoteToolActionRequest) async throws {
    let paneID = PaneContentID(action.address.paneContentID)
    guard let state = managedSSHRemoteTools.states[paneID],
      remoteToolSnapshots[paneID] == state.bridge.viewerBridge.snapshot,
      let operations = managedSSHRemoteTools.operations,
      currentManagedToolResource(
        state.resource, sessionID: state.sessionID, paneID: paneID, stateID: state.id)
    else { throw RemoteToolBridgeError.unavailable }
    let payload = try state.bridge.ownerAction(action)
    let response = try await operations.action(state.resource, state.sessionID, payload)
    guard
      currentManagedToolResource(
        state.resource, sessionID: state.sessionID, paneID: paneID, stateID: state.id)
    else {
      throw RemoteToolBridgeError.staleRegistration
    }
    try RemoteToolActionResponse.validate(kind: response.messageKind, payload: response.payload)
  }

  private func currentManagedToolResource(
    _ resource: ServerSSHConnectionResource, sessionID: String, paneID: PaneContentID, stateID: UUID
  ) -> Bool {
    managedSSHRemoteTools.states[paneID]?.id == stateID
      && managedSSHResource(for: paneID) == resource
      && sshRemoteCapabilitySnapshots[paneID]?.state == .ready
      && sshRemoteCapabilitySnapshots[paneID]?.sessionID == sessionID
      && managedSSHRemoteTools.states[paneID]?.resource == resource
      && managedSSHRemoteTools.states[paneID]?.sessionID == sessionID
  }
}
