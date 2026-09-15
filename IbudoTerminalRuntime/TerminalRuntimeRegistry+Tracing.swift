import IbudoCore

extension TerminalRuntimeRegistry {
  internal func record(_ name: String, paneContentID: PaneContentID) {
    guard let entry = entries[paneContentID] else {
      return
    }

    record(name, entry: entry)
  }

  internal func record(
    _ name: String,
    paneContentID: PaneContentID,
    state: TerminalRuntimeState,
    metadataAttributes: [String: String] = [:]
  ) {
    let entry = entries[paneContentID]
    traceRecorder?(
      TerminalRuntimeTraceEvent(
        name: name,
        workspaceTabID: entry?.workspaceTabID,
        paneContentID: paneContentID,
        requestedCWD: entry?.requestedCWD,
        reportedCWD: entry?.metadataSnapshot.reportedCWD,
        effectiveCWD: entry?.metadataSnapshot.effectiveCWD,
        state: state,
        failureCode: entry?.failureCode,
        metadataAttributes: metadataAttributes
      )
    )
  }

  internal func record(
    _ name: String,
    entry: Entry,
    metadataAttributes: [String: String] = [:]
  ) {
    traceRecorder?(
      TerminalRuntimeTraceEvent(
        name: name,
        workspaceTabID: entry.workspaceTabID,
        paneContentID: entry.paneContentID,
        requestedCWD: entry.requestedCWD,
        reportedCWD: entry.metadataSnapshot.reportedCWD,
        effectiveCWD: entry.metadataSnapshot.effectiveCWD,
        state: entry.state,
        failureCode: entry.failureCode,
        metadataAttributes: metadataAttributes
      )
    )
  }

  internal func recordSSHProcessTransition(
    _ paneContentID: PaneContentID,
    snapshot: SSHProcessLifecycleSnapshot
  ) {
    var attributes = [
      "pane_kind": PaneKind.sshTerminal.rawValue,
      "ssh_process_state": snapshot.state.rawValue,
    ]
    if let launchFailureCode = snapshot.launchFailureCode {
      attributes["diagnostic.code"] = launchFailureCode.rawValue
    }
    if let exitDisposition = snapshot.exitDisposition {
      switch exitDisposition {
      case .exitStatus(let code):
        attributes["ssh_exit_disposition"] = "exited"
        attributes["exit_code"] = String(code)
      case .signal(let signal):
        attributes["ssh_exit_disposition"] = "signaled"
        attributes["signal"] = String(signal)
      case .unknown:
        attributes["ssh_exit_disposition"] = "unknown"
      }
    }
    if let runtimeDurationNanos = snapshot.runtimeDurationNanos {
      attributes["runtime_duration_ns"] = String(runtimeDurationNanos)
    }

    let entry = entries[paneContentID]
    traceRecorder?(
      TerminalRuntimeTraceEvent(
        name: "terminal.ssh.process_state",
        workspaceTabID: entry?.workspaceTabID,
        paneContentID: paneContentID,
        state: entry?.state ?? .recorded,
        metadataAttributes: attributes
      )
    )
  }

  internal func recordSSHRemoteCapabilityDiagnostic(
    _ diagnosticEvent: SSHRemoteCapabilityDiagnosticEvent,
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) {
    guard sshRemoteCapabilityGenerations[paneContentID] == generation else { return }
    updateSSHStartupDiagnostic(diagnosticEvent, for: paneContentID)
    recordSSHRemoteCapabilityDiagnosticTrace(diagnosticEvent, paneContentID: paneContentID)
  }

  internal func recordSSHRemoteCWDTransition(
    paneContentID: PaneContentID,
    result: SSHRemoteCWDDiagnosticResult,
    diagnostic: SSHRemoteCWDDiagnosticCode
  ) {
    let entry = entries[paneContentID]
    traceRecorder?(
      TerminalRuntimeTraceEvent(
        name: "terminal.ssh.remote_cwd_operation",
        workspaceTabID: entry?.workspaceTabID,
        paneContentID: paneContentID,
        state: entry?.state ?? .recorded,
        metadataAttributes: [
          "pane_kind": PaneKind.sshTerminal.rawValue,
          "ssh_remote_cwd_operation": SSHRemoteCWDDiagnosticOperation
            .availabilityTransition.rawValue,
          "ssh_remote_cwd_result": result.rawValue,
          "ssh_remote_cwd_shell": SSHRemoteCWDShellCategory.unknown.rawValue,
          "diagnostic.code": diagnostic.rawValue,
        ]
      )
    )
  }

