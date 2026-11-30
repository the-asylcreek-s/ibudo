import Foundation
import IbudoCore

extension TerminalRuntimeRegistry {
  public func bindManagedSSHTransferRequest(
    _ request:
      @escaping @Sendable (
        ServerSSHConnectionResource, String, String, Data, (@Sendable () async throws -> Void)?
      ) async throws -> Data
  ) {
    managedSSHTransferRequest = request
  }

  public func bindManagedSSHFilesRequest(
    _ request:
      @escaping @Sendable (ServerSSHConnectionResource, String, Data) async throws ->
      RemoteCapabilityFrame
  ) {
    managedSSHFilesRequest = request
  }

  /// Called when the user asks a pane whose managed SSH connection was lost to reconnect.
  public func bindManagedSSHReconnectHandler(_ handler: (@MainActor (PaneContentID) -> Void)?) {
    (adapter as? GhosttyTerminalRuntimeAdapter)?.managedSSHReconnectHandler = handler
  }

  public func managedSSHResource(for paneContentID: PaneContentID) -> ServerSSHConnectionResource? {
    sshRemoteCWDBindings[paneContentID]?.managedResource
  }

  public func beginManagedSSHPreparation(for paneContentID: PaneContentID) {
    publishSSHStartupProgress(
      SSHStartupProgress(paneContentID: paneContentID, processGeneration: SSHProcessGeneration()),
      reason: .started)
  }

  public func prepareManagedSSHTerminal(
    _ request: ManagedSSHTerminalPreparationRequest
  ) -> TerminalPrepareResult {
    if let entry = entries[request.paneContentID], entry.state != .destroyed {
      return entry.prepareResult
    }
    endSSHProcessRemoteCapability(for: request.paneContentID)
    entries[request.paneContentID] = Entry(
      paneContentID: request.paneContentID, state: .recorded,
      workspaceTabID: request.workspaceTabID, isSSH: true)
    let process = sshProcessLifecycleStore.beginGeneration(for: request.paneContentID)
    let binding = SSHRemoteCWDProcessBinding(
      processGeneration: process.generation, channel: nil, launchIdentity: request.launchIdentity,
      capabilityEnvironment: [:], managedResource: request.resource)
    sshRemoteCWDBindings[request.paneContentID] = binding
    let capability = SSHCapabilityConnectionGeneration()
    sshRemoteCapabilityGenerations[request.paneContentID] = capability
    let preparation = sshStartupProgressSnapshots[request.paneContentID]
    beginSSHStartupProgress(
      for: request.paneContentID, binding: binding,
      startedAt: preparation?.capabilityGeneration == nil && preparation?.isRunning == true
        ? preparation?.startedAt : nil)
    attachSSHStartupCapability(for: request.paneContentID, generation: capability)
    applySSHRemoteCapabilitySnapshot(
      SSHRemoteCapabilitySnapshot(paneContentID: request.paneContentID, generation: capability))
    let adapterResult = (adapter as? ManagedSSHTerminalRuntimeAdapter)?.prepareManagedSSH(
      request, generation: process.generation)
    let result: TerminalPrepareResult
    switch adapterResult {
    case .running(let pane):
      result = preparedResult(pane, state: .running, requestedPaneContentID: request.paneContentID)
    case .prepared(let pane, let state):
      result = preparedResult(pane, state: state, requestedPaneContentID: request.paneContentID)
    default:
      result = TerminalPrepareResult(
        handleID: request.paneContentID, paneContentID: request.paneContentID,
        state: .failed, failureCode: .terminalRuntimeUnavailable)
    }
    entries[request.paneContentID]?.state = result.state
    entries[request.paneContentID]?.failureCode = result.failureCode
    entries[request.paneContentID]?.prepareResult = result
    if result.failureCode != nil {
      sshProcessLifecycleStore.apply(
        .launchFailed(.runtimeUnavailable), paneContentID: request.paneContentID,
        generation: process.generation)
    }
    recordSurfaceLifecycle(for: request.paneContentID)
    return result
  }

