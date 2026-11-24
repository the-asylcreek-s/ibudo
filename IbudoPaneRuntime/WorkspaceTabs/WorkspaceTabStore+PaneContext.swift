import Foundation
import IbudoCore

extension WorkspaceTabStore {
  func replaceFocusedTerminalContext(_ context: TerminalPaneContext) {
    guard let tabIndex = tabs.firstIndex(where: { $0.id == selectedTabID }) else {
      return
    }

    let focusedPaneID = tabs[tabIndex].focusState.selectedPaneContentID
    let lastTerminalPaneID = tabs[tabIndex].focusState.lastFocusedTerminalLikePaneContentID
    guard let paneID = focusedPaneID ?? lastTerminalPaneID else {
      return
    }
    guard let paneIndex = tabs[tabIndex].paneContents.firstIndex(where: { $0.id == paneID }) else {
      return
    }
    guard tabs[tabIndex].paneContents[paneIndex].kind == .terminal else {
      return
    }

    tabs[tabIndex].paneContents[paneIndex].terminalContext = context
  }

  @discardableResult
  public func updateSSHServerConnection(
    resource: ServerSSHConnectionResource?, pending: ServerSSHPendingConnection?,
    for paneContentID: PaneContentID
  ) -> Bool {
    updateSSHTerminalContext(for: paneContentID) { context in
      context.serverResource = resource
      context.pendingServerConnection = pending
    }
  }

  @discardableResult
  public func updateSSHClosePending(_ closePending: Bool, for paneContentID: PaneContentID) -> Bool
  {
    updateSSHTerminalContext(for: paneContentID) { context in
      context.closePending = closePending
    }
  }

  @discardableResult
  public func recordTerminalReportedCWD(
    _ cwd: String,
    for paneContentID: PaneContentID
  ) -> Bool {
    updateTerminalContext(for: paneContentID) { context in
      context.reportedCWD = cwd
    }
  }

  @discardableResult
  public func recordTerminalProgramTitle(
    _ title: String,
    for paneContentID: PaneContentID,
    acceptedAt: Date = Date()
  ) -> Bool {
    updateTerminalContext(for: paneContentID) { context in
      context.titleMetadata = TerminalTitleMetadata(
        programTitle: title,
        lastReportedTitle: title,
        lastAcceptedAt: acceptedAt
      )
    }
  }

  @discardableResult
  public func recordSSHTerminalProgramTitle(
    _ title: String,
    for paneContentID: PaneContentID,
    acceptedAt: Date = Date()
  ) -> Bool {
    updateSSHTerminalContext(for: paneContentID) { context in
      context.titleMetadata = TerminalTitleMetadata(
        programTitle: title,
        lastReportedTitle: title,
        lastAcceptedAt: acceptedAt
      )
    }
  }

  @discardableResult
  public func updateSSHTerminalProcessState(
    _ state: SSHProcessState,
    for paneContentID: PaneContentID
  ) -> Bool {
    updateSSHTerminalContext(for: paneContentID) { context in
      context.processState = state
    }
  }

  @discardableResult
  public func updateSSHTerminalReportedRemoteCWD(
    _ remoteCWD: RemoteLocation?,
    for paneContentID: PaneContentID
  ) -> Bool {
    updateSSHTerminalContext(for: paneContentID) { context in
      context.reportedRemoteCWD = remoteCWD
    }
  }

  @discardableResult
  public func recordTerminalShellIntegrationStatus(
    _ status: TerminalShellIntegrationStatus,
    for paneContentID: PaneContentID
  ) -> Bool {
    updateTerminalContext(for: paneContentID) { context in
      context.shellIntegrationStatus = status
    }
  }

  @discardableResult
  public func updateBrowserPaneContext(
    _ context: BrowserPaneContext,
    for paneContentID: PaneContentID
  ) -> Bool {
    guard isValidBrowserContext(context) else {
      return false
    }

    return updateBrowserContext(for: paneContentID) { browserContext in
      browserContext = context
    }
  }

  public func terminalMetadataSnapshot(
    for paneContentID: PaneContentID
  ) -> TerminalMetadataSnapshot? {
    terminalPane(for: paneContentID)?.pane.terminalContext?.metadataSnapshot
  }

  public func terminalPaneLocation(for paneContentID: PaneContentID) -> TerminalPaneLocation? {
    guard let match = terminalPane(for: paneContentID), let context = match.pane.terminalContext
    else {
      return nil
    }

    return TerminalPaneLocation(
      workspaceTabID: match.tab.id,
      paneContentID: match.pane.id,
      paneIndex: match.pane.displayIndex,
      paneTitle: match.pane.effectiveTitle,
      titleSource: titleSource(for: match.pane),
      hasUserTitleOverride: match.pane.titleOverride != nil,
      requestedCWD: context.requestedCWD,
      reportedCWD: context.reportedCWD,
      effectiveCWD: context.effectiveCWD,
      isSelected: match.tab.id == selectedTabID
        && match.tab.focusState.selectedPaneContentID == match.pane.id
    )
  }

  @discardableResult
  public func replaceExitedTerminalWithFreshTerminal(
    paneContentID: PaneContentID,
    requestedCWD: String
  ) -> WorkspaceTabTerminalReplacementResult {
    guard
      let tabIndex = tabs.firstIndex(where: { tab in
        tab.paneContents.contains { $0.id == paneContentID }
      })
    else {
      return .paneNotFound(paneContentID)
    }
    guard let paneIndex = tabs[tabIndex].paneContents.firstIndex(where: { $0.id == paneContentID })
    else {
      return .paneNotFound(paneContentID)
    }

    let previousPane = tabs[tabIndex].paneContents[paneIndex]
    guard previousPane.kind.isTerminalLike else {
      return .notTerminal(paneContentID)
    }

    let newPaneID = nextFreshPaneContentID()
    let newPane = PaneContentRecord(
      id: newPaneID,
      displayIndex: previousPane.displayIndex,
      kind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: requestedCWD),
      titleOverride: previousPane.titleOverride,
      fallbackTitle: previousPane.fallbackTitle
    )
    _ = replacePaneContent(paneContentID, with: newPane, in: tabs[tabIndex].id)
    return .replaced(oldPaneContentID: paneContentID, newPaneContentID: newPaneID)
  }

}

extension PaneContentRecord {
  mutating func preserveViewerState(
    from previous: PaneContentRecord, savedTerminalDirectory: String?, savedPaneTitle: String?
  ) {
    guard kind == previous.kind else { return }
    if previous.titleOverride != savedPaneTitle {
      titleOverride = previous.titleOverride
    }

    if let live = previous.terminalContext {
      if live.reportedCWD != savedTerminalDirectory {
        terminalContext?.reportedCWD = live.reportedCWD
      }
      terminalContext?.shellIntegrationStatus = live.shellIntegrationStatus
    }
    if let live = previous.sshTerminalContext, var restored = sshTerminalContext {
      // SSH reports are viewer-local and never enter session rows.
      restored.reportedRemoteCWD = live.reportedRemoteCWD
      restored.processState = live.processState
      restored.startupProgress = live.startupProgress
      restored.remoteConnectionGeneration = live.remoteConnectionGeneration
      restored.updateRemoteCapabilitySessionID(live.remoteCapabilitySessionID)
      restored.remoteCapabilityState = live.remoteCapabilityState
      restored.remoteCapabilityDiagnostic = live.remoteCapabilityDiagnostic
      restored.remoteCapabilitySummary = live.remoteCapabilitySummary
      sshTerminalContext = restored
    }
  }
}
