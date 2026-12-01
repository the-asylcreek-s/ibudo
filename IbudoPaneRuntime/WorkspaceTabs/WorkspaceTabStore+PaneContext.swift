import CryptoKit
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

    let newPaneID = Self.replacementID(for: paneContentID)
    let newPane = PaneContentRecord(
      id: newPaneID,
      displayIndex: previousPane.displayIndex,
      kind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: requestedCWD),
      titleOverride: previousPane.titleOverride,
      fallbackTitle: previousPane.fallbackTitle
    )
    guard case .replaced = replacePaneContent(paneContentID, with: newPane, in: tabs[tabIndex].id)
    else { return .duplicatePaneContentID(newPaneID) }
    return .replaced(oldPaneContentID: paneContentID, newPaneContentID: newPaneID)
  }

  // An exited ordinary terminal ID cannot start again, so it also identifies the exit.
  // UUIDv5 gives every viewer the same replacement in Ibudo's fixed namespace.
  private static func replacementID(for paneID: PaneContentID) -> PaneContentID {
    let namespace = UUID(uuidString: "651C89B6-67FC-4FA4-B8B5-A3C64DB1BB2D")!.uuid
    var name = withUnsafeBytes(of: namespace) { Data($0) }
    name.append(contentsOf: paneID.rawValue.utf8)
    var bytes = Array(Insecure.SHA1.hash(data: name).prefix(16))
    bytes[6] = (bytes[6] & 0x0f) | 0x50
    bytes[8] = (bytes[8] & 0x3f) | 0x80
    return PaneContentID(UUID(uuid: (
      bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
      bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
    )).uuidString)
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
