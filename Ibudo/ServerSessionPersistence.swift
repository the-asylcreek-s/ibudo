import Foundation
import IbudoCore
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import Observation
import os

/// Serializes layout replacements and keeps the newest eligible capture while a save is in flight.
@MainActor
@Observable
final class ServerSessionPersistence {
  struct Retry {
    let prepare: () -> Void
    let shouldPerform: (_ current: ServerSessionSnapshot, _ installed: ServerSessionSnapshot) throws -> Bool
    let perform: () throws -> SessionRowSnapshot
    let retriesConflicts: Bool

    init(
      prepare: @escaping () -> Void,
      shouldPerform: @escaping (_ current: ServerSessionSnapshot, _ installed: ServerSessionSnapshot) throws -> Bool,
      perform: @escaping () throws -> SessionRowSnapshot, retriesConflicts: Bool = false
    ) {
      self.prepare = prepare
      self.shouldPerform = shouldPerform
      self.perform = perform
      self.retriesConflicts = retriesConflicts
    }
  }

  private struct Action {
    let retry: Retry?
    let complete: @MainActor (Result<Void, Error>) -> Void
  }

  private struct Write {
    let snapshot: SessionRowSnapshot
    let actions: [Action]

    @MainActor func complete(_ result: Result<Void, Error>) {
      for action in actions { action.complete(result) }
    }
  }

  enum Owner {
    case local(clientDatabase: AppDatabase?)
    case forwarded(onWriteFailure: (Error) -> Void)
  }

  let service: ServerSessionService
  private let owner: Owner
  private let viewState: SessionViewStateStore?
  private(set) var revision: String
  // Runtime captures can normalize rows on restore. Compare incoming reads to the committed rows.
  private var sharedBaseline: SessionRowSnapshot?
  private var observedSharedRows: SessionRowSnapshot?
  private var committedOrdinaryIDs: Set<String>?
  private var preparedOrdinaryIDs: Set<String> = []
  private var intendedRemovals: Set<String> = []
  var terminateUncommittedTerminal: (@MainActor (String) async throws -> Void)?
  /// Set by the device before `observeLayout`. With it, and a server that streams, the layout is
  /// followed through the session stream instead of by polling.
  var streamBinding: SessionStreamBinding?
  /// The command channel of the stream being followed. Nil while there is none: polling, a server
  /// without the stream, or observation stopped.
  @ObservationIgnored var sessionCommands: ServerSessionCommands?
  /// Bumped by every whole-layout install. A stream that did not make the install holds batches
  /// older than the store.
  private(set) var layoutInstallCount = 0
  private var streamSyncedInstallCount = 0
  private var tracksOwnRevisions = false
  /// This app's `replace` writes whose batches have not arrived yet, oldest first.
  private var ownWrites: [(expected: String, produced: String)] = []
  private var pending: Write?
  private var worker: Task<Void, Never>?
  private var observation: Task<Void, Never>?
  private var recoverLayout: (@MainActor () async throws -> ServerSessionService.ReadResult)?
  private var installRows: ((SessionRowSnapshot) throws -> Void)?
  private var restartObservation: ((ServerServiceResult<ServerSessionService.ReadResult>) -> Void)?
  private var settlingForObservation = false
  private var resetting = false
  private var finishing = false
  private(set) var failed = false
  /// Runs once, when a local layout save first fails.
  var onLocalFailure: (@MainActor () -> Void)?
  private var suspended = false

  init(
    service: ServerSessionService, revision: String, owner: Owner,
    viewState: SessionViewStateStore? = nil, committedRows: SessionRowSnapshot? = nil
  ) {
    self.service = service
    self.revision = revision
    self.owner = owner
    self.viewState = viewState
    updateFileSearchMembership(committedRows)
  }

  var toolOpenService: ServerToolOpenService {
    ServerToolOpenService(client: service.client, identity: service.identity)
  }

