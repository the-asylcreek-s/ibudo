import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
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
  private var lastPaneExitPolicy: TerminalLastPaneExitPolicy
  private let fallbackCWD: String
  private let runtimeTraceRecorder: RuntimeTraceRecorder
  private let activityEventStore: (any ActivityEventSink)?
  private let managedSSHExitActivity: (any ActivityEventSink)?
  private let workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver?
  private let focusPane: PaneFocusHandler
  weak var sessionPersistence: SessionPersistenceCoordinator?

  init(
    store: WorkspaceTabStore,
    registry: TerminalRuntimeRegistry,
    bootstrap: TerminalRuntimeBootstrap,
    bonsplitSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry,
    lastPaneExitPolicy: TerminalLastPaneExitPolicy,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    fallbackCWD: String = NSHomeDirectory(),
    activityEventStore: (any ActivityEventSink)? = nil,
    managedSSHExitActivity: (any ActivityEventSink)? = nil,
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
    self.fallbackCWD = fallbackCWD
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.activityEventStore = activityEventStore
    self.managedSSHExitActivity = managedSSHExitActivity
    self.workspaceTabMutationObserver = workspaceTabMutationObserver
    self.focusPane = focusPane
  }

  func withForwardedExitPolicy(
    for paneID: PaneContentID, report: TerminalProcessExitReport, service: ServerSessionService,
    handshake: ServerHandshake, perform: @escaping @MainActor (TerminalLastPaneExitPolicy?) -> Void
  ) {
    if let owner = report.ownerContext {
      perform(owner.policy)
      return
    }
    guard handshake.info.methods.contains("terminal.policy.set"),
      let exit = context(for: paneID), exit.paneCount == 1, !exit.closePending,
      !(exit.isSavedSSHProfile && report.status == .exited(code: 255))
    else {
      perform(lastPaneExitPolicy)
      return
    }
    Task {
      let current: ServerHandshake
      do {
        current = try await service.client.handshake(expectedServerID: service.serverID)
      } catch ServerServiceError.staleIdentity {
        perform(nil)
        return
      } catch {
        // A transient read failure uses the last policy read from this server, so the exit is not dropped.
        perform(lastPaneExitPolicy)
        return
      }
      guard current.cursor.identity == service.identity else {
        perform(nil)
        return
      }
      let policy = current.info.whenLastPaneExits ?? .default
      lastPaneExitPolicy = policy
      perform(policy)
    }
  }

  func handleExit(paneContentID: PaneContentID, status: TerminalProcessExitStatus) {
    handleExit(paneContentID: paneContentID, report: .statusOnly(status))
  }

  func handleExit(
    paneContentID: PaneContentID, report: TerminalProcessExitReport,
    policy: TerminalLastPaneExitPolicy? = nil
  ) {
    guard bootstrap.managedSSHPaneIDs(in: [paneContentID]).isEmpty,
      registry.managedSSHResource(for: paneContentID) == nil
    else { return }
    if let sessionPersistence, context(for: paneContentID)?.paneKind == .terminal {
      sessionPersistence.performReplayableTerminalExit(paneContentID) { [weak self] in
        self?.applyExit(paneContentID: paneContentID, report: report, policy: policy)
      }
    } else {
      applyExit(paneContentID: paneContentID, report: report, policy: policy)
    }
  }

  private func applyExit(
    paneContentID: PaneContentID, report: TerminalProcessExitReport,
    policy: TerminalLastPaneExitPolicy?
  ) {
    registry.recordSSHProcessExit(paneContentID, report: report)
    guard let exitContext = context(for: paneContentID) else {
      registry.processExited(paneContentID, report: report)
      return
    }

    // Explicit close owns layout removal until its owner acknowledgement arrives.
    if exitContext.closePending {
      registry.processExited(paneContentID, report: report, retainingSurface: true)
      return
    }

    if exitContext.isSavedSSHProfile,
      registry.sshProcessSnapshot(for: paneContentID)?.exitDisposition == .exitStatus(255)
    {
      registry.processExited(paneContentID, report: report, retainingSurface: true)
      return
    }

    applyExitPolicy(exitContext, report: report, policy: policy)
  }

  func handleManagedSSHExit(
    _ paneID: PaneContentID, resource: ServerSSHConnectionResource,
    policy: TerminalLastPaneExitPolicy? = nil
  ) {
    let isCurrent = { [weak bootstrap] in
      bootstrap?.managedSSHRuntime?.isCurrentCleanExit(paneID, resource: resource) == true
    }
    let perform = { [weak self] in
      guard let self, let exit = context(for: paneID) else { return }
      applyExitPolicy(exit, report: .statusOnly(.exited(code: 0)), policy: policy)
    }
    if let sessionPersistence {
      sessionPersistence.performReplayableTerminalExit(paneID, kind: .sshTerminal, isCurrent: isCurrent, perform: perform)
    } else if isCurrent() {
      perform()
    }
  }

  private func applyExitPolicy(
    _ exitContext: ExitContext, report: TerminalProcessExitReport, policy: TerminalLastPaneExitPolicy?
  ) {
    if exitContext.paneCount > 1 {
      closeExitedPane(exitContext, report: report)
      return
    }

    switch report.ownerContext?.policy ?? policy ?? lastPaneExitPolicy {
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
        activityEventStore: exitContext.activityEventStore,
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
        activityEventStore: exitContext.activityEventStore,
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
            activityEventStore: exitContext.activityEventStore,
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
        activityEventStore: exitContext.activityEventStore,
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
    let cwd: String?
    if let owner = report.ownerContext {
      cwd = owner.cwd ?? exitContext.requestedCWD
    } else if exitContext.paneKind == .terminal, let sessionPersistence, sessionPersistence.usesServerTerminalMetadata {
      cwd = sessionPersistence.serverReportedTerminalDirectory(exitContext.paneContentID)
        ?? exitContext.requestedCWD
    } else {
      cwd = exitContext.effectiveCWD
    }
    switch ownerStore.replaceExitedTerminalWithFreshTerminal(
      paneContentID: exitContext.paneContentID,
      requestedCWD: cwd ?? fallbackCWD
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
        activityEventStore: exitContext.activityEventStore,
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
    case .paneNotFound, .notTerminal, .duplicatePaneContentID:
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
        closePending: pane.sshTerminalContext?.closePending == true,
        isSavedSSHProfile: {
          if case .profile = pane.sshTerminalContext?.launchIdentity { return true }
          return false
        }(),
        requestedCWD: pane.terminalContext?.requestedCWD,
        reportedCWD: pane.terminalContext?.reportedCWD,
        effectiveCWD: pane.terminalContext?.effectiveCWD,
        activityEventStore: pane.kind == .sshTerminal ? managedSSHExitActivity ?? activityEventStore : activityEventStore,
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
    let closePending: Bool
    let isSavedSSHProfile: Bool
    let requestedCWD: String?
    let reportedCWD: String?
    let effectiveCWD: String?
    let activityEventStore: (any ActivityEventSink)?
    let terminalPaneContentIDs: [PaneContentID]
  }
}
