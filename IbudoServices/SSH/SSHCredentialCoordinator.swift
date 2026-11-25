import Foundation
import IbudoCore

public enum SSHCredentialProfileOperationKind: String, Sendable, Equatable {
  case create
  case update
}

public enum SSHCredentialProfileOperation: Sendable, Equatable {
  case create(SSHProfileEditableDraft)
  case update(profileID: UUID, expectedRevision: SSHProfileRevision, draft: SSHProfileEditableDraft)

  public var kind: SSHCredentialProfileOperationKind {
    switch self {
    case .create: .create
    case .update: .update
    }
  }
}

public enum SSHCredentialProfileSaveRequestError: String, Error, Sendable, Equatable {
  case administratorMutationRequired = "administrator_mutation_required"
}

public struct SSHCredentialProfileSaveRequest: Sendable, Equatable {
  public let operation: SSHCredentialProfileOperation
  public let credentials: SSHCredentialCoordinationRequest
  public let administratorUsesLogin: Bool

  public init(
    operation: SSHCredentialProfileOperation,
    credentials: SSHCredentialCoordinationRequest,
    administratorUsesLogin: Bool = false
  ) throws {
    if administratorUsesLogin,
      !credentials.mutations.contains(where: { $0.purpose == .administratorPassword })
    {
      throw SSHCredentialProfileSaveRequestError.administratorMutationRequired
    }
    self.operation = operation
    self.credentials = credentials
    self.administratorUsesLogin = administratorUsesLogin
  }
}

public struct SSHCredentialLinkedState: Sendable, Equatable {
  public let purpose: SSHCredentialPurpose
  public let reference: SSHCredentialReference

  public init(purpose: SSHCredentialPurpose, reference: SSHCredentialReference) {
    self.purpose = purpose
    self.reference = reference
  }
}

public enum SSHCredentialPreflightOutcome: Sendable, Equatable {
  case available(revision: SSHProfileRevision, references: [SSHCredentialLinkedState])
  case stale
  case missing
  case unavailable
}

public struct SSHCredentialLinkMutation: Sendable, Equatable {
  public let purpose: SSHCredentialPurpose
  public let credentialID: SSHCredentialID

  public init(purpose: SSHCredentialPurpose, credentialID: SSHCredentialID) {
    self.purpose = purpose
    self.credentialID = credentialID
  }
}

public enum SSHCredentialStorageMutationOutcome: Sendable, Equatable {
  case committed(profile: SSHProfile?, cleanupWork: SSHCredentialDeletionCleanupWork)
  case stale
  case missing
  case unavailable
  case failed
}

public enum SSHCredentialCleanupDisposition: Sendable, Equatable {
  case deleteItem
  case preserveReferencedItem
  case missing
}

public struct SSHCredentialPendingDeletionCursor: Sendable, Equatable {
  public let createdAt: TimeInterval
  public let credentialID: SSHCredentialID

  public init(createdAt: TimeInterval, credentialID: SSHCredentialID) {
    self.createdAt = createdAt
    self.credentialID = credentialID
  }
}

public struct SSHCredentialPendingDeletionPage: Sendable, Equatable {
  public let work: SSHCredentialDeletionCleanupWork
  public let nextCursor: SSHCredentialPendingDeletionCursor?

  public init(
    work: SSHCredentialDeletionCleanupWork,
    nextCursor: SSHCredentialPendingDeletionCursor?
  ) {
    self.work = work
    self.nextCursor = nextCursor
  }
}

