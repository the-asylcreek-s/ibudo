import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage

@MainActor
protocol SessionPersistenceScheduledWork: AnyObject {
  func cancel()
}

@MainActor
protocol SessionPersistenceScheduling: AnyObject {
  func schedule(
    after delay: TimeInterval,
    _ operation: @escaping @MainActor () -> Void
  ) -> SessionPersistenceScheduledWork
}

@MainActor
final class SessionPersistenceDispatchScheduler: SessionPersistenceScheduling {
  func schedule(
    after delay: TimeInterval,
    _ operation: @escaping @MainActor () -> Void
  ) -> SessionPersistenceScheduledWork {
    let workItem = DispatchWorkItem {
      MainActor.assumeIsolated(operation)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    return SessionPersistenceDispatchScheduledWork(workItem: workItem)
  }
}

@MainActor
private final class SessionPersistenceDispatchScheduledWork: SessionPersistenceScheduledWork {
  private let workItem: DispatchWorkItem

  init(workItem: DispatchWorkItem) {
    self.workItem = workItem
  }

  func cancel() {
    workItem.cancel()
  }
}

struct SessionPersistenceWindowSnapshotContext {
  let windowID: String
  let metadata: SessionWindowMetadata?

  init(windowID: String = "main-window", metadata: SessionWindowMetadata? = nil) {
    self.windowID = windowID
    self.metadata = metadata
  }
}

@MainActor
struct SessionPersistenceWriteSnapshot {
  let workspaceStore: WorkspaceStore

  init(workspaceStore: WorkspaceStore) {
    self.workspaceStore = workspaceStore
  }
}

@MainActor
final class SessionPersistenceCoordinator {
  private static let localViewActionIDs: Set<ActionID> = [
    "workspace.select",
    "workspace.next",
    "workspace.previous",
    "workspace_tab.select",
    "workspace_tab.next",
    "workspace_tab.previous",
    "workspace_tab.goto",
    "workspace_tab.toggle_snippets_sidebar",
    "workspace_tab.toggle_files_sidebar",
    "workspace_tab.toggle_git_sidebar",
    "workspace_tab.toggle_activity_sidebar",
    "workspace_tab.show_activity_sidebar",
    "workspace_tab.toggle_ssh_sidebar",
    "workspace_tab.toggle_ports_sidebar",
    "pane.focus",
    "pane.focus_in_slot",
    "pane.focus_left",
    "pane.focus_right",
    "pane.focus_up",
    "pane.focus_down",
  ]

  let serverSessionPersistence: ServerSessionPersistence?
  private let writeSnapshotProvider: @MainActor () -> SessionPersistenceWriteSnapshot
  private let projection: SessionSnapshotProjection
  private let actionRegistry: ActionRegistry
  private let windowMetadataProvider: @MainActor () -> SessionPersistenceWindowSnapshotContext
  private let activityEventStore: (any ActivityEventSink)?
  private let runtimeTraceRecorder: RuntimeTraceRecorder?
  private let now: () -> Date
  private var applyingRestore = false

  init(
    serverSessionPersistence: ServerSessionPersistence? = nil,
    writeSnapshotProvider: @escaping @MainActor () -> SessionPersistenceWriteSnapshot,
    projection: SessionSnapshotProjection = SessionSnapshotProjection(),
    actionRegistry: ActionRegistry,
    windowMetadataProvider: @escaping @MainActor () -> SessionPersistenceWindowSnapshotContext = {
      SessionPersistenceWindowSnapshotContext()
    },
    scheduler: SessionPersistenceScheduling = SessionPersistenceDispatchScheduler(),
    activityEventStore: (any ActivityEventSink)? = nil,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    startsApplyingRestore: Bool = false,
    now: @escaping () -> Date = Date.init
  ) {
    self.serverSessionPersistence = serverSessionPersistence
    self.writeSnapshotProvider = writeSnapshotProvider
    self.projection = projection
    self.actionRegistry = actionRegistry
    self.windowMetadataProvider = windowMetadataProvider
    self.activityEventStore = activityEventStore
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.now = now
    applyingRestore = startsApplyingRestore
    serverSessionPersistence?.viewState?.bind(scheduler: scheduler) { [weak self] in
      guard let self else { throw CancellationError() }
      let rows = try projectRows(from: writeSnapshotProvider())
      var state = SessionViewStateRows.extract(rows)
      if let windowID = rows.windows.first?.id {
        state.windows[windowID]?.legacySelectedTabID =
          state.workspaces[WorkspaceStore.defaultWorkspaceID.rawValue]?.selectedTabID
      }
      return state
    }
  }

  func markViewStateDirty() {
    guard !applyingRestore else { return }
    serverSessionPersistence?.viewState?.markDirty()
  }

  func recordLocalViewMutation(reason: String) {
    markViewStateDirty()
  }

  func recordDispatch(request: ActionRequest, result: ActionDispatchResult) {
    guard case .succeeded(let receipt) = result,
      isLocalViewAction(receipt.actionID)
    else { return }
    markViewStateDirty()
  }

