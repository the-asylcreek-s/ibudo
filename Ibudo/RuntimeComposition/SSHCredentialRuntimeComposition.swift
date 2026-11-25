import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices

struct SSHCredentialProductionCompositionInstallation {
  let runtime: SSHCredentialRuntimeComposition
  let saveAuthorizationBridge:
    SSHCredentialSaveAuthorizationBridge<SSHProfileEditorCredentialSaveRequest>
  let startupRepairTask: Task<SSHCredentialCoordinationResult, Never>
}
struct SSHCredentialRuntimeComposition: Sendable {
  typealias Save =
    @Sendable (SSHCredentialProfileSaveRequest) async ->
    SSHCredentialCoordinationResult
  typealias SaveWithAuthoritativeProfile =
    @Sendable (SSHCredentialProfileSaveRequest) async ->
    SSHCredentialProfileSaveCoordinationResult
  typealias DeletePurpose =
    @Sendable (
      UUID, SSHProfileRevision, SSHCredentialPurpose
    ) async -> SSHCredentialCoordinationResult
  typealias DeleteProfile =
    @Sendable (
      UUID, SSHProfileRevision
    ) async -> SSHCredentialCoordinationResult
  typealias Cleanup =
    @Sendable (
      SSHCredentialDeletionCleanupWork
    ) async -> SSHCredentialCoordinationResult
  typealias Repair = @Sendable () async -> SSHCredentialCoordinationResult
  typealias ScheduleRepair = @Sendable (@escaping @Sendable () async -> Void) -> Void
  typealias DeleteInvalidProfile =
    @Sendable (
      UUID, SSHInvalidProfileDeletionToken
    ) async -> SSHCredentialCoordinationResult
  typealias LoadConfigured =
    @Sendable (UUID) async throws ->
    [SSHCredentialPurpose: SSHCredentialPresentation]

  private let saveOperation: SaveWithAuthoritativeProfile
  private let deletePurposeOperation: DeletePurpose
  private let deleteProfileOperation: DeleteProfile
  private let cleanupOperation: Cleanup
  private let repairOperation: Repair
  private let scheduleRepairOperation: ScheduleRepair
  private let repairSchedulingState = SSHCredentialRepairSchedulingState()
  private let deleteInvalidProfileOperation: DeleteInvalidProfile
  private let loadConfiguredOperation: LoadConfigured
  private let refreshProfiles: @Sendable () -> Void

  init(
    save: @escaping Save,
    deletePurpose: @escaping DeletePurpose,
    deleteProfile: @escaping DeleteProfile,
    cleanupCommittedDeletion: @escaping Cleanup,
    repairPendingDeletions: @escaping Repair,
    scheduleRepair: @escaping ScheduleRepair = { operation in
      Task { await operation() }
    },
    deleteInvalidProfile: @escaping DeleteInvalidProfile,
    loadConfigured: @escaping LoadConfigured,
    refreshProfiles: @escaping @Sendable () -> Void
  ) {
    self.saveOperation = { request in
      SSHCredentialProfileSaveCoordinationResult(
        coordinationResult: await save(request),
        authoritativeProfile: nil)
    }
    self.deletePurposeOperation = deletePurpose
    self.deleteProfileOperation = deleteProfile
    self.cleanupOperation = cleanupCommittedDeletion
    self.repairOperation = repairPendingDeletions
    self.scheduleRepairOperation = scheduleRepair
    self.deleteInvalidProfileOperation = deleteInvalidProfile
    self.loadConfiguredOperation = loadConfigured
    self.refreshProfiles = refreshProfiles
  }

  init(
    coordinator: SSHCredentialCoordinator,
    scheduleRepair: @escaping ScheduleRepair = { operation in
      Task { await operation() }
    },
    deleteInvalidProfile: @escaping DeleteInvalidProfile,
    loadConfigured: @escaping LoadConfigured,
    refreshProfiles: @escaping @Sendable () -> Void
  ) {
    self.init(
      saveWithAuthoritativeProfile: coordinator.saveWithAuthoritativeProfile,
      deletePurpose: coordinator.deletePurpose,
      deleteProfile: coordinator.deleteProfile,
      cleanupCommittedDeletion: coordinator.cleanupCommittedDeletion,
      repairPendingDeletions: coordinator.repairPendingDeletions,
      scheduleRepair: scheduleRepair,
      deleteInvalidProfile: deleteInvalidProfile,
      loadConfigured: loadConfigured,
      refreshProfiles: refreshProfiles)
  }

