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

  static func recordProcessExitClosedPane(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    paneKind: PaneKind = .terminal,
    requestedCWD: String?,
    reportedCWD: String?,
    effectiveCWD: String?,
    processReport: TerminalProcessExitReport,
    activityEventStore: (any ActivityEventSink)?,
    runtimeTraceRecorder: RuntimeTraceRecorder?
  ) {
    guard activityEventStore != nil || TerminalExitActivity.capturesForwarded else {
      return
    }
    recordProcessExit(
      eventType: "terminal.process_exit.closed_pane",
      summary: "Terminal process exit closed pane",
      diagnosticCode: "process_exit_closed_pane",
      workspaceTabID: workspaceTabID,
      paneContentID: paneContentID,
      paneKind: paneKind,
      requestedCWD: requestedCWD,
      reportedCWD: reportedCWD,
      effectiveCWD: effectiveCWD,
      processReport: processReport,
      scopeType: .pane,
      scopeID: paneContentID.rawValue,
      metadata: [:],
      activityEventStore: activityEventStore,
      runtimeTraceRecorder: runtimeTraceRecorder
    )
  }

  static func recordProcessExitReplacedPane(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    paneKind: PaneKind = .terminal,
    requestedCWD: String?,
    reportedCWD: String?,
    effectiveCWD: String?,
    replacementPaneContentID: PaneContentID,
    processReport: TerminalProcessExitReport,
    activityEventStore: (any ActivityEventSink)?,
    runtimeTraceRecorder: RuntimeTraceRecorder?
  ) {
    guard activityEventStore != nil || TerminalExitActivity.capturesForwarded else {
      return
    }
    recordProcessExit(
      eventType: "terminal.process_exit.replaced_pane",
      summary: "Terminal process exit replaced pane",
      diagnosticCode: "process_exit_replaced_pane",
      workspaceTabID: workspaceTabID,
      paneContentID: paneContentID,
      paneKind: paneKind,
      requestedCWD: requestedCWD,
      reportedCWD: reportedCWD,
      effectiveCWD: effectiveCWD,
      processReport: processReport,
      scopeType: .pane,
      scopeID: paneContentID.rawValue,
      metadata: ["replacement_pane_id": .string(replacementPaneContentID.rawValue)],
      activityEventStore: activityEventStore,
      runtimeTraceRecorder: runtimeTraceRecorder
    )
  }

  static func recordProcessExitClosedWorkspaceTab(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    paneKind: PaneKind = .terminal,
    requestedCWD: String?,
    reportedCWD: String?,
    effectiveCWD: String?,
    processReport: TerminalProcessExitReport,
    terminalPaneCount: Int,
    activityEventStore: (any ActivityEventSink)?,
    runtimeTraceRecorder: RuntimeTraceRecorder?
  ) {
    guard activityEventStore != nil || TerminalExitActivity.capturesForwarded else {
      return
    }
    recordProcessExit(
      eventType: "terminal.process_exit.closed_workspace_tab",
      summary: "Terminal process exit closed workspace tab",
      diagnosticCode: "process_exit_closed_workspace_tab",
      workspaceTabID: workspaceTabID,
      paneContentID: paneContentID,
      paneKind: paneKind,
      requestedCWD: requestedCWD,
      reportedCWD: reportedCWD,
      effectiveCWD: effectiveCWD,
      processReport: processReport,
      scopeType: .tab,
      scopeID: workspaceTabID.rawValue,
      metadata: ["terminal_pane_count": .number(Double(terminalPaneCount))],
      activityEventStore: activityEventStore,
      runtimeTraceRecorder: runtimeTraceRecorder
    )
  }

  static func recordProcessExitPreservedLastWorkspaceTab(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    paneKind: PaneKind = .terminal,
    requestedCWD: String?,
    reportedCWD: String?,
    effectiveCWD: String?,
    processReport: TerminalProcessExitReport,
    activityEventStore: (any ActivityEventSink)?,
    runtimeTraceRecorder: RuntimeTraceRecorder?
  ) {
    guard activityEventStore != nil || TerminalExitActivity.capturesForwarded else {
      return
    }
    var metadata = processExitMetadata(
      processReport,
      requestedCWD: requestedCWD,
      reportedCWD: reportedCWD,
      effectiveCWD: effectiveCWD
    )
    metadata["preservation_policy"] = .string("replace_last_terminal")
    TerminalExitActivity.record {
      record(
        eventType: "terminal.process_exit.preserved_last_workspace_tab",
        severity: .warning,
        status: .blocked,
        summary: "Terminal process exit preserved last workspace tab",
        message: nil,
        actionID: nil,
        diagnosticCode: "last_workspace_tab_preserved",
        recovery: .autoRecovered,
        context: tabContext(
          workspaceTabID: workspaceTabID,
          paneContentID: paneContentID,
          paneKind: paneKind,
          effectiveCWD: effectiveCWD
        ),
        metadata: metadata,
        activityEventStore: activityEventStore,
        runtimeTraceRecorder: runtimeTraceRecorder
      )
    }
  }

  static func recordSurfaceSyncFailed(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    paneKind: PaneKind = .terminal,
    requestedCWD: String?,
    reportedCWD: String?,
    effectiveCWD: String?,
    processReport: TerminalProcessExitReport,
    diagnosticCode: String,
    activityEventStore: (any ActivityEventSink)?,
    runtimeTraceRecorder: RuntimeTraceRecorder?
  ) {
    guard let activityEventStore else {
      return
    }
    record(
      eventType: "terminal.surface_sync.failed",
      severity: .error,
      status: .failed,
      summary: "Terminal surface sync failed",
      message: nil,
      actionID: nil,
      diagnosticCode: diagnosticCode,
      recovery: .retryable,
      context: paneContext(
        workspaceTabID: workspaceTabID,
        paneContentID: paneContentID,
        paneKind: paneKind,
        requestedCWD: effectiveCWD
      ),
      metadata: processExitMetadata(
        processReport,
        requestedCWD: requestedCWD,
        reportedCWD: reportedCWD,
        effectiveCWD: effectiveCWD
      ),
      activityEventStore: activityEventStore,
      runtimeTraceRecorder: runtimeTraceRecorder
    )
  }

  private static func recordProcessExit(
    eventType: String,
    summary: String,
    diagnosticCode: String,
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    paneKind: PaneKind,
    requestedCWD: String?,
    reportedCWD: String?,
    effectiveCWD: String?,
    processReport: TerminalProcessExitReport,
    scopeType: ActivityEventScopeType,
    scopeID: String,
    metadata: [String: ActivityMetadataValue],
    activityEventStore: (any ActivityEventSink)?,
    runtimeTraceRecorder: RuntimeTraceRecorder?
  ) {
    TerminalExitActivity.record {
      record(
        eventType: eventType,
        severity: .info,
        status: .succeeded,
        summary: summary,
        message: nil,
        actionID: nil,
        diagnosticCode: diagnosticCode,
        recovery: .autoRecovered,
        context: ActivityEventContext(
          workspaceTabID: workspaceTabID,
          paneID: paneContentID,
          paneKind: paneKind,
          cwd: effectiveCWD,
          scopeType: scopeType,
          scopeID: scopeID
        ),
        metadata: processExitMetadata(
          processReport,
          requestedCWD: requestedCWD,
          reportedCWD: reportedCWD,
          effectiveCWD: effectiveCWD
        ).merging(metadata) { _, new in new },
        activityEventStore: activityEventStore,
        runtimeTraceRecorder: runtimeTraceRecorder
      )
    }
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
    activityEventStore: (any ActivityEventSink)?,
    runtimeTraceRecorder: RuntimeTraceRecorder?
  ) {
    let span = activityEventStore == nil ? nil : runtimeTraceRecorder?.startSpan(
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
    if TerminalExitActivity.captureForwarded(draft) { return }
    guard let activityEventStore else { return }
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

  private static func tabContext(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    paneKind: PaneKind,
    effectiveCWD: String?
  ) -> ActivityEventContext {
    ActivityEventContext(
      workspaceTabID: workspaceTabID,
      paneID: paneContentID,
      paneKind: paneKind,
      cwd: effectiveCWD,
      scopeType: .tab,
      scopeID: workspaceTabID.rawValue
    )
  }

  static func processExitMetadata(
    _ report: TerminalProcessExitReport,
    requestedCWD: String?,
    reportedCWD: String?,
    effectiveCWD: String?
  ) -> [String: ActivityMetadataValue] {
    var metadata: [String: ActivityMetadataValue]
    switch report.status {
    case .exited(let code):
      metadata = [
        "exit_kind": .string("exited"),
        "exit_code": .number(Double(code)),
      ]
    case .signaled(let signal):
      metadata = [
        "exit_kind": .string("signaled"),
        "exit_signal": .number(Double(signal)),
      ]
    case .unknown:
      metadata = [
        "exit_kind": .string("unknown")
      ]
    }

    metadata["exit_status_source"] = .string(report.source.rawValue)
    if let requestedCWD {
      metadata["requested_cwd"] = .string(requestedCWD)
    }
    if let reportedCWD {
      metadata["reported_cwd"] = .string(reportedCWD)
    }
    if let effectiveCWD {
      metadata["effective_cwd"] = .string(effectiveCWD)
    }
    if let runtimeDurationNanos = report.runtimeDurationNanos {
      metadata["exit_runtime_ms"] = .number(Double(runtimeDurationNanos) / 1_000_000)
    }
    return metadata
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

// A layout conflict replaces the optimistic outcome with the outcome of the replay.
@MainActor
final class TerminalExitActivity {
  @TaskLocal private static var current: TerminalExitActivity?
  private var records: [() -> Void] = []
  private let isForwarded: Bool
  private(set) var forwardedDrafts: [ActivityEventDraft] = []

  init(isForwarded: Bool) {
    self.isForwarded = isForwarded
  }

  static var capturesForwarded: Bool { current?.isForwarded == true }

  static func captureForwarded(_ draft: ActivityEventDraft) -> Bool {
    guard let current, current.isForwarded else { return false }
    current.forwardedDrafts.append(draft)
    return true
  }

  static func record(_ record: @escaping () -> Void) {
    if let current, !current.isForwarded { current.records.append(record) } else { record() }
  }

  func capture(_ perform: () -> Void) {
    Self.$current.withValue(self, operation: perform)
  }

  func reset() {
    records.removeAll()
    forwardedDrafts.removeAll()
  }

  func complete(_ result: Result<Void, Error>) {
    defer { reset() }
    if case .success = result {
      for record in records { record() }
    }
  }
}