  var sharedComposerComments: SharedComposerComments {
    SharedComposerComments(service: ServerComposerService(
      client: service.client, identity: service.identity))
  }

  var acceptsStructuralActions: Bool {
    guard case .forwarded = owner else { return true }
    return !suspended && !finishing
  }

  private var usesLocalViewState: Bool { viewState?.hasDurableImport == true }

  var comparesSharedLayout: Bool { service.supportsLiveLayout || isForwarded || usesLocalViewState }

  private(set) var terminalMetadata: [String: ServerSessionService.TerminalMetadata] = [:]

  var usesServerTerminalMetadata: Bool { service.supportsLiveLayout }

  func recordTerminalMetadata(_ metadata: [String: ServerSessionService.TerminalMetadata]) {
    terminalMetadata = metadata
  }

  var canReplayActions: Bool { recoverLayout != nil && canObserveLayout }

  var canObserveLayout: Bool { !failed && !suspended && !finishing }

  private var isForwarded: Bool {
    if case .forwarded = owner { return true }
    return false
  }

  func seedSharedBaseline(
    _ snapshot: SessionRowSnapshot, layoutStateFrom incoming: SessionRowSnapshot? = nil
  ) {
    sharedBaseline = try? SessionViewStateRows.sharedContent(
      snapshot, terminalDirectories: incoming.map { SessionViewStateRows.terminalDirectories(in: $0) },
      paneTitles: incoming.map { SessionViewStateRows.paneTitles(in: $0) },
      workspaceTabTitles: incoming.map { SessionViewStateRows.workspaceTabTitles(in: $0) },
      stripsProgramMetadata: usesServerTerminalMetadata)
  }

  var savedTerminalDirectories: [PaneContentID: String] {
    (sharedBaseline ?? observedSharedRows).map { SessionViewStateRows.terminalDirectories(in: $0) } ?? [:]
  }

  var savedPaneTitles: [PaneContentID: String] {
    sharedBaseline.map { SessionViewStateRows.paneTitles(in: $0) } ?? [:]
  }

  var savedWorkspaceTabTitles: [WorkspaceTabID: String] {
    sharedBaseline.map { SessionViewStateRows.workspaceTabTitles(in: $0) } ?? [:]
  }

  func matchesSharedBaseline(_ snapshot: SessionRowSnapshot) -> Bool {
    guard let sharedBaseline else { return false }
    return (try? SessionViewStateRows.sharedContent(
      snapshot, terminalDirectories: usesServerTerminalMetadata ? savedTerminalDirectories : nil,
      stripsProgramMetadata: usesServerTerminalMetadata)) == sharedBaseline
  }

  func bindTerminalLifecycle(
    bootstrap: TerminalRuntimeBootstrap, registry: TerminalRuntimeRegistry,
    connection: ServerConnection?
  ) {
    guard service.supportsLiveLayout else { return }
    bootstrap.didPrepareOrdinaryTerminal = { [weak self] id in
      guard let self, committedOrdinaryIDs?.contains(id.rawValue) != true else { return }
      preparedOrdinaryIDs.insert(id.rawValue)
    }
    registry.deferUserCloseToLayout = { [weak self] id in self?.recordOrdinaryRemoval(id) == true }
    if let connection {
      terminateUncommittedTerminal = { [service] id in
        let identity = service.client.pinnedLocalOwnerIdentity ?? service.identity
        try await connection.terminateDetached(id, identity: identity)
      }
    }
  }

  @discardableResult
  func recordOrdinaryRemoval(_ id: PaneContentID) -> Bool {
    guard service.supportsLiveLayout,
      committedOrdinaryIDs?.contains(id.rawValue) == true || preparedOrdinaryIDs.contains(id.rawValue)
    else { return false }
    intendedRemovals.insert(id.rawValue)
    return true
  }

