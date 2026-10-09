import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import IbudoTerminalRuntime

extension TerminalRuntimeBootstrap {
  static func recordTraceEvent(
    _ event: TerminalRuntimeTraceEvent,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    activityEventStore: ActivityEventStore?
  ) {
    let attributes = traceAttributes(for: event).reduce(
      into: [String: RuntimeTraceAttributeValue]()
    ) { result, pair in
      result[pair.key] = .string(pair.value)
    }
    let span = runtimeTraceRecorder.startSpan(
      name: event.name,
      category: event.name == "terminal.ssh.remote_tool_operation" ? .remoteTool : .paneLifecycle,
      attributes: attributes
    )
    if let activityEventStore {
      recordActivityEventIfNeeded(
        for: event,
        spanContext: span.context,
        activityEventStore: activityEventStore
      )
    }
    span.finish(status: runtimeTraceStatus(for: event))
  }

  private static func traceAttributes(for event: TerminalRuntimeTraceEvent) -> [String: String] {
    if event.name == "terminal.ssh.startup_transition" {
      return sshStartupTraceAttributes(for: event)
    }
    if event.name == "terminal.ssh.remote_files_operation" {
      return remoteFilesTraceAttributes(for: event)
    }
    if event.name == "terminal.ssh.remote_tool_operation" {
      return remoteToolTraceAttributes(for: event)
    }
    if event.name == "terminal.ssh.remote_cwd_operation" {
      return sshRemoteCWDTraceAttributes(for: event)
    }
    guard event.name == "terminal.ssh.remote_capability_operation" else {
      return event.attributes
    }

    var attributes = [
      "pane_content_id": event.paneContentID.rawValue,
      "terminal_state": event.state.rawValue,
      "pane_kind": PaneKind.sshTerminal.rawValue,
    ]
    if let workspaceTabID = event.workspaceTabID {
      attributes["workspace_tab_id"] = workspaceTabID.rawValue
    }
    copyAllowedValue(
      from: event,
      key: "ssh_capability_operation",
      allowed: Set(SSHRemoteCapabilityDiagnosticOperation.allCases.map(\.rawValue)),
      into: &attributes
    )
    copyAllowedValue(
      from: event,
      key: "ssh_capability_state",
      allowed: Set(SSHRemoteCapabilityState.allCases.map(\.rawValue)),
      into: &attributes
    )
    copyAllowedValue(
      from: event,
      key: "ssh_capability_result",
      allowed: Set(SSHRemoteCapabilityDiagnosticResult.allCases.map(\.rawValue)),
      into: &attributes
    )
    copyAllowedValue(
      from: event,
      key: "ssh_capability_role",
      allowed: Set(SSHCapabilityProcessRole.allCases.map(\.rawValue)),
      into: &attributes
    )
    copyAllowedValue(
      from: event,
      key: "diagnostic.code",
      allowed: Set(SSHRemoteCapabilityDiagnostic.allCases.map(\.rawValue)),
      into: &attributes
    )
    copyAllowedValue(
      from: event,
      key: "ssh_protocol_version_category",
      allowed: [SSHRemoteCapabilityProtocolCategory.version1.rawValue],
      into: &attributes
    )
    copyAllowedValue(
      from: event,
      key: "ssh_helper_version_category",
      allowed: [SSHRemoteHelperVersionCategory.bundledCompatible.rawValue],
      into: &attributes
    )
    if let rawCount = event.metadataAttributes["ssh_capability_count"],
      let count = Int(rawCount),
      (0...SSHRemoteHelperCapability.allCases.count).contains(count)
    {
      attributes["ssh_capability_count"] = String(count)
    }
    if let rawDuration = event.metadataAttributes["ssh_capability_duration_ms"],
      let duration = Int(rawDuration),
      (0...SSHRemoteCapabilityDiagnosticEvent.maximumDurationMilliseconds).contains(duration)
    {
      attributes["ssh_capability_duration_ms"] = String(duration)
    }
    return attributes
  }