  public func recordManagedSSHPreparationFailure(for paneContentID: PaneContentID) {
    if sshStartupProgressSnapshots[paneContentID] == nil {
      sshStartupProgressSnapshots[paneContentID] = SSHStartupProgress(
        paneContentID: paneContentID, processGeneration: SSHProcessGeneration())
    }
    let reason: SSHStartupFailure = sshRemoteCWDBindings[paneContentID]?.managedResource == nil
      ? .connectionFailed : .remoteServicesUnavailable(nil)
    clearManagedSSHProjection(for: paneContentID, reason: reason)
  }

  public func clearManagedSSHProjection(
    for paneContentID: PaneContentID,
    reason: SSHStartupFailure = .remoteServicesUnavailable(nil)
  ) {
    applySSHStartupEvent(.stopped(reason), for: paneContentID)
    guard let generation = sshRemoteCapabilityGenerations[paneContentID] else { return }
    applySSHRemoteCapabilitySnapshot(
      SSHRemoteCapabilitySnapshot(paneContentID: paneContentID, generation: generation))
    sshRemoteCWDTransitionRevisions[paneContentID, default: 0] &+= 1
    sshRemoteCWDSnapshots.removeValue(forKey: paneContentID)
    clearManagedSSHRemoteTools(for: paneContentID)
    sshRemoteCWDTransitionHandler?(paneContentID, nil)
  }

  public func applyManagedSSHConnection(
    _ snapshot: ServerSSHConnectionSnapshot, for paneContentID: PaneContentID
  ) {
    guard let binding = sshRemoteCWDBindings[paneContentID],
      binding.managedResource == snapshot.resource,
      let process = sshProcessLifecycleStore.snapshot(for: paneContentID),
      process.generation == binding.processGeneration,
      let generation = sshRemoteCapabilityGenerations[paneContentID]
    else { return }
    switch snapshot.state {
    case .authenticating, .connected:
      applySSHStartupEvent(
        snapshot.state == .authenticating ? .authenticating : .connected, for: paneContentID)
      if process.state == .launching {
        sshProcessLifecycleStore.apply(
          .execSucceeded, paneContentID: paneContentID, generation: process.generation)
      }
    case .disconnected, .failed, .lost:
      clearManagedSSHProjection(
        for: paneContentID,
        reason: snapshot.state == .disconnected ? .connectionEnded : .remoteServicesUnavailable(nil)
      )
      if process.state == .launching {
        sshProcessLifecycleStore.apply(
          .launchFailed(.runtimeUnavailable), paneContentID: paneContentID,
          generation: process.generation)
      } else if process.state == .running {
        sshProcessLifecycleStore.apply(
          .exited(
            status: .exited(code: Int32(clamping: snapshot.exitCode ?? 1)),
            runtimeDurationNanos: nil),
          paneContentID: paneContentID, generation: process.generation)
      }
      return
    case .disconnecting:
      clearManagedSSHProjection(for: paneContentID, reason: .connectionCancelled)
      return
    case .starting:
      applySSHStartupEvent(.startingSSH, for: paneContentID)
    case .accepted: break
    }
    let capability = SSHRemoteCapabilitySnapshot(
      ownerHelper: snapshot.helper, paneContentID: paneContentID, generation: generation)
    if capability.state == .bootstrapping {
      applySSHStartupEvent(.startingServices, for: paneContentID)
    }
    if sshRemoteCapabilitySnapshots[paneContentID] != capability {
      applySSHRemoteCapabilitySnapshot(capability)
    }
    let cwd = snapshot.helper.flatMap { helper in
      helper.cwd.flatMap { report in
        guard capability.state == .ready else { return nil as SSHRemoteCWDSnapshot? }
        return SSHRemoteCWDSnapshot(
          ownerReport: report, paneContentID: paneContentID,
          processGeneration: binding.processGeneration,
          capabilityConnectionGeneration: generation, remoteCapabilitySessionID: helper.sessionID,
          launchIdentity: binding.launchIdentity)
      }
    }
    if sshRemoteCWDSnapshots[paneContentID] != cwd {
      sshRemoteCWDTransitionRevisions[paneContentID, default: 0] &+= 1
      sshRemoteCWDSnapshots[paneContentID] = cwd
      applySSHStartupEvent(
        cwd == nil ? .directoryTrackingCleared : .directoryTrackingAccepted, for: paneContentID)
      sshRemoteCWDTransitionHandler?(paneContentID, cwd)
    }
  }
}
