import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoTerminalRuntime

extension IbudoRuntime {
  func terminalContextProviderSnapshot() -> TerminalContextProviderStoreSnapshot {
    terminalToolRuntimeCoordinator.terminalContextProviderSnapshot()
  }

  func recordNvimTerminalContextProvider(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) {
    terminalToolRuntimeCoordinator.recordNvimTerminalContextProvider(provider, for: paneID)
  }

  func recordNvimRegistration(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) -> Bool {
    terminalToolRuntimeCoordinator.recordNvimRegistration(provider, for: paneID)
  }

  func recordNvimUpdate(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) -> Bool {
    terminalToolRuntimeCoordinator.recordNvimUpdate(provider, for: paneID)
  }

  func recordNvimHeartbeat(
    surfaceIdentity: NvimTerminalSurfaceIdentity,
    instanceID: String,
    lastSeenAt: Date,
    staleAfter: TimeInterval,
    receivedAt: Date,
    for paneID: PaneContentID
  ) -> Bool {
    terminalToolRuntimeCoordinator.recordNvimHeartbeat(
      surfaceIdentity: surfaceIdentity,
      instanceID: instanceID,
      lastSeenAt: lastSeenAt,
      staleAfter: staleAfter,
      receivedAt: receivedAt,
      for: paneID
    )
  }

  func unregisterNvimProvider(
    surfaceIdentity: NvimTerminalSurfaceIdentity,
    instanceID: String,
    for paneID: PaneContentID
  ) -> Bool {
    terminalToolRuntimeCoordinator.unregisterNvimProvider(
      surfaceIdentity: surfaceIdentity,
      instanceID: instanceID,
      for: paneID
    )
  }

  func nvimProvider(
    surfaceIdentity: NvimTerminalSurfaceIdentity,
    for paneID: PaneContentID
  ) -> NvimTerminalContextProviderSnapshot {
    terminalToolRuntimeCoordinator.nvimProvider(surfaceIdentity: surfaceIdentity, for: paneID)
  }

  func nvimSurfaceIdentities(for paneID: PaneContentID) -> [NvimTerminalSurfaceIdentity] {
    terminalToolRuntimeCoordinator.nvimSurfaceIdentities(for: paneID)
  }

  func nvimTmuxPaneValidationFailure(
    _ identity: NvimTmuxTerminalSurfaceIdentity,
    for paneID: PaneContentID
  ) async -> LocalControlNvimTmuxIdentityValidationFailure? {
    await terminalToolRuntimeCoordinator.nvimTmuxPaneValidationFailure(identity, for: paneID)
  }

  func recordTmuxTerminalContextProvider(
    _ provider: TmuxTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) {
    terminalToolRuntimeCoordinator.recordTmuxTerminalContextProvider(provider, for: paneID)
  }

  func recordTmuxIdentityHint(_ hint: TmuxTerminalIdentityHint, instanceID: String) -> Bool {
    terminalToolRuntimeCoordinator.recordTmuxIdentityHint(hint, instanceID: instanceID)
  }

  func recordTmuxIdentityHintResult(
    _ hint: TmuxTerminalIdentityHint,
    instanceID: String
  ) -> TmuxIdentityRecordResult {
    terminalToolRuntimeCoordinator.recordTmuxIdentityHintResult(hint, instanceID: instanceID)
  }

  func updateTmuxIdentityHint(_ hint: TmuxTerminalIdentityHint, instanceID: String) -> Bool {
    terminalToolRuntimeCoordinator.updateTmuxIdentityHint(hint, instanceID: instanceID)
  }

  func updateTmuxIdentityHintResult(
    _ hint: TmuxTerminalIdentityHint,
    instanceID: String
  ) -> TmuxIdentityRecordResult {
    terminalToolRuntimeCoordinator.updateTmuxIdentityHintResult(hint, instanceID: instanceID)
  }

  func refreshTmuxIdentityHint(
    instanceID: String,
    observedAt: Date,
    for paneID: PaneContentID
  ) -> Bool {
    terminalToolRuntimeCoordinator.refreshTmuxIdentityHint(
      instanceID: instanceID,
      observedAt: observedAt,
      for: paneID
    )
  }

  func unregisterTmuxIdentityHint(instanceID: String, for paneID: PaneContentID) -> Bool {
    terminalToolRuntimeCoordinator.unregisterTmuxIdentityHint(
      instanceID: instanceID,
      for: paneID
    )
  }