  private static func sshStartupTraceAttributes(
    for event: TerminalRuntimeTraceEvent
  ) -> [String: String] {
    var attributes = ["pane_content_id": event.paneContentID.rawValue]
    if let workspaceTabID = event.workspaceTabID {
      attributes["workspace_tab_id"] = workspaceTabID.rawValue
    }
    copyAllowedValue(
      from: event, key: "ssh_startup_phase",
      allowed: Set(SSHStartupDiagnosticPhase.allCases.map(\.rawValue)), into: &attributes)
    copyAllowedValue(
      from: event, key: "ssh_startup_reason",
      allowed: Set(SSHStartupDiagnosticReason.allCases.map(\.rawValue)), into: &attributes)
    copyBoundedInteger(
      from: event, key: "ssh_startup_elapsed_ms",
      maximum: SSHStartupDiagnostic.maximumElapsedMilliseconds, into: &attributes)
    return attributes
  }

  private static func remoteToolTraceAttributes(for event: TerminalRuntimeTraceEvent) -> [String:
    String]
  {
    var attributes: [String: String] = [:]
    if event.metadataAttributes["remote_tool_operation"] == "nvim_comment" {
      attributes["transport"] = "remote"
      attributes["pane_content_id"] = event.paneContentID.rawValue
      if let tab = event.workspaceTabID { attributes["workspace_tab_id"] = tab.rawValue }
      if let id = event.metadataAttributes["request.id"] { attributes["request.id"] = String(id.prefix(128)) }
    }
    copyAllowedValue(
      from: event, key: "remote_tool_operation",
      allowed: Set(RemoteToolBridgeDiagnosticOperation.allCases.map(\.rawValue)), into: &attributes)
    copyAllowedValue(
      from: event, key: "remote_tool_result",
      allowed: Set(RemoteToolBridgeDiagnosticResult.allCases.map(\.rawValue)), into: &attributes)
    copyAllowedValue(
      from: event, key: "diagnostic.code",
      allowed: Set(RemoteToolBridgeDiagnosticReason.allCases.map(\.rawValue)), into: &attributes)
    copyAllowedValue(
      from: event, key: "remote_tool_kind", allowed: ["tmux", "nvim"], into: &attributes)
    copyBoundedInteger(
      from: event, key: "remote_tool_count",
      maximum: RemoteToolBridgeDiagnosticEvent.maximumCount, into: &attributes)
    copyBoundedInteger(
      from: event, key: "remote_tool_duration_ms",
      maximum: RemoteToolBridgeDiagnosticEvent.maximumDurationMilliseconds, into: &attributes)
    return attributes
  }

  private static func sshRemoteCWDTraceAttributes(
    for event: TerminalRuntimeTraceEvent
  ) -> [String: String] {
    var attributes: [String: String] = [:]
    copyAllowedValue(
      from: event,
      key: "ssh_remote_cwd_operation",
      allowed: Set(SSHRemoteCWDDiagnosticOperation.allCases.map(\.rawValue)),
      into: &attributes
    )
    copyAllowedValue(
      from: event,
      key: "ssh_remote_cwd_result",
      allowed: Set(SSHRemoteCWDDiagnosticResult.allCases.map(\.rawValue)),
      into: &attributes
    )
    copyAllowedValue(
      from: event,
      key: "diagnostic.code",
      allowed: Set(SSHRemoteCWDDiagnosticCode.allCases.map(\.rawValue)),
      into: &attributes
    )
    copyAllowedValue(
      from: event,
      key: "ssh_remote_cwd_shell",
      allowed: Set(SSHRemoteCWDShellCategory.allCases.map(\.rawValue)),
      into: &attributes
    )
    copyBoundedInteger(
      from: event,
      key: "ssh_remote_cwd_count",
      maximum: SSHRemoteCWDDiagnosticLimits.maximumCount,
      into: &attributes
    )
    copyBoundedInteger(
      from: event,
      key: "ssh_remote_cwd_duration_ms",
      maximum: SSHRemoteCWDDiagnosticLimits.maximumDurationMilliseconds,
      into: &attributes
    )
    return attributes
  }

