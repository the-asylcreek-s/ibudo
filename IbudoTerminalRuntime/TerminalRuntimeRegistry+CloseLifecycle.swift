import AppKit
import IbudoCore

extension TerminalRuntimeRegistry {
  public var needsConfirmQuit: Bool {
    entries.values.contains { entry in
      guard entry.isLive else { return false }
      guard let adapter = adapter as? TerminalClosePreflightingAdapter else { return true }
      if adapter.preservesSessionOnApplicationExit(entry.paneContentID) { return false }

      // Ask the adapter directly so quitting does not record or consume pane-close approvals.
      switch adapter.preflightClose(entry.paneContentID, reason: .userRequested) {
      case .closed, .notRunning:
        return false
      case .requiresConfirmation, .failed:
        return true
      }
    }
  }

  public func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    guard var entry = entries[paneContentID], entry.canClose else {
      return entries[paneContentID]?.closeResult ?? .notRunning(paneContentID)
    }
    guard !entry.isSSH else {
      return .failed(
        TerminalRuntimeFailure(
          code: .terminalRuntimeUnavailable,
          paneContentID: paneContentID
        )
      )
    }

    let effectiveReason: TerminalCloseReason
    switch reason {
    case .userConfirmed(let confirmationID):
      guard let prompt = entry.pendingConfirmationPrompt else {
        effectiveReason = .userRequested
        break
      }
      guard prompt.id == confirmationID else {
        record("terminal.lifecycle.close", paneContentID: paneContentID)
        return .requiresConfirmation(prompt)
      }
      effectiveReason = reason
    case .userRequested, .paneDestroyed, .runtimeFailed:
      effectiveReason = reason
    }

