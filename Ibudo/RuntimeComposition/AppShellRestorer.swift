import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage

@MainActor
struct WorkspaceStoreLaunchState {
  let workspaceStore: WorkspaceStore
  let initialTerminalLaunchMode: ExistingTerminalLaunchMode
  let didApplyRestoredState: Bool
}

private struct SessionRestoreApplyFailure: LocalizedError {
  let reason: String

  var errorDescription: String? { reason }
}

struct StartupRestoreApplicationState {
  let appliesRestore: Bool
  let preservesSavedRows: Bool
}

@MainActor
struct RuntimeLaunchWorkspaceStoreInputs {
  let restorePlan: SessionRestorePlan?
  let workspaceIDGenerator: WorkspaceIDGenerator
  let workspaceTabIDGenerator: WorkspaceTabIDGenerator
  let defaultTerminalCWD: String
  let workspaceTabLifecycleRecorder: WorkspaceTabTraceRecorder
  let runtimeTraceRecorder: RuntimeTraceRecorder
  let activityEventStore: ActivityEventStore
}

@MainActor
enum AppShellRestorer {
  static func startupApplicationState(
    for restorePlan: SessionRestorePlan?
  ) -> StartupRestoreApplicationState {
    let preservesSavedRows = restorePlan?.preservesExistingRowsOnFreshStartup == true
    return StartupRestoreApplicationState(
      appliesRestore: restorePlan?.containsRestorableStructure == true && preservesSavedRows,
      preservesSavedRows: preservesSavedRows
    )
  }

  static func makeWorkspaceStoreLaunchState(
    _ inputs: RuntimeLaunchWorkspaceStoreInputs
  ) -> WorkspaceStoreLaunchState {
    guard let restoredState = restoredWorkspaceStoreLaunchState(inputs) else {
      return WorkspaceStoreLaunchState(
        workspaceStore: WorkspaceStore(
          idGenerator: inputs.workspaceIDGenerator,
          tabIDGenerator: inputs.workspaceTabIDGenerator,
          paneContentIDGenerator: newPaneIDGenerator(),
          defaultTerminalCWD: inputs.defaultTerminalCWD,
          lifecycleRecorder: inputs.workspaceTabLifecycleRecorder,
          workspaceLifecycleRecorder: inputs.workspaceTabLifecycleRecorder,
          paneLifecycleRecorder: inputs.workspaceTabLifecycleRecorder
        ),
        initialTerminalLaunchMode: .freshRuntime,
        didApplyRestoredState: false
      )
    }
    return restoredState
  }

  static func applyRuntimeRestoration(
    inputs: RuntimeLaunchInputs,
    foundation: RuntimeLaunchFoundationAssembly,
    persistence: RuntimeLaunchPersistenceAssembly,
    terminal: TerminalRuntimeCompositionAssembly,
    browser: BrowserRuntimeAssembly
  ) {
    if persistence.workspaceLaunchState.initialTerminalLaunchMode == .deferRestoredSession,
      let restoredWorkspaces = inputs.persistence.restorePlan.flatMap(
        restoredWorkspaceRecords(from:))
    {
      browser.recordRestoreDeferred(in: restoredWorkspaces)
      terminal.bootstrap.prepareRestoredTerminals(
        in: restoredWorkspaces,
        restoredLocalTerminalPaneIDs: Set(
          inputs.persistence.restorePlan?.restoredTerminalPaneIDs ?? []
        ),
        restoredSSHTerminalPaneIDs: Set(
          inputs.persistence.restorePlan?.restoredSSHTerminalPaneIDs ?? []
        )
      )
    }
    foundation.surfaceRegistry.transitionSelection(
      to: persistence.workspaceTabStore.selectedTabID,
      activeTabIDs: Set(persistence.workspaceTabStore.tabs.map(\.id))
    )
  }

  static func finishApplyingRestore(
    ifNeeded applicationState: StartupRestoreApplicationState,
    coordinator: SessionPersistenceCoordinator
  ) {
    guard applicationState.appliesRestore else {
      return
    }
    coordinator.finishApplyingRestore()
  }