  private static func remoteFilesTraceAttributes(
    for event: TerminalRuntimeTraceEvent
  ) -> [String: String] {
    var attributes: [String: String] = [:]
    copyAllowedValue(
      from: event, key: "files_method",
      allowed: Set(SSHRemoteFilesMethod.allCases.map(\.rawValue)), into: &attributes)
    copyAllowedValue(
      from: event, key: "files_result",
      allowed: [
        "success", "unavailable", "stale_context", "helper_failure", "protocol_failure",
        "deadline", "cancelled", "read_failure",
      ], into: &attributes)
    copyAllowedValue(
      from: event, key: "files_read_error",
      allowed: Set(SSHRemoteFilesReadError.allCases.map(\.rawValue)), into: &attributes)
    for (key, maximum) in [
      ("files_duration_ms", 600_000),
      ("files_count", SSHRemoteFilesLimits.maximumEntries),
      ("files_bytes", SSHRemoteFilesLimits.maximumReadBytes),
    ] {
      copyBoundedInteger(from: event, key: key, maximum: maximum, into: &attributes)
    }
    return attributes
  }

  private static func copyAllowedValue(
    from event: TerminalRuntimeTraceEvent,
    key: String,
    allowed: Set<String>,
    into attributes: inout [String: String]
  ) {
    guard let value = event.metadataAttributes[key], allowed.contains(value) else { return }
    attributes[key] = value
  }

  private static func copyBoundedInteger(
    from event: TerminalRuntimeTraceEvent,
    key: String,
    maximum: Int,
    into attributes: inout [String: String]
  ) {
    guard let rawValue = event.metadataAttributes[key],
      let value = Int(rawValue),
      (0...maximum).contains(value)
    else { return }
    attributes[key] = String(value)
  }

  private static func runtimeTraceStatus(for event: TerminalRuntimeTraceEvent) -> RuntimeTraceStatus
  {
    switch event.name {
    case "terminal.lifecycle.surface_failed", "terminal.restore.launch_failed",
      "ssh.launch_failed", "ssh.restore.launch_failed":
      .failed
    case "terminal.ssh.remote_tool_operation"
    where ["rejected", "unavailable"].contains(event.metadataAttributes["remote_tool_result"] ?? ""):
      .failed
    case "terminal.ssh.remote_files_operation"
    where event.metadataAttributes["files_result"] != "success":
      .failed
    case "terminal.ssh.startup_transition"
    where event.metadataAttributes["ssh_startup_reason"] == "connection_cancelled":
      .cancelled
    case "terminal.ssh.startup_transition"
    where [
      "activation_timeout", "connection_failed", "remote_services_unavailable",
      "remote_services_degraded",
    ].contains(event.metadataAttributes["ssh_startup_reason"] ?? ""):
      .failed
    case "terminal.ssh.remote_capability_operation"
    where event.metadataAttributes["ssh_capability_result"] == "cancelled":
      .cancelled
    case "terminal.ssh.remote_capability_operation"
    where event.metadataAttributes["ssh_capability_result"]
      == SSHRemoteCapabilityDiagnosticResult.failed.rawValue
      || event.metadataAttributes["ssh_capability_result"]
        == SSHRemoteCapabilityDiagnosticResult.degraded.rawValue:
      .failed
    default:
      .succeeded
    }
  }

