import Foundation
import IbudoCore

public struct GitHubCachedProjection<Value: Sendable>: Sendable {
  public let value: Value
  public let freshness: GitHubDataFreshness

  public init(value: Value, freshness: GitHubDataFreshness) {
    self.value = value
    self.freshness = freshness
  }
}

public struct GitHubPersistenceAdapter: Sendable {
  public let cacheTTL: TimeInterval
  public let loadRepository:
    @Sendable (GitRepositoryID, GitHubRepositoryID) async throws ->
      GitHubCachedProjection<GitHubRepositoryMetadata>?
  public let saveRepository:
    @Sendable (GitRepositoryID, GitHubRepositoryMetadata) async throws -> Void
  public let loadCurrent:
    @Sendable (GitRepositoryID, GitHubCurrentBranchQueryIdentity) async throws ->
      GitHubCachedProjection<GitHubPullRequestSummary?>?
  public let saveCurrent:
    @Sendable (GitRepositoryID, GitHubCurrentBranchQueryIdentity, GitHubPullRequestSummary?)
      async throws -> Void
  public let loadList:
    @Sendable (GitRepositoryID, GitHubPullRequestListQuery) async throws ->
      GitHubCachedProjection<[GitHubPullRequestSummary]>?
  public let saveList:
    @Sendable (GitRepositoryID, GitHubPullRequestListQuery, [GitHubPullRequestSummary]) async throws
      -> Void
  public let loadChecks:
    @Sendable (GitRepositoryID, GitHubRepositoryID) async throws ->
      [GitHubPullRequestID: GitHubCheckSummary]?
  public let saveChecks:
    @Sendable (GitRepositoryID, GitHubRepositoryID, [GitHubPullRequestID: GitHubCheckSummary])
      async throws -> Void
  public let expirePullRequests: @Sendable (GitHubRepositoryID) async throws -> Void
  public let loadUnresolved: GitHubOperationCoordinator.LoadUnresolved
  public let saveUnresolved: GitHubOperationCoordinator.SaveUnresolved
  public let deleteUnresolved: GitHubOperationCoordinator.DeleteUnresolved
  public let loadBinding: @Sendable (GitRepositoryID) async throws -> GitHubRepositoryID?
  public let saveBinding: @Sendable (GitRepositoryID, GitHubRepositoryID) async throws -> Void
  public let loadCurrentQuery:
    @Sendable (GitRepositoryID) async throws -> GitHubPersistedCurrentQuery?
  public let saveCurrentQuery:
    @Sendable (GitRepositoryID, GitHubPersistedCurrentQuery) async throws -> Void

  public init(
    cacheTTL: TimeInterval,
    loadRepository:
      @escaping @Sendable (GitRepositoryID, GitHubRepositoryID) async throws ->
      GitHubCachedProjection<GitHubRepositoryMetadata>?,
    saveRepository:
      @escaping @Sendable (GitRepositoryID, GitHubRepositoryMetadata) async throws -> Void,
    loadCurrent:
      @escaping @Sendable (GitRepositoryID, GitHubCurrentBranchQueryIdentity) async throws ->
      GitHubCachedProjection<GitHubPullRequestSummary?>?,
    saveCurrent:
      @escaping @Sendable (
        GitRepositoryID, GitHubCurrentBranchQueryIdentity, GitHubPullRequestSummary?
      ) async throws -> Void,
    loadList:
      @escaping @Sendable (GitRepositoryID, GitHubPullRequestListQuery) async throws ->
      GitHubCachedProjection<[GitHubPullRequestSummary]>?,
    saveList:
      @escaping @Sendable (GitRepositoryID, GitHubPullRequestListQuery, [GitHubPullRequestSummary])
      async throws -> Void,
    loadChecks:
      @escaping @Sendable (GitRepositoryID, GitHubRepositoryID) async throws ->
      [GitHubPullRequestID: GitHubCheckSummary]? = { _, _ in nil },
    saveChecks:
      @escaping @Sendable (
        GitRepositoryID, GitHubRepositoryID, [GitHubPullRequestID: GitHubCheckSummary]
      ) async throws -> Void = { _, _, _ in },
    expirePullRequests: @escaping @Sendable (GitHubRepositoryID) async throws -> Void = { _ in },
    loadUnresolved: @escaping GitHubOperationCoordinator.LoadUnresolved,
    saveUnresolved: @escaping GitHubOperationCoordinator.SaveUnresolved,
    deleteUnresolved: @escaping GitHubOperationCoordinator.DeleteUnresolved,
    loadBinding: @escaping @Sendable (GitRepositoryID) async throws -> GitHubRepositoryID? = {
      _ in nil
    },
    saveBinding: @escaping @Sendable (GitRepositoryID, GitHubRepositoryID) async throws -> Void = {
      _, _ in
    },
    loadCurrentQuery:
      @escaping @Sendable (GitRepositoryID) async throws -> GitHubPersistedCurrentQuery? = {
        _ in nil
      },
    saveCurrentQuery:
      @escaping @Sendable (GitRepositoryID, GitHubPersistedCurrentQuery) async throws -> Void = {
        _, _ in
      }
  ) {
    self.cacheTTL = cacheTTL
    self.loadRepository = loadRepository
    self.saveRepository = saveRepository
    self.loadCurrent = loadCurrent
    self.saveCurrent = saveCurrent
    self.loadList = loadList
    self.saveList = saveList
    self.loadChecks = loadChecks
    self.saveChecks = saveChecks
    self.expirePullRequests = expirePullRequests
    self.loadUnresolved = loadUnresolved
    self.saveUnresolved = saveUnresolved
    self.deleteUnresolved = deleteUnresolved
    self.loadBinding = loadBinding
    self.saveBinding = saveBinding
    self.loadCurrentQuery = loadCurrentQuery
    self.saveCurrentQuery = saveCurrentQuery
  }
}

