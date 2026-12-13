import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoTerminalRuntime

@MainActor
final class TerminalToolRuntimeReference {
  private weak var runtime: IbudoRuntime?

  func bind(to runtime: IbudoRuntime) {
    self.runtime = runtime
  }

  func focusPane(
    _ paneID: PaneContentID,
    tabID: WorkspaceTabID?,
    context: ActionContextSnapshot,
    reason: FocusTransitionReason
  ) -> ActionDispatchResult {
    runtime?.focusPaneKeyboardOwner(
      paneID,
      tabID: tabID,
      context: context,
      reason: reason
    ) ?? .unavailable(runtimeUnavailable())
  }

  func scheduleFileTreeReconcile() {
    runtime?.scheduleFileTreeRuntimeReconcile()
  }

  func scheduleGitFocusedRepoReconcile() {
    runtime?.scheduleGitFocusedRepoRuntimeReconcile()
  }

  func refreshActionContext(refreshingCommandPaletteContext: Bool) {
    runtime?.refreshActionContextProjection(
      refreshingCommandPaletteContext: refreshingCommandPaletteContext
    )
  }

  func dispatchObservedAction(
    _ request: ActionRequest,
    context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    guard let runtime else {
      return .unavailable(runtimeUnavailable())
    }
    let result = runtime.actionDispatcher.dispatch(request, context: context)
    runtime.postDispatchObserver?(request, result)
    return result
  }

  private func runtimeUnavailable() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Runtime is unavailable.",
      diagnosticCode: "runtime_unavailable"
    )
  }
}

@MainActor
final class TerminalContextProviderState {
  private var store: TerminalContextProviderStore
  private let tmuxIdentityRegistry: TmuxIdentityRegistry

  init(
    store: TerminalContextProviderStore,
    tmuxIdentityRegistry: TmuxIdentityRegistry
  ) {
    self.store = store
    self.tmuxIdentityRegistry = tmuxIdentityRegistry
  }

  func snapshot() -> TerminalContextProviderStoreSnapshot {
    store.snapshot()
  }

  func recordRemoteToolProvider(_ snapshot: RemoteToolProviderSnapshot?, for paneID: PaneContentID)
  {
    store.recordRemoteToolProvider(snapshot, for: paneID)
  }

  func recordNvimProvider(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) {
    store.recordNvimProvider(provider, for: paneID)
  }

  func recordNvimRegistration(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) -> Bool {
    let generation = store.generation
    store.recordNvimRegistration(provider, for: paneID)
    return store.generation != generation
  }

  func recordNvimUpdate(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) -> Bool {
    let generation = store.generation
    store.recordNvimUpdate(provider, for: paneID)
    return store.generation != generation
  }

  func recordNvimHeartbeat(
    surfaceIdentity: NvimTerminalSurfaceIdentity,
    instanceID: String,
    lastSeenAt: Date,
    staleAfter: TimeInterval,
    receivedAt: Date,
    for paneID: PaneContentID
  ) -> Bool {
    let generation = store.generation
    store.recordNvimHeartbeat(
      surfaceIdentity: surfaceIdentity,
      instanceID: instanceID,
      lastSeenAt: lastSeenAt,
      receivedAt: receivedAt,
      staleAfter: staleAfter,
      for: paneID
    )
    return store.generation != generation
  }

  func unregisterNvimProvider(
    surfaceIdentity: NvimTerminalSurfaceIdentity,
    instanceID: String,
    for paneID: PaneContentID
  ) -> Bool {
    let generation = store.generation
    store.unregisterNvimProvider(
      surfaceIdentity: surfaceIdentity,
      instanceID: instanceID,
      for: paneID
    )
    return store.generation != generation
  }

  func nvimProvider(
    surfaceIdentity: NvimTerminalSurfaceIdentity,
    for paneID: PaneContentID
  ) -> NvimTerminalContextProviderSnapshot {
    store.snapshot().nvimProvider(for: paneID, surfaceIdentity: surfaceIdentity)
  }

  func nvimSurfaceIdentities(for paneID: PaneContentID) -> [NvimTerminalSurfaceIdentity] {
    store.snapshot().nvimSurfaceIdentities(for: paneID)
  }

  func recordTmuxProvider(
    _ provider: TmuxTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) {
    store.recordTmuxProvider(provider, for: paneID)
  }

  func registerTmuxIdentity(
    _ hint: TmuxTerminalIdentityHint,
    instanceID: String
  ) -> (result: TmuxIdentityRecordResult, didChangeContext: Bool) {
    recordTmuxIdentity(
      hint,
      mutation: { tmuxIdentityRegistry.register($0, instanceID: instanceID) }
    )
  }

