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
    instanceID: String,
    lastSeenAt: Date,
    staleAfter: TimeInterval,
    receivedAt: Date,
    for paneID: PaneContentID
  ) -> Bool {
    terminalToolRuntimeCoordinator.recordNvimHeartbeat(
      instanceID: instanceID,
      lastSeenAt: lastSeenAt,
      staleAfter: staleAfter,
      receivedAt: receivedAt,
      for: paneID
    )
  }

  func unregisterNvimProvider(instanceID: String, for paneID: PaneContentID) -> Bool {
    terminalToolRuntimeCoordinator.unregisterNvimProvider(
      instanceID: instanceID,
      for: paneID
    )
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
    instanceID: String,
    lastSeenAt: Date,
    staleAfter: TimeInterval,
    receivedAt: Date,
    for paneID: PaneContentID
  ) -> Bool {
    let didMutate = terminalContextProviders.recordNvimHeartbeat(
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

  func unregisterNvimProvider(instanceID: String, for paneID: PaneContentID) -> Bool {
    let didMutate = terminalContextProviders.unregisterNvimProvider(
      instanceID: instanceID,
      for: paneID
    )
    if didMutate {
      terminalContextProviderDidMutate(recordingLocalControlMutation: false)
    }
    return didMutate
  }

  func recordTmuxTerminalContextProvider(
    _ provider: TmuxTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) {
    terminalContextProviders.recordTmuxProvider(provider, for: paneID)
    terminalContextProviderDidMutate()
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
      terminalContextProviderDidMutate(recordingLocalControlMutation: false)
    }
    return mutation.result
  }

  func refreshTmuxIdentityHint(
    instanceID: String,
    observedAt: Date,
    for paneID: PaneContentID
  ) -> Bool {
    terminalContextProviders.refreshTmuxIdentity(
      instanceID: instanceID,
      observedAt: observedAt,
      for: paneID
    )
  }

  func unregisterTmuxIdentityHint(instanceID: String, for paneID: PaneContentID) -> Bool {
    let didMutate = terminalContextProviders.unregisterTmuxIdentity(
      instanceID: instanceID,
      for: paneID
    )
    if didMutate {
      terminalContextProviderDidMutate(recordingLocalControlMutation: false)
    }
    return didMutate
  }

  func tmuxIdentityHint(for paneID: PaneContentID) -> TmuxTerminalIdentityHint? {
    terminalContextProviders.tmuxIdentityHint(for: paneID)
  }

  func removeTerminalContextProviders(for paneID: PaneContentID) {
    terminalContextProviders.removeProviders(for: paneID)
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
