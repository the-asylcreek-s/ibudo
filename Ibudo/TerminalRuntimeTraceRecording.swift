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
    let attributes = event.attributes.reduce(
      into: [String: RuntimeTraceAttributeValue]()
    ) { result, pair in
      result[pair.key] = .string(pair.value)
    }
    let span = runtimeTraceRecorder.startSpan(
      name: event.name,
      category: .paneLifecycle,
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

  private static func runtimeTraceStatus(for event: TerminalRuntimeTraceEvent) -> RuntimeTraceStatus
  {
    switch event.name {
    case "terminal.lifecycle.surface_failed", "terminal.restore.launch_failed",
      "ssh.launch_failed", "ssh.restore.launch_failed":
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
    default:
      return
    }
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
