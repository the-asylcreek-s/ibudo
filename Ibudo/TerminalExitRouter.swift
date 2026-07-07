import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime

@MainActor
final class TerminalExitRouter {
  typealias PaneFocusHandler = @MainActor (PaneContentID, WorkspaceTabID) -> Void

  private let store: WorkspaceTabStore
  private let paneOwnerProvider: (PaneContentID) -> WorkspaceRuntimeOwner?
  private let selectedWorkspaceTabStoreProvider: () -> WorkspaceTabStore
  private let registry: TerminalRuntimeRegistry
  private let bootstrap: TerminalRuntimeBootstrap
  private let bonsplitSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry
  private let lastPaneExitPolicy: TerminalLastPaneExitPolicy
  private let runtimeTraceRecorder: RuntimeTraceRecorder
  private let activityEventStore: ActivityEventStore?
  private let workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver?
  private let focusPane: PaneFocusHandler

  init(
    store: WorkspaceTabStore,
    registry: TerminalRuntimeRegistry,
    bootstrap: TerminalRuntimeBootstrap,
    bonsplitSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry,
    lastPaneExitPolicy: TerminalLastPaneExitPolicy,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    activityEventStore: ActivityEventStore? = nil,
    paneOwnerProvider: ((PaneContentID) -> WorkspaceRuntimeOwner?)? = nil,
    selectedWorkspaceTabStoreProvider: (() -> WorkspaceTabStore)? = nil,
    workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver? = nil,
    focusPane: @escaping PaneFocusHandler
  ) {
    self.store = store
    self.paneOwnerProvider =
      paneOwnerProvider
      ?? { paneContentID in
        for tab in store.tabs where tab.paneContents.contains(where: { $0.id == paneContentID }) {
          return WorkspaceRuntimeOwner(
            workspaceID: WorkspaceStore.defaultWorkspaceID,
            workspaceTabID: tab.id,
            paneContentID: paneContentID,
            tabStore: store
          )
        }
        return nil
      }
    self.selectedWorkspaceTabStoreProvider = selectedWorkspaceTabStoreProvider ?? { store }
    self.registry = registry
    self.bootstrap = bootstrap
    self.bonsplitSurfaceRegistry = bonsplitSurfaceRegistry
    self.lastPaneExitPolicy = lastPaneExitPolicy
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.activityEventStore = activityEventStore
    self.workspaceTabMutationObserver = workspaceTabMutationObserver
    self.focusPane = focusPane
  }

  func handleExit(paneContentID: PaneContentID, status: TerminalProcessExitStatus) {
    handleExit(paneContentID: paneContentID, report: .statusOnly(status))
  }

