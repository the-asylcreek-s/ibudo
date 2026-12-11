import Foundation
import IbudoCore

extension GhosttyTerminalRuntimeAdapter {
  func supportsSSHSecretDelivery(
    to paneContentID: PaneContentID,
    expectedGeneration: SSHProcessGeneration
  ) -> Bool {
    guard let handle = handles[paneContentID],
      handle.state == .running,
      handle.sshProcessGeneration == expectedGeneration,
      let session = handle.sshSession,
      session.generation == expectedGeneration,
      !session.isClosed
    else {
      return false
    }
    return true
  }

  func deliverSSHSecret(
    _ bytes: Data,
    to paneContentID: PaneContentID,
    expectedGeneration: SSHProcessGeneration
  ) -> SSHSecretDeliveryResult {
    guard let handle = handles[paneContentID],
      handle.state == .running,
      handle.sshProcessGeneration == expectedGeneration,
      let session = handle.sshSession,
      session.generation == expectedGeneration,
      !session.isClosed
    else {
      return .unavailable
    }

    return session.writeSecret(bytes, expectedGeneration: expectedGeneration)
  }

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
    // The handle owns the session, so capturing the handle here would keep it,
    // its controller, and the controller's managed config file alive.
    let paneContentID = handle.paneContentID

    do {
      let sshSession = try sshSessionFactory.startSession(
        for: pendingSSHLaunch.request,
        terminalSession: pendingSSHLaunch.terminalSession,
        outputBridge: pendingSSHLaunch.outputBridge,
        onExec: { [weak self] in
          self?.sshProcessEvidenceHandler?(paneContentID, generation, .execSucceeded)
        },
        onExit: { [weak self] report in
          self?.sshSessionExited(paneContentID, generation: generation, report: report)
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