  private static func recordActivityEventIfNeeded(
    for event: TerminalRuntimeTraceEvent,
    spanContext: RuntimeTraceContext,
    activityEventStore: ActivityEventStore
  ) {
    switch event.name {
    case "terminal.ssh.remote_tool_operation":
      NvimCommentActivityRecorder.recordRemoteFailure(
        event, activityEventStore: activityEventStore, spanContext: spanContext)
    case "terminal.lifecycle.surface_failed":
      recordTerminalSurfaceFailureActivity(
        event,
        spanContext: spanContext,
        activityEventStore: activityEventStore
      )
    case "terminal.restore.cwd_fallback":
      recordRestoreCWDFallbackActivity(
        event,
        spanContext: spanContext,
        activityEventStore: activityEventStore
      )
    case "terminal.restore.launch_failed":
      recordRestoreLaunchFailureActivity(
        event,
        spanContext: spanContext,
        activityEventStore: activityEventStore
      )
    case "ssh.launch_failed":
      recordSSHLaunchFailureActivity(
        event,
        spanContext: spanContext,
        activityEventStore: activityEventStore
      )
    case "ssh.restore.launch_failed":
      recordSSHRestoreLaunchFailureActivity(
        event,
        spanContext: spanContext,
        activityEventStore: activityEventStore
      )
    case "terminal.ssh.startup_transition":
      recordSSHStartupActivity(
        event,
        spanContext: spanContext,
        activityEventStore: activityEventStore
      )
    default:
      return
    }
  }

  private static func recordSSHStartupActivity(
    _ event: TerminalRuntimeTraceEvent,
    spanContext: RuntimeTraceContext,
    activityEventStore: ActivityEventStore
  ) {
    let attributes = sshStartupTraceAttributes(for: event)
    guard let phase = attributes["ssh_startup_phase"],
      let reason = attributes["ssh_startup_reason"]
    else { return }

    let summary: String
    switch (phase, reason) {
    case (SSHStartupDiagnosticPhase.directoryTrackingInactive.rawValue,
      SSHStartupDiagnosticReason.activationTimeout.rawValue):
      summary = "SSH directory tracking did not activate"
    case (SSHStartupDiagnosticPhase.stopped.rawValue,
      SSHStartupDiagnosticReason.remoteServicesUnavailable.rawValue):
      summary = "SSH remote services are unavailable"
    case (SSHStartupDiagnosticPhase.stopped.rawValue,
      SSHStartupDiagnosticReason.remoteServicesDegraded.rawValue):
      summary = "SSH remote services degraded"
    default:
      return
    }

    _ = try? activityEventStore.append(
      ActivityEventDraft(
        category: .ssh,
        eventType: "ssh.startup.warning",
        severity: .warning,
        status: .failed,
        summary: summary,
        diagnosticCode: reason,
        recovery: .retryable,
        durationMS: attributes["ssh_startup_elapsed_ms"].flatMap(Int.init),
        context: ActivityEventContext(
          workspaceTabID: event.workspaceTabID,
          paneID: event.paneContentID,
          paneKind: .sshTerminal,
          scopeType: .pane,
          scopeID: event.paneContentID.rawValue
        ),
        metadata: ["ssh_startup_phase": .string(phase), "ssh_startup_reason": .string(reason)],
        traceID: spanContext.traceID,
        spanID: spanContext.spanID
      )
    )
  }

  private static func recordTerminalSurfaceFailureActivity(
    _ event: TerminalRuntimeTraceEvent,
    spanContext: RuntimeTraceContext,
    activityEventStore: ActivityEventStore
  ) {
    let diagnosticCode = event.failureCode?.rawValue ?? "terminal_surface_failed"
    _ = try? activityEventStore.append(
      ActivityEventDraft(
        category: .terminal,
        eventType: "terminal.surface.failed",
        severity: .error,
        status: .failed,
        summary: "Terminal surface creation failed",
        diagnosticCode: diagnosticCode,
        recovery: .needsUserAction,
        context: ActivityEventContext(
          workspaceTabID: event.workspaceTabID,
          paneID: event.paneContentID,
          paneKind: .terminal,
          cwd: event.requestedCWD,
          scopeType: .pane,
          scopeID: event.paneContentID.rawValue
        ),
        traceID: spanContext.traceID,
        spanID: spanContext.spanID
      )
    )
  }