  private func acceptOrdinaryIDs(in rows: SessionRowSnapshot) {
    let ids = Set(rows.paneTabs.filter { $0.kind == "terminal" }.map(\.id))
    committedOrdinaryIDs = ids
    preparedOrdinaryIDs.subtract(rows.paneTabs.map(\.id))
    intendedRemovals.formIntersection(ids.union(preparedOrdinaryIDs))
  }

  private func cleanUncommittedTerminals(_ previouslyPrepared: Set<String>) async {
    let ids = preparedOrdinaryIDs.intersection(previouslyPrepared)
    preparedOrdinaryIDs.subtract(ids)
    intendedRemovals.subtract(ids)
    for id in ids.sorted() {
      do {
        guard let terminateUncommittedTerminal else { throw ServerServiceError.unsupported }
        try await terminateUncommittedTerminal(id)
      } catch {
        Logger(subsystem: "com.ibudo.app", category: "SessionPersistence")
          .warning("Could not clean up an uncommitted terminal: \(String(describing: error), privacy: .private)")
      }
    }
  }

  @discardableResult
  func enqueue(
    _ snapshot: SessionRowSnapshot, retry: Retry? = nil,
    complete: @escaping @MainActor (Result<Void, Error>) -> Void
  ) -> Bool {
    guard !failed, !resetting, !finishing else {
      complete(.failure(CancellationError()))
      return false
    }
    // A suspended forwarded graph can still capture its viewer’s selection and focus.
    viewState?.capture(snapshot)
    guard !suspended else {
      complete(.failure(ServerServiceError.disconnected))
      return false
    }
    // The newer capture covers every caller waiting on the superseded pending capture.
    pending = Write(
      snapshot: snapshot, actions: (pending?.actions ?? []) + [Action(retry: retry, complete: complete)])
    startWorker()
    return true
  }

  func observeLayout(
    loaded: ServerServiceResult<ServerSessionService.ReadResult>,
    coordinator: SessionPersistenceCoordinator,
    isCurrent: @escaping @MainActor () -> Bool,
    applyMetadata: @escaping @MainActor ([String: ServerSessionService.TerminalMetadata]) -> Void,
    install: @escaping @MainActor (SessionRowSnapshot) throws -> Void,
    reload: (@MainActor (Error) -> Void)?
  ) {
    guard service.supportsLiveLayout, let lineage = loaded.value.lineage,
      canObserveLayout, observation == nil
    else { return }
    terminalMetadata = loaded.value.terminalMetadata ?? [:]
    applyMetadata(terminalMetadata)
    observedSharedRows = try? SessionViewStateRows.sharedContent(
      loaded.value.snapshot.storageRows, stripsProgramMetadata: usesServerTerminalMetadata)
    acceptOrdinaryIDs(in: loaded.value.snapshot.storageRows)
    updateFileSearchMembership(loaded.value.snapshot.storageRows)
    restartObservation = { [weak self, weak coordinator] fresh in
      guard let self, let coordinator, isCurrent() else { return }
      observeLayout(
        loaded: fresh, coordinator: coordinator, isCurrent: isCurrent, applyMetadata: applyMetadata,
        install: install, reload: reload)
    }
    installRows = { [weak coordinator] rows in
      guard let coordinator else { throw CancellationError() }
      try coordinator.installSessionLayout(rows, perform: install)
    }
    recoverLayout = { [weak self] in
      guard let self, canObserveLayout, isCurrent(), !resetting
      else { throw CancellationError() }
      let fresh = try await service.read()
      try Task.checkCancellation()
      guard canObserveLayout, isCurrent(), !resetting else { throw CancellationError() }
      guard SessionLayoutObserver.accepts(
        fresh, after: loaded.cursor.identity, lineage: lineage,
        allowsEpochChange: service.client.hasPinnedLocalOwner)
      else { throw ServerServiceError.staleIdentity }
      terminalMetadata = fresh.value.terminalMetadata ?? [:]
      return fresh.value
    }
    let polling: @MainActor () -> Task<Void, Never> = { [weak self, weak coordinator] in
      guard let self, let coordinator else { return Task {} }
      tracksOwnRevisions = false
      ownWrites.removeAll()
      let task = SessionLayoutObserver.start(
        service: service, cursor: loaded.cursor, lineage: lineage, coordinator: coordinator,
        isCurrent: isCurrent, applyMetadata: applyMetadata, install: install, reload: reload)
      observation = task
      return task
    }
    if service.supportsSessionStream, let streamBinding {
      tracksOwnRevisions = true
      ownWrites.removeAll()
      observation = SessionStreamObserver.start(
        persistence: self, coordinator: coordinator, binding: streamBinding,
        identity: loaded.cursor.identity, lineage: lineage, isCurrent: isCurrent,
        applyMetadata: applyMetadata, install: install, reload: reload, fallback: polling)
    } else {
      observation = polling()
    }
  }