    let result = normalize(
      adapter.close(paneContentID, reason: effectiveReason), for: paneContentID)
    switch result {
    case .closed, .notRunning:
      cancelPendingFocus(for: paneContentID)
      blur(paneContentID)
      entry.stateBeforeClose = entry.state
      entry.state = .closing
      entry.closeResult = result
      entry.pendingConfirmationPromptBeforeClose = entry.pendingConfirmationPrompt
      entry.pendingConfirmationPrompt = nil
    case .failed(let failure):
      cancelPendingFocus(for: paneContentID)
      blur(paneContentID)
      entry.state = .failed
      entry.failureCode = failure.code
      entry.closeResult = result
      entry.pendingConfirmationPrompt = nil
      entry.pendingConfirmationPromptBeforeClose = nil
      hostViews[paneContentID] = nil
    case .requiresConfirmation(let prompt):
      entry.pendingConfirmationPrompt = prompt
      entry.pendingConfirmationPromptBeforeClose = nil
      entries[paneContentID] = entry
      record("terminal.lifecycle.close", paneContentID: paneContentID)
      return result
    }
    entry.prepareResult = TerminalPrepareResult(
      handleID: paneContentID,
      paneContentID: paneContentID,
      state: entry.state,
      failureCode: entry.failureCode
    )
    entries[paneContentID] = entry
    record("terminal.lifecycle.close", paneContentID: paneContentID)
    return result
  }

  public func preflightUserClose(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    guard var entry = entries[paneContentID] else {
      return .notRunning(paneContentID)
    }
    guard entry.canClose else {
      entry.resetUserClosePreflight()
      entries[paneContentID] = entry
      return entry.closeResult ?? .notRunning(paneContentID)
    }
    guard let adapter = adapter as? TerminalClosePreflightingAdapter else {
      entry.resetUserClosePreflight()
      entries[paneContentID] = entry
      return .failed(
        TerminalRuntimeFailure(
          code: .terminalRuntimeUnavailable,
          paneContentID: paneContentID
        )
      )
    }

    let currentIdentity = userClosePreflightIdentity(for: paneContentID, entry: entry)
    if entry.userClosePreflightAccepted {
      if entry.userClosePreflightWasConfirmed,
        entry.userClosePreflightIdentity == currentIdentity
      {
        return .closed(paneContentID)
      }
      entry.resetUserClosePreflight()
    }
    if case .userConfirmed(let confirmationID) = reason {
      guard let pendingPrompt = entry.pendingConfirmationPrompt else {
        entry.resetUserClosePreflight()
        entries[paneContentID] = entry
        return .failed(
          TerminalRuntimeFailure(code: .terminalRuntimeUnavailable, paneContentID: paneContentID)
        )
      }
      guard pendingPrompt.id == confirmationID else {
        return .requiresConfirmation(pendingPrompt)
      }
      guard entry.userClosePreflightIdentity == currentIdentity else {
        entry.resetUserClosePreflight()
        entries[paneContentID] = entry
        return .failed(
          TerminalRuntimeFailure(code: .terminalRuntimeUnavailable, paneContentID: paneContentID)
        )
      }
    }

    let preflightIdentity = userClosePreflightIdentity(for: paneContentID, entry: entry)
    let result = normalize(
      adapter.preflightClose(paneContentID, reason: reason), for: paneContentID)
    let latestEntry = entries[paneContentID] ?? entry
    guard preflightIdentity == userClosePreflightIdentity(for: paneContentID, entry: latestEntry)
    else {
      entry = latestEntry
      entry.resetUserClosePreflight()
      entries[paneContentID] = entry
      return .failed(
        TerminalRuntimeFailure(code: .terminalRuntimeUnavailable, paneContentID: paneContentID)
      )
    }
    entry = latestEntry
    switch result {
    case .closed, .notRunning:
      entry.userClosePreflightAccepted = true
      if case .userConfirmed = reason {
        entry.userClosePreflightWasConfirmed = true
      } else {
        entry.userClosePreflightWasConfirmed = false
      }
      entry.pendingConfirmationPrompt = nil
      entry.userClosePreflightIdentity = preflightIdentity
    case .requiresConfirmation(let prompt):
      entry.pendingConfirmationPrompt = prompt
      entry.userClosePreflightAccepted = false
      entry.userClosePreflightWasConfirmed = false
      entry.userClosePreflightIdentity = preflightIdentity
    case .failed:
      entry.resetUserClosePreflight()
    }
    entries[paneContentID] = entry
    return result
  }

  @discardableResult
  public func commitUserClose(_ paneContentID: PaneContentID) -> Bool {
    guard var entry = entries[paneContentID], entry.userClosePreflightAccepted,
      entry.userClosePreflightIdentity
        == userClosePreflightIdentity(for: paneContentID, entry: entry)
    else {
      resetUserClosePreflight(paneContentID)
      return false
    }

    if let snapshot = sshProcessLifecycleStore.snapshot(for: paneContentID) {
      _ = sshProcessLifecycleStore.cancel(
        paneContentID: paneContentID,
        generation: snapshot.generation
      )
    }
    (adapter as? TerminalChildTerminatingAdapter)?.terminateChild(paneContentID)
    cancelPendingFocus(for: paneContentID)
    blur(paneContentID)
    entry.stateBeforeClose = entry.state
    entry.state = .closing
    entry.closeResult = .closed(paneContentID)
    entry.pendingConfirmationPrompt = nil
    entry.userClosePreflightAccepted = false
    entry.userClosePreflightWasConfirmed = false
    entry.userClosePreflightIdentity = nil
    entry.prepareResult = TerminalPrepareResult(
      handleID: paneContentID,
      paneContentID: paneContentID,
      state: .closing,
      failureCode: entry.failureCode
    )
    entries[paneContentID] = entry
    return true
  }

  public func resetUserClosePreflight(_ paneContentID: PaneContentID) {
    guard var entry = entries[paneContentID] else {
      return
    }
    entry.resetUserClosePreflight()
    entries[paneContentID] = entry
  }

  internal func userClosePreflightIdentity(
    for paneContentID: PaneContentID,
    entry: Entry
  ) -> UserClosePreflightIdentity {
    let processSnapshot = entry.isSSH ? sshProcessLifecycleStore.snapshot(for: paneContentID) : nil
    return UserClosePreflightIdentity(
      runtimeState: entry.state,
      sshGeneration: processSnapshot?.generation,
      sshProcessState: processSnapshot?.state
    )
  }

  public func pendingUserCloseConfirmationID(
    for paneContentID: PaneContentID
  ) -> ActionConfirmationID? {
    entries[paneContentID]?.pendingConfirmationPrompt?.id
  }

  public func cancelClose(_ paneContentID: PaneContentID) {
    guard var entry = entries[paneContentID],
      entry.state == .closing,
      let stateBeforeClose = entry.stateBeforeClose
    else {
      return
    }

    (adapter as? TerminalCloseCancellationAdapter)?.cancelClose(paneContentID)
    entry.state = stateBeforeClose
    entry.closeResult = nil
    entry.stateBeforeClose = nil
    entry.pendingConfirmationPrompt = entry.pendingConfirmationPromptBeforeClose
    entry.pendingConfirmationPromptBeforeClose = nil
    entry.prepareResult = TerminalPrepareResult(
      handleID: paneContentID,
      paneContentID: paneContentID,
      state: stateBeforeClose,
      failureCode: entry.failureCode
    )
    entries[paneContentID] = entry
    record("terminal.lifecycle.close_cancelled", paneContentID: paneContentID)
  }

  /// Retires the viewer renderer for a committed removal. The owner closes the process.
  public func detachFromLayout(_ paneContentID: PaneContentID) {
    cancelPendingFocus(for: paneContentID)
    detachRenderer(paneContentID)
  }

  /// Retires the renderer and its focus. If a restored SSH pane has no entry yet,
  /// keep its pending focus for the first renderer that attaches after reconnect.
  public func detachRenderer(_ paneContentID: PaneContentID) {
    guard entries[paneContentID] != nil else {
      sshStartupProgressSnapshots[paneContentID] = nil
      return
    }
    let hostedView = hostViews[paneContentID]
    destroy(paneContentID)
    hostedView?.removeFromSuperview()
    entries[paneContentID] = nil
    hostViews[paneContentID] = nil
  }

  public func discardDestroyedEntry(_ paneContentID: PaneContentID) {
    guard entries[paneContentID]?.state == .destroyed else { return }
    detachFromLayout(paneContentID)
  }

  public func destroy(_ paneContentID: PaneContentID) {
    if entries[paneContentID]?.state == .destroyed {
      return
    }

    cancelPendingFocus(for: paneContentID)
    blur(paneContentID)
    endSSHProcessRemoteCapability(for: paneContentID)
    sshStartupProgressSnapshots[paneContentID] = nil
    adapter.destroy(paneContentID)
    hostViews[paneContentID] = makeRetiredHostView(for: paneContentID)
    var entry = entries[paneContentID] ?? Entry(paneContentID: paneContentID, state: .destroyed)
    entry.state = .destroyed
    entry.closeResult = nil
    entry.pendingConfirmationPrompt = nil
    entry.pendingConfirmationPromptBeforeClose = nil
    entry.userClosePreflightIdentity = nil
    entry.userClosePreflightAccepted = false
    entry.userClosePreflightWasConfirmed = false
    entry.stateBeforeClose = nil
    entry.prepareResult = TerminalPrepareResult(
      handleID: paneContentID,
      paneContentID: paneContentID,
      state: .destroyed,
      failureCode: entry.failureCode
    )
    entries[paneContentID] = entry
    record("terminal.lifecycle.destroy", paneContentID: paneContentID)
  }

  public func processExited(
    _ paneContentID: PaneContentID,
    status: TerminalProcessExitStatus
  ) {
    processExited(paneContentID, report: .statusOnly(status))
  }

  public func processExited(
    _ paneContentID: PaneContentID,
    report: TerminalProcessExitReport,
    retainingSurface: Bool = false
  ) {
    guard var entry = entries[paneContentID] else {
      record(
        "terminal.lifecycle.process_exit_stale", paneContentID: paneContentID, state: .destroyed)
      return
    }

    guard entry.state != .destroyed else {
      record(
        "terminal.lifecycle.process_exit_stale", paneContentID: paneContentID, state: entry.state)
      return
    }

    guard !retainingSurface || entry.lastProcessExitStatus == nil else { return }

    cancelPendingFocus(for: paneContentID)
    blur(paneContentID)
    endSSHProcessRemoteCapability(for: paneContentID)
    if !retainingSurface {
      adapter.destroy(paneContentID)
      hostViews[paneContentID] = makeRetiredHostView(for: paneContentID)
      entry.state = .destroyed
    }
    entry.lastProcessExitSource = report.source
    entry.lastProcessExitStatus = report.status
    entry.lastProcessExitRuntimeDurationNanos = report.runtimeDurationNanos
    entry.prepareResult = TerminalPrepareResult(
      handleID: paneContentID,
      paneContentID: paneContentID,
      state: entry.state,
      failureCode: entry.failureCode
    )
    entries[paneContentID] = entry
    record("terminal.lifecycle.process_exit", paneContentID: paneContentID)
  }

  public func surfaceLifecycleChanged(
    _ paneContentID: PaneContentID,
    state: TerminalRuntimeState,
    failureCode: TerminalRuntimeFailureCode? = nil
  ) {
    guard var entry = entries[paneContentID] else {
      record("terminal.lifecycle.surface_stale", paneContentID: paneContentID, state: .destroyed)
      return
    }

    guard entry.state != .destroyed else {
      record("terminal.lifecycle.surface_stale", paneContentID: paneContentID, state: entry.state)
      return
    }

    guard let next = lifecycleEntryState(state, failureCode: failureCode) else {
      return
    }

    if entry.state == next.state && entry.failureCode == next.failureCode {
      return
    }

    if next.state == .failed {
      cancelPendingFocus(for: paneContentID)
      blur(paneContentID)
      endSSHProcessRemoteCapability(for: paneContentID)
      hostViews[paneContentID] = nil
    }
    entry.state = next.state
    entry.failureCode = next.failureCode
    entry.prepareResult = TerminalPrepareResult(
      handleID: paneContentID,
      paneContentID: paneContentID,
      state: next.state,
      failureCode: next.failureCode
    )
    entries[paneContentID] = entry
    recordSurfaceLifecycle(for: paneContentID)
  }

  public func isRunning(_ paneContentID: PaneContentID) -> Bool {
    entries[paneContentID]?.state == .running
  }

  /// True while the pane has a runtime entry that is not destroyed, including one that failed or
  /// whose process exited.
  public func hasLiveEntry(_ paneContentID: PaneContentID) -> Bool {
    entries[paneContentID].map { $0.state != .destroyed } ?? false
  }

  public func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    guard let entry = entries[paneContentID] else {
      return adapter.debugSnapshot(for: paneContentID)
    }
    let adapterSnapshot = adapter.debugSnapshot(for: paneContentID)

    return TerminalRuntimeDebugSnapshot(
      paneContentID: paneContentID,
      state: entry.state,
      adapterState: adapterSnapshot?.state,
      failureCode: entry.failureCode,
      requestedCWD: entry.metadataSnapshot.requestedCWD.isEmpty
        ? adapterSnapshot?.requestedCWD
        : entry.metadataSnapshot.requestedCWD,
      reportedCWD: entry.metadataSnapshot.reportedCWD ?? adapterSnapshot?.reportedCWD,
      effectiveCWD: entry.metadataSnapshot.effectiveCWD.isEmpty
        ? adapterSnapshot?.effectiveCWD
        : entry.metadataSnapshot.effectiveCWD,
      titleMetadata: entry.metadataSnapshot.titleMetadata,
      titleSource: entry.titleSourceOverride ?? entry.metadataSnapshot.titleSource,
      hasUserTitleOverride: entry.hasUserTitleOverride,
      isFocused: focusedPaneContentID == paneContentID,
      shellIntegrationStatus: entry.metadataSnapshot.shellIntegrationStatus,
      progressMetadata: entry.runtimeMetadataSnapshot.progressMetadata,
      notificationMetadata: entry.runtimeMetadataSnapshot.notificationMetadata,
      lastProcessExitSource: entry.lastProcessExitSource ?? adapterSnapshot?.lastProcessExitSource,
      lastProcessExitStatus: entry.lastProcessExitStatus ?? adapterSnapshot?.lastProcessExitStatus,
      lastProcessExitRuntimeDurationNanos: entry.lastProcessExitRuntimeDurationNanos
        ?? adapterSnapshot?.lastProcessExitRuntimeDurationNanos,
      environmentKeys: adapterSnapshot?.environmentKeys ?? [],
      configFingerprint: adapterSnapshot?.configFingerprint,
      configLayerNames: adapterSnapshot?.configLayerNames ?? [],
      configDiagnostics: adapterSnapshot?.configDiagnostics ?? []
    )
  }

  public func isLive(_ paneContentID: PaneContentID) -> Bool {
    entries[paneContentID]?.isLive == true
  }

}
