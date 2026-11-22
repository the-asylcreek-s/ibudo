import Foundation
import GRDB
import IbudoAppShell
import IbudoCommands
import IbudoCore
import Security
import XCTest

@testable import IbudoServices
@testable import IbudoStorage

final class SSHCredentialRuntimeCompositionTests: XCTestCase {
  func testLiveRestartRepairDrainsEveryInitialPageOnceAndRetainsOnlyFailedClaim()
    async throws
  {
    let database = try migratedTemporaryDatabase()
    let credentialStore = SSHCredentialStore(database: database)
    let referencedID = credentialID(1)
    let failedID = credentialID(2)
    let succeedingIDs = (3...6).map(credentialID)
    let allIDs = [referencedID, failedID] + succeedingIDs
    let profile = try makeProfile(id: UUID(), name: "Referenced pending credential")
    try SSHProfileStore(database: database).insert(profile: profile)
    try await database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO ssh_credentials VALUES (?, 1, 1)",
        arguments: [referencedID.rawValue.uuidString])
      try db.execute(
        sql: """
          INSERT INTO ssh_profile_credential_links (profile_id, purpose, credential_id)
          VALUES (?, ?, ?)
          """,
        arguments: [
          profile.id.uuidString,
          SSHCredentialPurpose.loginPassword.rawValue,
          referencedID.rawValue.uuidString,
        ])
      for (index, id) in allIDs.enumerated() {
        try db.execute(
          sql: "INSERT INTO ssh_credential_pending_deletions VALUES (?, ?)",
          arguments: [id.rawValue.uuidString, Double(index + 1)])
      }
    }
    let security = RecordingSSHCredentialSecurityClient(
      deletionStatuses: [failedID: errSecInteractionNotAllowed])
    let composition = SSHCredentialRuntimeComposition.live(
      database: database,
      keychainStore: keychainStore(security),
      refreshProfiles: {})

    let result = await composition.repairPendingDeletions()

    XCTAssertEqual(result.outcome, .keychainCleanupFailed)
    XCTAssertFalse(result.profileLinksCommitted)
    XCTAssertEqual(result.cleanupOutcome, .keychainCleanupFailed)
    let activity = try XCTUnwrap(ActivityEventStore(database: database).recent(limit: 10).first {
      $0.draft.eventType == "ssh.profile.credential_repair"
    })
    XCTAssertEqual(activity.draft.status, .failed)
    XCTAssertEqual(activity.draft.diagnosticCode, "ssh_profile_credential_repair_keychain_cleanup_failed")
    XCTAssertEqual(security.deletedIDs, [failedID] + succeedingIDs)
    XCTAssertEqual(security.deletedIDs.filter { $0 == failedID }.count, 1)
    XCTAssertEqual(try pendingDeletionIDs(database), [failedID])
    XCTAssertEqual(try credentialStore.referenceCount(credentialID: referencedID), 1)
    XCTAssertEqual(security.unexpectedOperationCount, 0)
  }

  func testLiveInvalidProfileDeletionCleansSafeExactIDsAndRefreshesOnceOnFailure()
    async throws
  {
    let database = try migratedTemporaryDatabase()
    let profileStore = SSHProfileStore(database: database)
    let credentialStore = SSHCredentialStore(database: database)
    let deletedID = credentialID(11)
    let failedID = credentialID(12)
    let sharedID = credentialID(13)
    let invalidProfile = try makeProfile(id: UUID(), name: "Invalid after seeding")
    let sharingProfile = try makeProfile(id: UUID(), name: "Shared credential owner")
    try profileStore.insert(profile: invalidProfile)
    try profileStore.insert(profile: sharingProfile)
    try seedInvalidTypedCredentialProfile(
      invalidProfile: invalidProfile,
      sharingProfile: sharingProfile,
      credentialIDs: [deletedID, failedID, sharedID],
      database: database)
    let token = try invalidDeletionToken(
      try profileStore.invalidDeletionToken(id: invalidProfile.id))
    let security = RecordingSSHCredentialSecurityClient(
      deletionStatuses: [failedID: errSecInteractionNotAllowed])
    let refreshes = Counter()
    let repairScheduler = RepairScheduler()
    let composition = SSHCredentialRuntimeComposition.live(
      database: database,
      keychainStore: keychainStore(security),
      refreshProfiles: { refreshes.increment() },
      scheduleRepair: repairScheduler.schedule)

    let result = await composition.deleteInvalidProfile(
      profileID: invalidProfile.id,
      token: token)

    XCTAssertEqual(result.outcome, .keychainCleanupFailed)
    XCTAssertTrue(result.profileLinksCommitted)
    XCTAssertEqual(result.cleanupOutcome, .keychainCleanupFailed)
    let activity = try XCTUnwrap(ActivityEventStore(database: database).recent(limit: 10).first {
      $0.draft.eventType == "ssh.profile.deleteInvalid"
    })
    XCTAssertEqual(activity.draft.status, .succeeded)
    XCTAssertEqual(activity.draft.severity, .warning)
    XCTAssertTrue(activity.draft.summary.contains("Credential cleanup needs attention"))
    XCTAssertEqual(activity.draft.metadata["display_name"], .string("Invalid profile \(invalidProfile.id.uuidString.prefix(8))"))
    XCTAssertTrue(activity.draft.message?.contains("profile change was saved") == true)
    XCTAssertEqual(refreshes.value, 1)
    XCTAssertEqual(repairScheduler.count, 1)
    XCTAssertEqual(Set(security.deletedIDs), [deletedID, failedID])
    XCTAssertEqual(security.deletedIDs.count, 2)
    XCTAssertFalse(security.deletedIDs.contains(sharedID))
    XCTAssertNil(try profileStore.profile(id: invalidProfile.id))
    XCTAssertNotNil(try profileStore.profile(id: sharingProfile.id))
    XCTAssertEqual(try credentialStore.referenceCount(credentialID: sharedID), 1)
    XCTAssertEqual(try pendingDeletionIDs(database), [failedID])
    XCTAssertEqual(security.unexpectedOperationCount, 0)
  }

  func testLiveCredentialSaveRecordsCreateAndUpdateWithoutSecretPayloads() async throws {
    let database = try migratedTemporaryDatabase()
    let security = RecordingSSHCredentialSecurityClient(deletionStatuses: [:])
    let composition = SSHCredentialRuntimeComposition.live(
      database: database, keychainStore: keychainStore(security), refreshProfiles: {})
    let draft = try SSHProfileEditableDraft(displayName: "Activity fixture", address: "fixture.invalid")
    let credentials = try SSHCredentialCoordinationRequest(mutations: [])
    let created = await composition.saveWithAuthoritativeProfile(
      try SSHCredentialProfileSaveRequest(operation: .create(draft), credentials: credentials))
    let profile = try XCTUnwrap(created.authoritativeProfile)
    let updated = await composition.saveWithAuthoritativeProfile(
      try SSHCredentialProfileSaveRequest(operation: .update(profileID: profile.id,
        expectedRevision: SSHProfileRevision(profile.profileRevision), draft: draft),
        credentials: credentials))
    XCTAssertTrue(updated.coordinationResult.profileLinksCommitted)
    let events = try ActivityEventStore(database: database).recent(limit: 10)
    XCTAssertEqual(Set(events.map { $0.draft.eventType }), ["ssh.profile.create", "ssh.profile.update"])
    for event in events {
      XCTAssertEqual(event.draft.status, .succeeded)
      XCTAssertEqual(event.draft.context.hostAlias, "Activity fixture")
      XCTAssertFalse(String(describing: event.draft).contains("fixture.invalid"))
    }
    XCTAssertEqual(security.unexpectedOperationCount, 0)
  }

  func testLiveSaveRetainsCommittedProfileAndReportsFailedCredentialChange() async throws {
    let database = try migratedTemporaryDatabase()
    let security = RecordingSSHCredentialSecurityClient(deletionStatuses: [:])
    let composition = SSHCredentialRuntimeComposition.live(
      database: database, keychainStore: keychainStore(security), refreshProfiles: {})
    let draft = try SSHProfileEditableDraft(displayName: "Partial save", address: "fixture.invalid")
    let credentials = try SSHCredentialCoordinationRequest(mutations: [
      SSHCredentialFormMutation(purpose: .loginPassword, changeIntent: .create,
        secret: SSHCredentialSecret(validating: "credential-sentinel"))])
    // This fake Security client rejects adds; it never contacts the real Keychain.
    let result = await composition.saveWithAuthoritativeProfile(
      try SSHCredentialProfileSaveRequest(operation: .create(draft), credentials: credentials))
    XCTAssertTrue(result.coordinationResult.profileLinksCommitted)
    let activity = try XCTUnwrap(ActivityEventStore(database: database).recent(limit: 1).first)
    XCTAssertEqual(activity.draft.status, .succeeded)
    XCTAssertEqual(activity.draft.severity, .warning)
    XCTAssertEqual(activity.draft.attentionState, .unread)
    XCTAssertTrue(activity.draft.summary.contains("Some credential changes were not applied"))
    XCTAssertNotNil(activity.draft.diagnosticCode)
    XCTAssertFalse(String(describing: activity.draft).contains("credential-sentinel"))
  }

  func testCommittedMutationRefreshesExactlyOnceEvenWhenCleanupFails() async throws {
    let refreshes = Counter()
    let result = try SSHCredentialCoordinationResult(
      outcome: .keychainCleanupFailed,
      profileLinksCommitted: true,
      cleanupOutcome: .keychainCleanupFailed,
      touchedPurposes: [.loginPassword],
      purposeOutcomes: [
        SSHCredentialPurposeOutcome(
          purpose: .loginPassword,
          outcome: .keychainCleanupFailed)
      ])
    let composition = SSHCredentialRuntimeComposition(
      save: { _ in result },
      deletePurpose: { _, _, _ in result },
      deleteProfile: { _, _ in result },
      cleanupCommittedDeletion: { _ in result },
      repairPendingDeletions: { result },
      deleteInvalidProfile: { _, _ in result },
      loadConfigured: { _ in [:] },
      refreshProfiles: { refreshes.increment() })

    let received = await composition.deletePurpose(
      profileID: UUID(),
      expectedRevision: try SSHProfileRevision(1),
      purpose: .loginPassword)

    XCTAssertEqual(received, result)
    XCTAssertEqual(refreshes.value, 1)

    _ = await composition.deleteInvalidProfile(
      profileID: UUID(),
      token: try SSHInvalidProfileDeletionToken(encodedValue: String(repeating: "a", count: 64)))
    XCTAssertEqual(refreshes.value, 2)
  }

  func testUncommittedFailurePreservesProjection() async throws {
    let refreshes = Counter()
    let result = try SSHCredentialCoordinationResult(
      outcome: .staleProfile,
      profileLinksCommitted: false,
      touchedPurposes: [.loginPassword],
      purposeOutcomes: [
        SSHCredentialPurposeOutcome(purpose: .loginPassword, outcome: .staleProfile)
      ])
    let composition = SSHCredentialRuntimeComposition(
      save: { _ in result },
      deletePurpose: { _, _, _ in result },
      deleteProfile: { _, _ in result },
      cleanupCommittedDeletion: { _ in result },
      repairPendingDeletions: { result },
      deleteInvalidProfile: { _, _ in result },
      loadConfigured: { _ in [:] },
      refreshProfiles: { refreshes.increment() })

    _ = await composition.deletePurpose(
      profileID: UUID(),
      expectedRevision: try SSHProfileRevision(1),
      purpose: .loginPassword)

    XCTAssertEqual(refreshes.value, 0)
  }

  func testStartupRepairDelegatesOneCompleteDrain() async throws {
    let repairs = Counter()
    let succeeded = try Self.result(outcome: .saved, cleanup: .saved)
    let composition = SSHCredentialRuntimeComposition(
      save: { _ in succeeded },
      deletePurpose: { _, _, _ in succeeded },
      deleteProfile: { _, _ in succeeded },
      cleanupCommittedDeletion: { _ in succeeded },
      repairPendingDeletions: {
        repairs.increment()
        return succeeded
      },
      deleteInvalidProfile: { _, _ in succeeded },
      loadConfigured: { _ in [:] },
      refreshProfiles: {})

    _ = await composition.repairPendingDeletions()

    XCTAssertEqual(repairs.value, 1)
  }

  func testRetainedRepairFailureStopsWithoutSpinning() async throws {
    let repairs = Counter()
    let failed = try Self.result(
      outcome: .keychainCleanupFailed,
      cleanup: .keychainCleanupFailed)
    let composition = SSHCredentialRuntimeComposition(
      save: { _ in failed },
      deletePurpose: { _, _, _ in failed },
      deleteProfile: { _, _ in failed },
      cleanupCommittedDeletion: { _ in failed },
      repairPendingDeletions: {
        repairs.increment()
        return failed
      },
      deleteInvalidProfile: { _, _ in failed },
      loadConfigured: { _ in [:] },
      refreshProfiles: {})

    _ = await composition.repairPendingDeletions()

    XCTAssertEqual(repairs.value, 1)
  }

  func testCleanupFailureSchedulesOneRetriggeredRepair() async throws {
    let repairs = Counter()
    let scheduler = RepairScheduler()
    let cleanupFailed = try Self.result(
      outcome: .keychainCleanupFailed,
      cleanup: .keychainCleanupFailed,
      committed: true)
    let repaired = try Self.result(outcome: .saved, cleanup: .saved)
    let composition = SSHCredentialRuntimeComposition(
      save: { _ in cleanupFailed },
      deletePurpose: { _, _, _ in cleanupFailed },
      deleteProfile: { _, _ in cleanupFailed },
      cleanupCommittedDeletion: { _ in cleanupFailed },
      repairPendingDeletions: {
        repairs.increment()
        return repaired
      },
      scheduleRepair: scheduler.schedule,
      deleteInvalidProfile: { _, _ in cleanupFailed },
      loadConfigured: { _ in [:] },
      refreshProfiles: {})

    _ = await composition.deletePurpose(
      profileID: UUID(),
      expectedRevision: try SSHProfileRevision(1),
      purpose: .loginPassword)

    XCTAssertEqual(scheduler.count, 1)
    await scheduler.run()
    XCTAssertEqual(repairs.value, 1)
  }

  @MainActor
  func testPanelConsumesConfirmationBeforeAwaitedMutationAndPreventsReplay() async throws {
    let state = SSHProfilesPanelState()
    let calls = Counter()
    let request = ActionRequest(
      id: "ssh.delete_profile",
      payload: [
        "profile_id": .string(UUID().uuidString),
        "expected_revision": .string("1"),
      ])
    state.dispatch(request, context: ActionContextSnapshot()) { _, _, _ in
      .requiresConfirmation(
        ActionConfirmationPrompt(
          id: "exact-confirmation",
          title: "Delete SSH profile",
          message: "Delete profile and credentials?",
          destructive: true))
    }

    try await state.confirmPendingAsync(context: ActionContextSnapshot()) {
      _, _, confirmation in
      XCTAssertEqual(confirmation, .confirmed("exact-confirmation"))
      XCTAssertNil(state.pendingConfirmation)
      XCTAssertTrue(state.mutationPending)
      calls.increment()
      return .failed(
        ActionDispatchFailure(
          message: "Credential cleanup failed.",
          diagnostic: ActionDispatchDiagnostic(
            actionID: "ssh.delete_profile",
            domain: .storage,
            severity: .warning,
            recovery: .retryable,
            message: "Credential cleanup failed.",
            diagnosticCode: "keychain_cleanup_failed")))
    }
    try await state.confirmPendingAsync(context: ActionContextSnapshot()) {
      _, _, _ in
      calls.increment()
      return .succeeded(ActionDispatchReceipt(actionID: "ssh.delete_profile"))
    }

    XCTAssertEqual(calls.value, 1)
    XCTAssertFalse(state.mutationPending)
    XCTAssertEqual(state.failureMessage, "Credential cleanup failed.")
  }

  private static func result(
    outcome: SSHCredentialOutcome,
    cleanup: SSHCredentialOutcome,
    committed: Bool = false
  ) throws -> SSHCredentialCoordinationResult {
    try SSHCredentialCoordinationResult(
      outcome: outcome,
      profileLinksCommitted: committed,
      cleanupOutcome: cleanup,
      touchedPurposes: [],
      purposeOutcomes: [])
  }

  private func migratedTemporaryDatabase() throws -> AppDatabase {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ssh-credential-runtime-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let database = try AppDatabase.open(at: directory.appendingPathComponent("ibudo.sqlite"))
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    addTeardownBlock {
      try? database.queue.close()
      try? FileManager.default.removeItem(at: directory)
    }
    return database
  }

  private func makeProfile(id: UUID, name: String) throws -> SSHProfile {
    try SSHProfile(
      id: id,
      displayName: name,
      address: "runtime-composition.example",
      username: "deploy",
      authenticationMode: .interactive,
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1))
  }

  private func credentialID(_ suffix: Int) -> SSHCredentialID {
    SSHCredentialID(
      UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", suffix))!)
  }

  private func keychainStore(
    _ security: RecordingSSHCredentialSecurityClient
  ) -> SSHCredentialKeychainStore {
    SSHCredentialKeychainStore(
      service: "com.ibudo.ssh-credential.runtime-composition-test.v1",
      security: security.client,
      accessControlFactory: { _, _ in NSObject() })
  }

  private func pendingDeletionIDs(_ database: AppDatabase) throws -> [SSHCredentialID] {
    try database.queue.read { db in
      try String.fetchAll(
        db,
        sql: "SELECT credential_id FROM ssh_credential_pending_deletions ORDER BY credential_id"
      ).compactMap(UUID.init(uuidString:)).map(SSHCredentialID.init)
    }
  }

  private func invalidDeletionToken(
    _ outcome: SSHProfileMutationOutcome<SSHInvalidProfileDeletionToken>
  ) throws -> SSHInvalidProfileDeletionToken {
    guard case .succeeded(let token) = outcome else {
      throw SSHCredentialRuntimeCompositionTestError.missingInvalidDeletionToken
    }
    return token
  }

  private func seedInvalidTypedCredentialProfile(
    invalidProfile: SSHProfile,
    sharingProfile: SSHProfile,
    credentialIDs: [SSHCredentialID],
    database: AppDatabase
  ) throws {
    let purposes = SSHCredentialPurpose.allCases
    try database.queue.write { db in
      for id in credentialIDs {
        try db.execute(
          sql: "INSERT INTO ssh_credentials VALUES (?, 1, 1)",
          arguments: [id.rawValue.uuidString])
      }
      for (purpose, id) in zip(purposes, credentialIDs) {
        try db.execute(
          sql: """
            INSERT INTO ssh_profile_credential_links (profile_id, purpose, credential_id)
            VALUES (?, ?, ?)
            """,
          arguments: [invalidProfile.id.uuidString, purpose.rawValue, id.rawValue.uuidString])
      }
      try db.execute(
        sql: """
          INSERT INTO ssh_profile_credential_links (profile_id, purpose, credential_id)
          VALUES (?, ?, ?)
          """,
        arguments: [
          sharingProfile.id.uuidString,
          SSHCredentialPurpose.loginPassword.rawValue,
          credentialIDs[2].rawValue.uuidString,
        ])
      try db.execute(
        sql: "UPDATE ssh_profiles SET display_name = '' WHERE id = ?",
        arguments: [invalidProfile.id.uuidString])
    }
  }
}