  func stopObservingLayout() {
    observation?.cancel()
    observation = nil
  }

  /// Returns false when a newer write settled during the read and a fresh read is needed.
  func reconcileObservedLayout(
    _ read: ServerSessionService.ReadResult, previousRevision: String,
    isCurrent: () -> Bool, install: (SessionRowSnapshot) throws -> Void
  ) async throws -> Bool {
    if read.sessionRevision == revision {
      terminalMetadata = read.terminalMetadata ?? [:]
      return true
    }
    settlingForObservation = true
    defer {
      settlingForObservation = false
      startWorker()
    }
    await worker?.value
    try Task.checkCancellation()
    guard canObserveLayout, isCurrent() else { throw CancellationError() }
    if read.sessionRevision == revision { return true }
    guard revision == previousRevision, !resetting else { return false }

    terminalMetadata = read.terminalMetadata ?? [:]
    let rows = read.snapshot.storageRows
    let sharedRows = try SessionViewStateRows.sharedContent(rows, stripsProgramMetadata: usesServerTerminalMetadata)
    if sharedRows != observedSharedRows {
      do {
        try await settleLayout(read, rejected: nil, perform: install)
      } catch is CancellationError where resetting {
        return false
      } catch {
        fail(error)
        throw error
      }
    } else {
      revision = read.sessionRevision
    }
    return true
  }

  enum StreamStep {
    case proceed
    /// The stream no longer matches the store. Take a new one; its snapshot resynchronizes.
    case restart
  }

  /// The first snapshot normally carries the revision the app already holds: it only seeds the
  /// mirror. So does one the server took before writes of this app's own that have since
  /// succeeded: the store is already ahead of it and their batches follow. Any other snapshot
  /// installs the whole layout, replaying a queued write over it.
  func reconcileStreamedSnapshot(
    _ snapshot: ServerSessionEvent.Snapshot, binding: SessionStreamBinding,
    coordinator: SessionPersistenceCoordinator, isCurrent: () -> Bool,
    install: (SessionRowSnapshot) throws -> Void
  ) async throws {
    settlingForObservation = true
    defer {
      settlingForObservation = false
      startWorker()
    }
    try await awaitWorkerForObservation(isCurrent: isCurrent)

    let rows = snapshot.rows.storageRows
    let seeded = SessionRowMirror(
      snapshot: rows, sequence: snapshot.sequence, sessionRevision: snapshot.sessionRevision)
    // The own writes the snapshot already holds: all of them, or those before the one that
    // expected its revision. A successful write means no peer wrote in between, so the rest are
    // every batch from the snapshot to the store.
    let included =
      snapshot.sessionRevision == revision
      ? ownWrites.count : ownWrites.firstIndex { $0.expected == snapshot.sessionRevision }
    if let included {
      ownWrites.removeFirst(included)
      binding.applier.mirror = seeded
      streamSyncedInstallCount = layoutInstallCount
    } else {
      // Cleared first, so a write the install replays is still known when its batch arrives.
      ownWrites.removeAll()
      try await installStreamed(
        rows: rows, revision: snapshot.sessionRevision, mirror: seeded, binding: binding,
        coordinator: coordinator, install: install)
    }
  }