  private static func recordRestoreCWDFallbackActivity(
    _ event: TerminalRuntimeTraceEvent,
    spanContext: RuntimeTraceContext,
    activityEventStore: ActivityEventStore
  ) {
    _ = try? activityEventStore.append(
      ActivityEventDraft(
        category: .terminal,
        eventType: "terminal.restore.cwd_fallback",
        severity: .warning,
        status: .recovered,
        summary: "Restored terminal cwd fell back to default",
        diagnosticCode: event.metadataAttributes["diagnostic.code"] ?? "invalid_inherited_cwd",
        recovery: .autoRecovered,
        context: ActivityEventContext(
          workspaceTabID: event.workspaceTabID,
          paneID: event.paneContentID,
          paneKind: .terminal,
          cwd: event.effectiveCWD,
          scopeType: .pane,
          scopeID: event.paneContentID.rawValue
        ),
        traceID: spanContext.traceID,
        spanID: spanContext.spanID
      )
    )
  }

  private static func recordRestoreLaunchFailureActivity(
    _ event: TerminalRuntimeTraceEvent,
    spanContext: RuntimeTraceContext,
    activityEventStore: ActivityEventStore
  ) {
    let diagnosticCode = event.failureCode?.rawValue ?? "terminal_restore_launch_failed"
    _ = try? activityEventStore.append(
      ActivityEventDraft(
        category: .terminal,
        eventType: "terminal.restore.launch.failed",
        severity: .error,
        status: .failed,
        summary: "Restored terminal launch failed",
        diagnosticCode: diagnosticCode,
        recovery: .retryable,
        context: ActivityEventContext(
          workspaceTabID: event.workspaceTabID,
          paneID: event.paneContentID,
          paneKind: .terminal,
          cwd: event.requestedCWD,
          scopeType: .pane,
          scopeID: event.paneContentID.rawValue
        ),
        traceID: spanContext.traceID,
        spanID: spanContext.spanID
      )
    )
  }

  private static func recordSSHLaunchFailureActivity(
    _ event: TerminalRuntimeTraceEvent,
    spanContext: RuntimeTraceContext,
    activityEventStore: ActivityEventStore
  ) {
    recordSSHLaunchActivity(
      event,
      eventType: "ssh.launch.failed",
      summary: "SSH launch failed",
      diagnosticCode: event.failureCode?.rawValue ?? "ssh_launch_failed",
      spanContext: spanContext,
      activityEventStore: activityEventStore
    )
  }

  private static func recordSSHRestoreLaunchFailureActivity(
    _ event: TerminalRuntimeTraceEvent,
    spanContext: RuntimeTraceContext,
    activityEventStore: ActivityEventStore
  ) {
    recordSSHLaunchActivity(
      event,
      eventType: "ssh.restore.launch.failed",
      summary: "Restored SSH launch failed",
      diagnosticCode: event.failureCode?.rawValue ?? "ssh_restore_launch_failed",
      spanContext: spanContext,
      activityEventStore: activityEventStore
    )
  }

  private static func recordSSHLaunchActivity(
    _ event: TerminalRuntimeTraceEvent,
    eventType: String,
    summary: String,
    diagnosticCode: String,
    spanContext: RuntimeTraceContext,
    activityEventStore: ActivityEventStore
  ) {
    _ = try? activityEventStore.append(
      ActivityEventDraft(
        category: .ssh,
        eventType: eventType,
        severity: .error,
        status: .failed,
        summary: summary,
        diagnosticCode: diagnosticCode,
        recovery: .retryable,
        context: ActivityEventContext(
          workspaceTabID: event.workspaceTabID,
          paneID: event.paneContentID,
          paneKind: .sshTerminal,
          scopeType: .pane,
          scopeID: event.paneContentID.rawValue
        ),
        traceID: spanContext.traceID,
        spanID: spanContext.spanID
      )
    )
  }
}