  func recordWorkspaceTabStoreMutation(_ notification: WorkspaceTabStoreMutationNotification) {
    guard case .succeeded(let receipt) = notification.result else { return }
    guard notification.persistsSession
      || isLocalViewAction(receipt.actionID)
      || receipt.actionID == "workspace_tab.show_snippets_sidebar"
    else { return }
    markViewStateDirty()
  }

  func recordObservedLayoutMutation(reason: String) {
    markViewStateDirty()
  }

  func recordObservedFocusMutation(reason: String) {
    markViewStateDirty()
  }

  func isLocalViewAction(_ actionID: ActionID) -> Bool {
    Self.localViewActionIDs.contains(actionRegistry.canonicalID(for: actionID))
  }

  func flushForAppTermination() {
    serverSessionPersistence?.viewState?.flush()
  }

  func finishSavingForAppTermination() async {
    serverSessionPersistence?.stopObservingLayout()
    flushForAppTermination()
    try? await serverSessionPersistence?.finishSaving()
  }

  var acceptsStructuralActions: Bool { serverSessionPersistence?.acceptsStructuralActions ?? true }

  var savedTerminalDirectories: [PaneContentID: String] {
    serverSessionPersistence?.savedTerminalDirectories ?? [:]
  }

  var savedWorkspaceTabTitles: [WorkspaceTabID: String] {
    serverSessionPersistence?.savedWorkspaceTabTitles ?? [:]
  }

  func failObservedLayout(_ error: Error) {
    serverSessionPersistence?.fail(error)
  }

  func beginApplyingRestore() {
    applyingRestore = true
  }

  func finishApplyingRestore() {
    applyingRestore = false
  }

  func withApplyingRestore<Result>(
    when shouldApply: Bool,
    perform: () throws -> Result
  ) rethrows -> Result {
    guard shouldApply else {
      return try perform()
    }
    let wasApplyingRestore = applyingRestore
    applyingRestore = true
    defer { applyingRestore = wasApplyingRestore }
    return try perform()
  }

  func resetServerSessionRestore() async throws {
    do {
      guard let serverSessionPersistence else { throw ServerServiceError.unsupported }
      try await serverSessionPersistence.reset()
      recordResetSuccess()
    } catch {
      recordResetFailure(error)
      throw error
    }
  }

  private func recordResetSuccess() {
    traceReset(status: .succeeded, diagnosticCode: "session_restore_reset_succeeded")
    recordResetActivity(status: .succeeded, error: nil)
  }

  private func recordResetFailure(_ error: Error) {
    traceReset(status: .failed, diagnosticCode: "session_restore_reset_failed")
    recordResetActivity(status: .failed, error: error)
  }

  private func projectRows(
    from writeSnapshot: SessionPersistenceWriteSnapshot
  ) throws -> SessionRowSnapshot {
    let context = windowMetadataProvider()
    return try projection.snapshot(
      from: writeSnapshot.workspaceStore,
      selectedWindowID: context.windowID,
      windowMetadata: context.metadata,
      now: now()
    )
  }

  private func traceReset(
    status: RuntimeTraceStatus,
    diagnosticCode: String
  ) {
    let span = runtimeTraceRecorder?.startSpan(
      name: "storage.session.reset",
      category: .storage,
      attributes: [
        "diagnostic.code": .string(diagnosticCode)
      ]
    )
    let attributes: [String: RuntimeTraceAttributeValue] = [
      "diagnostic.code": .string(diagnosticCode),
      "status": .string(status == .succeeded ? "succeeded" : "failed"),
    ]
    span?.finish(status: status, attributes: attributes)
  }

  private func recordResetActivity(status: ActivityEventStatus, error: Error?) {
    guard let activityEventStore else {
      return
    }
    let failed = status == .failed
    try? activityEventStore.submit(
      ActivityEventDraft(
        category: .storage,
        eventType: "storage.session.reset",
        severity: failed ? .error : .info,
        status: status,
        summary: failed ? "Session restore reset failed" : "Session restore reset",
        message: error.map(LaunchFailureDetail.format),
        diagnosticCode: failed ? "session_restore_reset_failed" : "session_restore_reset_succeeded",
        recovery: failed ? .retryable : nil
      )
    )
  }
}

@MainActor
extension SessionRestoreDiagnosticActionHandlers {
  static func resetServer(
    _ request: ActionRequest, confirmation: ActionDispatchConfirmation,
    coordinator: SessionPersistenceCoordinator
  ) async -> ActionDispatchResult {
    guard confirmation == .confirmed("reset-session-restore") else {
      return .failed(resetFailure(
        actionID: request.id, message: "Wrong confirmation.", diagnosticCode: "wrong_confirmation"))
    }
    do {
      try await coordinator.resetServerSessionRestore()
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    } catch {
      return .failed(resetFailure(
        actionID: request.id, message: LaunchFailureDetail.format(error),
        diagnosticCode: "session_restore_reset_failed"))
    }
  }

  nonisolated private static func resetFailure(
    actionID: ActionID,
    message: String,
    diagnosticCode: String
  ) -> ActionDispatchFailure {
    ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID,
        domain: .storage,
        severity: .error,
        recovery: .retryable,
        message: message,
        diagnosticCode: diagnosticCode
      )
    )
  }
}