  /// Applies one batch inside the settle window, so a write that is still in flight has its
  /// revision recorded before its own batch is classified.
  func reconcileStreamedBatch(
    _ batch: ServerSessionEvent.Batch, binding: SessionStreamBinding,
    coordinator: SessionPersistenceCoordinator, isCurrent: () -> Bool,
    applyMetadata: ([String: ServerSessionService.TerminalMetadata]) -> Void,
    install: (SessionRowSnapshot) throws -> Void
  ) async throws -> StreamStep {
    settlingForObservation = true
    defer {
      settlingForObservation = false
      startWorker()
    }
    try await awaitWorkerForObservation(isCurrent: isCurrent)
    // Conflict recovery installed from a read, so the batch is older than the store.
    guard layoutInstallCount == streamSyncedInstallCount else { return .restart }

    let applier = binding.applier
    let rowBatch = SessionRowBatch(batch)
    if let own = ownWrites.firstIndex(where: { $0.produced == batch.sessionRevision }) {
      ownWrites.remove(at: own)
      return switch applier.mirror.apply(rowBatch) {
      case .applied, .stale: .proceed
      case .snapshotRequired: .restart
      }
    }
    var next = applier.mirror
    switch next.apply(rowBatch) {
    case .stale: return .proceed
    case .snapshotRequired: return .restart
    case .applied: break
    }
    let nextRows = next.snapshot
    let shared = try? SessionViewStateRows.sharedContent(
      nextRows, stripsProgramMetadata: usesServerTerminalMetadata)
    if let shared, shared == observedSharedRows {
      applier.mirror = next
      revision = batch.sessionRevision
      return .proceed
    }
    if pending != nil || coordinator.hasPendingDebouncedWrite {
      try await installStreamed(
        rows: nextRows, revision: batch.sessionRevision, mirror: next, binding: binding,
        coordinator: coordinator, install: install)
      return .proceed
    }

    let outcome = coordinator.withApplyingRestore(when: true) { binding.apply(rowBatch) }
    switch outcome {
    case .stale: return .proceed
    case .snapshotRequired: return .restart
    case .applied(let result):
      // Nothing may suspend between the apply and these updates.
      revision = batch.sessionRevision
      acceptOrdinaryIDs(in: nextRows)
      observedSharedRows = shared
      updateFileSearchMembership(nextRows)
      let stripped = (try? SessionViewStateRows.stripped(nextRows)) ?? nextRows
      if let captured = coordinator.captureSnapshot(reason: "observed_layout") {
        seedSharedBaseline(captured, layoutStateFrom: stripped)
        captureViewerState(captured)
      }
      if !result.panes.inserted.isEmpty { applyMetadata(terminalMetadata) }
      return .proceed
    }
  }

  private func awaitWorkerForObservation(isCurrent: () -> Bool) async throws {
    await worker?.value
    try Task.checkCancellation()
    guard canObserveLayout, isCurrent() else { throw CancellationError() }
  }

  private func installStreamed(
    rows: SessionRowSnapshot, revision: String, mirror: SessionRowMirror,
    binding: SessionStreamBinding, coordinator: SessionPersistenceCoordinator,
    install: (SessionRowSnapshot) throws -> Void
  ) async throws {
    let installsBefore = layoutInstallCount
    do {
      try await settleLayout(rows: rows, revision: revision, rejected: nil) { stripped in
        try coordinator.installSessionLayout(stripped, perform: install)
      }
    } catch is CancellationError where resetting {
      throw CancellationError()
    } catch {
      fail(error)
      throw error
    }
    binding.applier.mirror = mirror
    // A replay that conflicted again installed more than this layout; the stream restarts.
    if layoutInstallCount == installsBefore + 1 { streamSyncedInstallCount = layoutInstallCount }
  }

