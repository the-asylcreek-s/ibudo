import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime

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
  let paneContentIDGenerator: PaneContentIDGenerator
  let defaultTerminalCWD: String
  let workspaceTabLifecycleRecorder: WorkspaceTabTraceRecorder
  let runtimeTraceRecorder: RuntimeTraceRecorder
  let activityEventStore: (any ActivityEventSink)?
}

struct InstalledSessionLayout {
  typealias Pane = SessionPane

  let removedPanes: [Pane]
  let insertedPanes: [Pane]
}

@MainActor
enum AppShellRestorer {
  /// Pass committed rows with viewer hints overlaid and keep persistence captures suspended
  /// through installation. The caller handles inserted renderers and non-terminal cleanup.
  /// The insertion list excludes fallback panes synthesized by the restore decoder.
  static func installAuthoritativeLayout(
    _ rows: SessionRowSnapshot,
    in workspaceStore: WorkspaceStore,
    projection: WorkspaceTabActionContextProjection,
    terminalRegistry: TerminalRuntimeRegistry,
    defaultTerminalCWD: String,
    isGraphActive: Bool,
    savedTerminalDirectories: [PaneContentID: String] = [:],
    savedWorkspaceTabTitles: [WorkspaceTabID: String] = [:]
  ) throws -> InstalledSessionLayout {
    let plan = try SessionRestorePlanner(
      defaultTerminalCWD: defaultTerminalCWD, usesReportedCWDForRelaunch: false
    ).plan(from: rows, restoreOnStartup: .lastSession)
    let records: [RestoredWorkspaceRecord]
    switch plan.mode {
    case .emptyDefault where rows.windows.isEmpty && rows.workspaces.isEmpty
      && rows.workspaceTabs.isEmpty && rows.paneTabs.isEmpty && rows.layoutSnapshots.isEmpty:
      records = []
    case .restored:
      guard let restoredRecords = restoredWorkspaceRecords(from: plan) else {
        throw SessionRestoreApplyFailure(reason: "invalid_restored_workspace_records")
      }
      records = restoredRecords
    default:
      throw SessionRestoreApplyFailure(reason: "invalid_authoritative_layout")
    }

    let previousTabStores = Dictionary(uniqueKeysWithValues: workspaceStore.workspaces.flatMap {
      workspace in workspace.tabStore.tabs.map { ($0.id, workspace.tabStore) }
    })
    let before = workspaceStore.sessionPanes()
    workspaceStore.installRestoredWorkspaces(
      records, savedTerminalDirectories: savedTerminalDirectories,
      savedWorkspaceTabTitles: savedWorkspaceTabTitles, now: rows.updatedAt)
    let after = workspaceStore.sessionPanes()
    let oldKinds = Dictionary(uniqueKeysWithValues: before.map { ($0.content.id, $0.content.kind) })
    let newKinds = Dictionary(uniqueKeysWithValues: after.map { ($0.content.id, $0.content.kind) })
    let removed = before.filter { newKinds[$0.content.id] != $0.content.kind }
    let authoritativePaneIDs = Set(rows.paneTabs.map { PaneContentID($0.id) })
    let inserted = after.filter {
      authoritativePaneIDs.contains($0.content.id) && oldKinds[$0.content.id] != $0.content.kind
    }
    for pane in removed where pane.content.kind.isTerminalLike {
      terminalRegistry.detachFromLayout(pane.content.id)
    }
    for pane in inserted where pane.content.kind.isTerminalLike {
      // The server may still own the shell after an optimistic close retired its renderer.
      terminalRegistry.discardDestroyedEntry(pane.content.id)
    }

    refreshPaneTitlePresentation(before: before, after: after, in: terminalRegistry)
    projection.refreshAfterLayoutInstall(
      in: workspaceStore, previousTabStores: previousTabStores, isGraphActive: isGraphActive
    )
    return InstalledSessionLayout(removedPanes: removed, insertedPanes: inserted)
  }

  static func refreshPaneTitlePresentation(
    before: [SessionPane], after: [SessionPane], in registry: TerminalRuntimeRegistry
  ) {
    let previous = Dictionary(
      before.map { ($0.content.id, $0.content) }, uniquingKeysWith: { first, _ in first })
    for pane in after.map(\.content) where pane.kind.isTerminalLike {
      guard let old = previous[pane.id], old.kind == pane.kind,
        old.titleOverride != pane.titleOverride
      else { continue }
      registry.updatePanePresentation(
        for: pane.id, titleSource: pane.terminalTitleSource,
        hasUserTitleOverride: pane.titleOverride != nil)
    }
  }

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
          paneContentIDGenerator: inputs.paneContentIDGenerator,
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
        paneContentIDGenerator: inputs.paneContentIDGenerator,
        defaultTerminalCWD: inputs.defaultTerminalCWD,
        lifecycleRecorder: inputs.workspaceTabLifecycleRecorder,
        workspaceLifecycleRecorder: inputs.workspaceTabLifecycleRecorder,
        paneLifecycleRecorder: inputs.workspaceTabLifecycleRecorder
      ),
      initialTerminalLaunchMode: launchMode,
      didApplyRestoredState: true
    )
  }

  static func restoredWorkspaceRecords(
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
    try? inputs.activityEventStore?.submit(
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
    try? inputs.activityEventStore?.submit(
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