  func tmuxIdentityHint(for paneID: PaneContentID) -> TmuxTerminalIdentityHint? {
    terminalToolRuntimeCoordinator.tmuxIdentityHint(for: paneID)
  }

  func removeTerminalContextProviders(for paneID: PaneContentID) {
    terminalToolRuntimeCoordinator.removeTerminalContextProviders(for: paneID)
  }

  func removeTerminalContextProviders(for paneIDs: [PaneContentID]) {
    terminalToolRuntimeCoordinator.removeTerminalContextProviders(for: paneIDs)
  }

  func removeTerminalContextProviders(in tabID: WorkspaceTabID) {
    terminalToolRuntimeCoordinator.removeTerminalContextProviders(in: tabID)
  }
}

extension TerminalToolRuntimeCoordinator {
  func terminalContextProviderSnapshot() -> TerminalContextProviderStoreSnapshot {
    terminalContextProviders.snapshot()
  }

  func recordNvimTerminalContextProvider(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) {
    terminalContextProviders.recordNvimProvider(provider, for: paneID)
    terminalContextProviderDidMutate()
  }

  func recordNvimRegistration(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) -> Bool {
    let didMutate = terminalContextProviders.recordNvimRegistration(provider, for: paneID)
    if didMutate {
      terminalContextProviderDidMutate(recordingLocalControlMutation: false)
    }
    return didMutate
  }

  func recordNvimUpdate(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) -> Bool {
    let didMutate = terminalContextProviders.recordNvimUpdate(provider, for: paneID)
    if didMutate {
      terminalContextProviderDidMutate(recordingLocalControlMutation: false)
    }
    return didMutate
  }

  func recordNvimHeartbeat(
    surfaceIdentity: NvimTerminalSurfaceIdentity,
    instanceID: String,
    lastSeenAt: Date,
    staleAfter: TimeInterval,
    receivedAt: Date,
    for paneID: PaneContentID
  ) -> Bool {
    let didMutate = terminalContextProviders.recordNvimHeartbeat(
      surfaceIdentity: surfaceIdentity,
      instanceID: instanceID,
      lastSeenAt: lastSeenAt,
      staleAfter: staleAfter,
      receivedAt: receivedAt,
      for: paneID
    )
    if didMutate {
      terminalContextProviderDidMutate(recordingLocalControlMutation: false)
    }
    return didMutate
  }

  func unregisterNvimProvider(
    surfaceIdentity: NvimTerminalSurfaceIdentity,
    instanceID: String,
    for paneID: PaneContentID
  ) -> Bool {
    let didMutate = terminalContextProviders.unregisterNvimProvider(
      surfaceIdentity: surfaceIdentity,
      instanceID: instanceID,
      for: paneID
    )
    if didMutate {
      terminalContextProviderDidMutate(recordingLocalControlMutation: false)
    }
    return didMutate
  }

  func nvimProvider(
    surfaceIdentity: NvimTerminalSurfaceIdentity,
    for paneID: PaneContentID
  ) -> NvimTerminalContextProviderSnapshot {
    terminalContextProviders.nvimProvider(surfaceIdentity: surfaceIdentity, for: paneID)
  }

  func nvimSurfaceIdentities(for paneID: PaneContentID) -> [NvimTerminalSurfaceIdentity] {
    terminalContextProviders.nvimSurfaceIdentities(for: paneID)
  }

  func nvimTmuxPaneValidationFailure(
    _ identity: NvimTmuxTerminalSurfaceIdentity,
    for paneID: PaneContentID
  ) async -> LocalControlNvimTmuxIdentityValidationFailure? {
    guard currentPaneKind(for: paneID) == .terminal,
      let executableURL = tmuxContextProvider.executableResolver(identity.serverPID)
    else {
      return .paneMissing
    }
    let result = await tmuxContextProvider.runner.run(
      TmuxCommandRequest(
        executableURL: executableURL,
        argv: LocalControlNvimTmuxPaneProbe.argv(for: identity),
        timeout: tmuxContextProvider.timeout
      )
    )
    guard case .success(let output) = result else {
      return .paneMissing
    }
    return LocalControlNvimTmuxPaneProbe.validationFailure(output, identity: identity)
  }

