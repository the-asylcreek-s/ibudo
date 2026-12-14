import Foundation
import IbudoCore
import IbudoServices
import IbudoStorage
import Observation

/// Observes the authoritative session stream, owns the command channel and per-Mac view-state
/// store, and coordinates explicit session resets.
@MainActor
@Observable
final class ServerSessionPersistence {
  enum Owner {
    case local(clientDatabase: AppDatabase?)
    case forwarded(onWriteFailure: (Error) -> Void)
  }

  let service: ServerSessionService
  private let owner: Owner
  let viewState: SessionViewStateStore?
  private let readAfterReset: (@MainActor () async throws -> ServerServiceResult<ServerSessionService.ReadResult>)?
  private(set) var revision: String
  private var observedShared: SharedSessionRows?
  /// Set by the device before `observeLayout` so the layout is followed through the session stream.
  var streamBinding: SessionStreamBinding?
  /// The command channel of the stream being followed. Nil while observation is stopped.
  @ObservationIgnored var sessionCommands: ServerSessionCommands?
  /// Bumped by every whole-layout install. A stream that did not make the install holds batches
  /// older than the store.
  private(set) var layoutInstallCount = 0
  private var streamSyncedInstallCount = 0
  private var observation: Task<Void, Never>?
  private var installRows: ((SessionRowSnapshot) throws -> Void)?
  private var restartObservation: ((ServerServiceResult<ServerSessionService.ReadResult>) -> Void)?
  private var resetting = false
  private var finishing = false
  private(set) var failed = false
  /// Runs once, when observed session tracking first fails.
  var onLocalFailure: (@MainActor () -> Void)?
  private var suspended = false

  init(
    service: ServerSessionService, revision: String, owner: Owner,
    viewState: SessionViewStateStore? = nil, committedRows: SessionRowSnapshot? = nil,
    readAfterReset: (@MainActor () async throws -> ServerServiceResult<ServerSessionService.ReadResult>)? = nil
  ) {
    self.service = service
    self.revision = revision
    self.owner = owner
    self.viewState = viewState
    self.readAfterReset = readAfterReset
    if let committedRows {
      observedShared = try? SharedSessionRows(committedRows)
    }
    updateFileSearchMembership(committedRows)
  }

  var sharedComposerComments: SharedComposerComments {
    SharedComposerComments(service: ServerComposerService(
      client: service.client, identity: service.identity))
  }

  var acceptsStructuralActions: Bool {
    guard case .forwarded = owner else { return true }
    return !suspended && !finishing
  }

  /// The owner's latest per-pane report. A batch that inserts panes applies it again.
  private(set) var metadata = ServerSessionMetadata()
  var terminalMetadata: [String: ServerSessionService.TerminalMetadata] { metadata.terminal }

  func recordMetadata(_ metadata: ServerSessionMetadata) {
    self.metadata = metadata
  }

  var canObserveLayout: Bool { !failed && !suspended && !finishing }

  var savedTerminalDirectories: [PaneContentID: String] {
    observedShared.map { SessionViewStateRows.terminalDirectories(in: $0.snapshot) } ?? [:]
  }

  var savedWorkspaceTabTitles: [WorkspaceTabID: String] {
    observedShared.map { SessionViewStateRows.workspaceTabTitles(in: $0.snapshot) } ?? [:]
  }

