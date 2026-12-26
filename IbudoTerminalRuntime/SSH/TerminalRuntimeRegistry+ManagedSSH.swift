import Foundation
import IbudoCore

extension TerminalRuntimeRegistry {
  public func bindManagedSSHHelperRetry(
    _ retry: @escaping @Sendable (ServerSSHConnectionResource) async throws -> Void
  ) {
    managedSSHHelperRetry = retry
  }

  @discardableResult
  public func retrySSHRemoteCapability(for paneContentID: PaneContentID) -> Bool {
    guard canRetrySSHRemoteCapability(for: paneContentID) else { return false }
    guard let resource = managedSSHResource(for: paneContentID), let retry = managedSSHHelperRetry
    else { return false }
    Task { try? await retry(resource) }
    return true
  }

  public func canRetrySSHRemoteCapability(for paneContentID: PaneContentID) -> Bool {
    guard let snapshot = sshRemoteCapabilitySnapshots[paneContentID],
      snapshot.state == .unavailable,
      let binding = sshRemoteCWDBindings[paneContentID],
      binding.managedResource != nil, managedSSHHelperRetry != nil,
      let process = sshProcessLifecycleStore.snapshot(for: paneContentID),
      process.generation == binding.processGeneration,
      process.state == .launching || process.state == .running
    else { return false }
    return true
  }

  public func bindManagedSSHTransferRequest(
    supportsFolders: @escaping @Sendable () async -> Bool = { false },
    _ request:
      @escaping @Sendable (
        ServerSSHConnectionResource, String, String, Data, (@Sendable () async throws -> Void)?
      ) async throws -> Data
  ) {
    managedSSHSupportsFolders = supportsFolders
    managedSSHTransferRequest = request
  }

  public func bindManagedSSHFilesRequest(
    _ request:
      @escaping @Sendable (ServerSSHConnectionResource, String, Data) async throws ->
      RemoteCapabilityFrame
  ) {
    managedSSHFilesRequest = request
  }

  public func bindManagedSSHIndexRequest(
    _ request:
      @escaping @Sendable (ServerSSHConnectionResource, String, SSHFileIndexRequest) async throws ->
      SSHFileIndexResponse
  ) {
    managedSSHIndexRequest = request
  }

  public func managedSSHResource(for paneContentID: PaneContentID) -> ServerSSHConnectionResource? {
    sshRemoteCWDBindings[paneContentID]?.managedResource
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
    let generation = SSHProcessGeneration(managed: request.resource)
    let binding = SSHRemoteCWDProcessBinding(
      processGeneration: generation, launchIdentity: request.launchIdentity,
      managedResource: request.resource)
    sshRemoteCWDBindings[request.paneContentID] = binding
    let capability =
      UUID(uuidString: request.resource.generation)
      .map { SSHCapabilityConnectionGeneration(id: $0) } ?? SSHCapabilityConnectionGeneration()
    sshRemoteCapabilityGenerations[request.paneContentID] = capability
    applySSHRemoteCapabilitySnapshot(
      SSHRemoteCapabilitySnapshot(paneContentID: request.paneContentID, generation: capability))
    let adapterResult = (adapter as? ManagedSSHTerminalRuntimeAdapter)?.prepareManagedSSH(
      request, generation: generation)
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
    recordSurfaceLifecycle(for: request.paneContentID)
    return result
  }

  public func clearManagedSSHProjection(for paneContentID: PaneContentID) {
    guard let generation = sshRemoteCapabilityGenerations[paneContentID] else { return }
    applySSHRemoteCapabilitySnapshot(
      SSHRemoteCapabilitySnapshot(paneContentID: paneContentID, generation: generation))
    sshRemoteCWDTransitionRevisions[paneContentID, default: 0] &+= 1
    sshRemoteCWDSnapshots.removeValue(forKey: paneContentID)
    sshRemoteFallbackCWDs.removeValue(forKey: paneContentID)
    clearManagedSSHRemoteTools(for: paneContentID)
    sshRemoteCWDTransitionHandler?(paneContentID, nil, nil)
  }

  public func applyManagedSSHConnection(
    _ snapshot: ServerSSHConnectionSnapshot, for paneContentID: PaneContentID
  ) {
    sshProcessLifecycleStore.publishManaged(snapshot, for: paneContentID)
    let progress = SSHStartupProgress(paneContentID: paneContentID, managed: snapshot)
    if sshStartupProgressSnapshots[paneContentID] != progress {
      publishSSHStartupProgress(progress)
    }
    guard let binding = sshRemoteCWDBindings[paneContentID],
      binding.managedResource == snapshot.resource,
      let process = sshProcessLifecycleStore.snapshot(for: paneContentID),
      process.generation == binding.processGeneration,
      var generation = sshRemoteCapabilityGenerations[paneContentID]
    else { return }
    if snapshot.isDown || snapshot.state == .disconnecting {
      clearManagedSSHProjection(for: paneContentID)
      return
    }
    if let helperID = snapshot.helper.flatMap({ UUID(uuidString: $0.sessionID) }) {
      let helperGeneration = SSHCapabilityConnectionGeneration(id: helperID)
      if generation != helperGeneration {
        clearManagedSSHRemoteTools(for: paneContentID)
        generation = helperGeneration
        sshRemoteCapabilityGenerations[paneContentID] = generation
        applySSHRemoteCapabilitySnapshot(
          SSHRemoteCapabilitySnapshot(paneContentID: paneContentID, generation: generation))
      }
    }
    let capability = SSHRemoteCapabilitySnapshot(
      ownerHelper: snapshot.helper, paneContentID: paneContentID, generation: generation)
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
    let fallback =
      capability.state == .ready
      ? RemoteLocation(
        helperFallbackPath: snapshot.helper?.fallbackCwd,
        launchIdentity: binding.launchIdentity)
      : nil
    let fallbackChanged = sshRemoteFallbackCWDs[paneContentID] != fallback
    sshRemoteFallbackCWDs[paneContentID] = fallback
    let cwdChanged = sshRemoteCWDSnapshots[paneContentID] != cwd
    sshRemoteCWDSnapshots[paneContentID] = cwd
    if cwdChanged || fallbackChanged {
      sshRemoteCWDTransitionRevisions[paneContentID, default: 0] &+= 1
      sshRemoteCWDTransitionHandler?(paneContentID, cwd, fallback)
    }
  }
}
