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
protocol SessionPersistenceStore {
  func replaceCurrentSession(_ snapshot: SessionRowSnapshot, updatedAt: Date) throws
  func resetSessionRestore() throws
}

extension SessionStore: SessionPersistenceStore {}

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
  let workspaceStore: WorkspaceStore?
  let workspaceTabStore: WorkspaceTabStore
  let isBaseCompatible: Bool

  init(workspaceStore: WorkspaceStore) {
    self.workspaceStore = workspaceStore
    self.workspaceTabStore = workspaceStore.selectedTabStore
    self.isBaseCompatible = true
  }

  init(workspaceTabStore: WorkspaceTabStore, isBaseCompatible: Bool) {
    self.workspaceStore = nil
    self.workspaceTabStore = workspaceTabStore
    self.isBaseCompatible = isBaseCompatible
  }
}

@MainActor
final class SessionPersistenceCoordinator {
  private let sessionStore: SessionPersistenceStore?
  let serverSessionPersistence: ServerSessionPersistence?
  private let writeSnapshotProvider: @MainActor () -> SessionPersistenceWriteSnapshot
  private let projection: SessionSnapshotProjection
  private let actionRegistry: ActionRegistry
  private let windowMetadataProvider: @MainActor () -> SessionPersistenceWindowSnapshotContext
  private let scheduler: SessionPersistenceScheduling
  private let activityEventStore: (any ActivityEventSink)?
  private let runtimeTraceRecorder: RuntimeTraceRecorder?
  private let now: () -> Date
  private let durablePolicy = DurableSessionActionPolicy()
  private var pendingDebouncedWrite: SessionPersistenceScheduledWork?
  private var pendingDebouncedReason: String?
  private var pendingDebouncedSnapshot: SessionRowSnapshot?
  private var applyingRestore = false
  private var preservingStartupRows = false
  private var suppressingGenericWritesAfterReset = false
  private var suppressedObservationActionIDs: [ActionID] = []
  private var suppressedMutationActionIDs: [ActionID] = []

  private enum DurableReplacementWriteResult {
    case wroteReplacement
    case skippedNonBaseSnapshot
    case skipped
  }