  static func finishStartupPreservation(
    ifRestored workspaceLaunchState: WorkspaceStoreLaunchState,
    coordinator: SessionPersistenceCoordinator
  ) {
    guard workspaceLaunchState.didApplyRestoredState else {
      return
    }
    coordinator.finishStartupPreservation()
  }

  private static func restoredWorkspaceStoreLaunchState(
    _ inputs: RuntimeLaunchWorkspaceStoreInputs
  ) -> WorkspaceStoreLaunchState? {
    guard let restorePlan = inputs.restorePlan, restorePlan.containsRestorableStructure else {
      return nil
    }
    guard let selectedWorkspaceID = restorePlan.selectedWorkspaceID else {
      recordRestoreApplyFailure(
        reason: "missing_selected_workspace", restorePlan: restorePlan, inputs: inputs)
      return nil
    }
    guard let restoredWorkspaces = restoredWorkspaceRecords(from: restorePlan) else {
      recordRestoreApplyFailure(
        reason: "invalid_restored_workspace_records", restorePlan: restorePlan, inputs: inputs)
      return nil
    }
    guard restoredWorkspaces.contains(where: { $0.id == selectedWorkspaceID }) else {
      recordRestoreApplyFailure(
        reason: "missing_selected_workspace", restorePlan: restorePlan, inputs: inputs)
      return nil
    }
    recordRestoreApply(
      restorePlan: restorePlan,
      restoredWorkspaces: restoredWorkspaces,
      inputs: inputs
    )

    let launchMode: ExistingTerminalLaunchMode =
      restorePlan.mode == .restored ? .deferRestoredSession : .freshRuntime
    return WorkspaceStoreLaunchState(
      workspaceStore: WorkspaceStore(
        restoredWorkspaces: restoredWorkspaces,
        selectedWorkspaceID: selectedWorkspaceID,
        idGenerator: inputs.workspaceIDGenerator,
        tabIDGenerator: inputs.workspaceTabIDGenerator,
        paneContentIDGenerator: newPaneIDGenerator(),
        defaultTerminalCWD: inputs.defaultTerminalCWD,
        lifecycleRecorder: inputs.workspaceTabLifecycleRecorder,
        workspaceLifecycleRecorder: inputs.workspaceTabLifecycleRecorder,
        paneLifecycleRecorder: inputs.workspaceTabLifecycleRecorder
      ),
      initialTerminalLaunchMode: launchMode,
      didApplyRestoredState: true
    )
  }

  private static func newPaneIDGenerator() -> PaneContentIDGenerator {
    #if IBUDO_SERVER_LAB
      // Closed server terminals outlive the saved layout, so their IDs cannot be reused.
      return .uuid()
    #else
      return .deterministic(prefix: "pane")
    #endif
  }

  private static func restoredWorkspaceRecords(
    from restorePlan: SessionRestorePlan
  ) -> [RestoredWorkspaceRecord]? {
    let records = restorePlan.workspaces.compactMap(restoredWorkspaceRecord)
    guard records.count == restorePlan.workspaces.count, !records.isEmpty else {
      return nil
    }
    return records
  }

  private static func restoredWorkspaceRecord(
    from workspace: RestoredSessionWorkspace
  ) -> RestoredWorkspaceRecord? {
    guard let selectedTabID = workspace.selectedTabID ?? workspace.tabs.first?.id else {
      return nil
    }
    return RestoredWorkspaceRecord(
      id: workspace.id,
      displayIndex: workspace.displayIndex,
      name: workspace.name,
      isDefault: workspace.isDefault,
      selectedTabID: selectedTabID,
      tabs: workspace.tabs,
      createdAt: workspace.createdAt,
      updatedAt: workspace.updatedAt
    )
  }

