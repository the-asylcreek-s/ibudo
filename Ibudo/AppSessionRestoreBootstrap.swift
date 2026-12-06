import Foundation
import IbudoAppShell
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage

@MainActor
enum AppSessionRestoreBootstrap {
  static func plan(
    sessionStore: SessionStore,
    configuration: ConfigurationBootstrapResult?,
    defaultTerminalCWD: String,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    activityEventStore: (any ActivityEventSink)? = nil,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared
  ) throws -> SessionRestorePlan {
    try plan(
      rows: sessionStore.currentSessionRows(), configuration: configuration,
      defaultTerminalCWD: defaultTerminalCWD, runtimeTraceRecorder: runtimeTraceRecorder,
      activityEventStore: activityEventStore, recorder: recorder)
  }

  static func plan(
    rows: SessionRowSnapshot,
    configuration: ConfigurationBootstrapResult?,
    defaultTerminalCWD: String,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    activityEventStore: (any ActivityEventSink)? = nil,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared
  ) throws -> SessionRestorePlan {
    let restorePlan: SessionRestorePlan
    if configuration?.config.session.restoreOnStartup == .empty {
      // Only the SQLite fixture supplies this setting here. The owner applies it before reading rows.
      var fixturePlan = SessionRestorePlan.emptyPlan(mode: .disabled)
      fixturePlan.preservesFixtureRows = rowCount(rows) > 0
      restorePlan = fixturePlan
    } else {
      restorePlan = try SessionRestorePlanner(defaultTerminalCWD: defaultTerminalCWD).plan(from: rows)
    }

    let traceContext = recordRestorePlanTrace(
      rows: rows,
      plan: restorePlan,
      runtimeTraceRecorder: runtimeTraceRecorder
    )
    recordWarningTraces(
      restorePlan.warnings,
      runtimeTraceRecorder: runtimeTraceRecorder
    )
    recordRecoveredDefaultTrace(
      restorePlan,
      runtimeTraceRecorder: runtimeTraceRecorder
    )
    appendWarningActivityEvents(
      restorePlan.warnings,
      mode: restorePlan.mode,
      activityEventStore: activityEventStore,
      runtimeTraceRecorder: runtimeTraceRecorder,
      recorder: recorder,
      traceContext: traceContext
    )

    return restorePlan
  }

  private static func recordRestorePlanTrace(
    rows: SessionRowSnapshot,
    plan: SessionRestorePlan,
    runtimeTraceRecorder: RuntimeTraceRecorder?
  ) -> RuntimeTraceContext? {
    let workspaceTabs = plan.workspaces.flatMap(\.tabs)
    let span = runtimeTraceRecorder?.startSpan(
      name: "storage.session.restore_plan",
      category: .storage,
      attributes: [
        "session.row_count": .number(Double(rowCount(rows))),
        "session.window_count": .number(Double(rows.windows.count)),
        "session.workspace_row_count": .number(Double(rows.workspaces.count)),
        "session.selected_workspace_id": .string(
          plan.selectedWorkspaceID?.rawValue ?? rows.windows.first?.selectedWorkspaceID ?? ""
        ),
        "session.workspace_count": .number(Double(plan.workspaces.count)),
        "session.workspace_tab_row_count": .number(Double(rows.workspaceTabs.count)),
        "session.pane_row_count": .number(Double(rows.paneTabs.count)),
        "session.layout_row_count": .number(Double(rows.layoutSnapshots.count)),
        "session.workspace_tab_count": .number(Double(workspaceTabs.count)),
        "session.tab_count": .number(Double(workspaceTabs.count)),
        "session.pane_count": .number(Double(workspaceTabs.flatMap(\.paneContents).count)),
        "session.layout_count": .number(Double(workspaceTabs.count)),
        "session.restore_mode": .string(traceMode(plan.mode)),
        "session.warning_count": .number(Double(plan.warnings.count)),
        "session.restored_ssh_terminal_count": .number(
          Double(plan.restoredSSHTerminalPaneIDs.count)
        ),
      ]
    )
    span?.finish(status: .succeeded)
    return span?.context
  }

  private static func recordWarningTraces(
    _ warnings: [SessionRestoreWarning],
    runtimeTraceRecorder: RuntimeTraceRecorder?
  ) {
    let visibleWarnings = warnings.filter(isPrunedWarning)
    guard !visibleWarnings.isEmpty else {
      return
    }

    let span = runtimeTraceRecorder?.startSpan(
      name: "storage.session.restore_pruned",
      category: .storage,
      attributes: [
        "session.warning_count": .number(Double(visibleWarnings.count)),
        "diagnostic.code": .string(visibleWarnings.map(\.code).joined(separator: ",")),
      ]
    )
    span?.finish(status: .succeeded)
  }

