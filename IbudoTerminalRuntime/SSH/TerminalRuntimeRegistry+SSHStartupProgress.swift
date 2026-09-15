import Foundation
import IbudoCore

extension TerminalRuntimeRegistry {
  public func bindSSHStartupProgressHandler(
    _ handler: (@MainActor (PaneContentID, SSHStartupProgress) -> Void)?
  ) {
    sshStartupProgressHandler = handler
  }

  public func sshStartupProgress(for paneContentID: PaneContentID) -> SSHStartupProgress? {
    sshStartupProgressSnapshots[paneContentID]
  }

  internal func beginSSHStartupProgress(
    for paneContentID: PaneContentID, binding: SSHRemoteCWDProcessBinding
  ) {
    sshStartupDeadlineTasks.removeValue(forKey: paneContentID)?.cancel()
    guard case .profile = binding.launchIdentity else {
      sshStartupProgressSnapshots[paneContentID] = nil
      return
    }
    publishSSHStartupProgress(
      SSHStartupProgress(
        paneContentID: paneContentID, processGeneration: binding.processGeneration))
    if sshRemoteCapabilityRuntime == nil {
      applySSHStartupEvent(.stopped(.remoteServicesUnavailable(nil)), for: paneContentID)
    }
  }

  internal func attachSSHStartupCapability(
    for paneContentID: PaneContentID, generation: SSHCapabilityConnectionGeneration
  ) {
    guard var progress = sshStartupProgressSnapshots[paneContentID] else { return }
    sshStartupDeadlineTasks.removeValue(forKey: paneContentID)?.cancel()
    if progress.capabilityGeneration != nil {
      progress = SSHStartupProgress(
        paneContentID: paneContentID, processGeneration: progress.processGeneration,
        capabilityGeneration: generation)
    } else {
      progress.attachCapabilityGeneration(generation)
    }
    publishSSHStartupProgress(progress)
  }

  internal func updateSSHStartupProcess(
    _ snapshot: SSHProcessLifecycleSnapshot, for paneContentID: PaneContentID
  ) {
    guard sshStartupProgressSnapshots[paneContentID]?.processGeneration == snapshot.generation
    else { return }
    switch snapshot.state {
    case .launchFailed: applySSHStartupEvent(.stopped(.connectionFailed), for: paneContentID)
    case .exited: applySSHStartupEvent(.stopped(.connectionEnded), for: paneContentID)
    case .cancelled: applySSHStartupEvent(.stopped(.connectionCancelled), for: paneContentID)
    case .notStarted, .launching, .running: break
    }
  }

  internal func updateSSHStartupCapability(_ snapshot: SSHRemoteCapabilitySnapshot) {
    guard
      sshStartupProgressSnapshots[snapshot.paneContentID]?.capabilityGeneration
        == snapshot.generation
    else { return }
    let event: SSHStartupEvent
    switch snapshot.state {
    case .probing: event = .checkingEnvironment
    case .startingHelper: event = .startingServices
    case .ready: event = .helperReady
    case .unavailable: event = .stopped(.remoteServicesUnavailable(snapshot.diagnostic))
    case .degraded: event = .stopped(.remoteServicesDegraded(snapshot.diagnostic))
    case .ended: event = .stopped(.remoteServicesEnded)
    case .notStarted, .evaluating, .bootstrapping: return
    }
    applySSHStartupEvent(event, for: snapshot.paneContentID)
  }

  internal func updateSSHStartupDiagnostic(
    _ diagnostic: SSHRemoteCapabilityDiagnosticEvent, for paneContentID: PaneContentID
  ) {
    let event: SSHStartupEvent
    switch (diagnostic.operation, diagnostic.result) {
    case (.probeHelper, .started): event = .checkingEnvironment
    case (.probeHelper, .succeeded): event = .environmentChecked
    case (.uploadHelper, .started), (.bootstrapHelper, .started): event = .installingIntegration
    case (.bootstrapHelper, .succeeded): event = .integrationInstalled
    case (.startPrimaryTransport, .started), (.startFilesystemTransport, .started):
      event = .startingServices
    default: return
    }
    applySSHStartupEvent(event, for: paneContentID)
  }

  internal func applySSHStartupEvent(
    _ event: SSHStartupEvent, for paneContentID: PaneContentID, at now: Date = Date()
  ) {
    guard var progress = sshStartupProgressSnapshots[paneContentID] else { return }
    let previous = progress
    progress.apply(
      event, processGeneration: progress.processGeneration,
      capabilityGeneration: progress.capabilityGeneration, at: now)
    guard previous != progress else { return }
    publishSSHStartupProgress(progress)
    if !progress.isRunning {
      sshStartupDeadlineTasks.removeValue(forKey: paneContentID)?.cancel()
    } else if let readyAt = progress.helperReadyAt, previous.helperReadyAt == nil {
      let processGeneration = progress.processGeneration
      let capabilityGeneration = progress.capabilityGeneration
      sshStartupDeadlineTasks[paneContentID] = Task { @MainActor [weak self] in
        try? await Task.sleep(
          for: .seconds(
            max(0, SSHStartupProgress.activationTimeout - Date().timeIntervalSince(readyAt))))
        guard !Task.isCancelled,
          let current = self?.sshStartupProgressSnapshots[paneContentID],
          current.processGeneration == processGeneration,
          current.capabilityGeneration == capabilityGeneration
        else { return }
        self?.applySSHStartupEvent(.activationDeadline, for: paneContentID)
      }
    }
  }

  private func publishSSHStartupProgress(_ progress: SSHStartupProgress) {
    sshStartupProgressSnapshots[progress.paneContentID] = progress
    sshStartupProgressHandler?(progress.paneContentID, progress)
  }
}
