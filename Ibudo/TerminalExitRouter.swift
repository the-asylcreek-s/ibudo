import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime

@MainActor
final class TerminalExitRouter {
  private let store: WorkspaceTabStore
  private let registry: TerminalRuntimeRegistry
  private let bootstrap: TerminalRuntimeBootstrap
  private let bonsplitSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry
  private let lastPaneExitPolicy: TerminalLastPaneExitPolicy
  private let runtimeTraceRecorder: RuntimeTraceRecorder
  private let activityEventStore: ActivityEventStore?
  private let workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver?

  init(
    store: WorkspaceTabStore,
    registry: TerminalRuntimeRegistry,
    bootstrap: TerminalRuntimeBootstrap,
    bonsplitSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry,
    lastPaneExitPolicy: TerminalLastPaneExitPolicy,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    activityEventStore: ActivityEventStore? = nil,
    workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver? = nil
  ) {
    self.store = store
    self.registry = registry
    self.bootstrap = bootstrap
    self.bonsplitSurfaceRegistry = bonsplitSurfaceRegistry
    self.lastPaneExitPolicy = lastPaneExitPolicy
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.activityEventStore = activityEventStore
    self.workspaceTabMutationObserver = workspaceTabMutationObserver
  }

  func handleExit(paneContentID: PaneContentID, status: TerminalProcessExitStatus) {
    handleExit(paneContentID: paneContentID, report: .statusOnly(status))
  }

  func handleExit(paneContentID: PaneContentID, report: TerminalProcessExitReport) {
    guard let exitContext = context(for: paneContentID) else {
      registry.processExited(paneContentID, status: report.status)
      return
    }

    if exitContext.paneCount > 1 {
      closeExitedPane(exitContext, report: report)
      return
    }

    switch lastPaneExitPolicy {
    case .newTerminal:
      replaceExitedPane(exitContext, report: report)
    case .closeWorkspaceTab:
      closeTabOrPreserveWorkspace(exitContext, report: report)
    }
  }

  private func closeTabOrPreserveWorkspace(
    _ exitContext: ExitContext,
    report: TerminalProcessExitReport
  ) {
    guard store.tabs.count > 1 else {
      traceLastWorkspaceTabPreserved(exitContext)
      TerminalActivityEventRecorder.recordProcessExitPreservedLastWorkspaceTab(
        workspaceTabID: exitContext.tabID,
        paneContentID: exitContext.paneContentID,
        requestedCWD: exitContext.requestedCWD,
        processReport: report,
        activityEventStore: activityEventStore,
        runtimeTraceRecorder: runtimeTraceRecorder
      )
      replaceExitedPane(exitContext, report: report)
      return
    }

    let terminalPaneIDs = exitContext.terminalPaneContentIDs
    var mutationNotification: WorkspaceTabStoreMutationNotification?
    var didProcessExit = false
    if case .closed = store.closeTab(exitContext.tabID) {
      for paneID in terminalPaneIDs where paneID != exitContext.paneContentID {
        registry.destroy(paneID)
      }
      registry.processExited(exitContext.paneContentID, status: report.status)
      didProcessExit = true
      TerminalActivityEventRecorder.recordProcessExitClosedWorkspaceTab(
        workspaceTabID: exitContext.tabID,
        paneContentID: exitContext.paneContentID,
        requestedCWD: exitContext.requestedCWD,
        processReport: report,
        terminalPaneCount: terminalPaneIDs.count,
        activityEventStore: activityEventStore,
        runtimeTraceRecorder: runtimeTraceRecorder
      )
      mutationNotification = WorkspaceTabStoreMutationNotification(
        workspaceTabAction: ActionRequest(
          id: "workspace_tab.close",
          payload: ["workspace_tab_id": .string(exitContext.tabID.rawValue)]
        ),
        result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close"))
      )
    }
    bonsplitSurfaceRegistry.unregisterMissing(activeTabIDs: Set(store.tabs.map(\.id)))
    bonsplitSurfaceRegistry.refreshViewMenuAvailability()
    if !didProcessExit {
      registry.processExited(exitContext.paneContentID, status: report.status)
    }
    if let mutationNotification {
      workspaceTabMutationObserver?(mutationNotification)
    }
  }

