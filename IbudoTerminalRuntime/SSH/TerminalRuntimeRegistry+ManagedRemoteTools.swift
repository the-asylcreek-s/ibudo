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
  public func refreshManagedSSHTools(for paneID: PaneContentID, deliversComments: Bool = true) async {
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
      guard deliversComments else { return }
      for id in read.comments.prefix(8) {
        // Reserve before claim and before the local side effect. A lost receipt cannot replay it.
        guard managedSSHRemoteTools.states[paneID]?.reserveComment(id) == true else { continue }
        // Each pane incarnation has a distinct claim owner, including duplicate resource views.
        let viewerID = stateID.uuidString
        let claimStarted = ContinuousClock.now
        let claim: ServerSSHToolCommentClaim
        do {
          claim = try await operations.claim(resource, sessionID, id, viewerID)
        } catch ServerServiceError.remote(let code, _)
          where code == "already_claimed" || code == "missing_operation"
        {
          continue
        }
        let frame = claim.frame
        guard !Task.isCancelled,
          claim.permitsDelivery(
            elapsed: Double(
              SSHRemoteHelperBootstrapCoordinator.elapsedMilliseconds(since: claimStarted)) / 1_000),
          currentManagedToolResource(
            resource, sessionID: sessionID, paneID: paneID, stateID: stateID),
          frame.requestID.rawValue == id
        else { return }
        let result: RemoteNvimCommentResult
        do {
          guard let bridge = managedSSHRemoteTools.states[paneID]?.bridge else { return }
          result = receiveRemoteComment(try bridge.viewerComment(frame), generation: generation)
        } catch {
          result = .rejected("stale_tool_identity")
        }
        let rejection: String?
        let reason: RemoteToolBridgeDiagnosticReason
        switch result {
        case .accepted:
          rejection = nil
          reason = .actionCompleted
        case .rejected(let code):
          rejection = "tool_unavailable"
          reason = RemoteToolBridgeDiagnosticReason(rawValue: code) ?? .actionRejected
        }
        recordRemoteToolDiagnostic(
          .init(
            operation: .nvimComment, result: rejection == nil ? .succeeded : .rejected,
            reason: reason,
            toolKind: .nvim, durationMilliseconds: 0),
          paneContentID: paneID, generation: generation)
        do {
          try await operations.reply(resource, sessionID, id, viewerID, rejection)
        } catch {
          // Delivery may already have happened. The claimed request is never offered again.
          recordRemoteToolDiagnostic(
            .init(
              operation: .nvimComment, result: .rejected, reason: .acknowledgementFailed,
              toolKind: .nvim, durationMilliseconds: 0),
            paneContentID: paneID, generation: generation)
        }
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