  internal func recordOwnedSSHRemoteCapabilityEnd(paneContentID: PaneContentID) {
    recordSSHRemoteCapabilityDiagnosticTrace(
      SSHRemoteCapabilityDiagnosticEvent(
        operation: .sessionTransition,
        role: nil,
        state: .ended,
        result: .ended
      ),
      paneContentID: paneContentID
    )
  }

  private func recordSSHRemoteCapabilityDiagnosticTrace(
    _ diagnosticEvent: SSHRemoteCapabilityDiagnosticEvent,
    paneContentID: PaneContentID
  ) {
    var attributes = [
      "pane_kind": PaneKind.sshTerminal.rawValue,
      "ssh_capability_operation": diagnosticEvent.operation.rawValue,
      "ssh_capability_state": diagnosticEvent.state.rawValue,
      "ssh_capability_result": diagnosticEvent.result.rawValue,
    ]
    if let role = diagnosticEvent.role {
      attributes["ssh_capability_role"] = role.rawValue
    }
    if let diagnostic = diagnosticEvent.diagnostic {
      attributes["diagnostic.code"] = diagnostic.rawValue
    }
    if let durationMilliseconds = diagnosticEvent.durationMilliseconds {
      attributes["ssh_capability_duration_ms"] = String(durationMilliseconds)
    }
    if let protocolCategory = diagnosticEvent.protocolCategory {
      attributes["ssh_protocol_version_category"] = protocolCategory.rawValue
    }
    if let helperVersionCategory = diagnosticEvent.helperVersionCategory {
      attributes["ssh_helper_version_category"] = helperVersionCategory.rawValue
    }
    if let capabilityCount = diagnosticEvent.capabilityCount {
      attributes["ssh_capability_count"] = String(capabilityCount)
    }

    let entry = entries[paneContentID]
    traceRecorder?(
      TerminalRuntimeTraceEvent(
        name: "terminal.ssh.remote_capability_operation",
        workspaceTabID: entry?.workspaceTabID,
        paneContentID: paneContentID,
        state: entry?.state ?? .recorded,
        metadataAttributes: attributes
      )
    )
  }

  internal func recordReload(
    _ configuration: EffectiveTerminalConfiguration,
    paneContentID: PaneContentID,
    source: TerminalConfigReloadSource,
    result: TerminalConfigReloadResult
  ) {
    guard let entry = entries[paneContentID] else {
      return
    }

    traceRecorder?(
      TerminalRuntimeTraceEvent(
        name: "terminal.config.reload",
        workspaceTabID: entry.workspaceTabID,
        paneContentID: paneContentID,
        requestedCWD: entry.requestedCWD,
        reportedCWD: entry.metadataSnapshot.reportedCWD,
        effectiveCWD: entry.metadataSnapshot.effectiveCWD,
        state: entry.state,
        failureCode: entry.failureCode,
        configFingerprint: configuration.fingerprint,
        configLayerNames: configuration.layerNames,
        reloadSource: source,
        reloadFailureDiagnosticCode: result.failure?.diagnosticCode
      )
    )
  }

  internal func recordSurfaceLifecycle(for paneContentID: PaneContentID) {
    guard let entry = entries[paneContentID],
      let name = surfaceLifecycleTraceName(for: entry.state)
    else {
      return
    }
    record(name, entry: entry)
  }

  internal func surfaceLifecycleTraceName(for state: TerminalRuntimeState) -> String? {
    switch state {
    case .pendingSurface, .waitingForWindow, .waitingForSize:
      "terminal.lifecycle.surface_pending"
    case .running:
      "terminal.lifecycle.surface_created"
    case .failed:
      "terminal.lifecycle.surface_failed"
    case .recorded, .closing, .destroyed:
      nil
    }
  }

}