public struct SSHCredentialCoordinatorStorage: Sendable {
  public var preflight: @Sendable (UUID, SSHProfileRevision) async throws -> SSHCredentialPreflightOutcome
  public var recordPendingDeletion: @Sendable (SSHCredentialID) async throws -> Void
  public var commit:
    @Sendable (
      SSHCredentialProfileOperation, [SSHCredentialLinkMutation]
    ) async throws -> SSHCredentialStorageMutationOutcome
  public var advanceUpdatedAt: @Sendable (SSHCredentialID) async throws -> Void
  public var pendingDeletionDrainUpperBound:
    @Sendable () async throws -> SSHCredentialPendingDeletionCursor?
  public var pendingDeletionWork:
    @Sendable (
      SSHCredentialPendingDeletionCursor?, SSHCredentialPendingDeletionCursor
    ) async throws -> SSHCredentialPendingDeletionPage
  public var prepareCleanup: @Sendable (SSHCredentialID) async throws -> SSHCredentialCleanupDisposition
  public var completeCleanup: @Sendable (SSHCredentialID) async throws -> Void
  public var discardPendingDeletion: @Sendable (SSHCredentialID) async throws -> Void
  public var unlink:
    @Sendable (
      UUID, SSHProfileRevision, SSHCredentialPurpose
    ) async throws -> SSHCredentialStorageMutationOutcome
  public var deleteProfile:
    @Sendable (
      UUID, SSHProfileRevision
    ) async throws -> SSHCredentialStorageMutationOutcome

  public init(
    preflight:
      @escaping @Sendable (UUID, SSHProfileRevision) async throws -> SSHCredentialPreflightOutcome,
    recordPendingDeletion: @escaping @Sendable (SSHCredentialID) async throws -> Void,
    commit:
      @escaping @Sendable (
        SSHCredentialProfileOperation, [SSHCredentialLinkMutation]
      ) async throws -> SSHCredentialStorageMutationOutcome,
    advanceUpdatedAt: @escaping @Sendable (SSHCredentialID) async throws -> Void,
    pendingDeletionDrainUpperBound:
      @escaping @Sendable () async throws -> SSHCredentialPendingDeletionCursor?,
    pendingDeletionWork:
      @escaping @Sendable (
        SSHCredentialPendingDeletionCursor?, SSHCredentialPendingDeletionCursor
      ) async throws -> SSHCredentialPendingDeletionPage,
    prepareCleanup: @escaping @Sendable (SSHCredentialID) async throws -> SSHCredentialCleanupDisposition,
    completeCleanup: @escaping @Sendable (SSHCredentialID) async throws -> Void,
    discardPendingDeletion: @escaping @Sendable (SSHCredentialID) async throws -> Void,
    unlink:
      @escaping @Sendable (
        UUID, SSHProfileRevision, SSHCredentialPurpose
      ) async throws -> SSHCredentialStorageMutationOutcome,
    deleteProfile:
      @escaping @Sendable (
        UUID, SSHProfileRevision
      ) async throws -> SSHCredentialStorageMutationOutcome
  ) {
    self.preflight = preflight
    self.recordPendingDeletion = recordPendingDeletion
    self.commit = commit
    self.advanceUpdatedAt = advanceUpdatedAt
    self.pendingDeletionDrainUpperBound = pendingDeletionDrainUpperBound
    self.pendingDeletionWork = pendingDeletionWork
    self.prepareCleanup = prepareCleanup
    self.completeCleanup = completeCleanup
    self.discardPendingDeletion = discardPendingDeletion
    self.unlink = unlink
    self.deleteProfile = deleteProfile
  }
}

public struct SSHCredentialCoordinatorKeychain: Sendable {
  public var add: @Sendable (SSHCredentialID, Data) -> Result<Void, SSHCredentialKeychainError>
  public var replace: @Sendable (SSHCredentialID, Data) -> Result<Void, SSHCredentialKeychainError>
  public var delete: @Sendable (SSHCredentialID) -> Result<Void, SSHCredentialKeychainError>

  public init(
    add: @escaping @Sendable (SSHCredentialID, Data) -> Result<Void, SSHCredentialKeychainError>,
    replace:
      @escaping @Sendable (SSHCredentialID, Data) -> Result<Void, SSHCredentialKeychainError>,
    delete: @escaping @Sendable (SSHCredentialID) -> Result<Void, SSHCredentialKeychainError>
  ) {
    self.add = add
    self.replace = replace
    self.delete = delete
  }
}

public struct SSHCredentialSecurityScheduler: Sendable {
  public var run:
    @Sendable (
      @escaping @Sendable () -> Result<Void, SSHCredentialKeychainError>
    ) async -> Result<Void, SSHCredentialKeychainError>

  public init(
    run:
      @escaping @Sendable (
        @escaping @Sendable () -> Result<Void, SSHCredentialKeychainError>
      ) async -> Result<Void, SSHCredentialKeychainError>
  ) {
    self.run = run
  }