public enum GitHubMutationAdmission: Equatable, Sendable {
  case admitted
  case excluded
  case startupNotRestored
  case invalid
}

public enum GitHubSyncDisposition: Equatable, Sendable {
  case ordinary
  case refusedActiveMutation
  case startupNotRestored
  case reconcile(GitHubDurableUnresolvedMutation)
}

public enum GitHubOperationCoordinatorError: Error, Equatable, Sendable {
  case duplicateDurableRepository(GitHubRepositoryID)
  case ownershipMismatch
}

public actor GitHubOperationCoordinator {
  public typealias LoadUnresolved =
    @Sendable () async throws -> [GitHubDurableUnresolvedMutation]
  public typealias SaveUnresolved =
    @Sendable (GitHubDurableUnresolvedMutation) async throws -> Void
  public typealias DeleteUnresolved = @Sendable (GitHubRepositoryID) async throws -> Void
  public typealias OwnershipObserver = @Sendable (GitHubRepositoryID) async -> Void

  private let loadUnresolved: LoadUnresolved
  private let saveUnresolved: SaveUnresolved
  private let deleteUnresolved: DeleteUnresolved
  private enum RestoreState { case pending, restoring, restored }

  private var restoreState = RestoreState.pending
  private var restoreWaiters: [CheckedContinuation<Void, Error>] = []
  private var ownerships: [GitHubRepositoryID: GitHubOperationOwnership] = [:]
  private var unresolved: [GitHubRepositoryID: GitHubDurableUnresolvedMutation] = [:]
  private var activeBindings: [GitHubRepositoryID: GitHubDurableUnresolvedMutation] = [:]
  private var activeReconciliations: Set<GitHubRepositoryID> = []
  private var persistenceWrites: Set<GitHubRepositoryID> = []
  private var ownershipObserver: OwnershipObserver?

  public init(
    loadUnresolved: @escaping LoadUnresolved,
    saveUnresolved: @escaping SaveUnresolved,
    deleteUnresolved: @escaping DeleteUnresolved
  ) {
    self.loadUnresolved = loadUnresolved
    self.saveUnresolved = saveUnresolved
    self.deleteUnresolved = deleteUnresolved
  }

  public func restoreUnresolved() async throws {
    switch restoreState {
    case .restored:
      return
    case .restoring:
      return try await withCheckedThrowingContinuation { restoreWaiters.append($0) }
    case .pending:
      restoreState = .restoring
    }
    do {
      let records = try await loadUnresolved()
      var restoredRecords: [GitHubRepositoryID: GitHubDurableUnresolvedMutation] = [:]
      var restoredOwnerships: [GitHubRepositoryID: GitHubOperationOwnership] = [:]
      for record in records {
        guard restoredRecords[record.repositoryID] == nil else {
          throw GitHubOperationCoordinatorError.duplicateDurableRepository(record.repositoryID)
        }
        restoredRecords[record.repositoryID] = record
        restoredOwnerships[record.repositoryID] = try GitHubOperationOwnership(
          repositoryID: record.repositoryID, operationID: record.operationID, kind: record.kind,
          state: .unresolved)
      }
      unresolved = restoredRecords
      ownerships = restoredOwnerships
      restoreState = .restored
      let waiters = restoreWaiters
      restoreWaiters.removeAll()
      waiters.forEach { $0.resume() }
    } catch {
      restoreState = .pending
      let waiters = restoreWaiters
      restoreWaiters.removeAll()
      waiters.forEach { $0.resume(throwing: error) }
      throw error
    }
  }

  private func admit(_ binding: GitHubDurableUnresolvedMutation) -> GitHubMutationAdmission {
    guard case .restored = restoreState else { return .startupNotRestored }
    guard ownerships[binding.repositoryID]?.excludesMutations != true else { return .excluded }
    do {
      ownerships[binding.repositoryID] = try GitHubOperationOwnership(
        repositoryID: binding.repositoryID, operationID: binding.operationID, kind: binding.kind,
        state: .active)
      return .admitted
    } catch {
      return .invalid
    }
  }

  public func begin(_ binding: GitHubDurableUnresolvedMutation) async -> GitHubMutationAdmission {
    let admission = admit(binding)
    if admission == .admitted { activeBindings[binding.repositoryID] = binding }
    if admission == .admitted { await notifyOwnershipChanged(binding.repositoryID) }
    return admission
  }

  public func completeActive(
    _ binding: GitHubDurableUnresolvedMutation, outcome: GitHubMutationOutcome
  ) async throws {
    let repositoryID = binding.repositoryID
    guard case .restored = restoreState,
      let ownership = ownerships[repositoryID], ownership.state == .active,
      ownership.operationID == binding.operationID, ownership.kind == binding.kind,
      activeBindings[repositoryID] == binding
    else {
      throw GitHubOperationCoordinatorError.ownershipMismatch
    }
    guard outcome != .unresolved else {
      throw GitHubOperationCoordinatorError.ownershipMismatch
    }
    if unresolved[repositoryID] == binding {
      try await deleteUnresolved(repositoryID)
      unresolved.removeValue(forKey: repositoryID)
    }
    activeBindings.removeValue(forKey: repositoryID)
    ownerships.removeValue(forKey: repositoryID)
    await notifyOwnershipChanged(repositoryID)
  }

  public func updateActive(
    _ record: GitHubDurableUnresolvedMutation,
    as updatedRecord: GitHubDurableUnresolvedMutation
  ) async throws {
    let repositoryID = record.repositoryID
    if activeReconciliations.contains(repositoryID) {
      if activeBindings[repositoryID] == updatedRecord,
        unresolved[repositoryID] == updatedRecord
      {
        return
      }
      guard case .restored = restoreState,
        let ownership = ownerships[repositoryID], ownership.state == .active,
        ownership.operationID == record.operationID, ownership.kind == record.kind,
        let binding = activeBindings[repositoryID], unresolved[repositoryID] == binding,
        binding.operationID == record.operationID, binding.kind == record.kind,
        updatedRecord.repositoryID == repositoryID,
        updatedRecord.operationID == record.operationID,
        updatedRecord.kind == record.kind,
        updatedRecord.target == record.target,
        updatedRecord.intendedConsequence == record.intendedConsequence,
        updatedRecord.cleanupBindings == record.cleanupBindings,
        updatedRecord.cleanup?.requested == record.cleanup?.requested,
        record.cleanup?.completed.starts(with: binding.cleanup?.completed ?? []) == true,
        updatedRecord.cleanup?.completed.starts(with: record.cleanup?.completed ?? []) == true
      else { throw GitHubOperationCoordinatorError.ownershipMismatch }
      activeBindings[repositoryID] = updatedRecord
      unresolved[repositoryID] = updatedRecord
      ownerships[repositoryID] = try GitHubOperationOwnership(
        repositoryID: repositoryID, operationID: record.operationID,
        kind: record.kind, state: .persistingUnresolved)
      await notifyOwnershipChanged(repositoryID)
      persistenceWrites.insert(repositoryID)
      defer { persistenceWrites.remove(repositoryID) }
      try await saveUnresolved(updatedRecord)
      ownerships[repositoryID] = ownership
      await notifyOwnershipChanged(repositoryID)
      return
    }
    if activeBindings[repositoryID] == updatedRecord { return }
    guard case .restored = restoreState,
      let ownership = ownerships[repositoryID], ownership.state == .active,
      ownership.operationID == record.operationID, ownership.kind == record.kind,
      activeBindings[repositoryID] == record,
      updatedRecord.repositoryID == repositoryID,
      updatedRecord.operationID == record.operationID,
      updatedRecord.kind == record.kind,
      updatedRecord.target == record.target,
      updatedRecord.intendedConsequence == record.intendedConsequence,
      updatedRecord.cleanupBindings == record.cleanupBindings,
      updatedRecord.cleanup?.requested == record.cleanup?.requested,
      updatedRecord.cleanup?.completed.starts(with: record.cleanup?.completed ?? []) == true
    else { throw GitHubOperationCoordinatorError.ownershipMismatch }
    activeBindings[repositoryID] = updatedRecord
    ownerships[repositoryID] = try GitHubOperationOwnership(
      repositoryID: repositoryID, operationID: record.operationID,
      kind: record.kind, state: .persistingUnresolved)
    await notifyOwnershipChanged(repositoryID)
    persistenceWrites.insert(repositoryID)
    defer { persistenceWrites.remove(repositoryID) }
    try await saveUnresolved(updatedRecord)
    if unresolved[repositoryID] == record || unresolved[repositoryID] == nil {
      unresolved[repositoryID] = updatedRecord
    }
    ownerships[repositoryID] = ownership
    await notifyOwnershipChanged(repositoryID)
  }

  public func markUnresolved(_ record: GitHubDurableUnresolvedMutation) async throws {
    guard case .restored = restoreState,
      let ownership = ownerships[record.repositoryID], ownership.state == .active,
      ownership.operationID == record.operationID, ownership.kind == record.kind,
      activeBindings[record.repositoryID] == record
    else { throw GitHubOperationCoordinatorError.ownershipMismatch }

    ownerships[record.repositoryID] = try GitHubOperationOwnership(
      repositoryID: record.repositoryID, operationID: record.operationID, kind: record.kind,
      state: .persistingUnresolved)
    await notifyOwnershipChanged(record.repositoryID)
    persistenceWrites.insert(record.repositoryID)
    defer { persistenceWrites.remove(record.repositoryID) }
    do {
      try await saveUnresolved(record)
    } catch {
      throw error
    }
    activeBindings.removeValue(forKey: record.repositoryID)
    unresolved[record.repositoryID] = record
    ownerships[record.repositoryID] = try GitHubOperationOwnership(
      repositoryID: record.repositoryID, operationID: record.operationID, kind: record.kind,
      state: .unresolved)
    await notifyOwnershipChanged(record.repositoryID)
  }

  public func retainActive(
    _ record: GitHubDurableUnresolvedMutation,
    as updatedRecord: GitHubDurableUnresolvedMutation
  ) async throws {
    let repositoryID = record.repositoryID
    guard case .restored = restoreState,
      let ownership = ownerships[repositoryID], ownership.state == .active,
      ownership.operationID == record.operationID, ownership.kind == record.kind,
      activeBindings[repositoryID] == record,
      updatedRecord.repositoryID == repositoryID,
      updatedRecord.operationID == record.operationID,
      updatedRecord.kind == record.kind,
      updatedRecord.target == record.target,
      updatedRecord.intendedConsequence == record.intendedConsequence,
      updatedRecord.cleanupBindings == record.cleanupBindings,
      updatedRecord.cleanup?.requested == record.cleanup?.requested,
      updatedRecord.cleanup?.completed.starts(with: record.cleanup?.completed ?? []) == true
    else { throw GitHubOperationCoordinatorError.ownershipMismatch }
    ownerships[repositoryID] = try GitHubOperationOwnership(
      repositoryID: repositoryID, operationID: record.operationID,
      kind: record.kind, state: .persistingUnresolved)
    await notifyOwnershipChanged(repositoryID)
    activeBindings[repositoryID] = updatedRecord
    persistenceWrites.insert(repositoryID)
    defer { persistenceWrites.remove(repositoryID) }
    try await saveUnresolved(updatedRecord)
    activeBindings.removeValue(forKey: repositoryID)
    unresolved[repositoryID] = updatedRecord
    ownerships[repositoryID] = try GitHubOperationOwnership(
      repositoryID: repositoryID, operationID: record.operationID,
      kind: record.kind, state: .unresolved)
  }

  public func retryPendingPersistence(
    _ record: GitHubDurableUnresolvedMutation
  ) async throws {
    guard case .restored = restoreState,
      let ownership = ownerships[record.repositoryID],
      ownership.state == .persistingUnresolved,
      ownership.operationID == record.operationID, ownership.kind == record.kind,
      activeBindings[record.repositoryID] == record,
      !persistenceWrites.contains(record.repositoryID)
    else { throw GitHubOperationCoordinatorError.ownershipMismatch }
    persistenceWrites.insert(record.repositoryID)
    defer { persistenceWrites.remove(record.repositoryID) }
    try await saveUnresolved(record)
    guard ownerships[record.repositoryID]?.state == .persistingUnresolved,
      activeBindings[record.repositoryID] == record
    else { throw GitHubOperationCoordinatorError.ownershipMismatch }
    activeBindings.removeValue(forKey: record.repositoryID)
    unresolved[record.repositoryID] = record
    ownerships[record.repositoryID] = try GitHubOperationOwnership(
      repositoryID: record.repositoryID, operationID: record.operationID,
      kind: record.kind, state: .unresolved)
    await notifyOwnershipChanged(record.repositoryID)
  }

  public func terminateStartedMutation(_ record: GitHubDurableUnresolvedMutation) async throws {
    try await markUnresolved(record)
  }

  public func terminateStartedMutation(operationID: String) async throws
    -> GitHubDurableUnresolvedMutation?
  {
    guard
      let record = activeBindings.values.first(where: {
        $0.operationID == operationID
      })
    else { return nil }
    guard
      let ownership = ownerships[record.repositoryID],
      ownership.operationID == record.operationID,
      ownership.kind == record.kind
    else { throw GitHubOperationCoordinatorError.ownershipMismatch }
    switch ownership.state {
    case .active:
      try await markUnresolved(record)
    case .persistingUnresolved:
      try await retryPendingPersistence(record)
    default:
      throw GitHubOperationCoordinatorError.ownershipMismatch
    }
    return record
  }

  public func recordReconciliation(
    _ outcome: GitHubMutationOutcome, for record: GitHubDurableUnresolvedMutation
  ) async throws {
    let repositoryID = record.repositoryID
    guard case .restored = restoreState, unresolved[repositoryID] == record,
      let ownership = ownerships[repositoryID], ownership.state == .unresolved,
      ownership.operationID == record.operationID, ownership.kind == record.kind
    else { throw GitHubOperationCoordinatorError.ownershipMismatch }
    guard outcome != .unresolved else { return }

    ownerships[repositoryID] = try GitHubOperationOwnership(
      repositoryID: repositoryID, operationID: record.operationID, kind: record.kind,
      state: .deletingUnresolved)
    do {
      try await deleteUnresolved(repositoryID)
    } catch {
      if unresolved[repositoryID] == record,
        ownerships[repositoryID]?.state == .deletingUnresolved
      {
        ownerships[repositoryID] = ownership
      }
      throw error
    }
    guard unresolved[repositoryID] == record,
      let deleting = ownerships[repositoryID], deleting.state == .deletingUnresolved,
      deleting.operationID == record.operationID, deleting.kind == record.kind
    else { throw GitHubOperationCoordinatorError.ownershipMismatch }
    unresolved.removeValue(forKey: repositoryID)
    ownerships.removeValue(forKey: repositoryID)
    await notifyOwnershipChanged(repositoryID)
  }

  public func beginReconciliation(_ record: GitHubDurableUnresolvedMutation) async -> Bool {
    guard case .restored = restoreState, unresolved[record.repositoryID] == record,
      let ownership = ownerships[record.repositoryID], ownership.state == .unresolved,
      ownership.operationID == record.operationID, ownership.kind == record.kind,
      activeBindings[record.repositoryID] == nil
    else { return false }
    guard
      let active = try? GitHubOperationOwnership(
        repositoryID: record.repositoryID, operationID: record.operationID,
        kind: record.kind, state: .active)
    else { return false }
    ownerships[record.repositoryID] = active
    activeBindings[record.repositoryID] = record
    activeReconciliations.insert(record.repositoryID)
    await notifyOwnershipChanged(record.repositoryID)
    return true
  }

  public func completeReconciliation(
    _ record: GitHubDurableUnresolvedMutation, outcome: GitHubMutationOutcome
  ) async throws {
    let repositoryID = record.repositoryID
    guard unresolved[repositoryID] == record,
      let ownership = ownerships[repositoryID], ownership.state == .active,
      ownership.operationID == record.operationID, ownership.kind == record.kind,
      activeBindings[repositoryID] == record
    else { throw GitHubOperationCoordinatorError.ownershipMismatch }
    activeReconciliations.remove(repositoryID)
    if outcome == .unresolved {
      activeBindings.removeValue(forKey: repositoryID)
      ownerships[repositoryID] = try GitHubOperationOwnership(
        repositoryID: repositoryID, operationID: record.operationID,
        kind: record.kind, state: .unresolved)
      await notifyOwnershipChanged(repositoryID)
      return
    }
    ownerships[repositoryID] = try GitHubOperationOwnership(
      repositoryID: repositoryID, operationID: record.operationID,
      kind: record.kind, state: .deletingUnresolved)
    do {
      try await deleteUnresolved(repositoryID)
    } catch {
      activeBindings.removeValue(forKey: repositoryID)
      ownerships[repositoryID] = try GitHubOperationOwnership(
        repositoryID: repositoryID, operationID: record.operationID,
        kind: record.kind, state: .unresolved)
      throw error
    }
    guard unresolved[repositoryID] == record,
      ownerships[repositoryID]?.state == .deletingUnresolved,
      activeBindings[repositoryID] == record
    else { throw GitHubOperationCoordinatorError.ownershipMismatch }
    activeBindings.removeValue(forKey: repositoryID)
    unresolved.removeValue(forKey: repositoryID)
    ownerships.removeValue(forKey: repositoryID)
    await notifyOwnershipChanged(repositoryID)
  }

  public func retainReconciliation(
    _ record: GitHubDurableUnresolvedMutation,
    as updatedRecord: GitHubDurableUnresolvedMutation
  ) async throws {
    let repositoryID = record.repositoryID
    guard unresolved[repositoryID] == record,
      let ownership = ownerships[repositoryID], ownership.state == .active,
      ownership.operationID == record.operationID, ownership.kind == record.kind,
      activeBindings[repositoryID] == record,
      updatedRecord.repositoryID == repositoryID,
      updatedRecord.operationID == record.operationID,
      updatedRecord.kind == record.kind,
      updatedRecord.target == record.target,
      updatedRecord.intendedConsequence == record.intendedConsequence,
      updatedRecord.cleanupBindings == record.cleanupBindings,
      updatedRecord.cleanup?.requested == record.cleanup?.requested,
      updatedRecord.cleanup?.completed.starts(with: record.cleanup?.completed ?? []) == true
    else { throw GitHubOperationCoordinatorError.ownershipMismatch }
    activeReconciliations.remove(repositoryID)
    ownerships[repositoryID] = try GitHubOperationOwnership(
      repositoryID: repositoryID, operationID: record.operationID, kind: record.kind,
      state: .persistingUnresolved)
    persistenceWrites.insert(repositoryID)
    defer { persistenceWrites.remove(repositoryID) }
    do {
      try await saveUnresolved(updatedRecord)
    } catch {
      activeBindings.removeValue(forKey: repositoryID)
      ownerships[repositoryID] = try GitHubOperationOwnership(
        repositoryID: repositoryID, operationID: record.operationID, kind: record.kind,
        state: .unresolved)
      throw error
    }
    activeBindings.removeValue(forKey: repositoryID)
    unresolved[repositoryID] = updatedRecord
    ownerships[repositoryID] = try GitHubOperationOwnership(
      repositoryID: repositoryID, operationID: record.operationID, kind: record.kind,
      state: .unresolved)
  }

  public func syncDisposition(for repositoryID: GitHubRepositoryID) -> GitHubSyncDisposition {
    guard case .restored = restoreState else { return .startupNotRestored }
    if let state = ownerships[repositoryID]?.state,
      state == .active || state == .persistingUnresolved || state == .deletingUnresolved
    {
      return .refusedActiveMutation
    }
    if let record = unresolved[repositoryID] { return .reconcile(record) }
    return .ordinary
  }

  public func ownership(for repositoryID: GitHubRepositoryID) -> GitHubOperationOwnership? {
    ownerships[repositoryID]
  }

  public func setOwnershipObserver(_ observer: @escaping OwnershipObserver) {
    ownershipObserver = observer
  }

  private func notifyOwnershipChanged(_ repositoryID: GitHubRepositoryID) async {
    await ownershipObserver?(repositoryID)
  }

  public func detachView(repositoryID _: GitHubRepositoryID) {}
}
