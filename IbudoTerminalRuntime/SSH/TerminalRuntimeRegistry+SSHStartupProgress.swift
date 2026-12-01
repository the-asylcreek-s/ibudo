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
    for paneContentID: PaneContentID, binding: SSHRemoteCWDProcessBinding, startedAt: Date? = nil
  ) {
    sshStartupDeadlineTasks.removeValue(forKey: paneContentID)?.cancel()
    guard case .profile = binding.launchIdentity else {
      sshStartupProgressSnapshots[paneContentID] = nil
      return
    }
    publishSSHStartupProgress(
      SSHStartupProgress(
        paneContentID: paneContentID, processGeneration: binding.processGeneration,
        startedAt: startedAt ?? Date()),
      reason: .started)
    // A managed connection's owner runs the helper and reports its state; no local runtime needed.
    if sshRemoteCapabilityRuntime == nil, binding.managedResource == nil {
      applySSHStartupEvent(.stopped(.remoteServicesUnavailable(nil)), for: paneContentID)
    }
  }

  internal func attachSSHStartupCapability(
    for paneContentID: PaneContentID, generation: SSHCapabilityConnectionGeneration
  ) {
    guard var progress = sshStartupProgressSnapshots[paneContentID], !progress.isManaged else { return }
    sshStartupDeadlineTasks.removeValue(forKey: paneContentID)?.cancel()
    progress.attachCapabilityGeneration(generation)
    publishSSHStartupProgress(progress, reason: .capabilityRestarted)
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
    case (.uploadHelper, .started), (.bootstrapHelper, .started),
      (.installShellIntegration, .started):
      event = .installingIntegration
    case (.installShellIntegration, .succeeded), (.installShellIntegration, .reused):
      event = .integrationInstalled
    case (.installToolIntegrations, .started): event = .toolIntegration(.installing)
    case (.installToolIntegrations, .succeeded): event = .toolIntegration(.installed)
    case (.installToolIntegrations, .reused): event = .toolIntegration(.reused)
    case (.installToolIntegrations, .failed), (.installToolIntegrations, .cancelled):
      event = .toolIntegration(.failed)
    case (.startPrimaryTransport, .started), (.startFilesystemTransport, .started):
      event = .startingServices
    default: return
    }
    applySSHStartupEvent(event, for: paneContentID)
  }

  internal func applySSHStartupEvent(
    _ event: SSHStartupEvent, for paneContentID: PaneContentID, at now: Date = Date()
  ) {
    guard var progress = sshStartupProgressSnapshots[paneContentID], !progress.isManaged else { return }
    let previous = progress
    progress.apply(
      event, processGeneration: progress.processGeneration,
      capabilityGeneration: progress.capabilityGeneration, at: now)
    guard previous != progress else { return }
    publishSSHStartupProgress(progress, reason: SSHStartupDiagnosticReason(event), at: now)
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

  internal func publishSSHStartupProgress(
    _ progress: SSHStartupProgress, reason: SSHStartupDiagnosticReason, at now: Date = Date()
  ) {
    let previous = sshStartupProgressSnapshots[progress.paneContentID]
    let newAttempt =
      previous?.processGeneration != progress.processGeneration
      || (previous?.capabilityGeneration != nil
        && previous?.capabilityGeneration != progress.capabilityGeneration)
    if newAttempt || previous?.phase != progress.phase {
      let diagnostic = SSHStartupDiagnostic(progress: progress, reason: reason, at: now)
      let entry = entries[progress.paneContentID]
      traceRecorder?(
        TerminalRuntimeTraceEvent(
          name: "terminal.ssh.startup_transition", workspaceTabID: entry?.workspaceTabID,
          paneContentID: progress.paneContentID, state: entry?.state ?? .recorded,
          metadataAttributes: diagnostic.traceAttributes))
    }
    sshStartupProgressSnapshots[progress.paneContentID] = progress
    sshStartupProgressHandler?(progress.paneContentID, progress)
  }
}
