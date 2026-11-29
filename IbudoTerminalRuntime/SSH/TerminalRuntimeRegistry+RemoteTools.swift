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
  func bindRemoteCommentHandler(
    for paneContentID: PaneContentID, generation: SSHCapabilityConnectionGeneration,
    handler: @escaping RemoteNvimCommentHandler)
  func performRemoteToolAction(_ action: RemoteToolActionRequest) async throws
}

extension SSHRemoteToolRuntimeManaging {
  public func bindRemoteCommentHandler(
    for paneContentID: PaneContentID, generation: SSHCapabilityConnectionGeneration,
    handler: @escaping RemoteNvimCommentHandler
  ) {}
}

extension TerminalRuntimeRegistry {
  public func bindRemoteCommentHandler(
    _ handler: @escaping @MainActor (RemoteNvimCommentRequest) async -> RemoteNvimCommentResult
  ) {
    remoteCommentHandler = handler
  }

  internal func receiveRemoteComment(
    _ request: RemoteNvimCommentRequest, generation: SSHCapabilityConnectionGeneration
  ) async -> RemoteNvimCommentResult {
    let paneID = PaneContentID(request.address.paneContentID)
    guard !Task.isCancelled, sshRemoteCapabilityGenerations[paneID] == generation,
      !generation.isEnded, let tools = remoteToolSnapshots[paneID], tools.isFresh(at: Date()),
      tools.address == request.address.session, tools.registrations.contains(where: request.matches)
    else { return .rejected("stale_tool_identity") }
    return await remoteCommentHandler?(request) ?? .rejected("tool_unavailable")
  }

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
    if managedSSHResource(for: paneID) != nil {
      let started = ContinuousClock.now
      do {
        try await performManagedSSHRemoteToolAction(action)
        recordManagedRemoteToolAction(action, started: started, error: nil)
      } catch {
        recordManagedRemoteToolAction(action, started: started, error: error)
        throw error
      }
      return
    }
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
