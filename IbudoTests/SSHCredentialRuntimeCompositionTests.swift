import Foundation
import GRDB
import IbudoAppShell
import IbudoCommands
import IbudoCore
import Security
import XCTest

@testable import IbudoServices
@testable import IbudoStorage

@MainActor
final class SSHCredentialRuntimeCompositionTests: XCTestCase {
  func testLiveRestartRepairDrainsEveryInitialPageOnceAndRetainsOnlyFailedClaim()
    async throws
  {
    let bootstrap = try migratedTemporaryDatabase()
    let database = bootstrap.database
    let referencedID = credentialID(1)
    let failedID = credentialID(2)
    let succeedingIDs = (3...6).map(credentialID)
    let allIDs = [referencedID, failedID] + succeedingIDs
    let profile = try makeProfile(id: UUID(), name: "Referenced pending credential")
    try insertProfileRow(profile, into: database)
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
    let owner = try await SSHCredentialOwnerFixture(bootstrap)
    defer { owner.stop() }
    let composition = SSHCredentialRuntimeComposition.live(
      service: owner.service,
      keychainStore: keychainStore(security),
      activityEventStore: owner.activity,
      refreshProfiles: {})

    let result = await composition.repairPendingDeletions()

    XCTAssertEqual(result.outcome, .keychainCleanupFailed)
    XCTAssertFalse(result.profileLinksCommitted)
    XCTAssertEqual(result.cleanupOutcome, .keychainCleanupFailed)
    await owner.activity.drain()
    let events = try await owner.recentActivity(limit: 10)
    let activity = try XCTUnwrap(
      events.first {
        $0.draft.eventType == "ssh.profile.credential_repair"
      })
    XCTAssertEqual(activity.draft.status, .failed)
    XCTAssertEqual(activity.draft.diagnosticCode, "ssh_profile_credential_repair_keychain_cleanup_failed")
    XCTAssertEqual(security.deletedIDs, [failedID] + succeedingIDs)
    XCTAssertEqual(security.deletedIDs.filter { $0 == failedID }.count, 1)
    let remaining = try await pendingDeletionIDs(owner.service)
    XCTAssertEqual(remaining, [failedID])
    let references = try await owner.service.references(profileID: profile.id)
    XCTAssertEqual(references.map(\.reference.id), [referencedID])
    XCTAssertEqual(security.unexpectedOperationCount, 0)
  }

