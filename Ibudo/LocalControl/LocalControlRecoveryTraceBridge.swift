import IbudoCommands
import IbudoCore

@MainActor
extension LocalControlEndpoint {
  func recordTmuxRecoveryStarted(
    _ recovery: LocalControlRecoveryTracePayload?,
    target: LocalControlResolvedTarget,
    paneID: PaneContentID,
    requestID: String,
    instanceID: String,
    tmuxPaneID: String?
  ) {
    guard let recovery else {
      return
    }
    if recovery.wasSuspended {
      recordTmuxRecovery(
        .suspended,
        recovery: recovery,
        target: target,
        paneID: paneID,
        requestID: requestID,
        instanceID: instanceID,
        tmuxPaneID: tmuxPaneID,
        providerStatus: .notRegistered
      )
    }
    recordTmuxRecovery(
      .started,
      recovery: recovery,
      target: target,
      paneID: paneID,
      requestID: requestID,
      instanceID: instanceID,
      tmuxPaneID: tmuxPaneID,
      providerStatus: .notRegistered
    )
  }

  func recordTmuxRecoveryFinished(
    _ event: TmuxRecoveryTraceEvent,
    recovery: LocalControlRecoveryTracePayload?,
    target: LocalControlResolvedTarget,
    paneID: PaneContentID,
    requestID: String,
    instanceID: String,
    tmuxPaneID: String?,
    providerStatus: TerminalContextProviderStatus
  ) {
    guard let recovery else {
      return
    }
    recordTmuxRecovery(
      event,
      recovery: recovery,
      target: target,
      paneID: paneID,
      requestID: requestID,
      instanceID: instanceID,
      tmuxPaneID: tmuxPaneID,
      providerStatus: providerStatus
    )
  }

  func recordNvimRecoveryStarted(
    _ recovery: LocalControlRecoveryTracePayload?,
    target: LocalControlResolvedTarget,
    paneID: PaneContentID,
    requestID: String,
    instanceID: String,
    tmuxPaneID: String?
  ) {
    guard let recovery else {
      return
    }
    recordNvimRecovery(
      .started,
      recovery: recovery,
      target: target,
      paneID: paneID,
      requestID: requestID,
      instanceID: instanceID,
      tmuxPaneID: tmuxPaneID,
      providerStatus: .notRegistered
    )
    if recovery.attempt > 1 {
      recordNvimRecovery(
        .waitingForBinding,
        recovery: recovery,
        target: target,
        paneID: paneID,
        requestID: requestID,
        instanceID: instanceID,
        tmuxPaneID: tmuxPaneID,
        providerStatus: .notRegistered
      )
    }
  }

  func recordNvimRecoveryFinished(
    _ event: NvimRecoveryTraceEvent,
    recovery: LocalControlRecoveryTracePayload?,
    target: LocalControlResolvedTarget,
    paneID: PaneContentID,
    requestID: String,
    instanceID: String,
    tmuxPaneID: String?,
    providerStatus: TerminalContextProviderStatus
  ) {
    guard let recovery else {
      return
    }
    recordNvimRecovery(
      event,
      recovery: recovery,
      target: target,
      paneID: paneID,
      requestID: requestID,
      instanceID: instanceID,
      tmuxPaneID: tmuxPaneID,
      providerStatus: providerStatus
    )
  }

  private func recordTmuxRecovery(
    _ event: TmuxRecoveryTraceEvent,
    recovery: LocalControlRecoveryTracePayload,
    target: LocalControlResolvedTarget,
    paneID: PaneContentID,
    requestID: String,
    instanceID: String,
    tmuxPaneID: String?,
    providerStatus: TerminalContextProviderStatus
  ) {
    tmuxTraceRecorder?.recordRecovery(
      event,
      workspaceID: target.workspaceID,
      workspaceTabID: target.workspaceTabID,
      paneID: paneID,
      instanceID: instanceID,
      reason: recovery.reason,
      attempt: recovery.attempt,
      bindingEpoch: recovery.bindingEpoch,
      tmuxPaneID: tmuxPaneID,
      providerStatus: providerStatus,
      requestID: requestID
    )
  }

  private func recordNvimRecovery(
    _ event: NvimRecoveryTraceEvent,
    recovery: LocalControlRecoveryTracePayload,
    target: LocalControlResolvedTarget,
    paneID: PaneContentID,
    requestID: String,
    instanceID: String,
    tmuxPaneID: String?,
    providerStatus: TerminalContextProviderStatus
  ) {
    nvimTraceRecorder?.recordRecovery(
      event,
      workspaceID: target.workspaceID,
      workspaceTabID: target.workspaceTabID,
      paneID: paneID,
      instanceID: instanceID,
      reason: recovery.reason,
      attempt: recovery.attempt,
      bindingEpoch: recovery.bindingEpoch,
      tmuxPaneID: tmuxPaneID,
      providerStatus: providerStatus,
      requestID: requestID
    )
  }
}