  private static func recordRestoreApplyFailure(
    reason: String,
    restorePlan: SessionRestorePlan,
    inputs: RuntimeLaunchWorkspaceStoreInputs
  ) {
    let span = inputs.runtimeTraceRecorder.startSpan(
      name: "storage.session.restore_apply_failed",
      category: .startup,
      attributes: [
        "diagnostic.code": .string("session_restore_apply_failed"),
        "diagnostic.reason": .string(reason),
        "restore.mode": .string(traceModeName(restorePlan.mode)),
        "selected_workspace_id": restorePlan.selectedWorkspaceID.map { .string($0.rawValue) }
          ?? .null,
      ]
    )
    _ = try? inputs.activityEventStore.append(
      ActivityEventDraft(
        category: .storage,
        eventType: "storage.session.restore_apply.failed",
        severity: .error,
        status: .failed,
        summary: "Session restore application failed",
        diagnosticCode: reason,
        recovery: .retryable,
        context: ActivityEventContext(
          workspaceID: restorePlan.selectedWorkspaceID,
          scopeType: .app,
          scopeID: "session_restore"
        ),
        traceID: span.context.traceID,
        spanID: span.context.spanID
      )
    )
    span.fail(error: SessionRestoreApplyFailure(reason: reason))
  }

  private static func recordRestoreApply(
    restorePlan: SessionRestorePlan,
    restoredWorkspaces: [RestoredWorkspaceRecord],
    inputs: RuntimeLaunchWorkspaceStoreInputs
  ) {
    let workspaceTabs = restoredWorkspaces.flatMap(\.tabs)
    let paneCount = workspaceTabs.flatMap(\.paneContents).count
    let span = inputs.runtimeTraceRecorder.startSpan(
      name: "storage.session.restore_apply",
      category: .startup,
      attributes: [
        "session.restore_mode": .string(traceModeName(restorePlan.mode)),
        "session.selected_workspace_id": restorePlan.selectedWorkspaceID.map {
          .string($0.rawValue)
        } ?? .null,
        "session.workspace_count": .number(Double(restoredWorkspaces.count)),
        "session.workspace_tab_count": .number(Double(workspaceTabs.count)),
        "session.pane_count": .number(Double(paneCount)),
        "session.restored_terminal_count": .number(
          Double(restorePlan.restoredTerminalPaneIDs.count)
        ),
        "session.restored_ssh_terminal_count": .number(
          Double(restorePlan.restoredSSHTerminalPaneIDs.count)
        ),
      ]
    )
    span.finish(status: .succeeded)
    recordSSHRestoreContextWarnings(restorePlan.warnings, inputs: inputs)
  }

  private static func recordSSHRestoreContextWarnings(
    _ warnings: [SessionRestoreWarning],
    inputs: RuntimeLaunchWorkspaceStoreInputs
  ) {
    for warning in warnings where isSSHRestoreContextWarning(warning) {
      recordSSHRestoreContextWarning(warning, inputs: inputs)
    }
  }

  private static func recordSSHRestoreContextWarning(
    _ warning: SessionRestoreWarning,
    inputs: RuntimeLaunchWorkspaceStoreInputs
  ) {
    let paneID = warning.recordID.map { PaneContentID($0) }
    let paneContentIDAttribute: RuntimeTraceAttributeValue =
      paneID.map { .string($0.rawValue) } ?? .null
    let span = inputs.runtimeTraceRecorder.startSpan(
      name: "ssh.restore.context_invalid",
      category: .startup,
      attributes: [
        "diagnostic.code": .string(warning.code),
        "pane_content_id": paneContentIDAttribute,
      ]
    )
    _ = try? inputs.activityEventStore.append(
      ActivityEventDraft(
        category: .ssh,
        eventType: "ssh.restore.context.invalid",
        severity: .warning,
        status: .failed,
        summary: "Restored SSH context was invalid",
        diagnosticCode: warning.code,
        recovery: .retryable,
        context: ActivityEventContext(
          paneID: paneID,
          paneKind: .sshTerminal,
          scopeType: .pane,
          scopeID: paneID?.rawValue
        ),
        traceID: span.context.traceID,
        spanID: span.context.spanID
      )
    )
    span.finish(status: RuntimeTraceStatus.failed)
  }

  private static func isSSHRestoreContextWarning(_ warning: SessionRestoreWarning) -> Bool {
    warning.code == "missing_ssh_terminal_context"
      || warning.code == "invalid_ssh_terminal_context"
  }

  private static func traceModeName(_ mode: SessionRestoreMode) -> String {
    switch mode {
    case .restored:
      return "restored"
    case .emptyDefault:
      return "emptyDefault"
    case .disabled:
      return "disabled"
    case .recoveredDefault:
      return "recoveredDefault"
    }
  }

}