  func updateTmuxIdentity(
    _ hint: TmuxTerminalIdentityHint,
    instanceID: String
  ) -> (result: TmuxIdentityRecordResult, didChangeContext: Bool) {
    recordTmuxIdentity(
      hint,
      mutation: { tmuxIdentityRegistry.update($0, instanceID: instanceID) }
    )
  }

  func refreshTmuxIdentity(
    instanceID: String,
    observedAt: Date,
    for paneID: PaneContentID
  ) -> Bool {
    guard tmuxIdentityRegistry.hasMatchingInstance(instanceID, for: paneID) else {
      return false
    }
    tmuxIdentityRegistry.heartbeat(instanceID: instanceID, observedAt: observedAt, for: paneID)
    return true
  }

  func unregisterTmuxIdentity(instanceID: String, for paneID: PaneContentID) -> Bool {
    let generation = tmuxIdentityRegistry.generation
    tmuxIdentityRegistry.unregister(instanceID: instanceID, for: paneID)
    let didMutate = tmuxIdentityRegistry.generation != generation
    if didMutate {
      store.removeTmuxProvider(for: paneID)
    }
    return didMutate
  }

  func tmuxIdentityHint(for paneID: PaneContentID) -> TmuxTerminalIdentityHint? {
    tmuxIdentityRegistry.identityHint(for: paneID)
  }

  func removeProviders(for paneID: PaneContentID) {
    tmuxIdentityRegistry.removeIdentity(for: paneID)
    store.removeRecordedProviders(for: paneID)
  }

  private func recordTmuxIdentity(
    _ hint: TmuxTerminalIdentityHint,
    mutation: (TmuxTerminalIdentityHint) -> TmuxIdentityRecordResult
  ) -> (result: TmuxIdentityRecordResult, didChangeContext: Bool) {
    let previous = tmuxIdentityRegistry.identityHint(for: hint.paneContentID)
    let generation = tmuxIdentityRegistry.generation
    let result = mutation(hint)
    let didMutate = result.didMutate && tmuxIdentityRegistry.generation != generation
    if didMutate {
      let sameServer = previous.map {
        $0.socketPath == hint.socketPath && $0.serverPID == hint.serverPID
      } ?? false
      if !sameServer {
        store.removeTmuxProvider(for: hint.paneContentID)
      }
    }
    return (result, didMutate)
  }
}

@MainActor
final class TmuxPendingWorkState {
  private var refreshTasks: [PaneContentID: Task<Void, Never>] = [:]
  private var refreshAgainPaneIDs: Set<PaneContentID> = []
  private var selectionTasks: [UUID: Task<Void, Never>] = [:]
  private var cwdSensitiveWorkCount = 0
  private var cwdSensitiveWorkWaiters: [CheckedContinuation<Void, Never>] = []

  func scheduledRefreshTask(for paneID: PaneContentID) -> Task<Void, Never>? {
    refreshTasks[paneID]
  }

  func scheduleRefresh(
    for paneID: PaneContentID,
    refreshAgainIfPending: Bool = false,
    operation: @escaping @MainActor @Sendable () async -> Void
  ) {
    guard refreshTasks[paneID] == nil else {
      if refreshAgainIfPending {
        refreshAgainPaneIDs.insert(paneID)
      }
      return
    }
    refreshTasks[paneID] = Task { @MainActor [weak self] in
      repeat {
        self?.refreshAgainPaneIDs.remove(paneID)
        await operation()
      } while self?.refreshAgainPaneIDs.contains(paneID) == true
      self?.refreshTasks.removeValue(forKey: paneID)
    }
  }

  func scheduleSelection(
    operation: @escaping @MainActor @Sendable () async -> Void
  ) {
    let taskID = UUID()
    selectionTasks[taskID] = Task(priority: .utility) { @MainActor [weak self] in
      await operation()
      self?.selectionTasks.removeValue(forKey: taskID)
    }
  }

  func waitForPendingWork() async {
    while true {
      let tasks = Array(refreshTasks.values) + Array(selectionTasks.values)
      if tasks.isEmpty, cwdSensitiveWorkCount == 0 {
        return
      }
      for task in tasks {
        await task.value
      }
      if cwdSensitiveWorkCount > 0 {
        await withCheckedContinuation { continuation in
          cwdSensitiveWorkWaiters.append(continuation)
        }
      }
    }
  }

  func beginCwdSensitiveWork() {
    cwdSensitiveWorkCount += 1
  }

  func finishCwdSensitiveWork() {
    precondition(cwdSensitiveWorkCount > 0)
    cwdSensitiveWorkCount -= 1
    guard cwdSensitiveWorkCount == 0 else {
      return
    }
    let waiters = cwdSensitiveWorkWaiters
    cwdSensitiveWorkWaiters.removeAll()
    for waiter in waiters {
      waiter.resume()
    }
  }
}