  func captureViewerState(_ snapshot: SessionRowSnapshot) {
    viewState?.capture(snapshot)
  }

  private func startWorker() {
    guard worker == nil, pending != nil, !settlingForObservation, !resetting,
      !failed, !suspended
    else { return }
    worker = Task { await drain() }
  }

  /// The old queue never resumes. Install a new queue using a fresh authoritative read.
  func suspendForwardedWrites() {
    guard case .forwarded = owner, !suspended else { return }
    suspend(ServerServiceError.disconnected)
  }

  func fail(_ error: Error) {
    stopObservingLayout()
    switch owner {
    case .local:
      updateFileSearchMembership(nil)
      let isFirstFailure = !failed
      failed = true
      discardPending(error)
      if isFirstFailure { onLocalFailure?() }
    case .forwarded(let onWriteFailure):
      guard !suspended else { return }
      suspend(error)
      onWriteFailure(error)
    }
  }

  private func suspend(_ error: Error) {
    suspended = true
    stopObservingLayout()
    worker?.cancel()
    discardPending(error)
  }

  private func discardPending(_ error: Error) {
    let write = pending
    pending = nil
    write?.complete(.failure(error))
  }

  func finishSaving(timeout: Duration = .seconds(2)) async throws {
    finishing = true
    stopObservingLayout()
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while worker != nil || resetting || settlingForObservation || pending != nil {
      guard ContinuousClock.now < deadline, !Task.isCancelled else {
        fail(ServerServiceError.timeout)
        throw ServerServiceError.timeout
      }
      try? await Task.sleep(for: .milliseconds(25))
    }
  }

  func reset() async throws {
    guard case .local = owner else { throw ServerServiceError.unsupported }
    guard !resetting, !finishing else {
      throw ServerServiceError.remote(code: "busy", message: "The layout is busy.")
    }
    resetting = true
    defer { resetting = false }

    // Only a mutation already in flight may finish ahead of this explicit reset.
    discardPending(CancellationError())
    await worker?.value
    while settlingForObservation {
      try await Task.sleep(for: .milliseconds(10))
    }
    stopObservingLayout()
    let before: ServerSessionService.Lineage?
    do {
      before = try await resetCurrentRows()
    } catch ServerServiceError.remote("session_conflict", _) {
      before = try await resetCurrentRows()
    }
    sharedBaseline = nil
    viewState?.clearAfterReset()
    if let before, let restartObservation {
      do {
        let fresh = try await service.read()
        guard let lineage = fresh.value.lineage,
          lineage.databaseGeneration == before.databaseGeneration,
          lineage.resetCounter == before.resetCounter &+ 1
        else { throw ServerServiceError.staleIdentity }
        if fresh.value.sessionRevision != revision, let installRows {
          try installLayout(fresh.value, perform: installRows)
        }
        restartObservation(fresh)
      } catch {
        fail(error)
      }
    }
  }

  private func resetCurrentRows() async throws -> ServerSessionService.Lineage? {
    let loaded = try await service.read().value
    let keys = try SessionResetTerminalIntent.keys(for: loaded.snapshot.storageRows.paneTabs)
    let reply = try await service.reset(
      expectedRevision: loaded.sessionRevision, resetTerminals: keys)
    revision = reply.sessionRevision
    updateFileSearchMembership(
      SessionRowSnapshot(windows: [], workspaceTabs: [], paneTabs: [], layoutSnapshots: [], updatedAt: .now))
    return loaded.lineage
  }