  init(
    saveWithAuthoritativeProfile: @escaping SaveWithAuthoritativeProfile,
    deletePurpose: @escaping DeletePurpose,
    deleteProfile: @escaping DeleteProfile,
    cleanupCommittedDeletion: @escaping Cleanup,
    repairPendingDeletions: @escaping Repair,
    scheduleRepair: @escaping ScheduleRepair,
    deleteInvalidProfile: @escaping DeleteInvalidProfile,
    loadConfigured: @escaping LoadConfigured,
    refreshProfiles: @escaping @Sendable () -> Void
  ) {
    saveOperation = saveWithAuthoritativeProfile
    deletePurposeOperation = deletePurpose
    deleteProfileOperation = deleteProfile
    cleanupOperation = cleanupCommittedDeletion
    repairOperation = repairPendingDeletions
    scheduleRepairOperation = scheduleRepair
    deleteInvalidProfileOperation = deleteInvalidProfile
    loadConfiguredOperation = loadConfigured
    self.refreshProfiles = refreshProfiles
  }

  func save(_ request: SSHCredentialProfileSaveRequest) async -> SSHCredentialCoordinationResult {
    await saveWithAuthoritativeProfile(request).coordinationResult
  }

  func saveWithAuthoritativeProfile(
    _ request: SSHCredentialProfileSaveRequest
  ) async -> SSHCredentialProfileSaveCoordinationResult {
    let saveResult = await saveOperation(request)
    applyCommittedMutationEffects(saveResult.coordinationResult)
    return saveResult
  }

  func deletePurpose(
    profileID: UUID,
    expectedRevision: SSHProfileRevision,
    purpose: SSHCredentialPurpose
  ) async -> SSHCredentialCoordinationResult {
    await refreshingCommittedMutation {
      await deletePurposeOperation(profileID, expectedRevision, purpose)
    }
  }

  func deleteProfile(
    profileID: UUID,
    expectedRevision: SSHProfileRevision
  ) async -> SSHCredentialCoordinationResult {
    await refreshingCommittedMutation {
      await deleteProfileOperation(profileID, expectedRevision)
    }
  }

  func cleanupCommittedDeletion(
    _ work: SSHCredentialDeletionCleanupWork
  ) async -> SSHCredentialCoordinationResult {
    await refreshingCommittedMutation { await cleanupOperation(work) }
  }

  func repairPendingDeletions() async -> SSHCredentialCoordinationResult {
    await repairOperation()
  }

  func deleteInvalidProfile(
    profileID: UUID,
    token: SSHInvalidProfileDeletionToken
  ) async -> SSHCredentialCoordinationResult {
    await refreshingCommittedMutation {
      await deleteInvalidProfileOperation(profileID, token)
    }
  }

  func configuredCredentials(
    profileID: UUID
  ) async throws -> [SSHCredentialPurpose: SSHCredentialPresentation] {
    try await loadConfiguredOperation(profileID)
  }

  private func refreshingCommittedMutation(
    _ operation: () async -> SSHCredentialCoordinationResult
  ) async -> SSHCredentialCoordinationResult {
    let result = await operation()
    applyCommittedMutationEffects(result)
    return result
  }

  private func applyCommittedMutationEffects(_ result: SSHCredentialCoordinationResult) {
    if result.profileLinksCommitted { refreshProfiles() }
    if result.cleanupOutcome == .keychainCleanupFailed { schedulePendingRepair() }
  }

  private func schedulePendingRepair() {
    guard repairSchedulingState.begin() else { return }
    scheduleRepairOperation {
      _ = await repairPendingDeletions()
      repairSchedulingState.end()
    }
  }
}

private final class SSHCredentialRepairSchedulingState: @unchecked Sendable {
  private let lock = NSLock()
  private var scheduled = false

  func begin() -> Bool {
    lock.withLock {
      guard !scheduled else { return false }
      scheduled = true
      return true
    }
  }

  func end() {
    lock.withLock { scheduled = false }
  }
}