  init(
    sessionStore: SessionPersistenceStore?,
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
    startsPreservingStartupRows: Bool = false,
    now: @escaping () -> Date = Date.init
  ) {
    self.sessionStore = sessionStore
    self.serverSessionPersistence = serverSessionPersistence
    self.writeSnapshotProvider = writeSnapshotProvider
    self.projection = projection
    self.actionRegistry = actionRegistry
    self.windowMetadataProvider = windowMetadataProvider
    self.scheduler = scheduler
    self.activityEventStore = activityEventStore
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.now = now
    applyingRestore = startsApplyingRestore
    preservingStartupRows = startsPreservingStartupRows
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

  convenience init(
    sessionStore: SessionPersistenceStore,
    workspaceTabStoreProvider: @escaping @MainActor () -> WorkspaceTabStore,
    projection: SessionSnapshotProjection = SessionSnapshotProjection(),
    actionRegistry: ActionRegistry,
    windowMetadataProvider: @escaping @MainActor () -> SessionPersistenceWindowSnapshotContext = {
      SessionPersistenceWindowSnapshotContext()
    },
    scheduler: SessionPersistenceScheduling = SessionPersistenceDispatchScheduler(),
    activityEventStore: (any ActivityEventSink)? = nil,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    now: @escaping () -> Date = Date.init
  ) {
    self.init(
      sessionStore: sessionStore,
      writeSnapshotProvider: {
        SessionPersistenceWriteSnapshot(
          workspaceTabStore: workspaceTabStoreProvider(),
          isBaseCompatible: true
        )
      },
      projection: projection,
      actionRegistry: actionRegistry,
      windowMetadataProvider: windowMetadataProvider,
      scheduler: scheduler,
      activityEventStore: activityEventStore,
      runtimeTraceRecorder: runtimeTraceRecorder,
      now: now
    )
  }

  convenience init(
    sessionStore: SessionPersistenceStore,
    workspaceTabStore: WorkspaceTabStore,
    projection: SessionSnapshotProjection = SessionSnapshotProjection(),
    actionRegistry: ActionRegistry,
    windowMetadataProvider: @escaping @MainActor () -> SessionPersistenceWindowSnapshotContext = {
      SessionPersistenceWindowSnapshotContext()
    },
    scheduler: SessionPersistenceScheduling = SessionPersistenceDispatchScheduler(),
    activityEventStore: (any ActivityEventSink)? = nil,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    now: @escaping () -> Date = Date.init
  ) {
    self.init(
      sessionStore: sessionStore,
      workspaceTabStoreProvider: { workspaceTabStore },
      projection: projection,
      actionRegistry: actionRegistry,
      windowMetadataProvider: windowMetadataProvider,
      scheduler: scheduler,
      activityEventStore: activityEventStore,
      runtimeTraceRecorder: runtimeTraceRecorder,
      now: now
    )
  }

  func recordDispatch(request: ActionRequest, result: ActionDispatchResult) {
    guard case .succeeded(let receipt) = result else {
      return
    }
    if removeSuppressedMutationActionID(receipt.actionID) {
      traceSkip(reason: request.id.rawValue, diagnosticCode: "action_suppressed_session_write")
      return
    }
    guard isDurableSessionAction(receipt.actionID) else {
      return
    }
    if serverSessionPersistence != nil {
      markViewStateDirty()
      return
    }
    let reason = request.id.rawValue
    switch writeDurableReplacement(reason: reason) {
    case .wroteReplacement:
      cancelPendingDebouncedWrite(supersededBy: request.id.rawValue)
    case .skippedNonBaseSnapshot, .skipped:
      break
    }
  }

  func markViewStateDirty() {
    guard !applyingRestore else { return }
    serverSessionPersistence?.viewState?.markDirty()
  }

  func recordLocalViewMutation(reason: String) {
    if serverSessionPersistence == nil {
      scheduleDebouncedWrite(reason: reason)
    } else {
      markViewStateDirty()
    }
  }

  func scheduleWrite(reason: String) {
    guard shouldWriteOrTraceSkip(reason: reason) else {
      return
    }
    guard let snapshot = captureSnapshot(reason: reason) else {
      return
    }
    if write(reason: reason, snapshot: snapshot) {
      cancelPendingDebouncedWrite(supersededBy: reason)
    }
  }

  func scheduleDebouncedWrite(reason: String, delay: TimeInterval = 0.05) {
    guard shouldWriteOrTraceSkip(reason: reason) else {
      return
    }
    guard let snapshot = captureSnapshot(reason: reason) else {
      cancelPendingDebouncedWrite(supersededBy: reason)
      return
    }
    if let pendingDebouncedWrite {
      pendingDebouncedWrite.cancel()
      traceSkip(reason: pendingDebouncedReason ?? reason, diagnosticCode: "superseded")
    }
    pendingDebouncedReason = reason
    pendingDebouncedSnapshot = snapshot
    pendingDebouncedWrite = scheduler.schedule(after: delay) { [weak self] in
      guard let self else { return }
      let reason = self.pendingDebouncedReason ?? reason
      guard let snapshot = self.pendingDebouncedSnapshot else {
        return
      }
      self.pendingDebouncedWrite = nil
      self.pendingDebouncedReason = nil
      self.pendingDebouncedSnapshot = nil
      guard self.shouldWriteOrTraceSkip(reason: reason) else {
        return
      }
      _ = self.write(reason: reason, snapshot: snapshot)
    }
  }

  @discardableResult
  func writeNow(reason: String) -> Bool {
    guard shouldWriteOrTraceSkip(reason: reason),
      let snapshot = captureSnapshot(reason: reason),
      write(reason: reason, snapshot: snapshot)
    else { return false }
    cancelPendingDebouncedWrite(supersededBy: reason)
    return true
  }

  func writeNowAndWait(reason: String) async -> Bool {
    guard serverSessionPersistence != nil else { return writeNow(reason: reason) }
    guard shouldWriteOrTraceSkip(reason: reason),
      let snapshot = captureSnapshot(reason: reason)
    else { return false }

    return await withCheckedContinuation { continuation in
      if write(reason: reason, snapshot: snapshot, complete: { result in
        switch result {
        case .success: continuation.resume(returning: true)
        case .failure: continuation.resume(returning: false)
        }
      }) {
        cancelPendingDebouncedWrite(supersededBy: reason)
      }
    }
  }

  func flush(reason: String = "flush") {
    guard shouldWriteOrTraceSkip(reason: reason) else {
      return
    }
    let snapshot = pendingDebouncedSnapshot ?? captureSnapshot(reason: reason)
    pendingDebouncedWrite?.cancel()
    pendingDebouncedWrite = nil
    pendingDebouncedReason = nil
    pendingDebouncedSnapshot = nil
    guard let snapshot else {
      return
    }
    _ = write(reason: reason, snapshot: snapshot)
  }

  func flushForAppTermination() {
    serverSessionPersistence?.viewState?.flush()
    flush(reason: "app_termination")
  }

  var acceptsStructuralActions: Bool { serverSessionPersistence?.acceptsStructuralActions ?? true }

  var hasPendingDebouncedWrite: Bool { pendingDebouncedWrite != nil }

  var layoutUnsaved: Bool { serverSessionPersistence?.failed ?? false }

  var savedTerminalDirectories: [PaneContentID: String] {
    serverSessionPersistence?.savedTerminalDirectories ?? [:]
  }

  var savedWorkspaceTabTitles: [WorkspaceTabID: String] {
    serverSessionPersistence?.savedWorkspaceTabTitles ?? [:]
  }

  func finishSavingForAppTermination() async {
    serverSessionPersistence?.stopObservingLayout()
    flushForAppTermination()
    do {
      try await serverSessionPersistence?.finishSaving()
    } catch {
      traceWriteFailure(reason: "app_termination")
    }
  }

  func failObservedLayout(_ error: Error) {
    serverSessionPersistence?.fail(error)
    traceWriteFailure(reason: "observe_layout")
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

  func seedStartupServerBaseline() {
    guard let serverSessionPersistence, serverSessionPersistence.comparesSharedLayout,
      let snapshot = captureSnapshot(reason: "startup_baseline")
    else { return }
    serverSessionPersistence.seedSharedBaseline(snapshot)
  }

  func finishStartupPreservation() {
    preservingStartupRows = false
  }

  func suppressNextSessionMutationWrite(actionID: ActionID) {
    suppressedMutationActionIDs.append(actionRegistry.canonicalID(for: actionID))
  }

  func resetSessionRestore() throws {
    cancelPendingDebouncedWrite(supersededBy: "reset")
    do {
      guard let sessionStore else { throw ServerServiceError.unsupported }
      try sessionStore.resetSessionRestore()
      recordResetSuccess()
    } catch {
      recordResetFailure(error)
      throw error
    }
  }

  func resetServerSessionRestore() async throws {
    cancelPendingDebouncedWrite(supersededBy: "reset")
    do {
      guard let serverSessionPersistence else { throw ServerServiceError.unsupported }
      try await serverSessionPersistence.reset()
      if let snapshot = captureSnapshot(reason: "reset_baseline") {
        serverSessionPersistence.seedSharedBaseline(snapshot)
      }
      recordResetSuccess()
    } catch {
      recordResetFailure(error)
      throw error
    }
  }

  private func recordResetSuccess() {
    finishStartupPreservation()
    suppressingGenericWritesAfterReset = true
    traceReset(status: .succeeded, diagnosticCode: "session_restore_reset_succeeded")
    recordResetActivity(status: .succeeded, error: nil)
  }

  private func recordResetFailure(_ error: Error) {
    traceReset(status: .failed, diagnosticCode: "session_restore_reset_failed")
    recordResetActivity(status: .failed, error: error)
  }

  func recordObservedLayoutMutation(reason: String, changesStructure: Bool = false) {
    guard suppressedObservationActionIDs.isEmpty else {
      traceSkip(reason: reason, diagnosticCode: "action_mediated_observation")
      return
    }
    if changesStructure {
      markViewStateDirty()
      scheduleDebouncedWrite(reason: reason)
    } else {
      recordLocalViewMutation(reason: reason)
    }
  }

  func recordObservedFocusMutation(reason: String) {
    guard suppressedObservationActionIDs.isEmpty else {
      traceSkip(reason: reason, diagnosticCode: "action_mediated_observation")
      return
    }
    if serverSessionPersistence == nil {
      writeNow(reason: reason)
    } else {
      markViewStateDirty()
    }
  }

  func withActionMediatedObservationSuppression<Result>(
    for request: ActionRequest,
    perform: () -> Result
  ) -> Result {
    guard suppressesActionMediatedObservation(request.id) else {
      return perform()
    }
    suppressedObservationActionIDs.append(request.id)
    defer { _ = suppressedObservationActionIDs.popLast() }
    return perform()
  }

  func recordWorkspaceTabStoreMutation(_ notification: WorkspaceTabStoreMutationNotification) {
    guard case .succeeded(let receipt) = notification.result else {
      return
    }
    guard notification.persistsSession || isDurableSessionAction(receipt.actionID) else {
      return
    }
    for id in notification.removedTerminalPaneIDs {
      serverSessionPersistence?.recordOrdinaryRemoval(id)
    }
    if serverSessionPersistence != nil {
      markViewStateDirty()
      if notification.removedTerminalPaneIDs.isEmpty,
        isDurableSessionAction(receipt.actionID)
          || receipt.actionID == "workspace_tab.show_snippets_sidebar"
      { return }
    }
    switch writeDurableReplacement(reason: notification.workspaceTabAction.id.rawValue) {
    case .wroteReplacement:
      cancelPendingDebouncedWrite(supersededBy: notification.workspaceTabAction.id.rawValue)
    case .skippedNonBaseSnapshot, .skipped:
      break
    }
  }

  func isDurableSessionAction(_ actionID: ActionID) -> Bool {
    durablePolicy.contains(actionRegistry.canonicalID(for: actionID))
  }

  private func shouldWriteOrTraceSkip(reason: String) -> Bool {
    guard !layoutUnsaved else { return false }
    if applyingRestore {
      traceSkip(reason: reason, diagnosticCode: "restore_applying")
      return false
    }
    if preservingStartupRows {
      traceSkip(reason: reason, diagnosticCode: "startup_preserving_saved_rows")
      return false
    }
    if suppressingGenericWritesAfterReset {
      traceSkip(reason: reason, diagnosticCode: "session_restore_reset")
      return false
    }
    return true
  }

  @discardableResult
  private func writeDurableReplacement(
    reason: String
  ) -> DurableReplacementWriteResult {
    guard !layoutUnsaved else { return .skipped }
    guard !applyingRestore else {
      traceSkip(reason: reason, diagnosticCode: "restore_applying")
      return .skipped
    }
    let snapshot = writeSnapshotProvider()
    guard snapshot.isBaseCompatible else {
      traceSkip(reason: reason, diagnosticCode: "non_base_workspace_legacy_session_write")
      return .skippedNonBaseSnapshot
    }
    guard let rowSnapshot = captureSnapshot(reason: reason, from: snapshot) else {
      return .skipped
    }
    if (preservingStartupRows || suppressingGenericWritesAfterReset),
      serverSessionPersistence?.matchesSharedBaseline(rowSnapshot) == true
    {
      return .skipped
    }
    guard write(reason: reason, snapshot: rowSnapshot) else {
      return .skipped
    }
    finishStartupPreservation()
    suppressingGenericWritesAfterReset = false
    return .wroteReplacement
  }

  private func removeSuppressedMutationActionID(_ actionID: ActionID) -> Bool {
    let canonicalID = actionRegistry.canonicalID(for: actionID)
    guard let index = suppressedMutationActionIDs.firstIndex(of: canonicalID) else {
      return false
    }
    suppressedMutationActionIDs.remove(at: index)
    return true
  }

  private func suppressesActionMediatedObservation(_ actionID: ActionID) -> Bool {
    actionRegistry.descriptor(for: actionID)?.sideEffects.contains(.mutatesSession) == true
  }

  func cancelPendingDebouncedWrite(supersededBy reason: String) {
    guard let pendingDebouncedWrite else {
      return
    }
    pendingDebouncedWrite.cancel()
    traceSkip(reason: pendingDebouncedReason ?? reason, diagnosticCode: "superseded")
    self.pendingDebouncedWrite = nil
    pendingDebouncedReason = nil
    pendingDebouncedSnapshot = nil
  }

  @discardableResult
  func captureSnapshot(reason: String) -> SessionRowSnapshot? {
    captureSnapshot(reason: reason, from: writeSnapshotProvider())
  }

  private func captureSnapshot(
    reason: String,
    from writeSnapshot: SessionPersistenceWriteSnapshot
  ) -> SessionRowSnapshot? {
    guard writeSnapshot.isBaseCompatible else {
      traceSkip(reason: reason, diagnosticCode: "non_base_workspace_legacy_session_write")
      return nil
    }
    do {
      return try projectRows(from: writeSnapshot)
    } catch {
      traceWriteFailure(reason: reason)
      serverSessionPersistence?.fail(error)
      return nil
    }
  }

  private func projectRows(
    from writeSnapshot: SessionPersistenceWriteSnapshot
  ) throws -> SessionRowSnapshot {
    let context = windowMetadataProvider()
    if let workspaceStore = writeSnapshot.workspaceStore {
      return try projection.snapshot(
        from: workspaceStore,
        selectedWindowID: context.windowID,
        windowMetadata: context.metadata,
        now: now()
      )
    }
    return try projection.snapshot(
      from: writeSnapshot.workspaceTabStore,
      selectedWindowID: context.windowID,
      windowMetadata: context.metadata,
      now: now()
    )
  }

  @discardableResult
  private func write(
    reason: String, snapshot: SessionRowSnapshot,
    complete: (@MainActor (Result<Void, Error>) -> Void)? = nil
  ) -> Bool {
    let startedAt = Date()
    if let serverSessionPersistence {
      return serverSessionPersistence.enqueue(snapshot) { [weak self] result in
        switch result {
        case .success:
          self?.traceWriteSuccess(reason: reason, snapshot: snapshot, startedAt: startedAt)
        case .failure:
          self?.traceWriteFailure(reason: reason, startedAt: startedAt)
        }
        complete?(result)
      }
    }
    guard let sessionStore else { return false }
    do {
      try sessionStore.replaceCurrentSession(snapshot, updatedAt: snapshot.updatedAt)
      traceWriteSuccess(reason: reason, snapshot: snapshot, startedAt: startedAt)
      return true
    } catch {
      traceWriteFailure(reason: reason, startedAt: startedAt)
      return false
    }
  }

  private func traceWriteSuccess(reason: String, snapshot: SessionRowSnapshot, startedAt: Date) {
    let span = runtimeTraceRecorder?.startSpan(
      name: "storage.session.write",
      category: .storage,
      attributes: ["reason": .string(reason)],
      startedAt: startedAt
    )
    span?.finish(
      status: .succeeded,
      attributes: [
        "reason": .string(reason),
        "status": .string("written"),
        "window_row_count": .number(Double(snapshot.windows.count)),
        "workspace_row_count": .number(Double(snapshot.workspaces.count)),
        "selected_workspace_id": .string(snapshot.windows.first?.selectedWorkspaceID ?? ""),
        "workspace_count": .number(Double(snapshot.workspaces.count)),
        "workspace_tab_count": .number(Double(snapshot.workspaceTabs.count)),
        "pane_count": .number(Double(snapshot.paneTabs.count)),
        "layout_count": .number(Double(snapshot.layoutSnapshots.count)),
        "warning_count": .number(0),
      ]
    )
  }

  private func traceWriteFailure(reason: String, startedAt: Date = Date()) {
    let span = runtimeTraceRecorder?.startSpan(
      name: "storage.session.write_failed",
      category: .storage,
      attributes: ["reason": .string(reason)],
      startedAt: startedAt
    )
    span?.finish(
      status: .failed,
      attributes: [
        "reason": .string(reason),
        "status": .string("failed"),
        "diagnostic.code": .string("session_write_failed"),
      ]
    )
  }

  private func traceSkip(reason: String, diagnosticCode: String) {
    let span = runtimeTraceRecorder?.startSpan(
      name: "storage.session.write_skipped",
      category: .storage,
      attributes: [
        "reason": .string(reason),
        "status": .string("skipped"),
        "diagnostic.code": .string(diagnosticCode),
      ]
    )
    span?.finish(
      status: .failed,
      attributes: [
        "reason": .string(reason),
        "status": .string("skipped"),
        "diagnostic.code": .string(diagnosticCode),
      ]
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
  static func coordinatorBacked(
    _ coordinator: SessionPersistenceCoordinator
  ) -> SessionRestoreDiagnosticActionHandlers {
    SessionRestoreDiagnosticActionHandlers(
      resetSessionRestore: resetSessionRestoreHandler(coordinator))
  }

  private static func resetSessionRestoreHandler(
    _ coordinator: SessionPersistenceCoordinator
  ) -> ActionHandler {
    { request, _, confirmation in
      guard Thread.isMainThread else {
        return .failed(
          resetFailure(
            actionID: request.id,
            message: "Session restore reset must run on the main thread.",
            diagnosticCode: "session_restore_reset_off_main_thread"
          ))
      }
      return MainActor.assumeIsolated {
        guard confirmation == .confirmed("reset-session-restore") else {
          return .failed(
            resetFailure(
              actionID: request.id,
              message: "Wrong confirmation.",
              diagnosticCode: "wrong_confirmation"
            ))
        }
        do {
          coordinator.suppressNextSessionMutationWrite(actionID: request.id)
          try coordinator.resetSessionRestore()
          return .succeeded(ActionDispatchReceipt(actionID: request.id))
        } catch {
          return .failed(
            resetFailure(
              actionID: request.id,
              message: LaunchFailureDetail.format(error),
              diagnosticCode: "session_restore_reset_failed"
            ))
        }
      }
    }
  }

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
      coordinator.suppressNextSessionMutationWrite(actionID: request.id)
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