  private func drain() async {
    defer { worker = nil }
    while !failed, !suspended, !settlingForObservation, !resetting, let write = pending {
      pending = nil
      do {
        try await replace(write.snapshot)
        write.complete(.success(()))
      } catch ServerServiceError.remote("session_conflict", _) where recoverLayout != nil {
        do {
          guard let recoverLayout, let installRows else { throw CancellationError() }
          let fresh = try await recoverLayout()
          try await settleLayout(fresh, rejected: write, perform: installRows)
        } catch is CancellationError where resetting {
          write.complete(.failure(CancellationError()))
          return
        } catch {
          fail(error)
          write.complete(.failure(error))
          return
        }
      } catch {
        fail(error)
        write.complete(.failure(error))
        return
      }
    }
  }

  private func installLayout(
    _ read: ServerSessionService.ReadResult, perform install: (SessionRowSnapshot) throws -> Void
  ) throws {
    try installLayout(
      rows: read.snapshot.storageRows, revision: read.sessionRevision, perform: install)
  }

  private func installLayout(
    rows: SessionRowSnapshot, revision: String, perform install: (SessionRowSnapshot) throws -> Void
  ) throws {
    let shared = try SessionViewStateRows.sharedContent(rows, stripsProgramMetadata: usesServerTerminalMetadata)
    let stripped = try SessionViewStateRows.stripped(rows)
    intendedRemovals.removeAll()
    acceptOrdinaryIDs(in: rows)
    try install(stripped)
    observedSharedRows = shared
    self.revision = revision
    layoutInstallCount += 1
    updateFileSearchMembership(rows)
  }

  func terminalExitRetry(
    _ paneID: PaneContentID, kind: PaneKind, isCurrent: @escaping () -> Bool,
    activity: TerminalExitActivity, perform: @escaping () throws -> SessionRowSnapshot
  ) -> Retry {
    let id = paneID.rawValue
    var wasCommitted = false
    return Retry(
      prepare: { [weak self] in
        if self?.observedSharedRows?.paneTabs.contains(where: { $0.id == id }) == true {
          wasCommitted = true
        }
      },
      shouldPerform: { rows, installed in
        let shouldReplay = isCurrent() && rows.paneTabs.contains { $0.id == id && $0.kind == kind.rawValue }
        let replacementMatches = activity.replacementPaneID.map { replacementID in
          installed.paneTabs.contains { $0.id == replacementID.rawValue }
        } ?? true
        // A queued exit can target a replacement built by an earlier action in this replay.
        if !shouldReplay, wasCommitted, !installed.paneTabs.contains(where: { $0.id == id }), replacementMatches {
          activity.complete(.success(()))
        } else {
          activity.reset()
        }
        return shouldReplay
      }, perform: perform, retriesConflicts: true)
  }

  private func settleLayout(
    _ read: ServerSessionService.ReadResult, rejected: Write?,
    perform install: (SessionRowSnapshot) throws -> Void
  ) async throws {
    try await settleLayout(
      rows: read.snapshot.storageRows, revision: read.sessionRevision, rejected: rejected,
      perform: install)
  }