  private func closeExitedPane(
    _ exitContext: ExitContext,
    report: TerminalProcessExitReport
  ) {
    if let surface = bonsplitSurfaceRegistry.surface(for: exitContext.tabID) {
      switch surface.performClose(paneContentID: exitContext.paneContentID) {
      case .succeeded:
        focusSelectedTerminal(in: exitContext.tabID)
        focusSelectedTerminalAfterCloseSettles(in: exitContext.tabID)
        registry.processExited(exitContext.paneContentID, status: report.status)
        TerminalActivityEventRecorder.recordProcessExitClosedPane(
          workspaceTabID: exitContext.tabID,
          paneContentID: exitContext.paneContentID,
          requestedCWD: exitContext.requestedCWD,
          processReport: report,
          activityEventStore: activityEventStore,
          runtimeTraceRecorder: runtimeTraceRecorder
        )
        return
      case .rejected(let code), .unavailable(let code):
        traceSurfaceSyncFailed(exitContext, diagnosticCode: code)
      }
    } else {
      traceSurfaceSyncFailed(exitContext, diagnosticCode: "missing_pane_surface")
    }
    if case .closed = store.closePaneContent(exitContext.paneContentID, in: exitContext.tabID) {
      focusSelectedTerminal(in: exitContext.tabID)
      focusSelectedTerminalAfterCloseSettles(in: exitContext.tabID)
      registry.processExited(exitContext.paneContentID, status: report.status)
      TerminalActivityEventRecorder.recordProcessExitClosedPane(
        workspaceTabID: exitContext.tabID,
        paneContentID: exitContext.paneContentID,
        requestedCWD: exitContext.requestedCWD,
        processReport: report,
        activityEventStore: activityEventStore,
        runtimeTraceRecorder: runtimeTraceRecorder
      )
      bonsplitSurfaceRegistry.refreshViewMenuAvailability()
      return
    }
    bonsplitSurfaceRegistry.refreshViewMenuAvailability()
    registry.processExited(exitContext.paneContentID, status: report.status)
  }

  private func replaceExitedPane(
    _ exitContext: ExitContext,
    report: TerminalProcessExitReport
  ) {
    switch store.replaceExitedTerminalWithFreshTerminal(
      paneContentID: exitContext.paneContentID,
      requestedCWD: exitContext.requestedCWD
    ) {
    case .replaced(_, let newPaneContentID):
      TerminalActivityEventRecorder.recordProcessExitReplacedPane(
        workspaceTabID: exitContext.tabID,
        paneContentID: exitContext.paneContentID,
        requestedCWD: exitContext.requestedCWD,
        replacementPaneContentID: newPaneContentID,
        processReport: report,
        activityEventStore: activityEventStore,
        runtimeTraceRecorder: runtimeTraceRecorder
      )
      guard let tab = store.tabs.first(where: { $0.id == exitContext.tabID }),
        let pane = tab.paneContents.first(where: { $0.id == newPaneContentID })
      else {
        registry.processExited(exitContext.paneContentID, status: report.status)
        return
      }
      bootstrap.prepare(pane, in: tab.id)
      if bonsplitSurfaceRegistry.surface(for: tab.id)?
        .replacePaneContent(exitContext.paneContentID, with: pane) == false
      {
        traceSurfaceSyncFailed(exitContext, diagnosticCode: "pane_surface_replace_failed")
      }
      registry.focus(newPaneContentID)
      bonsplitSurfaceRegistry.refreshViewMenuAvailability()
      registry.processExited(exitContext.paneContentID, status: report.status)
    case .paneNotFound, .notTerminal:
      registry.processExited(exitContext.paneContentID, status: report.status)
      return
    }
  }