  func recordTmuxTerminalContextProvider(
    _ provider: TmuxTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) {
    let previous = terminalContextProviders.snapshot().tmuxProvider(for: paneID)
    terminalContextProviders.recordTmuxProvider(provider, for: paneID)
    if let binding = TmuxEventBinding(paneID: paneID, provider: provider) {
      tmuxEventForwarder.reconcile(
        binding, for: paneID,
        executableURL: tmuxContextProvider.executableResolver(binding.session.serverPID))
    } else {
      tmuxEventForwarder.invalidateUnlessMatching(
        terminalContextProviders.tmuxIdentityHint(for: paneID), for: paneID)
    }
    if !Self.tmuxProviderSemanticallyMatches(previous, provider) {
      terminalContextProviderDidMutate()
    }
  }

  private static func tmuxProviderSemanticallyMatches(
    _ previous: TmuxTerminalContextProviderSnapshot,
    _ current: TmuxTerminalContextProviderSnapshot
  ) -> Bool {
    if let staleAfter = previous.staleAfter,
      Date().timeIntervalSince1970 > staleAfter
    {
      return false
    }
    var lhs = previous
    var rhs = current
    lhs.lastSeenAt = nil
    rhs.lastSeenAt = nil
    lhs.staleAfter = nil
    rhs.staleAfter = nil
    return lhs == rhs
  }

  func recordTmuxIdentityHint(_ hint: TmuxTerminalIdentityHint, instanceID: String) -> Bool {
    recordTmuxIdentityHintResult(hint, instanceID: instanceID).isAccepted
  }

  func recordTmuxIdentityHintResult(
    _ hint: TmuxTerminalIdentityHint,
    instanceID: String
  ) -> TmuxIdentityRecordResult {
    let mutation = terminalContextProviders.registerTmuxIdentity(hint, instanceID: instanceID)
    if mutation.didChangeContext {
      tmuxEventForwarder.invalidateUnlessMatching(hint, for: hint.paneContentID)
      terminalContextProviderDidMutate(recordingLocalControlMutation: false)
    }
    return mutation.result
  }

  func updateTmuxIdentityHint(_ hint: TmuxTerminalIdentityHint, instanceID: String) -> Bool {
    updateTmuxIdentityHintResult(hint, instanceID: instanceID).isAccepted
  }

  func updateTmuxIdentityHintResult(
    _ hint: TmuxTerminalIdentityHint,
    instanceID: String
  ) -> TmuxIdentityRecordResult {
    let mutation = terminalContextProviders.updateTmuxIdentity(hint, instanceID: instanceID)
    if mutation.didChangeContext {
      tmuxEventForwarder.invalidateUnlessMatching(hint, for: hint.paneContentID)
      terminalContextProviderDidMutate(recordingLocalControlMutation: false)
    }
    return mutation.result
  }

  func refreshTmuxIdentityHint(
    instanceID: String,
    observedAt: Date,
    for paneID: PaneContentID
  ) -> Bool {
    guard terminalContextProviders.refreshTmuxIdentity(
      instanceID: instanceID,
      observedAt: observedAt,
      for: paneID
    ) else { return false }
    scheduleTmuxContextRefreshIfNeeded(for: paneID, refreshEvenIfAvailable: true)
    return true
  }

  func unregisterTmuxIdentityHint(instanceID: String, for paneID: PaneContentID) -> Bool {
    let didMutate = terminalContextProviders.unregisterTmuxIdentity(
      instanceID: instanceID,
      for: paneID
    )
    if didMutate {
      tmuxEventForwarder.remove(paneID)
      terminalContextProviderDidMutate(recordingLocalControlMutation: false)
    }
    return didMutate
  }

  func tmuxIdentityHint(for paneID: PaneContentID) -> TmuxTerminalIdentityHint? {
    terminalContextProviders.tmuxIdentityHint(for: paneID)
  }

  func removeTerminalContextProviders(for paneID: PaneContentID) {
    terminalContextProviders.removeProviders(for: paneID)
    tmuxEventForwarder.remove(paneID)
    terminalContextProviderDidMutate()
  }

  func removeTerminalContextProviders(for paneIDs: [PaneContentID]) {
    for paneID in paneIDs {
      removeTerminalContextProviders(for: paneID)
    }
  }

  func removeTerminalContextProviders(in tabID: WorkspaceTabID) {
    guard let store = tabStore(containing: tabID),
      let tab = store.tabs.first(where: { $0.id == tabID })
    else {
      return
    }
    for pane in tab.paneContents where pane.kind == .terminal {
      removeTerminalContextProviders(for: pane.id)
    }
  }

}