  private func settleLayout(
    rows layoutRows: SessionRowSnapshot, revision layoutRevision: String, rejected: Write?,
    perform install: (SessionRowSnapshot) throws -> Void
  ) async throws {
    let snapshot = ServerSessionSnapshot(rows: layoutRows)
    let waiting = pending
    pending = nil
    let actions = [rejected, waiting].compactMap { $0 }.flatMap(\.actions)
    let eligible = preparedOrdinaryIDs
    do {
      // Installing the peer layout can displace a selection that exists only in optimistic rows.
      for action in actions { action.retry?.prepare() }
      try installLayout(rows: layoutRows, revision: layoutRevision, perform: install)
      var replayedSnapshot: SessionRowSnapshot?
      let results: [Result<Void, Error>]
      do {
        results = try actions.map { action in
          guard let retry = action.retry else { return .failure(CancellationError()) }
          do {
            let current = replayedSnapshot.map { ServerSessionSnapshot(rows: $0) } ?? snapshot
            guard try retry.shouldPerform(current, snapshot) else { return .success(()) }
          } catch {
            return .failure(error)
          }
          replayedSnapshot = try retry.perform()
          return .success(())
        }
      } catch {
        try installLayout(rows: layoutRows, revision: layoutRevision, perform: install)
        await cleanUncommittedTerminals(eligible)
        for action in actions { action.complete(.failure(error)) }
        return
      }
      if let replayedSnapshot {
        do {
          try await replace(replayedSnapshot)
        } catch ServerServiceError.remote("session_conflict", _) {
          guard let recoverLayout else { throw CancellationError() }
          let latest = try await recoverLayout()
          let retryingExits = zip(actions, results).compactMap { action, result in
            guard action.retry?.retriesConflicts == true, case .success = result else { return nil as Action? }
            return action
          }
          let retrying = retryingExits.isEmpty ? nil : Write(snapshot: replayedSnapshot, actions: retryingExits)
          try await settleLayout(latest, rejected: retrying, perform: install)
          let error = ServerServiceError.remote(
            code: "session_conflict", message: "The layout changed again. Try the edit again.")
          for (action, result) in zip(actions, results) {
            if action.retry?.retriesConflicts == true, case .success = result { continue }
            action.complete(result.flatMap { .failure(error) })
          }
          return
        }
      }
      await cleanUncommittedTerminals(eligible)
      for (action, result) in zip(actions, results) { action.complete(result) }
    } catch {
      waiting?.complete(.failure(error))
      throw error
    }
  }

  private func replace(_ snapshot: SessionRowSnapshot) async throws {
    // Only the legacy path falls back to captured rows if it cannot strip view state.
    let stripped: SessionRowSnapshot?
    if service.supportsLiveLayout {
      stripped = try SessionViewStateRows.stripped(
        snapshot, terminalDirectories: savedTerminalDirectories, stripsProgramMetadata: true)
    } else {
      stripped = comparesSharedLayout ? (try? SessionViewStateRows.stripped(snapshot)) : nil
    }
    let comparison =
      isForwarded || stripped != nil
      ? (try? SessionViewStateRows.sharedContent(
        snapshot, terminalDirectories: usesServerTerminalMetadata ? savedTerminalDirectories : nil,
        stripsProgramMetadata: usesServerTerminalMetadata)) : nil
    let closedUncommittedIDs = intendedRemovals.intersection(preparedOrdinaryIDs)
      .subtracting(snapshot.paneTabs.map(\.id))
    if let comparison, comparison == sharedBaseline {
      await cleanUncommittedTerminals(closedUncommittedIDs)
      return
    }
    let rows = stripped ?? snapshot
    let removedIDs: [String]?
    if let committedOrdinaryIDs {
      let remaining = Set(rows.paneTabs.filter { $0.kind == "terminal" }.map(\.id))
      let removed = committedOrdinaryIDs.subtracting(remaining)
      guard removed.isSubset(of: intendedRemovals) else {
        throw ServerServiceError.remote(
          code: "session_removal_mismatch", message: "The layout would remove an unexpected terminal.")
      }
      removedIDs = removed.sorted()
    } else {
      removedIDs = nil
    }
    let expected = revision
    let reply = try await service.replace(
      ServerSessionSnapshot(rows: rows), expectedRevision: expected, removedTerminalIDs: removedIDs)
    guard !suspended else { throw ServerServiceError.disconnected }
    revision = reply.sessionRevision
    if tracksOwnRevisions { ownWrites.append((expected, reply.sessionRevision)) }
    updateFileSearchMembership(rows)
    if committedOrdinaryIDs != nil { acceptOrdinaryIDs(in: rows) }
    sharedBaseline = comparison
    observedSharedRows = comparison
    await cleanUncommittedTerminals(closedUncommittedIDs)
  }

  private func updateFileSearchMembership(_ rows: SessionRowSnapshot?) {
    if case .local(let clientDatabase) = owner {
      clientDatabase?.updateFileSearchMembership(from: rows)
    }
  }
}
