import Foundation
import IbudoCore

extension GhosttyTerminalRuntimeAdapter {
  internal func sshSessionExited(
    _ paneContentID: PaneContentID,
    generation: SSHProcessGeneration,
    report: TerminalProcessExitReport
  ) {
    sshProcessEvidenceHandler?(
      paneContentID,
      generation,
      .exited(status: report.status, runtimeDurationNanos: report.runtimeDurationNanos)
    )
    guard let handle = handles[paneContentID],
      handle.sshProcessGeneration == generation,
      handle.acceptsTerminalCloseCallback
    else {
      return
    }

    handle.clearSSHSessionAfterExit()
    handle.childExitReport = report
    emitProcessExitIfNeeded(for: handle)
  }

  internal func startSSHSessionIfNeeded(for handle: GhosttyTerminalHandle) -> Bool {
    guard let pendingSSHLaunch = handle.pendingSSHLaunch else {
      return true
    }

    let generation = pendingSSHLaunch.request.generation

    do {
      let sshSession = try sshSessionFactory.startSession(
        for: pendingSSHLaunch.request,
        terminalSession: pendingSSHLaunch.terminalSession,
        outputBridge: pendingSSHLaunch.outputBridge,
        onExec: { [weak self] in
          self?.sshProcessEvidenceHandler?(handle.paneContentID, generation, .execSucceeded)
        },
        onExit: { [weak self] report in
          self?.sshSessionExited(handle.paneContentID, generation: generation, report: report)
        }
      )
      pendingSSHLaunch.sessionBox.setSession(sshSession)
      handle.sshSession = sshSession
      handle.sshSessionBox = pendingSSHLaunch.sessionBox
      handle.pendingSSHLaunch = nil
      return true
    } catch {
      handle.pendingSSHLaunch = nil
      let code = (error as? SSHSessionLaunchError)?.code ?? .factorySetupFailed
      failSSHLaunch(handle, code: code)
      return false
    }
  }

  internal func failSSHLaunch(
    _ handle: GhosttyTerminalHandle,
    code: SSHProcessLaunchFailureCode
  ) {
    handle.state = .failed
    handle.failureCode = .terminalRuntimeUnavailable
    failedHosts[handle.paneContentID] = Self.makeFailedHostView(
      for: handle.paneContentID,
      code: .terminalRuntimeUnavailable
    )
    if let generation = handle.sshProcessGeneration {
      sshProcessEvidenceHandler?(handle.paneContentID, generation, .launchFailed(code))
    }
    lifecycleHandler?(handle.paneContentID, .failed, .terminalRuntimeUnavailable)
  }

}