  private func context(for paneContentID: PaneContentID) -> ExitContext? {
    for tab in store.tabs {
      guard let pane = tab.paneContents.first(where: { $0.id == paneContentID }) else {
        continue
      }
      guard pane.kind == .terminal else {
        return nil
      }
      return ExitContext(
        tabID: tab.id,
        paneContentID: paneContentID,
        paneCount: tab.paneContents.count,
        requestedCWD: pane.terminalContext?.effectiveCWD ?? NSHomeDirectory(),
        terminalPaneContentIDs: tab.paneContents
          .filter { $0.kind == .terminal }
          .map(\.id)
      )
    }
    return nil
  }

  private func focusSelectedTerminal(in tabID: WorkspaceTabID) {
    guard let tab = store.tabs.first(where: { $0.id == tabID }),
      let focusedPaneContentID = tab.focusState.focusedPaneContentID,
      tab.paneContents.first(where: { $0.id == focusedPaneContentID })?.kind == .terminal
    else {
      return
    }

    registry.focus(focusedPaneContentID)
  }

  private func focusSelectedTerminalAfterCloseSettles(in tabID: WorkspaceTabID) {
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        self?.focusSelectedTerminal(in: tabID)
      }
    }
  }

  private func traceLastWorkspaceTabPreserved(_ exitContext: ExitContext) {
    let span = runtimeTraceRecorder.startSpan(
      name: "last_workspace_tab_preserved",
      category: .paneLifecycle,
      attributes: [
        "workspace_tab_id": .string(exitContext.tabID.rawValue),
        "pane_content_id": .string(exitContext.paneContentID.rawValue),
      ]
    )
    span.finish(status: .succeeded)
  }

  private func traceSurfaceSyncFailed(
    _ exitContext: ExitContext,
    diagnosticCode: String
  ) {
    let span = runtimeTraceRecorder.startSpan(
      name: "terminal.lifecycle.surface_failed",
      category: .paneLifecycle,
      attributes: [
        "workspace_tab_id": .string(exitContext.tabID.rawValue),
        "pane_content_id": .string(exitContext.paneContentID.rawValue),
        "diagnostic.code": .string(diagnosticCode),
      ]
    )
    span.finish(status: .failed)
    TerminalActivityEventRecorder.recordSurfaceSyncFailed(
      workspaceTabID: exitContext.tabID,
      paneContentID: exitContext.paneContentID,
      requestedCWD: exitContext.requestedCWD,
      diagnosticCode: diagnosticCode,
      activityEventStore: activityEventStore,
      runtimeTraceRecorder: runtimeTraceRecorder
    )
  }

  private struct ExitContext {
    let tabID: WorkspaceTabID
    let paneContentID: PaneContentID
    let paneCount: Int
    let requestedCWD: String
    let terminalPaneContentIDs: [PaneContentID]
  }
}

