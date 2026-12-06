import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import IbudoTerminalRuntime

@MainActor
enum TerminalActivityEventRecorder {
  static func recordCloseConfirmationRequired(
    _ prompt: ActionConfirmationPrompt,
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    paneKind: PaneKind = .terminal,
    requestedCWD: String?,
    activityEventStore: any ActivityEventSink,
    runtimeTraceRecorder: RuntimeTraceRecorder?
  ) {
    record(
      eventType: "terminal.close.confirmation_required",
      severity: .warning,
      status: .blocked,
      summary: prompt.title,
      message: prompt.message,
      actionID: "pane.close",
      diagnosticCode: "terminal_close_requires_confirmation",
      recovery: .needsUserAction,
      context: paneContext(
        workspaceTabID: workspaceTabID,
        paneContentID: paneContentID,
        paneKind: paneKind,
        requestedCWD: requestedCWD
      ),
      metadata: ["destructive": .bool(prompt.destructive)],
      activityEventStore: activityEventStore,
      runtimeTraceRecorder: runtimeTraceRecorder
    )
  }

  private static func record(
    eventType: String,
    severity: ActivityEventSeverity,
    status: ActivityEventStatus,
    summary: String,
    message: String?,
    actionID: ActionID?,
    diagnosticCode: String,
    recovery: RecoveryKind?,
    context: ActivityEventContext,
    metadata: [String: ActivityMetadataValue],
    activityEventStore: any ActivityEventSink,
    runtimeTraceRecorder: RuntimeTraceRecorder?
  ) {
    let span = runtimeTraceRecorder?.startSpan(
      name: eventType,
      category: .paneLifecycle,
      attributes: traceAttributes(
        eventType: eventType,
        diagnosticCode: diagnosticCode,
        context: context,
        metadata: metadata
      )
    )
    let draft = ActivityEventDraft(
      category: activityCategory(for: context.paneKind),
      eventType: eventType,
      severity: severity,
      status: status,
      summary: summary,
      message: message,
      actionID: actionID,
      diagnosticCode: diagnosticCode,
      recovery: recovery,
      context: context,
      metadata: metadata,
      traceID: span?.context.traceID,
      spanID: span?.context.spanID
    )
    if let error = ActivityLaunchRecorder.append(
      draft,
      store: activityEventStore,
      runtimeTraceRecorder: runtimeTraceRecorder
    ) {
      span?.fail(error: error)
      return
    }
    span?.finish(status: traceStatus(for: status))
  }

  private static func paneContext(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    paneKind: PaneKind = .terminal,
    requestedCWD: String?
  ) -> ActivityEventContext {
    ActivityEventContext(
      workspaceTabID: workspaceTabID,
      paneID: paneContentID,
      paneKind: paneKind,
      cwd: requestedCWD,
      scopeType: .pane,
      scopeID: paneContentID.rawValue
    )
  }

  static func traceMetadataAttributes(
    _ metadata: [String: ActivityMetadataValue]
  ) -> [String: RuntimeTraceAttributeValue] {
    metadata.reduce(into: [:]) { attributes, pair in
      switch pair.value {
      case .string(let value):
        attributes[pair.key] = .string(value)
      case .number(let value):
        attributes[pair.key] = .number(value)
      case .bool(let value):
        attributes[pair.key] = .bool(value)
      case .null:
        attributes[pair.key] = .null
      }
    }
  }

  private static func traceAttributes(
    eventType: String,
    diagnosticCode: String,
    context: ActivityEventContext,
    metadata: [String: ActivityMetadataValue]
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "activity_event.type": .string(eventType),
      "activity_event.category": .string(activityCategory(for: context.paneKind).rawValue),
      "diagnostic.code": .string(diagnosticCode),
    ]
    if let workspaceTabID = context.workspaceTabID {
      attributes["workspace_tab_id"] = .string(workspaceTabID.rawValue)
    }
    if let paneID = context.paneID {
      attributes["pane_content_id"] = .string(paneID.rawValue)
    }
    if let paneKind = context.paneKind {
      attributes["pane.kind"] = .string(paneKind.rawValue)
    }
    if let cwd = context.cwd {
      attributes["effective_cwd"] = .string(cwd)
    }
    if case .string(let requestedCWD)? = metadata["requested_cwd"] {
      attributes["requested_cwd"] = .string(requestedCWD)
    }
    if case .string(let reportedCWD)? = metadata["reported_cwd"] {
      attributes["reported_cwd"] = .string(reportedCWD)
    }
    attributes.merge(traceMetadataAttributes(metadata)) { current, _ in current }
    return attributes
  }

  private static func activityCategory(for paneKind: PaneKind?) -> ActivityEventCategory {
    paneKind == .sshTerminal ? .ssh : .terminal
  }

  private static func traceStatus(for status: ActivityEventStatus) -> RuntimeTraceStatus {
    switch status {
    case .succeeded, .recovered:
      .succeeded
    case .started, .failed, .blocked:
      .failed
    }
  }
}