  func observeLayout(
    loaded: ServerServiceResult<ServerSessionService.ReadResult>,
    coordinator: SessionPersistenceCoordinator,
    isCurrent: @escaping @MainActor () -> Bool,
    applyMetadata: @escaping @MainActor (ServerSessionMetadata) -> Void,
    install: @escaping @MainActor (SessionRowSnapshot) throws -> Void,
    reload: (@MainActor (Error) -> Void)?
  ) {
    guard let streamBinding, let lineage = loaded.value.lineage,
      canObserveLayout, observation == nil
    else { return }
    metadata = loaded.value.metadata
    applyMetadata(metadata)
    observedShared = try? SharedSessionRows(loaded.value.snapshot.storageRows)
    updateFileSearchMembership(loaded.value.snapshot.storageRows)
    // A resume sends no snapshot, so the read seeds the mirror here. A read whose revision is not
    // the one the store holds (after a failed reset) takes the snapshot path, which installs it.
    var resumeAfter: UInt64?
    if streamBinding.makeResumedSource != nil, loaded.value.sessionRevision == revision {
      streamBinding.applier.mirror = SessionRowMirror(
        snapshot: loaded.value.snapshot.storageRows, sequence: loaded.value.sequence,
        sessionRevision: loaded.value.sessionRevision)
      streamSyncedInstallCount = layoutInstallCount
      resumeAfter = loaded.value.sequence
    }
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
    observation = SessionStreamObserver.start(
      persistence: self, coordinator: coordinator, binding: streamBinding,
      identity: loaded.cursor.identity, lineage: lineage, resumeAfter: resumeAfter,
      isCurrent: isCurrent,
      applyMetadata: applyMetadata, install: install, reload: reload)
  }

  func stopObservingLayout() {
    observation?.cancel()
    observation = nil
  }

  enum StreamStep {
    case proceed
    /// The stream no longer matches the store. Take a new one; its snapshot resynchronizes.
    case restart
  }

  /// The first snapshot normally carries the revision the app already holds: it only seeds the
  /// mirror. Any other snapshot installs the whole layout.
  func reconcileStreamedSnapshot(
    _ snapshot: ServerSessionEvent.Snapshot, binding: SessionStreamBinding,
    coordinator: SessionPersistenceCoordinator, isCurrent: () -> Bool,
    install: (SessionRowSnapshot) throws -> Void
  ) throws {
    guard canObserveLayout, isCurrent() else { throw CancellationError() }
    let rows = snapshot.rows.storageRows
    let seeded = SessionRowMirror(
      snapshot: rows, sequence: snapshot.sequence, sessionRevision: snapshot.sessionRevision)
    if snapshot.sessionRevision == revision {
      binding.applier.mirror = seeded
      streamSyncedInstallCount = layoutInstallCount
    } else {
      try installStreamed(
        rows: rows, revision: snapshot.sessionRevision, mirror: seeded, binding: binding,
        coordinator: coordinator, install: install)
    }
  }

  func reconcileStreamedBatch(
    _ batch: ServerSessionEvent.Batch, binding: SessionStreamBinding,
    coordinator: SessionPersistenceCoordinator, isCurrent: () -> Bool,
    applyMetadata: (ServerSessionMetadata) -> Void
  ) throws -> StreamStep {
    guard canObserveLayout, isCurrent() else { throw CancellationError() }
    guard layoutInstallCount == streamSyncedInstallCount else { return .restart }

    let applier = binding.applier
    let rowBatch = SessionRowBatch(batch)
    let next: SessionRowMirror
    let delta: SessionRowDelta
    switch applier.stage(rowBatch) {
    case .stale: return .proceed
    case .snapshotRequired: return .restart
    case .ready(let mirror, let applied):
      next = mirror
      delta = applied
    }

    // Only the rows the batch wrote are normalized again; a whole-session rebuild is the
    // fallback when there is nothing to patch or a touched row cannot be read.
    var patch: SharedSessionRows.Patch?
    var rebuilt: SharedSessionRows?
    if let observedShared, let touched = try? observedShared.patch(
      for: rowBatch, before: delta.before, after: next)
    {
      patch = touched
    } else {
      rebuilt = try? SharedSessionRows(next.snapshot)
    }
    if patch?.isEmpty == true || (rebuilt != nil && rebuilt == observedShared) {
      applier.mirror = next
      revision = batch.sessionRevision
      return .proceed
    }

    let outcome = coordinator.withApplyingRestore(when: true) { binding.apply(rowBatch) }
    switch outcome {
    case .stale: return .proceed
    case .snapshotRequired: return .restart
    case .applied(let result):
      // Nothing may suspend between the apply and these updates.
      revision = batch.sessionRevision
      if let patch, var updated = observedShared {
        updated.apply(patch)
        observedShared = updated
      } else {
        observedShared = rebuilt
      }
      updateFileSearchMembership(of: next)
      if !result.panes.inserted.isEmpty { applyMetadata(metadata) }
      coordinator.markViewStateDirty()
      return .proceed
    }
  }