  func handleExit(paneContentID: PaneContentID, report: TerminalProcessExitReport) {
    guard let exitContext = context(for: paneContentID) else {
      registry.processExited(paneContentID, report: report)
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
    let ownerStore = exitContext.store
    guard ownerStore.tabs.count > 1 else {
      traceLastWorkspaceTabPreserved(exitContext, report: report)
      TerminalActivityEventRecorder.recordProcessExitPreservedLastWorkspaceTab(
        workspaceTabID: exitContext.tabID,
        paneContentID: exitContext.paneContentID,
        paneKind: exitContext.paneKind,
        requestedCWD: exitContext.requestedCWD,
        reportedCWD: exitContext.reportedCWD,
        effectiveCWD: exitContext.effectiveCWD,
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
    if case .closed = ownerStore.closeTab(exitContext.tabID) {
      for paneID in terminalPaneIDs where paneID != exitContext.paneContentID {
        registry.destroy(paneID)
      }
      registry.processExited(exitContext.paneContentID, report: report)
      didProcessExit = true
      TerminalActivityEventRecorder.recordProcessExitClosedWorkspaceTab(
        workspaceTabID: exitContext.tabID,
        paneContentID: exitContext.paneContentID,
        paneKind: exitContext.paneKind,
        requestedCWD: exitContext.requestedCWD,
        reportedCWD: exitContext.reportedCWD,
        effectiveCWD: exitContext.effectiveCWD,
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
        result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close")),
        removedTerminalPaneIDs: terminalPaneIDs
      )
    }
    if isSelected(ownerStore) {
      bonsplitSurfaceRegistry.unregisterMissing(activeTabIDs: Set(ownerStore.tabs.map(\.id)))
      bonsplitSurfaceRegistry.refreshViewMenuAvailability()
    }
    if !didProcessExit {
      registry.processExited(exitContext.paneContentID, report: report)
    }
    if let mutationNotification {
      workspaceTabMutationObserver?(mutationNotification)
    }
  }

  private func closeExitedPane(
    _ exitContext: ExitContext,
    report: TerminalProcessExitReport
  ) {
    let ownerStore = exitContext.store
    if isSelected(ownerStore) {
      if let surface = bonsplitSurfaceRegistry.surface(for: exitContext.tabID) {
        switch surface.performClose(paneContentID: exitContext.paneContentID) {
        case .succeeded:
          focusSelectedTerminal(in: exitContext.tabID, store: ownerStore)
          focusSelectedTerminalAfterCloseSettles(in: exitContext.tabID, store: ownerStore)
          registry.processExited(exitContext.paneContentID, report: report)
          TerminalActivityEventRecorder.recordProcessExitClosedPane(
            workspaceTabID: exitContext.tabID,
            paneContentID: exitContext.paneContentID,
            paneKind: exitContext.paneKind,
            requestedCWD: exitContext.requestedCWD,
            reportedCWD: exitContext.reportedCWD,
            effectiveCWD: exitContext.effectiveCWD,
            processReport: report,
            activityEventStore: activityEventStore,
            runtimeTraceRecorder: runtimeTraceRecorder
          )
          workspaceTabMutationObserver?(
            WorkspaceTabStoreMutationNotification(
              workspaceTabAction: ActionRequest(
                id: "pane.close",
                payload: [
                  "workspace_tab_id": .string(exitContext.tabID.rawValue),
                  "pane_id": .string(exitContext.paneContentID.rawValue),
                ]
              ),
              result: .succeeded(ActionDispatchReceipt(actionID: "pane.close")),
              removedTerminalPaneIDs: [exitContext.paneContentID]
            )
          )
          return
        case .rejected(let code), .unavailable(let code):
          traceSurfaceSyncFailed(exitContext, report: report, diagnosticCode: code)
        }
      } else {
        traceSurfaceSyncFailed(exitContext, report: report, diagnosticCode: "missing_pane_surface")
      }
    }
    if case .closed = ownerStore.closePaneContent(exitContext.paneContentID, in: exitContext.tabID)
    {
      if isSelected(ownerStore) {
        focusSelectedTerminal(in: exitContext.tabID, store: ownerStore)
        focusSelectedTerminalAfterCloseSettles(in: exitContext.tabID, store: ownerStore)
      }
      registry.processExited(exitContext.paneContentID, report: report)
      TerminalActivityEventRecorder.recordProcessExitClosedPane(
        workspaceTabID: exitContext.tabID,
        paneContentID: exitContext.paneContentID,
        paneKind: exitContext.paneKind,
        requestedCWD: exitContext.requestedCWD,
        reportedCWD: exitContext.reportedCWD,
        effectiveCWD: exitContext.effectiveCWD,
        processReport: report,
        activityEventStore: activityEventStore,
        runtimeTraceRecorder: runtimeTraceRecorder
      )
      if isSelected(ownerStore) {
        bonsplitSurfaceRegistry.refreshViewMenuAvailability()
      }
      workspaceTabMutationObserver?(
        WorkspaceTabStoreMutationNotification(
          workspaceTabAction: ActionRequest(
            id: "pane.close",
            payload: [
              "workspace_tab_id": .string(exitContext.tabID.rawValue),
              "pane_id": .string(exitContext.paneContentID.rawValue),
            ]
          ),
          result: .succeeded(ActionDispatchReceipt(actionID: "pane.close")),
          removedTerminalPaneIDs: [exitContext.paneContentID]
        )
      )
      return
    }
    if isSelected(ownerStore) {
      bonsplitSurfaceRegistry.refreshViewMenuAvailability()
    }
    registry.processExited(exitContext.paneContentID, report: report)
  }

  private func replaceExitedPane(
    _ exitContext: ExitContext,
    report: TerminalProcessExitReport
  ) {
    let ownerStore = exitContext.store
    switch ownerStore.replaceExitedTerminalWithFreshTerminal(
      paneContentID: exitContext.paneContentID,
      requestedCWD: exitContext.effectiveCWD ?? NSHomeDirectory()
    ) {
    case .replaced(_, let newPaneContentID):
      TerminalActivityEventRecorder.recordProcessExitReplacedPane(
        workspaceTabID: exitContext.tabID,
        paneContentID: exitContext.paneContentID,
        paneKind: exitContext.paneKind,
        requestedCWD: exitContext.requestedCWD,
        reportedCWD: exitContext.reportedCWD,
        effectiveCWD: exitContext.effectiveCWD,
        replacementPaneContentID: newPaneContentID,
        processReport: report,
        activityEventStore: activityEventStore,
        runtimeTraceRecorder: runtimeTraceRecorder
      )
      guard let tab = ownerStore.tabs.first(where: { $0.id == exitContext.tabID }),
        let pane = tab.paneContents.first(where: { $0.id == newPaneContentID })
      else {
        registry.processExited(exitContext.paneContentID, report: report)
        return
      }
      if isSelected(ownerStore) {
        bootstrap.prepare(pane, in: tab.id)
        if let surface = bonsplitSurfaceRegistry.surface(for: tab.id) {
          if !surface.replacePaneContent(exitContext.paneContentID, with: pane) {
            traceSurfaceSyncFailed(
              exitContext,
              report: report,
              diagnosticCode: "pane_surface_replace_failed"
            )
          }
        } else {
          traceSurfaceSyncFailed(
            exitContext, report: report, diagnosticCode: "missing_pane_surface")
        }
        focusPane(newPaneContentID, tab.id)
        bonsplitSurfaceRegistry.refreshViewMenuAvailability()
      }
      registry.processExited(exitContext.paneContentID, report: report)
      workspaceTabMutationObserver?(
        WorkspaceTabStoreMutationNotification(
          workspaceTabAction: ActionRequest(
            id: "terminal.process_exit.replace_exited_terminal",
            payload: [
              "workspace_tab_id": .string(exitContext.tabID.rawValue),
              "pane_id": .string(exitContext.paneContentID.rawValue),
            ]
          ),
          result: .succeeded(
            ActionDispatchReceipt(actionID: "terminal.process_exit.replace_exited_terminal")
          ),
          persistsSession: true,
          removedTerminalPaneIDs: [exitContext.paneContentID]
        )
      )
    case .paneNotFound, .notTerminal:
      registry.processExited(exitContext.paneContentID, report: report)
      return
    }
  }

  private func context(for paneContentID: PaneContentID) -> ExitContext? {
    guard let owner = paneOwnerProvider(paneContentID) else {
      return nil
    }
    let ownerStore = owner.tabStore
    for tab in ownerStore.tabs {
      guard let pane = tab.paneContents.first(where: { $0.id == paneContentID }) else {
        continue
      }
      guard pane.kind.isTerminalLike else {
        return nil
      }
      return ExitContext(
        store: ownerStore,
        tabID: tab.id,
        paneContentID: paneContentID,
        paneCount: tab.paneContents.count,
        paneKind: pane.kind,
        requestedCWD: pane.terminalContext?.requestedCWD,
        reportedCWD: pane.terminalContext?.reportedCWD,
        effectiveCWD: pane.terminalContext?.effectiveCWD,
        terminalPaneContentIDs: tab.paneContents
          .filter { $0.kind.isTerminalLike }
          .map(\.id)
      )
    }
    return nil
  }

  private func isSelected(_ store: WorkspaceTabStore) -> Bool {
    store === selectedWorkspaceTabStoreProvider()
  }

  private func focusSelectedTerminal(in tabID: WorkspaceTabID, store: WorkspaceTabStore) {
    guard let tab = store.tabs.first(where: { $0.id == tabID }),
      let selectedPaneContentID = tab.focusState.selectedPaneContentID,
      tab.paneContents.first(where: { $0.id == selectedPaneContentID })?.kind.isTerminalLike == true
    else {
      return
    }

    focusPane(selectedPaneContentID, tabID)
  }

  private func focusSelectedTerminalAfterCloseSettles(
    in tabID: WorkspaceTabID,
    store: WorkspaceTabStore
  ) {
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        self?.focusSelectedTerminal(in: tabID, store: store)
      }
    }
  }

  private func traceLastWorkspaceTabPreserved(
    _ exitContext: ExitContext,
    report: TerminalProcessExitReport
  ) {
    let metadata = TerminalActivityEventRecorder.processExitMetadata(
      report,
      requestedCWD: exitContext.requestedCWD,
      reportedCWD: exitContext.reportedCWD,
      effectiveCWD: exitContext.effectiveCWD
    )
    let span = runtimeTraceRecorder.startSpan(
      name: "last_workspace_tab_preserved",
      category: .paneLifecycle,
      attributes: [
        "workspace_tab_id": .string(exitContext.tabID.rawValue),
        "pane_content_id": .string(exitContext.paneContentID.rawValue),
      ].merging(TerminalActivityEventRecorder.traceMetadataAttributes(metadata)) { _, new in new }
    )
    span.finish(status: .succeeded)
  }

  private func traceSurfaceSyncFailed(
    _ exitContext: ExitContext,
    report: TerminalProcessExitReport,
    diagnosticCode: String
  ) {
    let metadata = TerminalActivityEventRecorder.processExitMetadata(
      report,
      requestedCWD: exitContext.requestedCWD,
      reportedCWD: exitContext.reportedCWD,
      effectiveCWD: exitContext.effectiveCWD
    )
    let span = runtimeTraceRecorder.startSpan(
      name: "terminal.lifecycle.surface_failed",
      category: .paneLifecycle,
      attributes: [
        "workspace_tab_id": .string(exitContext.tabID.rawValue),
        "pane_content_id": .string(exitContext.paneContentID.rawValue),
        "diagnostic.code": .string(diagnosticCode),
      ].merging(TerminalActivityEventRecorder.traceMetadataAttributes(metadata)) { _, new in new }
    )
    span.finish(status: .failed)
    TerminalActivityEventRecorder.recordSurfaceSyncFailed(
      workspaceTabID: exitContext.tabID,
      paneContentID: exitContext.paneContentID,
      paneKind: exitContext.paneKind,
      requestedCWD: exitContext.requestedCWD,
      reportedCWD: exitContext.reportedCWD,
      effectiveCWD: exitContext.effectiveCWD,
      processReport: report,
      diagnosticCode: diagnosticCode,
      activityEventStore: activityEventStore,
      runtimeTraceRecorder: runtimeTraceRecorder
    )
  }

  private struct ExitContext {
    let store: WorkspaceTabStore
    let tabID: WorkspaceTabID
    let paneContentID: PaneContentID
    let paneCount: Int
    let paneKind: PaneKind
    let requestedCWD: String?
    let reportedCWD: String?
    let effectiveCWD: String?
    let terminalPaneContentIDs: [PaneContentID]
  }
}

@MainActor
enum TerminalActivityEventRecorder {
  static func recordCloseConfirmationRequired(
    _ prompt: ActionConfirmationPrompt,
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    paneKind: PaneKind = .terminal,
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
    activityEventStore: ActivityEventStore?,
    runtimeTraceRecorder: RuntimeTraceRecorder?
  ) {
    guard let activityEventStore else {
      return
    }
    var metadata = processExitMetadata(
      processReport,
      requestedCWD: requestedCWD,
      reportedCWD: reportedCWD,
      effectiveCWD: effectiveCWD
    )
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
        paneKind: paneKind,
        effectiveCWD: effectiveCWD
      ),
      metadata: metadata,
      activityEventStore: activityEventStore,
      runtimeTraceRecorder: runtimeTraceRecorder
    )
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