  public static let immediate = Self(run: { operation in operation() })

  public static let live = Self(run: { operation in
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(returning: operation())
      }
    }
  })
}

private struct SSHCredentialSaveMutationContext {
  let references: [SSHCredentialPurpose: SSHCredentialID]
  let separatingAdministrator: Bool
}

private struct SSHCredentialSaveMutationState {
  var links: [SSHCredentialPurpose: SSHCredentialID]
  var outcomes: [SSHCredentialPurpose: SSHCredentialOutcome] = [:]
  var newClaims: [SSHCredentialID] = []
  var commitDependentPurposes: Set<SSHCredentialPurpose> = []
  var cleanupCount = 0
  var cleanupFailed = false
}

private struct SSHCredentialCleanupResult {
  var outcome: SSHCredentialOutcome = .saved
  var purposeOutcome: SSHCredentialOutcome = .saved

  mutating func recordFailure(_ failure: SSHCredentialOutcome) {
    outcome = .keychainCleanupFailed
    if purposeOutcome == .saved { purposeOutcome = failure }
  }
}

public struct SSHCredentialProfileSaveCoordinationResult: Sendable, Equatable {
  public let coordinationResult: SSHCredentialCoordinationResult
  public let authoritativeProfile: SSHProfile?

  public init(
    coordinationResult: SSHCredentialCoordinationResult,
    authoritativeProfile: SSHProfile?
  ) {
    self.coordinationResult = coordinationResult
    self.authoritativeProfile = authoritativeProfile
  }
}