  private static func recordRecoveredDefaultTrace(
    _ plan: SessionRestorePlan,
    runtimeTraceRecorder: RuntimeTraceRecorder?
  ) {
    let workspaceTabs = plan.workspaces.flatMap(\.tabs)
    guard
      plan.mode == .recoveredDefault || workspaceTabs.contains(where: usesRecoveredDefaultLayout)
    else {
      return
    }

    let span = runtimeTraceRecorder?.startSpan(
      name: "storage.session.restore_recovered_default",
      category: .storage,
      attributes: [
        "session.warning_count": .number(Double(plan.warnings.count)),
        "diagnostic.code": .string("session_restore_recovered_default"),
      ]
    )
    span?.finish(status: .succeeded)
  }

  private static func appendWarningActivityEvents(
    _ warnings: [SessionRestoreWarning],
    mode: SessionRestoreMode,
    activityEventStore: (any ActivityEventSink)?,
    runtimeTraceRecorder: RuntimeTraceRecorder?,
    recorder: AppLifecycleRecording,
    traceContext: RuntimeTraceContext?
  ) {
    guard let activityEventStore else {
      return
    }

    var drafts = warnings.filter(isVisibleActivityWarning).map {
      ActivityEventDraft(
        category: .storage,
        eventType: "storage.session.restore.warning",
        severity: .warning,
        status: .recovered,
        summary: $0.message,
        diagnosticCode: $0.code,
        recovery: .autoRecovered,
        context: ActivityEventContext(scopeType: .app, scopeID: "session_restore"),
        metadata: restoreWarningMetadata($0),
        traceID: traceContext?.traceID,
        spanID: traceContext?.spanID
      )
    }

    if mode == .recoveredDefault {
      drafts.append(
        ActivityEventDraft(
          category: .storage,
          eventType: "storage.session.restore.warning",
          severity: .warning,
          status: .recovered,
          summary: "Saved session could not be restored",
          diagnosticCode: "session_restore_recovered_default",
          recovery: .autoRecovered,
          context: ActivityEventContext(scopeType: .app, scopeID: "session_restore"),
          traceID: traceContext?.traceID,
          spanID: traceContext?.spanID
        )
      )
    }

    for draft in drafts {
      _ = ActivityLaunchRecorder.append(
        draft,
        store: activityEventStore,
        runtimeTraceRecorder: runtimeTraceRecorder,
        recorder: recorder
      )
    }
  }

  private static func restoreWarningMetadata(_ warning: SessionRestoreWarning)
    -> [String: ActivityMetadataValue]
  {
    guard let recordID = warning.recordID else {
      return [:]
    }
    return ["record_id": .string(recordID)]
  }

  private static func rowCount(_ rows: SessionRowSnapshot) -> Int {
    rows.windows.count + rows.workspaces.count + rows.workspaceTabs.count + rows.paneTabs.count
      + rows.layoutSnapshots.count
  }

  private static func traceMode(_ mode: SessionRestoreMode) -> String {
    switch mode {
    case .restored:
      "restored"
    case .emptyDefault:
      "empty_default"
    case .disabled:
      "disabled"
    case .recoveredDefault:
      "recovered_default"
    }
  }

  private static func isPrunedWarning(_ warning: SessionRestoreWarning) -> Bool {
    prunedWarningCodes.contains(warning.code)
  }

  private static func isVisibleActivityWarning(_ warning: SessionRestoreWarning) -> Bool {
    isPrunedWarning(warning)
  }

  private static func usesRecoveredDefaultLayout(_ tab: WorkspaceTabRecord) -> Bool {
    tab.layoutState.slotRecords.contains { slot in
      slot.id.rawValue.hasPrefix("recovered-slot-\(tab.id.rawValue)-")
    }
  }

  private static let prunedWarningCodes: Set<String> = [
    "duplicate_window",
    "unsupported_version",
    "invalid_json",
    "tab_id_mismatch",
    "duplicate_tab",
    "duplicate_workspace",
    "workspace_id_mismatch",
    "duplicate_base_workspace",
    "tab_workspace_mismatch",
    "tab_missing_workspace",
    "missing_base_workspace",
    "workspace_missing_tabs",
    "selected_workspace_missing",
    "selected_tab_missing",
    "missing_tab",
    "pane_id_mismatch",
    "pane_tab_mismatch",
    "pane_kind_mismatch",
    "unknown_pane_kind",
    "unsupported_pane_kind",
    "missing_terminal_context",
    "missing_ssh_terminal_context",
    "invalid_ssh_terminal_context",
    "missing_file_preview_context",
    "duplicate_pane",
    "missing_restorable_panes",
    "layout_missing_tab",
    "duplicate_layout",
    "layout_tab_mismatch",
    "layout_version_mismatch",
    "missing_layout",
    "layout_missing_panes",
    "invalid_layout",
  ]
}