private enum SSHCredentialRuntimeCompositionTestError: Error {
  case missingInvalidDeletionToken
}

private final class RecordingSSHCredentialSecurityClient: @unchecked Sendable {
  private let lock = NSLock()
  private let deletionStatuses: [SSHCredentialID: OSStatus]
  private var recordedDeletedIDs: [SSHCredentialID] = []
  private var recordedUnexpectedOperationCount = 0

  init(deletionStatuses: [SSHCredentialID: OSStatus]) {
    self.deletionStatuses = deletionStatuses
  }

  var deletedIDs: [SSHCredentialID] {
    lock.withLock { recordedDeletedIDs }
  }

  var unexpectedOperationCount: Int {
    lock.withLock { recordedUnexpectedOperationCount }
  }

  var client: SSHCredentialSecurityClient {
    SSHCredentialSecurityClient(
      add: { [self] _ in unexpectedOperation() },
      copyMatching: { [self] _ in (unexpectedOperation(), nil) },
      update: { [self] _, _ in unexpectedOperation() },
      delete: { [self] query in delete(query) })
  }

  private func unexpectedOperation() -> OSStatus {
    lock.withLock { recordedUnexpectedOperationCount += 1 }
    return errSecInternalError
  }

  private func delete(_ query: [CFString: Any]) -> OSStatus {
    guard let account = query[kSecAttrAccount] as? String,
      let rawID = UUID(uuidString: account)
    else { return unexpectedOperation() }
    let id = SSHCredentialID(rawID)
    lock.withLock { recordedDeletedIDs.append(id) }
    return deletionStatuses[id] ?? errSecSuccess
  }
}

private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  var value: Int { lock.withLock { count } }

  func increment() {
    lock.withLock { count += 1 }
  }
}

private final class RepairScheduler: @unchecked Sendable {
  typealias Operation = @Sendable () async -> Void

  private let lock = NSLock()
  private var operations: [Operation] = []

  var count: Int { lock.withLock { operations.count } }

  func schedule(_ operation: @escaping Operation) {
    lock.withLock { operations.append(operation) }
  }

  func run() async {
    let operation = lock.withLock { operations.isEmpty ? nil : operations.removeFirst() }
    await operation?()
  }
}