public actor SSHCredentialCoordinator {
  private let storage: SSHCredentialCoordinatorStorage
  private let keychain: SSHCredentialCoordinatorKeychain
  private let makeID: @Sendable () -> SSHCredentialID
  private let clock: @Sendable () -> Date
  private let scheduler: SSHCredentialSecurityScheduler
  private let diagnostics: SSHCredentialDiagnostics
  private var operationInProgress = false
  private var operationWaiters: [CheckedContinuation<Void, Never>] = []

  public init(
    storage: SSHCredentialCoordinatorStorage,
    keychain: SSHCredentialCoordinatorKeychain,
    id: @escaping @Sendable () -> SSHCredentialID = { SSHCredentialID(UUID()) },
    clock: @escaping @Sendable () -> Date = { Date() },
    scheduler: SSHCredentialSecurityScheduler = .live,
    diagnostics: @escaping SSHCredentialDiagnostics.Sink = { _ in }
  ) {
    self.storage = storage
    self.keychain = keychain
    self.makeID = id
    self.clock = clock
    self.scheduler = scheduler
    self.diagnostics = SSHCredentialDiagnostics(sink: diagnostics)
  }

  public func save(
    _ request: SSHCredentialProfileSaveRequest
  ) async -> SSHCredentialCoordinationResult {
    await saveWithAuthoritativeProfile(request).coordinationResult
  }

  public func saveWithAuthoritativeProfile(
    _ request: SSHCredentialProfileSaveRequest
  ) async -> SSHCredentialProfileSaveCoordinationResult {
    await beginOperation()
    defer { endOperation() }
    let startedAt = clock()
    let touched = request.credentials.mutations.map(\.purpose)
    var references: [SSHCredentialPurpose: SSHCredentialID] = [:]
    if case .update(let profileID, let expectedRevision, _) = request.operation {
      do {
        switch try await storage.preflight(profileID, expectedRevision) {
        case .available(let revision, let linked) where revision == expectedRevision:
          references = Dictionary(
            uniqueKeysWithValues: linked.map { ($0.purpose, $0.reference.id) })
        case .stale, .available:
          return saveResult(
            finish(
              operation: .save, startedAt: startedAt,
              result: result(.staleProfile, false, touched, all: .staleProfile)))
        case .missing, .unavailable:
          return saveResult(
            finish(
              operation: .save, startedAt: startedAt,
              result: result(.failed, false, touched, all: .failed)))
        }
      } catch {
        return saveResult(
          finish(
            operation: .save, startedAt: startedAt,
            result: result(.failed, false, touched, all: .failed)))
      }
    }

    if mustSupplyIndependentAdministrator(request, references: references) {
      return saveResult(
        finish(
          operation: .save, startedAt: startedAt,
          result: result(.failed, false, touched, all: .failed)))
    }

    var state = SSHCredentialSaveMutationState(links: references)
    let context = SSHCredentialSaveMutationContext(
      references: references,
      separatingAdministrator: !request.administratorUsesLogin
        && references[.loginPassword] != nil
        && references[.loginPassword] == references[.administratorPassword])
    for mutation in ordered(request.credentials.mutations) {
      await apply(mutation, context: context, state: &state)
    }
    applyAdministratorReuse(request, state: &state)

    let commitOutcome: SSHCredentialStorageMutationOutcome
    do {
      commitOutcome = try await storage.commit(
        request.operation,
        orderedLinks(state.links))
    } catch {
      return saveResult(
        await failedCommit(
          startedAt: startedAt, touched: touched, outcomes: state.outcomes,
          claims: state.newClaims, commitDependentPurposes: state.commitDependentPurposes))
    }

    switch commitOutcome {
    case .committed(let profile, let cleanupWork):
      let committedCleanup = await cleanup(cleanupWork).outcome
      let cleanup: SSHCredentialOutcome =
        state.cleanupFailed || committedCleanup == .keychainCleanupFailed
        ? .keychainCleanupFailed : .saved
      let aggregate =
        cleanup == .keychainCleanupFailed
        ? .keychainCleanupFailed : aggregate(state.outcomes)
      return saveResult(
        finish(
          operation: .save, startedAt: startedAt,
          cleanupCount: state.cleanupCount + cleanupWork.credentialIDs.count,
          result: makeResult(
            aggregate, true, cleanup: cleanup, touched: touched, outcomes: state.outcomes)),
        profile: profile)
    case .stale:
      return saveResult(
        await failedCommit(
          startedAt: startedAt, touched: touched, outcomes: state.outcomes,
          claims: state.newClaims,
          commitDependentPurposes: state.commitDependentPurposes,
          failure: .staleProfile))
    case .missing, .unavailable, .failed:
      return saveResult(
        await failedCommit(
          startedAt: startedAt, touched: touched, outcomes: state.outcomes,
          claims: state.newClaims, commitDependentPurposes: state.commitDependentPurposes))
    }
  }

  private func saveResult(
    _ coordinationResult: SSHCredentialCoordinationResult,
    profile: SSHProfile? = nil
  ) -> SSHCredentialProfileSaveCoordinationResult {
    SSHCredentialProfileSaveCoordinationResult(
      coordinationResult: coordinationResult,
      authoritativeProfile: profile)
  }

  public func deletePurpose(
    profileID: UUID,
    expectedRevision: SSHProfileRevision,
    purpose: SSHCredentialPurpose
  ) async -> SSHCredentialCoordinationResult {
    await beginOperation()
    defer { endOperation() }
    let startedAt = clock()
    return await committedDeletion(
      operation: .deletePurpose, startedAt: startedAt, touched: [purpose]
    ) {
      try await storage.unlink(profileID, expectedRevision, purpose)
    }
  }

  public func deleteProfile(
    profileID: UUID,
    expectedRevision: SSHProfileRevision
  ) async -> SSHCredentialCoordinationResult {
    await beginOperation()
    defer { endOperation() }
    let startedAt = clock()
    return await committedDeletion(
      operation: .deleteProfile, startedAt: startedAt, touched: []
    ) {
      try await storage.deleteProfile(profileID, expectedRevision)
    }
  }

  public func cleanupCommittedDeletion(
    _ work: SSHCredentialDeletionCleanupWork
  ) async -> SSHCredentialCoordinationResult {
    await beginOperation()
    defer { endOperation() }
    let startedAt = clock()
    let cleanupOutcome = await cleanup(work).outcome
    return finish(
      operation: .deleteProfile, startedAt: startedAt, cleanupCount: work.credentialIDs.count,
      result: makeResult(
        cleanupOutcome, true, cleanup: cleanupOutcome, touched: [], outcomes: [:]))
  }

  public func repairPendingDeletions() async -> SSHCredentialCoordinationResult {
    await beginOperation()
    defer { endOperation() }
    let startedAt = clock()
    do {
      guard let upperBound = try await storage.pendingDeletionDrainUpperBound() else {
        return finish(
          operation: .repairPendingDeletions, startedAt: startedAt,
          result: makeResult(.saved, false, cleanup: .saved, touched: [], outcomes: [:]))
      }
      var cursor: SSHCredentialPendingDeletionCursor?
      var cleanupOutcome = SSHCredentialOutcome.saved
      var cleanupCount = 0
      repeat {
        let page = try await storage.pendingDeletionWork(cursor, upperBound)
        guard !page.work.credentialIDs.isEmpty, let nextCursor = page.nextCursor else { break }
        let pageResult = await cleanup(page.work)
        cleanupCount += page.work.credentialIDs.count
        if pageResult.outcome == .keychainCleanupFailed {
          cleanupOutcome = .keychainCleanupFailed
        }
        cursor = nextCursor
      } while cursor != upperBound
      return finish(
        operation: .repairPendingDeletions, startedAt: startedAt,
        cleanupCount: cleanupCount,
        result: makeResult(
          cleanupOutcome, false, cleanup: cleanupOutcome, touched: [], outcomes: [:]))
    } catch {
      return finish(
        operation: .repairPendingDeletions, startedAt: startedAt,
        result: makeResult(.failed, false, touched: [], outcomes: [:]))
    }
  }

  private func apply(
    _ mutation: SSHCredentialFormMutation,
    context: SSHCredentialSaveMutationContext,
    state: inout SSHCredentialSaveMutationState
  ) async {
    if context.separatingAdministrator && mutation.purpose == .administratorPassword {
      guard let secret = mutation.secret else {
        state.outcomes[mutation.purpose] = .failed
        return
      }
      await addBrandNew(purpose: mutation.purpose, secret: secret, state: &state)
      return
    }
    switch mutation.changeIntent {
    case .preserve:
      state.outcomes[mutation.purpose] =
        context.references[mutation.purpose] == nil ? .failed : .preserved
    case .remove:
      state.links[mutation.purpose] = nil
      if context.references[mutation.purpose] == nil {
        state.outcomes[mutation.purpose] = .itemMissing
      } else {
        state.outcomes[mutation.purpose] = .saved
        state.commitDependentPurposes.insert(mutation.purpose)
      }
    case .create:
      guard context.references[mutation.purpose] == nil, let secret = mutation.secret else {
        state.outcomes[mutation.purpose] = .failed
        return
      }
      await addBrandNew(purpose: mutation.purpose, secret: secret, state: &state)
    case .replace:
      guard let id = context.references[mutation.purpose], let secret = mutation.secret else {
        state.outcomes[mutation.purpose] = .itemMissing
        return
      }
      var keychainResult = await scheduler.run { [keychain] in
        keychain.replace(id, Data(secret.value.utf8))
      }
      if case .failure(.itemMissing) = keychainResult {
        keychainResult = await scheduler.run { [keychain] in
          keychain.add(id, Data(secret.value.utf8))
        }
      }
      switch keychainResult {
      case .success:
        do {
          try await storage.advanceUpdatedAt(id)
          state.outcomes[mutation.purpose] = .saved
        } catch {
          state.outcomes[mutation.purpose] = .profileSaveFailed
        }
      case .failure(let error):
        state.outcomes[mutation.purpose] = outcome(error)
      }
    }
  }

  private func addBrandNew(
    purpose: SSHCredentialPurpose,
    secret: SSHCredentialSecret,
    state: inout SSHCredentialSaveMutationState
  ) async {
    let id = makeID()
    do {
      try await storage.recordPendingDeletion(id)
      state.newClaims.append(id)
    } catch {
      state.outcomes[purpose] = .profileSaveFailed
      return
    }
    let keychainResult = await scheduler.run { [keychain] in
      keychain.add(id, Data(secret.value.utf8))
    }
    switch keychainResult {
    case .success:
      state.links[purpose] = id
      state.outcomes[purpose] = .saved
      state.commitDependentPurposes.insert(purpose)
    case .failure(.duplicateItem):
      do {
        try await storage.discardPendingDeletion(id)
        state.newClaims.removeAll { $0 == id }
        state.outcomes[purpose] = .failed
      } catch {
        state.outcomes[purpose] = .profileSaveFailed
        state.cleanupFailed = true
      }
    case .failure(let error):
      state.outcomes[purpose] = outcome(error)
      do {
        state.cleanupCount += 1
        if await cleanup(try SSHCredentialDeletionCleanupWork(credentialIDs: [id])).outcome
          == .keychainCleanupFailed
        {
          state.cleanupFailed = true
        }
      } catch {
        state.outcomes[purpose] = .failed
        state.cleanupFailed = true
      }
    }
  }

}

