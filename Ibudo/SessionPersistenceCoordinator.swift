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
  @TaskLocal private static var replayRequest: ActionRequest?
  @TaskLocal static var selectCreatedTabOnReplay = true
  private var terminalExit: (retry: ServerSessionPersistence.Retry?, activity: TerminalExitActivity)?
  @TaskLocal static var replayingTerminalExit = false
  var onLayoutRetryRefused: ((String) -> Void)?

  static var isReplayingAction: Bool { replayRequest != nil }
  static var replayingAcknowledgedClose: Bool {
    if case .bool(true)? = replayRequest?.payload["managed_close_acknowledged"] { return true }
    return false
  }

  static var replayingWorkspaceDeletion: Bool { replayRequest?.id == "workspace.delete" }

  static func replayID(_ key: String) -> String? {
    if case .string(let id)? = replayRequest?.payload[key] { return id }
    return nil
  }

  private let sessionStore: SessionPersistenceStore?
  let serverSessionPersistence: ServerSessionPersistence?
  private let writeSnapshotProvider: @MainActor () -> SessionPersistenceWriteSnapshot
  private let projection: SessionSnapshotProjection
  private let actionRegistry: ActionRegistry
  private let paneSurfaceForTab: PaneActionSurfaceLookup?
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
    paneSurfaceForTab: PaneActionSurfaceLookup? = nil,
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
    self.paneSurfaceForTab = paneSurfaceForTab
    self.windowMetadataProvider = windowMetadataProvider
    self.scheduler = scheduler
    self.activityEventStore = activityEventStore
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.now = now
    applyingRestore = startsApplyingRestore
    preservingStartupRows = startsPreservingStartupRows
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
    let reason = request.id.rawValue
    var retry: ServerSessionPersistence.Retry?
    if SessionLayoutActionReplay.editsTitle(receipt.actionID) {
      // Dispatches outside the layout recorder can still save surviving titles.
      retry = .init(prepare: {}, shouldPerform: { _, _ in true }, perform: { [weak self] in
        guard let snapshot = self?.captureSnapshot(reason: reason) else { throw CancellationError() }
        return snapshot
      })
    }
    switch writeDurableReplacement(reason: reason, retry: retry) {
    case .wroteReplacement:
      cancelPendingDebouncedWrite(supersededBy: request.id.rawValue)
    case .skippedNonBaseSnapshot, .skipped:
      break
    }
  }

  var didCommitSSHPaneCreation: ((PaneContentRecord, WorkspaceTabID) -> Void)?

  func replaysLayoutAction(_ id: ActionID) -> Bool {
    serverSessionPersistence?.canReplayActions == true
      && SessionLayoutActionReplay.supports(id)
  }

  func dispatchLayoutAction(
    _ request: ActionRequest, context: ActionContextSnapshot,
    onComplete: ((ActionDispatchResult, Bool) -> Void)? = nil,
    perform: @escaping @MainActor (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  ) -> ActionDispatchResult {
    let record = layoutActionRecorder(request, context: context, onComplete: onComplete, replay: perform)
    let result = withActionMediatedObservationSuppression(for: request) { perform(request, context) }
    record(result)
    return result
  }

  func layoutActionRecorder(
    _ request: ActionRequest, context: ActionContextSnapshot, acknowledgedClose: Bool = false,
    onComplete: ((ActionDispatchResult, Bool) -> Void)? = nil,
    replay perform: @escaping @MainActor (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  ) -> (ActionDispatchResult) -> Void {
    let workspaceStore = writeSnapshotProvider().workspaceStore
    let actionRegistry = actionRegistry
    let surfaceForTab = paneSurfaceForTab
    let previousPanes = Set(workspaceStore?.workspaces.flatMap {
      $0.tabStore.tabs.flatMap { $0.paneContents.map(\.id) }
    } ?? [])
    let confirmed = SessionLayoutActionReplay.closeContents(request, context: context, store: workspaceStore)
    let destinationPanes = SessionLayoutActionReplay.destinationPanes(in: request, store: workspaceStore)
    let targetedRequest = SessionLayoutActionReplay.pinTitleTarget(request, context: context, store: workspaceStore)
    return { [weak self] result in
      guard let self, case .succeeded(let receipt) = result,
        let snapshot = captureSnapshot(reason: request.id.rawValue)
      else {
        onComplete?(result, false)
        return
      }
      var replayRequest = SessionLayoutActionReplay.addCreationIDs(
        to: request, receipt: receipt, previousPanes: previousPanes, store: workspaceStore)
      let sshCreation = SessionLayoutActionReplay.createdSSHPane(replayRequest, store: workspaceStore)
      if acknowledgedClose, confirmed != nil {
        var payload = replayRequest.payload
        payload["managed_close_acknowledged"] = .bool(true)
        replayRequest = ActionRequest(id: replayRequest.id, payload: payload)
      }
      let tabStore = request.id == "workspace_tab.create"
        ? workspaceStore?.workspaces.first { $0.id == context.workspace?.id }?.tabStore : nil
      let workspaceSelection = workspaceStore?.selectedWorkspaceID
      let tabSelection = tabStore?.selectedTabID
      var selectCreatedTab = true
      var dispatchRequest = targetedRequest
      var dispatchContext: ActionContextSnapshot? = context
      let retry = ServerSessionPersistence.Retry(prepare: {
        guard let tabStore else { return }
        selectCreatedTab = workspaceStore?.selectedWorkspaceID == workspaceSelection
          && tabStore.selectedTabID == tabSelection
      }, shouldPerform: { _, installedRows in
        if SessionLayoutActionReplay.editsTitle(request.id) {
          dispatchContext = try SessionLayoutActionReplay.titleReplayContext(
            targetedRequest, context: context, store: workspaceStore, installedRows: installedRows)
          return true
        }
        if let confirmed, let current = SessionLayoutActionReplay.closeContents(
          request, context: context, store: workspaceStore)
        {
          if current.isEmpty { return false }
          guard current.isSubset(of: confirmed) else {
            throw ServerServiceError.remote(
              code: "session_retry_refused", message: "The target gained a tab or pane. Confirm the close again.")
          }
        }
        try SessionLayoutActionReplay.validateTarget(replayRequest, context: context, store: workspaceStore)
        dispatchRequest = try SessionLayoutActionReplay.resolvingDestination(
          in: request, through: destinationPanes, store: workspaceStore)
        try SessionLayoutActionReplay.validatePaneSurface(
          dispatchRequest, context: context, store: workspaceStore, actionRegistry: actionRegistry,
          surfaceForTab: surfaceForTab, acknowledgedClose: acknowledgedClose)
        return true
      }, perform: { [weak self] in
        guard let self else { throw CancellationError() }
        guard let dispatchContext else {
          guard let snapshot = captureSnapshot(reason: request.id.rawValue) else { throw CancellationError() }
          return snapshot
        }
        let replay = Self.$replayRequest.withValue(replayRequest) {
          Self.$selectCreatedTabOnReplay.withValue(selectCreatedTab) {
            withActionMediatedObservationSuppression(for: dispatchRequest) {
              if let (pane, tabID) = sshCreation {
                return SessionLayoutActionReplay.replaySSHCreation(
                  pane, tabID: tabID, store: workspaceStore, surfaceForTab: surfaceForTab)
              }
              return perform(dispatchRequest, dispatchContext)
            }
          }
        }
        switch replay {
        case .succeeded:
          guard let snapshot = captureSnapshot(reason: request.id.rawValue) else { throw CancellationError() }
          cancelPendingDebouncedWrite(supersededBy: request.id.rawValue)
          return snapshot
        case .unavailable(let reason):
          throw ServerServiceError.remote(code: "session_retry_refused", message: reason.reason)
        case .failed(let error):
          throw ServerServiceError.remote(code: "session_retry_refused", message: error.message)
        case .requiresConfirmation:
          throw ServerServiceError.remote(
            code: "session_retry_refused", message: "The layout changed. Confirm the edit again.")
        }
      })
      let saved = write(reason: request.id.rawValue, snapshot: snapshot, retry: retry, complete: { [weak self] writeResult in
        switch writeResult {
        case .success:
          if let (pane, tabID) = sshCreation { self?.didCommitSSHPaneCreation?(pane, tabID) }
          onComplete?(result, true)
        case .failure: onComplete?(result, false)
        }
        guard case .failure(ServerServiceError.remote(let code, let message)) = writeResult,
          ["session_conflict", "session_retry_refused"].contains(code)
        else { return }
        self?.onLayoutRetryRefused?(message)
        guard !LocalTerminalServer.isRunningUnderXCTest else { return }
        Task { await ImagePasteNotificationService.shared.notifyCloseFailure(message: message) }
      })
      if saved {
        // Direct callers awaiting completion do not report the dispatch again.
        if onComplete == nil { suppressNextSessionMutationWrite(actionID: request.id) }
        cancelPendingDebouncedWrite(supersededBy: request.id.rawValue)
      }
      if serverSessionPersistence == nil { onComplete?(result, saved) }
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
    flush(reason: "app_termination")
  }

  var acceptsStructuralActions: Bool { serverSessionPersistence?.acceptsStructuralActions ?? true }

  var layoutUnsaved: Bool { serverSessionPersistence?.failed ?? false }

  var savedTerminalDirectories: [PaneContentID: String] {
    serverSessionPersistence?.savedTerminalDirectories ?? [:]
  }

  var savedPaneTitles: [PaneContentID: String] {
    serverSessionPersistence?.savedPaneTitles ?? [:]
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
      traceWriteFailure(reason: "app_termination", error: error)
    }
  }

  func failObservedLayout(_ error: Error) {
    serverSessionPersistence?.fail(error)
    traceWriteFailure(reason: "observe_layout", error: error)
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

  func beginStartupPreservingSavedSessionRows() {
    preservingStartupRows = true
  }

  func seedServerBaselineIfPreservingStartupRows() {
    guard preservingStartupRows, let serverSessionPersistence,
      serverSessionPersistence.comparesSharedLayout,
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
    traceReset(status: .succeeded, diagnosticCode: "session_restore_reset_succeeded", error: nil)
    recordResetActivity(status: .succeeded, error: nil)
  }

  private func recordResetFailure(_ error: Error) {
    traceReset(status: .failed, diagnosticCode: "session_restore_reset_failed", error: error)
    recordResetActivity(status: .failed, error: error)
  }

  func recordObservedLayoutMutation(reason: String) {
    guard suppressedObservationActionIDs.isEmpty else {
      traceSkip(reason: reason, diagnosticCode: "action_mediated_observation")
      return
    }
    scheduleDebouncedWrite(reason: reason)
  }

  func recordObservedFocusMutation(reason: String) {
    guard suppressedObservationActionIDs.isEmpty else {
      traceSkip(reason: reason, diagnosticCode: "action_mediated_observation")
      return
    }
    writeNow(reason: reason)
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

  func performReplayableTerminalExit(
    _ paneID: PaneContentID, kind: PaneKind = .terminal,
    isCurrent: @escaping () -> Bool = { true }, perform: @escaping () -> Void
  ) {
    guard isCurrent() else { return }
    guard let serverSessionPersistence else {
      perform()
      return
    }
    let activity = TerminalExitActivity(isForwarded: serverSessionPersistence.isForwarded)
    let retry = ServerSessionPersistence.Retry(
      prepare: {},
      shouldPerform: { rows, _ in
        activity.reset()
        return isCurrent() && rows.paneTabs.contains { $0.id == paneID.rawValue && $0.kind == kind.rawValue }
      },
      perform: { [weak self] in
        guard let self else { throw CancellationError() }
        return try Self.$replayingTerminalExit.withValue(true) {
          activity.capture(perform)
          guard let snapshot = captureSnapshot(reason: "terminal.process_exit") else {
            throw CancellationError()
          }
          return snapshot
        }
      }, retriesConflicts: true)
    let previousExit = terminalExit
    terminalExit = (serverSessionPersistence.canReplayActions ? retry : nil, activity)
    defer { terminalExit = previousExit }
    activity.capture(perform)
  }

  func serverReportedTerminalDirectory(_ paneID: PaneContentID) -> String? {
    serverSessionPersistence?.terminalMetadata[paneID.rawValue]?.cwd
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
    guard !Self.replayingTerminalExit else { return }
    switch writeDurableReplacement(
      reason: notification.workspaceTabAction.id.rawValue, retry: terminalExit?.retry,
      complete: terminalExit?.activity.complete
    ) {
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
    guard !layoutUnsaved, terminalExit == nil, !Self.replayingTerminalExit else { return false }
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
    reason: String, retry: ServerSessionPersistence.Retry? = nil,
    complete: (@MainActor (Result<Void, Error>) -> Void)? = nil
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
    guard write(reason: reason, snapshot: rowSnapshot, retry: retry, complete: complete) else {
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
    } catch {
      traceWriteFailure(reason: reason, error: error)
      serverSessionPersistence?.fail(error)
      return nil
    }
  }

  @discardableResult
  private func write(
    reason: String, snapshot: SessionRowSnapshot,
    retry: ServerSessionPersistence.Retry? = nil,
    complete: (@MainActor (Result<Void, Error>) -> Void)? = nil
  ) -> Bool {
    let startedAt = Date()
    if let serverSessionPersistence {
      return serverSessionPersistence.enqueue(snapshot, retry: retry, exitActivity: terminalExit?.activity) { [weak self] result in
        switch result {
        case .success:
          self?.traceWriteSuccess(reason: reason, snapshot: snapshot, startedAt: startedAt)
        case .failure(let error):
          self?.traceWriteFailure(reason: reason, error: error, startedAt: startedAt)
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
      traceWriteFailure(reason: reason, error: error, startedAt: startedAt)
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

  private func traceWriteFailure(reason: String, error: Error, startedAt: Date = Date()) {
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
        "failure.message": .string(LaunchFailureDetail.format(error)),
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
    diagnosticCode: String,
    error: Error?
  ) {
    let span = runtimeTraceRecorder?.startSpan(
      name: "storage.session.reset",
      category: .storage,
      attributes: [
        "diagnostic.code": .string(diagnosticCode)
      ]
    )
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "diagnostic.code": .string(diagnosticCode),
      "status": .string(status == .succeeded ? "succeeded" : "failed"),
    ]
    if let error {
      attributes["failure.message"] = .string(LaunchFailureDetail.format(error))
    }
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
