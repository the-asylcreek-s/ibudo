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

  /// The owner terminal to watch and the tools revision its snapshot is current to. Nil until a
  /// read has reported one for the current attempt.
  public func managedSSHToolsTarget(
    for paneID: PaneContentID
  ) -> (terminalID: String, after: UInt64)? {
    guard let state = managedSSHRemoteTools.states[paneID], let cursor = state.toolsRevision,
      currentManagedToolResource(
        state.resource, sessionID: state.sessionID, paneID: paneID, stateID: state.id)
    else { return nil }
    return (state.resource.terminalID, cursor)
  }

  /// Called when the observation sees the attempt's helper ready or the server stamps the tools.
  /// A request that arrives mid-read is remembered and served by one more read, so the last change
  /// is never dropped. Returns false only when a read ran and failed for the current attempt; a
  /// request merged into a running read returns true.
  @discardableResult
  public func refreshManagedSSHTools(for paneID: PaneContentID) async -> Bool {
    guard let resource = managedSSHResource(for: paneID),
      let capability = sshRemoteCapabilitySnapshots[paneID], capability.state == .ready,
      let sessionID = capability.sessionID,
      let operations = managedSSHRemoteTools.operations,
      sshRemoteCapabilityGenerations[paneID] != nil
    else {
      clearManagedSSHRemoteTools(for: paneID)
      return true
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
    guard let stateID = managedSSHRemoteTools.states[paneID]?.id else { return true }
    switch managedSSHRemoteTools.states[paneID]?.refresh {
    case .idle: break
    case .running:
      managedSSHRemoteTools.states[paneID]?.refresh = .runningWithPending
      return true
    case .runningWithPending, nil: return true
    }
    managedSSHRemoteTools.states[paneID]?.refresh = .running
    while true {
      // Read the generation each pass: a pending read may follow a capability that came back newer.
      guard let generation = sshRemoteCapabilityGenerations[paneID] else {
        managedSSHRemoteTools.states[paneID]?.refresh = .idle
        return true
      }
      let succeeded = await readManagedSSHTools(
        operations, resource: resource, sessionID: sessionID, paneID: paneID, stateID: stateID,
        generation: generation)
      guard
        currentManagedToolResource(resource, sessionID: sessionID, paneID: paneID, stateID: stateID)
      else {
        // A state that survived the gap, such as a capability that left `.ready` and came back,
        // must not stay `.running`: every later request would only mark it pending.
        if managedSSHRemoteTools.states[paneID]?.id == stateID {
          managedSSHRemoteTools.states[paneID]?.refresh = .idle
        }
        return succeeded
      }
      guard !Task.isCancelled, managedSSHRemoteTools.states[paneID]?.refresh == .runningWithPending
      else {
        managedSSHRemoteTools.states[paneID]?.refresh = .idle
        return succeeded
      }
      managedSSHRemoteTools.states[paneID]?.refresh = .running
    }
  }

  private func readManagedSSHTools(
    _ operations: ManagedSSHRemoteToolOperations, resource: ServerSSHConnectionResource,
    sessionID: String, paneID: PaneContentID, stateID: UUID,
    generation: SSHCapabilityConnectionGeneration
  ) async -> Bool {
    let read: ServerSSHToolRead
    do {
      read = try await operations.read(resource, sessionID)
    } catch {
      guard
        currentManagedToolResource(resource, sessionID: sessionID, paneID: paneID, stateID: stateID)
      else { return true }
      clearRemoteToolSnapshot(for: paneID)
      return false
    }
    guard !Task.isCancelled,
      currentManagedToolResource(resource, sessionID: sessionID, paneID: paneID, stateID: stateID)
    else { return true }
    managedSSHRemoteTools.states[paneID]?.toolsRevision = read.toolsRevision
    do {
      try managedSSHRemoteTools.states[paneID]?.bridge.accept(read)
      if let snapshot = managedSSHRemoteTools.states[paneID]?.bridge.viewerBridge.snapshot {
        if remoteToolSnapshots[paneID] != snapshot {
          applyRemoteToolSnapshot(
            snapshot, revision: remoteToolPublicationRevisions[paneID, default: 0] &+ 1,
            for: paneID, generation: generation)
        }
      } else {
        clearRemoteToolSnapshot(for: paneID)
      }
    } catch {
      clearRemoteToolSnapshot(for: paneID)
    }
    return true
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