extension SSHCredentialCoordinator {

  private func beginOperation() async {
    guard operationInProgress else {
      operationInProgress = true
      return
    }
    await withCheckedContinuation { operationWaiters.append($0) }
  }

  private func endOperation() {
    guard !operationWaiters.isEmpty else {
      operationInProgress = false
      return
    }
    operationWaiters.removeFirst().resume()
  }

  private func failedCommit(
    startedAt: Date,
    touched: [SSHCredentialPurpose],
    outcomes: [SSHCredentialPurpose: SSHCredentialOutcome],
    claims: [SSHCredentialID],
    commitDependentPurposes: Set<SSHCredentialPurpose>,
    failure: SSHCredentialOutcome = .profileSaveFailed
  ) async -> SSHCredentialCoordinationResult {
    let uniqueClaims = Set(claims).sorted { $0.rawValue.uuidString < $1.rawValue.uuidString }
    let work: SSHCredentialDeletionCleanupWork
    do {
      work = try SSHCredentialDeletionCleanupWork(credentialIDs: uniqueClaims)
    } catch {
      return finish(
        operation: .save, startedAt: startedAt,
        result: result(.failed, false, touched, all: .failed))
    }
    let cleanupOutcome = await cleanup(work).outcome
    var truthfulOutcomes = outcomes
    for purpose in commitDependentPurposes where truthfulOutcomes[purpose] == .saved {
      truthfulOutcomes[purpose] = failure
    }
    return finish(
      operation: .save, startedAt: startedAt, cleanupCount: work.credentialIDs.count,
      result: makeResult(
        failure, false, cleanup: cleanupOutcome, touched: touched, outcomes: truthfulOutcomes))
  }

