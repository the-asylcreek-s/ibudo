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