@MainActor
enum TerminalActivityEventRecorder {
  static func recordCloseConfirmationRequired(
    _ prompt: ActionConfirmationPrompt,
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    requestedCWD: String?,
    activityEventStore: ActivityEventStore,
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
    requestedCWD: String,
    processReport: TerminalProcessExitReport,
    activityEventStore: ActivityEventStore?,
    runtimeTraceRecorder: RuntimeTraceRecorder?
  ) {
    guard let activityEventStore else {
      return
    }
    recordProcessExit(
      eventType: "terminal.process_exit.closed_pane",
      summary: "Terminal process exit closed pane",
      diagnosticCode: "process_exit_closed_pane",
      workspaceTabID: workspaceTabID,
      paneContentID: paneContentID,
      requestedCWD: requestedCWD,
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
    requestedCWD: String,
    replacementPaneContentID: PaneContentID,
    processReport: TerminalProcessExitReport,
    activityEventStore: ActivityEventStore?,
    runtimeTraceRecorder: RuntimeTraceRecorder?
  ) {
    guard let activityEventStore else {
      return
    }
    recordProcessExit(
      eventType: "terminal.process_exit.replaced_pane",
      summary: "Terminal process exit replaced pane",
      diagnosticCode: "process_exit_replaced_pane",
      workspaceTabID: workspaceTabID,
      paneContentID: paneContentID,
      requestedCWD: requestedCWD,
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
    requestedCWD: String,
    processReport: TerminalProcessExitReport,
    terminalPaneCount: Int,
    activityEventStore: ActivityEventStore?,
    runtimeTraceRecorder: RuntimeTraceRecorder?
  ) {
    guard let activityEventStore else {
      return
    }
    recordProcessExit(
      eventType: "terminal.process_exit.closed_workspace_tab",
      summary: "Terminal process exit closed workspace tab",
      diagnosticCode: "process_exit_closed_workspace_tab",
      workspaceTabID: workspaceTabID,
      paneContentID: paneContentID,
      requestedCWD: requestedCWD,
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
    requestedCWD: String,
    processReport: TerminalProcessExitReport,
    activityEventStore: ActivityEventStore?,
    runtimeTraceRecorder: RuntimeTraceRecorder?
  ) {
    guard let activityEventStore else {
      return
    }
    var metadata = processExitMetadata(processReport)
    metadata["preservation_policy"] = .string("replace_last_terminal")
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
        requestedCWD: requestedCWD
      ),
      metadata: metadata,
      activityEventStore: activityEventStore,
      runtimeTraceRecorder: runtimeTraceRecorder
    )
  }

  static func recordSurfaceSyncFailed(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    requestedCWD: String,
    diagnosticCode: String,
    activityEventStore: ActivityEventStore?,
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
        requestedCWD: requestedCWD
      ),
      metadata: [:],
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
    requestedCWD: String,
    processReport: TerminalProcessExitReport,
    scopeType: ActivityEventScopeType,
    scopeID: String,
    metadata: [String: ActivityMetadataValue],
    activityEventStore: ActivityEventStore,
    runtimeTraceRecorder: RuntimeTraceRecorder?
  ) {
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
        paneKind: .terminal,
        cwd: requestedCWD,
        scopeType: scopeType,
        scopeID: scopeID
      ),
      metadata: processExitMetadata(processReport).merging(metadata) { _, new in new },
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
    activityEventStore: ActivityEventStore,
    runtimeTraceRecorder: RuntimeTraceRecorder?
  ) {
    let span = runtimeTraceRecorder?.startSpan(
      name: eventType,
      category: .paneLifecycle,
      attributes: traceAttributes(
        eventType: eventType,
        diagnosticCode: diagnosticCode,
        context: context
      )
    )
    let draft = ActivityEventDraft(
      category: .terminal,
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
    requestedCWD: String?
  ) -> ActivityEventContext {
    ActivityEventContext(
      workspaceTabID: workspaceTabID,
      paneID: paneContentID,
      paneKind: .terminal,
      cwd: requestedCWD,
      scopeType: .pane,
      scopeID: paneContentID.rawValue
    )
  }

  private static func tabContext(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    requestedCWD: String
  ) -> ActivityEventContext {
    ActivityEventContext(
      workspaceTabID: workspaceTabID,
      paneID: paneContentID,
      paneKind: .terminal,
      cwd: requestedCWD,
      scopeType: .tab,
      scopeID: workspaceTabID.rawValue
    )
  }

  private static func processExitMetadata(
    _ report: TerminalProcessExitReport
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
    if let runtimeDurationNanos = report.runtimeDurationNanos {
      metadata["exit_runtime_ms"] = .number(Double(runtimeDurationNanos) / 1_000_000)
    }
    return metadata
  }

  private static func traceAttributes(
    eventType: String,
    diagnosticCode: String,
    context: ActivityEventContext
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "activity_event.type": .string(eventType),
      "activity_event.category": .string(ActivityEventCategory.terminal.rawValue),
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
      attributes["requested_cwd"] = .string(cwd)
    }
    return attributes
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