  private func committedDeletion(
    operation: SSHCredentialDiagnosticOperation,
    startedAt: Date,
    touched: [SSHCredentialPurpose],
    mutation: () async throws -> SSHCredentialStorageMutationOutcome
  ) async -> SSHCredentialCoordinationResult {
    do {
      switch try await mutation() {
      case .committed(_, let work):
        let cleanupResult = await cleanup(work)
        let purposeOutcome = touched.isEmpty ? cleanupResult.outcome : cleanupResult.purposeOutcome
        return finish(
          operation: operation, startedAt: startedAt, cleanupCount: work.credentialIDs.count,
          result: result(
            cleanupResult.outcome, true, touched, all: purposeOutcome,
            cleanup: cleanupResult.outcome))
      case .stale:
        return finish(
          operation: operation, startedAt: startedAt,
          result: result(.staleProfile, false, touched, all: .staleProfile))
      case .missing, .unavailable, .failed:
        return finish(
          operation: operation, startedAt: startedAt,
          result: result(.failed, false, touched, all: .failed))
      }
    } catch {
      return finish(
        operation: operation, startedAt: startedAt,
        result: result(.failed, false, touched, all: .failed))
    }
  }

  private func cleanup(_ work: SSHCredentialDeletionCleanupWork) async -> SSHCredentialCleanupResult {
    var result = SSHCredentialCleanupResult()
    for id in work.credentialIDs {
      do {
        switch try await storage.prepareCleanup(id) {
        case .preserveReferencedItem, .missing:
          continue
        case .deleteItem:
          let deletion = await scheduler.run { [keychain] in keychain.delete(id) }
          switch deletion {
          case .success, .failure(.itemMissing):
            try await storage.completeCleanup(id)
          case .failure(let error):
            result.recordFailure(outcome(error))
          }
        }
      } catch {
        result.recordFailure(.failed)
      }
    }
    return result
  }