  private func installStreamed(
    rows: SessionRowSnapshot, revision: String, mirror: SessionRowMirror,
    binding: SessionStreamBinding, coordinator: SessionPersistenceCoordinator,
    install: (SessionRowSnapshot) throws -> Void
  ) throws {
    do {
      try installLayout(rows: rows, revision: revision) { stripped in
        try coordinator.installSessionLayout(stripped, perform: install)
      }
    } catch is CancellationError where resetting {
      throw CancellationError()
    } catch {
      fail(error)
      throw error
    }
    binding.applier.mirror = mirror
    streamSyncedInstallCount = layoutInstallCount
  }

  /// Stops observation and marks the forwarded graph suspended; a fresh read creates a new instance.
  func suspendForwardedObservation() {
    guard case .forwarded = owner, !suspended else { return }
    suspend()
  }

  func fail(_ error: Error) {
    stopObservingLayout()
    switch owner {
    case .local:
      updateFileSearchMembership(nil)
      let isFirstFailure = !failed
      failed = true
      if isFirstFailure { onLocalFailure?() }
    case .forwarded(let onWriteFailure):
      guard !suspended else { return }
      suspend()
      onWriteFailure(error)
    }
  }

  private func suspend() {
    suspended = true
    stopObservingLayout()
  }

  func finishSaving(timeout: Duration = .seconds(2)) async throws {
    finishing = true
    stopObservingLayout()
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while resetting {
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
    viewState?.pauseForReset()
    defer {
      viewState?.resumeAfterReset()
      resetting = false
    }

    stopObservingLayout()
    let before: ServerSessionService.Lineage?
    do {
      do {
        before = try await resetCurrentRows()
      } catch ServerServiceError.remote("session_conflict", _) {
        before = try await resetCurrentRows()
      }
    } catch {
      await followLayoutAfterFailedReset()
      throw error
    }
    observedShared = nil
    viewState?.clearAfterReset()
    guard let readAfterReset else { return }
    do {
      let fresh = try await readAfterReset()
      if let before {
        guard let lineage = fresh.value.lineage,
          lineage.databaseGeneration == before.databaseGeneration,
          lineage.resetCounter == before.resetCounter &+ 1
        else { throw ServerServiceError.staleIdentity }
      }
      if let installRows {
        try installLayout(fresh.value, perform: installRows)
      }
      restartObservation?(fresh)
    } catch {
      fail(error)
    }
  }

  /// The layout that is still there is followed again; commands need its stream.
  private func followLayoutAfterFailedReset() async {
    guard let restartObservation else { return }
    do {
      let fresh =
        if let readAfterReset { try await readAfterReset() } else { try await service.read() }
      restartObservation(fresh)
    } catch {
      fail(error)
    }
  }

  private func resetCurrentRows() async throws -> ServerSessionService.Lineage? {
    let loaded = try await service.read().value
    let reply = try await LocalTerminalServer.resetSession(service, current: loaded)
    revision = reply.sessionRevision
    updateFileSearchMembership(
      SessionRowSnapshot(windows: [], workspaceTabs: [], paneTabs: [], layoutSnapshots: [], updatedAt: .now))
    return loaded.lineage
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
    let shared = try SharedSessionRows(rows)
    let stripped = try SessionViewStateRows.stripped(rows)
    try install(stripped)
    observedShared = shared
    self.revision = revision
    layoutInstallCount += 1
    updateFileSearchMembership(rows)
  }

  private func updateFileSearchMembership(of mirror: SessionRowMirror) {
    // The forwarded owner has no membership to keep, so it does not build the rows.
    if case .local(let clientDatabase?) = owner {
      clientDatabase.updateFileSearchMembership(from: mirror.snapshot)
    }
  }

  private func updateFileSearchMembership(_ rows: SessionRowSnapshot?) {
    if case .local(let clientDatabase) = owner {
      clientDatabase?.updateFileSearchMembership(from: rows)
    }
  }
}
