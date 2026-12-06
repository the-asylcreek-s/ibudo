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
  public func updateManagedSSHBindingState(
    _ state: SSHTerminalPaneContext.ManagedBindingState?, for paneID: PaneContentID
  ) -> Bool {
    updateSSHTerminalContext(for: paneID) { context in
      context.managedBindingState = state
      if let state {
        context.serverResource = nil
        context.pendingServerConnection = nil
        context.startupProgress = nil
        context.processState = state == .awaiting ? .launching : .notStarted
      }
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
      // Rows omit server-owned titles; keep the live one until the server's metadata replaces it.
      if terminalContext?.titleMetadata.programTitle == nil {
        terminalContext?.titleMetadata = live.titleMetadata
      }
    }
    if let live = previous.sshTerminalContext, var restored = sshTerminalContext {
      if restored.titleMetadata.programTitle == nil {
        restored.titleMetadata = live.titleMetadata
      }
      // SSH reports are viewer-local and never enter session rows.
      restored.reportedRemoteCWD = live.reportedRemoteCWD
      restored.serverResource = live.serverResource
      restored.managedBindingState = live.managedBindingState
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