  private func mustSupplyIndependentAdministrator(
    _ request: SSHCredentialProfileSaveRequest,
    references: [SSHCredentialPurpose: SSHCredentialID]
  ) -> Bool {
    guard !request.administratorUsesLogin,
      references[.loginPassword] != nil,
      references[.loginPassword] == references[.administratorPassword]
    else { return false }
    return !request.credentials.mutations.contains {
      $0.purpose == .administratorPassword
        && ($0.changeIntent == .create || $0.changeIntent == .replace)
    }
  }

  private func applyAdministratorReuse(
    _ request: SSHCredentialProfileSaveRequest,
    state: inout SSHCredentialSaveMutationState
  ) {
    guard request.administratorUsesLogin else { return }
    guard let loginID = state.links[.loginPassword] else {
      state.outcomes[.administratorPassword] = .failed
      return
    }
    let changed = state.links[.administratorPassword] != loginID
    state.links[.administratorPassword] = loginID
    state.outcomes[.administratorPassword] = changed ? .saved : .preserved
    if changed { state.commitDependentPurposes.insert(.administratorPassword) }
  }

  private func aggregate(
    _ outcomes: [SSHCredentialPurpose: SSHCredentialOutcome]
  ) -> SSHCredentialOutcome {
    for purpose in SSHCredentialPurpose.allCases {
      if let value = outcomes[purpose], ![.saved, .preserved].contains(value) { return value }
    }
    return outcomes.values.contains(.saved) ? .saved : .preserved
  }

  private func outcome(_ error: SSHCredentialKeychainError) -> SSHCredentialOutcome {
    switch error {
    case .cancelled: .cancelled
    case .authenticationDenied: .authenticationDenied
    case .lockedOrUnavailable: .keychainLocked
    case .itemMissing: .itemMissing
    case .duplicateItem, .failed: .failed
    }
  }

  private func ordered(
    _ mutations: [SSHCredentialFormMutation]
  ) -> [SSHCredentialFormMutation] {
    mutations.sorted { order($0.purpose) < order($1.purpose) }
  }

  private func orderedLinks(
    _ links: [SSHCredentialPurpose: SSHCredentialID]
  ) -> [SSHCredentialLinkMutation] {
    SSHCredentialPurpose.allCases.compactMap { purpose in
      links[purpose].map { SSHCredentialLinkMutation(purpose: purpose, credentialID: $0) }
    }
  }

  private func order(_ purpose: SSHCredentialPurpose) -> Int {
    SSHCredentialPurpose.allCases.firstIndex(of: purpose) ?? Int.max
  }

  private func result(
    _ outcome: SSHCredentialOutcome,
    _ committed: Bool,
    _ touched: [SSHCredentialPurpose],
    all purposeOutcome: SSHCredentialOutcome,
    cleanup: SSHCredentialOutcome? = nil
  ) -> SSHCredentialCoordinationResult {
    makeResult(
      outcome, committed, cleanup: cleanup, touched: touched,
      outcomes: Dictionary(uniqueKeysWithValues: touched.map { ($0, purposeOutcome) }))
  }

  private func makeResult(
    _ outcome: SSHCredentialOutcome,
    _ committed: Bool,
    cleanup: SSHCredentialOutcome? = nil,
    touched: [SSHCredentialPurpose],
    outcomes: [SSHCredentialPurpose: SSHCredentialOutcome]
  ) -> SSHCredentialCoordinationResult {
    do {
      return try SSHCredentialCoordinationResult(
        outcome: outcome,
        profileLinksCommitted: committed,
        cleanupOutcome: cleanup,
        touchedPurposes: touched,
        purposeOutcomes: touched.map {
          SSHCredentialPurposeOutcome(purpose: $0, outcome: outcomes[$0] ?? .failed)
        })
    } catch {
      preconditionFailure("Coordinator produced an invalid bounded result")
    }
  }

  private func finish(
    operation: SSHCredentialDiagnosticOperation,
    startedAt: Date,
    cleanupCount: Int = 0,
    result: SSHCredentialCoordinationResult
  ) -> SSHCredentialCoordinationResult {
    diagnostics.record(
      operation: operation, result: result, startedAt: startedAt,
      finishedAt: clock(), cleanupCount: cleanupCount)
    return result
  }
}