  func testLiveInvalidProfileDeletionCleansSafeExactIDsAndRefreshesOnceOnFailure()
    async throws
  {
    let bootstrap = try migratedTemporaryDatabase()
    let database = bootstrap.database
    let deletedID = credentialID(11)
    let failedID = credentialID(12)
    let sharedID = credentialID(13)
    let invalidProfile = try makeProfile(id: UUID(), name: "Invalid after seeding")
    let sharingProfile = try makeProfile(id: UUID(), name: "Shared credential owner")
    try insertProfileRow(invalidProfile, into: database)
    try insertProfileRow(sharingProfile, into: database)
    try seedInvalidTypedCredentialProfile(
      invalidProfile: invalidProfile,
      sharingProfile: sharingProfile,
      credentialIDs: [deletedID, failedID, sharedID],
      database: database)
    let security = RecordingSSHCredentialSecurityClient(
      deletionStatuses: [failedID: errSecInteractionNotAllowed])
    let refreshes = Counter()
    let repairScheduler = RepairScheduler()
    let owner = try await SSHCredentialOwnerFixture(bootstrap)
    defer { owner.stop() }
    let token = try invalidDeletionToken(
      try await owner.profiles.invalidDeletionToken(id: invalidProfile.id))
    let composition = SSHCredentialRuntimeComposition.live(
      service: owner.service,
      keychainStore: keychainStore(security),
      activityEventStore: owner.activity,
      refreshProfiles: { refreshes.increment() },
      scheduleRepair: repairScheduler.schedule)

    let result = await composition.deleteInvalidProfile(
      profileID: invalidProfile.id,
      token: token)

    XCTAssertEqual(result.outcome, .keychainCleanupFailed)
    XCTAssertTrue(result.profileLinksCommitted)
    XCTAssertEqual(result.cleanupOutcome, .keychainCleanupFailed)
    await owner.activity.drain()
    let events = try await owner.recentActivity(limit: 10)
    let activity = try XCTUnwrap(
      events.first {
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
    let deleted = try await owner.service.profile(id: invalidProfile.id)
    XCTAssertNil(deleted)
    let references = try await owner.service.references(profileID: sharingProfile.id)
    XCTAssertEqual(references.map(\.reference.id), [sharedID])
    let remaining = try await pendingDeletionIDs(owner.service)
    XCTAssertEqual(remaining, [failedID])
    XCTAssertEqual(security.unexpectedOperationCount, 0)
  }

  func testLinkedCreateReplaceDeleteAndRepairWithSwiftDatabaseClosed() async throws {
    let bootstrap = try migratedTemporaryDatabase()
    let owner = try await SSHCredentialOwnerFixture(bootstrap)
    defer { owner.stop() }
    try bootstrap.database.close()
    let security = RecordingSSHCredentialSecurityClient(deletionStatuses: [:], acceptsWrites: true)
    let composition = SSHCredentialRuntimeComposition.live(
      service: owner.service, keychainStore: keychainStore(security),
      activityEventStore: owner.activity, refreshProfiles: {})
    let draft = try SSHProfileEditableDraft(displayName: "Linked RPC fixture", address: "fixture.invalid")
    let created = await composition.saveWithAuthoritativeProfile(
      try SSHCredentialProfileSaveRequest(operation: .create(draft),
        credentials: SSHCredentialCoordinationRequest(mutations: [
          SSHCredentialFormMutation(purpose: .loginPassword, changeIntent: .create,
            secret: SSHCredentialSecret(validating: "initial-fixture-value"))
        ])))
    XCTAssertEqual(created.coordinationResult.outcome, .saved)
    let original = try XCTUnwrap(created.authoritativeProfile)
    let id = try XCTUnwrap(original.credentialLinks.first?.credentialID)
    let before = try await owner.service.references(profileID: original.id)
    let request = try SSHCredentialProfileSaveRequest(
      operation: .update(profileID: original.id, expectedRevision: SSHProfileRevision(original.profileRevision), draft: draft),
      credentials: SSHCredentialCoordinationRequest(mutations: [
        SSHCredentialFormMutation(purpose: .loginPassword, changeIntent: .replace,
          secret: SSHCredentialSecret(validating: "replacement-fixture-value"))
      ]))
    let update = await composition.saveWithAuthoritativeProfile(request)
    XCTAssertEqual(update.coordinationResult.outcome, .saved)
    let profile = try XCTUnwrap(update.authoritativeProfile)
    XCTAssertEqual(profile.credentialLinks, original.credentialLinks)
    let after = try await owner.service.references(profileID: original.id)
    XCTAssertGreaterThan(try XCTUnwrap(after.first?.reference.updatedAt),
      try XCTUnwrap(before.first?.reference.updatedAt))

    let stale = await composition.save(request)
    XCTAssertEqual(stale.outcome, .staleProfile)
    XCTAssertEqual(security.replacementCount, 1)
    let deleted = await composition.deleteProfile(
      profileID: original.id, expectedRevision: try SSHProfileRevision(profile.profileRevision))
    XCTAssertEqual(deleted.outcome, .saved)
    XCTAssertEqual(security.deletedIDs, [id])
    let remaining = try await owner.service.profile(id: original.id)
    XCTAssertNil(remaining)
    let pending = try await pendingDeletionIDs(owner.service)
    XCTAssertTrue(pending.isEmpty)
    await owner.activity.drain()
  }

  func testSaveRecoversCommittedProfileAfterLosingFirstReceiptPage() async throws {
    try await checkSaveWithLostReceiptPages(pageFailures: 1, expectedOutcome: .saved)
  }

  func testStillUnknownSavePreservesKeychainItemReferencedByOwner() async throws {
    try await checkSaveWithLostReceiptPages(pageFailures: 2, expectedOutcome: .profileSaveFailed)
  }

  // Go commits before it marks the receipt completed, so recovery can first observe `running`.
  func testSaveRecoveryWaitsForARunningReceiptAfterLosingSubmitAndStatus() async throws {
    try await checkSaveWithLostReceiptPages(
      faults: .init(submitFailures: 1, statusFailures: 1, runningStatuses: 1),
      expectedOutcome: .saved)
  }

  private func checkSaveWithLostReceiptPages(
    pageFailures: Int, expectedOutcome: SSHCredentialOutcome
  ) async throws {
    try await checkSaveWithLostReceiptPages(
      faults: .init(pageFailures: pageFailures), expectedOutcome: expectedOutcome)
  }

  private func checkSaveWithLostReceiptPages(
    faults: LosingCredentialReceiptPages.Faults, expectedOutcome: SSHCredentialOutcome
  ) async throws {
    let bootstrap = try migratedTemporaryDatabase()
    let owner = try await SSHCredentialOwnerFixture(bootstrap)
    defer { owner.stop() }
    try bootstrap.database.close()
    let socket = try XCTUnwrap(owner.process.environment?["IBUDO_CREDENTIAL_FIXTURE_SOCKET"])
    let transport = LosingCredentialReceiptPages(socketPath: socket, faults: faults)
    let service = ServerSSHCredentialService(
      client: ServerServiceClient(transport: transport), owner: try await owner.profiles.identity())
    let security = RecordingSSHCredentialSecurityClient(deletionStatuses: [:], acceptsWrites: true)
    let composition = SSHCredentialRuntimeComposition.live(
      service: service, keychainStore: keychainStore(security),
      activityEventStore: owner.activity, refreshProfiles: {})
    let draft = try SSHProfileEditableDraft(displayName: "Lost receipt fixture", address: "fixture.invalid")
    let request = try SSHCredentialProfileSaveRequest(
      operation: .create(draft),
      credentials: SSHCredentialCoordinationRequest(mutations: [
        SSHCredentialFormMutation(purpose: .loginPassword, changeIntent: .create,
          secret: SSHCredentialSecret(validating: "receipt-fixture-value"))
      ]))

    let result = await composition.saveWithAuthoritativeProfile(request)

    let listed = try await owner.profiles.profiles().value
    XCTAssertEqual(listed.count, 1)
    guard case .valid(let committed) = listed.first else {
      return XCTFail("The owner must have committed the profile before the response was lost")
    }
    XCTAssertEqual(result.coordinationResult.outcome, expectedOutcome)
    if expectedOutcome == .saved {
      XCTAssertTrue(result.coordinationResult.profileLinksCommitted)
      XCTAssertEqual(result.authoritativeProfile, committed)
    } else {
      XCTAssertFalse(result.coordinationResult.profileLinksCommitted)
      XCTAssertNil(result.authoritativeProfile)
      XCTAssertEqual(result.coordinationResult.cleanupOutcome, .saved)
      // Exercise repair with a pending row as well as the adopted claim in the failed save.
      let id = try XCTUnwrap(committed.credentialLinks.first?.credentialID)
      try await owner.service.recordPendingDeletion(id)
      let repaired = await composition.repairPendingDeletions()
      XCTAssertEqual(repaired.outcome, .saved)
      let pending = try await pendingDeletionIDs(owner.service)
      XCTAssertTrue(pending.isEmpty)
    }
    let id = try XCTUnwrap(committed.credentialLinks.first?.credentialID)
    XCTAssertTrue(security.contains(id))
    XCTAssertTrue(security.deletedIDs.isEmpty)
    let calls = await transport.calls
    let remaining = await transport.faults
    XCTAssertEqual(remaining, .init(), "Every injected fault must have fired")
    if faults.pageFailures > 0 {
      XCTAssertEqual(calls["ssh.exchange.submit"], 1)
      XCTAssertEqual(calls["ssh.exchange.status"], 1)
      XCTAssertEqual(calls["ssh.exchange.page"], 2)
    }
    XCTAssertEqual(calls["ssh.exchange.release", default: 0], expectedOutcome == .saved ? 1 : 0)
    await owner.activity.drain()
  }

  func testRepairRetriesMissingKeychainItemAfterOwnerRestart() async throws {
    let bootstrap = try migratedTemporaryDatabase()
    let owner = try await SSHCredentialOwnerFixture(bootstrap)
    defer { owner.stop() }
    try bootstrap.database.close()
    let id = credentialID(55)
    try await owner.service.recordPendingDeletion(id)
    let disposition = try await owner.service.prepareCleanup(id)
    XCTAssertEqual(disposition, .deleteItem)
    let security = RecordingSSHCredentialSecurityClient(deletionStatuses: [:], acceptsWrites: true)
    let keychain = keychainStore(security)
    try keychain.add(id: id, secret: Data("fixture".utf8))
    try keychain.delete(id: id)
    // The first Keychain deletion succeeded before the old owner received completion.
    owner.stop()
    let restarted = try await SSHCredentialOwnerFixture(bootstrap, stateRoot: owner.root)
    defer { restarted.stop() }
    let repaired = await SSHCredentialRuntimeComposition.live(
      service: restarted.service, keychainStore: keychain,
      activityEventStore: restarted.activity, refreshProfiles: {}).repairPendingDeletions()
    XCTAssertEqual(repaired.outcome, .saved)
    XCTAssertEqual(security.deletedIDs, [id, id])
    let remaining = try await pendingDeletionIDs(restarted.service)
    XCTAssertTrue(remaining.isEmpty)
    await restarted.activity.drain()
  }

  func testLiveCredentialSaveRecordsCreateAndUpdateWithoutSecretPayloads() async throws {
    let bootstrap = try migratedTemporaryDatabase()
    let security = RecordingSSHCredentialSecurityClient(deletionStatuses: [:])
    let owner = try await SSHCredentialOwnerFixture(bootstrap)
    defer { owner.stop() }
    let composition = SSHCredentialRuntimeComposition.live(
      service: owner.service, keychainStore: keychainStore(security), activityEventStore: owner.activity, refreshProfiles: {})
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
    await owner.activity.drain()
    let events = try await owner.recentActivity(limit: 10)
    XCTAssertEqual(Set(events.map { $0.draft.eventType }), ["ssh.profile.create", "ssh.profile.update"])
    for event in events {
      XCTAssertEqual(event.draft.status, .succeeded)
      XCTAssertEqual(event.draft.context.hostAlias, "Activity fixture")
      XCTAssertFalse(String(describing: event.draft).contains("fixture.invalid"))
    }
    XCTAssertEqual(security.unexpectedOperationCount, 0)
  }

  func testLiveSaveRetainsCommittedProfileAndReportsFailedCredentialChange() async throws {
    let bootstrap = try migratedTemporaryDatabase()
    let security = RecordingSSHCredentialSecurityClient(deletionStatuses: [:])
    let owner = try await SSHCredentialOwnerFixture(bootstrap)
    defer { owner.stop() }
    let composition = SSHCredentialRuntimeComposition.live(
      service: owner.service, keychainStore: keychainStore(security), activityEventStore: owner.activity, refreshProfiles: {})
    let draft = try SSHProfileEditableDraft(displayName: "Partial save", address: "fixture.invalid")
    let credentials = try SSHCredentialCoordinationRequest(mutations: [
      SSHCredentialFormMutation(purpose: .loginPassword, changeIntent: .create,
        secret: SSHCredentialSecret(validating: "credential-sentinel"))])
    // This fake Security client rejects adds; it never contacts the real Keychain.
    let result = await composition.saveWithAuthoritativeProfile(
      try SSHCredentialProfileSaveRequest(operation: .create(draft), credentials: credentials))
    XCTAssertTrue(result.coordinationResult.profileLinksCommitted)
    await owner.activity.drain()
    let events = try await owner.recentActivity(limit: 1)
    let activity = try XCTUnwrap(events.first)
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

  private func migratedTemporaryDatabase() throws -> DatabaseBootstrapResult {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ssh-credential-runtime-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let result = try DatabaseBootstrapper(
      pathResolver: .testing(databaseURL: directory.appendingPathComponent("server.sqlite"))
    ).bootstrap()
    addTeardownBlock { try? result.database.close() }
    return result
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

  /// Inserts the columns a simple profile uses; the owner reads the row from this database.
  private func insertProfileRow(_ profile: SSHProfile, into database: AppDatabase) throws {
    try database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO ssh_profiles (
            id, profile_revision, display_name, address, username, port, authentication_mode,
            is_favorite, created_at, updated_at
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          profile.id.uuidString, Int64(profile.profileRevision), profile.displayName,
          profile.address, profile.username, profile.port.map { Int($0) },
          profile.authenticationMode.rawValue, profile.isFavorite,
          profile.createdAt.timeIntervalSince1970, profile.updatedAt.timeIntervalSince1970,
        ])
    }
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

  private func pendingDeletionIDs(_ service: ServerSSHCredentialService) async throws -> [SSHCredentialID] {
    guard let bound = try await service.pendingDeletionDrainUpperBound() else { return [] }
    return try await service.pendingDeletionWork(after: nil, through: bound).work.credentialIDs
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
  private let acceptsWrites: Bool
  private var replacements = 0
  private var items: Set<SSHCredentialID> = []
  private var recordedDeletedIDs: [SSHCredentialID] = []
  private var recordedUnexpectedOperationCount = 0

  init(deletionStatuses: [SSHCredentialID: OSStatus], acceptsWrites: Bool = false) {
    self.deletionStatuses = deletionStatuses
    self.acceptsWrites = acceptsWrites
  }

  var deletedIDs: [SSHCredentialID] {
    lock.withLock { recordedDeletedIDs }
  }

  var unexpectedOperationCount: Int {
    lock.withLock { recordedUnexpectedOperationCount }
  }

  var replacementCount: Int { lock.withLock { replacements } }

  func contains(_ id: SSHCredentialID) -> Bool { lock.withLock { items.contains(id) } }

  var client: SSHCredentialSecurityClient {
    SSHCredentialSecurityClient(
      add: { [self] query in
        guard acceptsWrites, let id = credentialID(query) else { return unexpectedOperation() }
        return lock.withLock { items.insert(id).inserted ? errSecSuccess : errSecDuplicateItem }
      },
      copyMatching: { [self] _ in (unexpectedOperation(), nil) },
      update: { [self] query, _ in
        guard acceptsWrites, let id = credentialID(query) else { return unexpectedOperation() }
        return lock.withLock {
          guard items.contains(id) else { return errSecItemNotFound }
          replacements += 1
          return errSecSuccess
        }
      },
      delete: { [self] query in delete(query) })
  }

  private func unexpectedOperation() -> OSStatus {
    lock.withLock { recordedUnexpectedOperationCount += 1 }
    return errSecInternalError
  }

  private func credentialID(_ query: [CFString: Any]) -> SSHCredentialID? {
    (query[kSecAttrAccount] as? String).flatMap(UUID.init(uuidString:)).map(SSHCredentialID.init)
  }

  private func delete(_ query: [CFString: Any]) -> OSStatus {
    guard let id = credentialID(query) else { return unexpectedOperation() }
    return lock.withLock {
      recordedDeletedIDs.append(id)
      if let status = deletionStatuses[id] { return status }
      return acceptsWrites && items.remove(id) == nil ? errSecItemNotFound : errSecSuccess
    }
  }
}

private actor LosingCredentialReceiptPages: ServerServiceTransport {
  /// Each count applies to the next matching replies after the owner has handled the request.
  struct Faults: Equatable, Sendable {
    var submitFailures = 0
    var statusFailures = 0
    var runningStatuses = 0
    var pageFailures = 0
  }

  private let transport: UnixServerServiceTransport
  private(set) var faults: Faults
  private(set) var calls: [String: Int] = [:]

  init(socketPath: String, faults: Faults) {
    transport = UnixServerServiceTransport(socketPath: socketPath)
    self.faults = faults
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    struct Envelope: Decodable {
      struct Service: Decodable { let method: String }
      let service: Service
    }
    let method = try JSONDecoder().decode(Envelope.self, from: request).service.method
    calls[method, default: 0] += 1
    let reply = try await transport.exchange(request, timeout: timeout)
    switch method {
    case "ssh.exchange.submit" where faults.submitFailures > 0:
      faults.submitFailures -= 1
      throw ServerServiceError.disconnected
    case "ssh.exchange.status" where faults.statusFailures > 0:
      faults.statusFailures -= 1
      throw ServerServiceError.disconnected
    case "ssh.exchange.status" where faults.runningStatuses > 0:
      let text = try XCTUnwrap(String(data: reply, encoding: .utf8))
      guard text.contains(#""state":"completed""#) else { return reply }
      faults.runningStatuses -= 1
      return Data(
        text.replacingOccurrences(of: #""state":"completed""#, with: #""state":"running""#).utf8)
    case "ssh.exchange.page" where faults.pageFailures > 0:
      faults.pageFailures -= 1
      throw ServerServiceError.disconnected
    default:
      return reply
    }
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
