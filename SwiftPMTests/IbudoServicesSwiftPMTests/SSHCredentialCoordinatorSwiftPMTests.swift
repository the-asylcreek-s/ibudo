import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("SSHCredentialCoordinatorSwiftPMTests")
struct SSHCredentialCoordinatorSwiftPMTests {
  @Test
  func createClaimsBeforeAddAndCommitsAllPurposes() async throws {
    let fixture = Fixture()
    let request = try fixture.createRequest([
      .loginPassword: "login-secret",
      .privateKeyPassphrase: "key-secret",
      .administratorPassword: "admin-secret",
    ])

    let result = await fixture.coordinator.save(request)

    #expect(result.outcome == .saved)
    #expect(result.profileLinksCommitted)
    #expect(result.purposeOutcomes.map(\.outcome) == [.saved, .saved, .saved])
    #expect(
      fixture.events == [
        "claim:\(fixture.ids[0])", "add:\(fixture.ids[0])",
        "claim:\(fixture.ids[1])", "add:\(fixture.ids[1])",
        "claim:\(fixture.ids[2])", "add:\(fixture.ids[2])", "commit:create",
      ])
  }

  @Test
  func createSupportsZeroAndTwoCredentialPurposes() async throws {
    let empty = Fixture()
    let emptyResult = await empty.coordinator.save(try empty.createRequest([:]))
    #expect(emptyResult.profileLinksCommitted)
    #expect(emptyResult.touchedPurposes.isEmpty)
    #expect(empty.events == ["commit:create"])

    let two = Fixture()
    let twoResult = await two.coordinator.save(
      try two.createRequest([.loginPassword: "login", .privateKeyPassphrase: "key"]))
    #expect(twoResult.profileLinksCommitted)
    #expect(twoResult.purposeOutcomes.map(\.outcome) == [.saved, .saved])
    #expect(two.events.filter { $0.hasPrefix("claim:") }.count == 2)
    #expect(two.events.filter { $0.hasPrefix("add:") }.count == 2)
  }

  @Test
  func blankEditPreservesWithNoKeychainCall() async throws {
    let fixture = Fixture(existing: [.loginPassword])
    let request = try fixture.editRequest([.loginPassword: .preserve])

    let result = await fixture.coordinator.save(request)

    #expect(result.outcome == .preserved)
    #expect(
      result.purposeOutcomes == [
        SSHCredentialPurposeOutcome(purpose: .loginPassword, outcome: .preserved)
      ])
    #expect(fixture.events == ["preflight", "commit:update"])
  }

  @Test
  func replacementUsesSameIDAndRestoresOnlyAfterItemMissing() async throws {
    let fixture = Fixture(existing: [.loginPassword])
    fixture.replaceResults = [.failure(.itemMissing)]
    let request = try fixture.editRequest([.loginPassword: .replace("new-secret")])

    let result = await fixture.coordinator.save(request)

    #expect(result.outcome == .saved)
    #expect(
      fixture.events == [
        "preflight", "replace:\(fixture.existingID)", "add:\(fixture.existingID)",
        "advance:\(fixture.existingID)", "commit:update",
      ])
  }

  @Test
  func replacementAdvancesMetadataBeforeUnrelatedProfileCommitFailure() async throws {
    let fixture = Fixture(existing: [.loginPassword])
    fixture.commitResult = .failed
    let request = try fixture.editRequest([.loginPassword: .replace("new-secret")])

    let result = await fixture.coordinator.save(request)

    #expect(result.outcome == .profileSaveFailed)
    #expect(!result.profileLinksCommitted)
    #expect(result.purposeOutcomes.map(\.outcome) == [.saved])
    #expect(
      fixture.events == [
        "preflight", "replace:\(fixture.existingID)", "advance:\(fixture.existingID)",
        "commit:update",
      ])
  }

  @Test
  func staleRevisionStopsBeforeMutation() async throws {
    let fixture = Fixture(existing: [.loginPassword])
    fixture.preflightResult = .stale

    let result = await fixture.coordinator.save(
      try fixture.editRequest([.loginPassword: .replace("new-secret")]))

    #expect(result.outcome == .staleProfile)
    #expect(fixture.events == ["preflight"])
  }

  @Test
  func administratorReuseSharesLoginAndCleansOldAdministrator() async throws {
    let fixture = Fixture(existing: [.loginPassword, .administratorPassword])
    fixture.commitResult = .committed(
      profile: nil,
      cleanupWork: try SSHCredentialDeletionCleanupWork(
        credentialIDs: [fixture.administratorID]))
    let request = try fixture.editRequest(
      [.loginPassword: .preserve, .administratorPassword: .preserve],
      administratorUsesLogin: true)

    let result = await fixture.coordinator.save(request)

    #expect(result.profileLinksCommitted)
    #expect(fixture.committedLinks[.administratorPassword] == fixture.existingID)
    #expect(
      fixture.events.suffix(3) == [
        "prepare:\(fixture.administratorID)", "delete:\(fixture.administratorID)",
        "complete:\(fixture.administratorID)",
      ])
  }

  @Test
  func administratorReuseStaleCommitDoesNotReportSavedOrCleanOldItem() async throws {
    let fixture = Fixture(existing: [.loginPassword, .administratorPassword])
    fixture.commitResult = .stale
    let request = try fixture.editRequest(
      [.loginPassword: .preserve, .administratorPassword: .preserve],
      administratorUsesLogin: true)

    let result = await fixture.coordinator.save(request)

    #expect(result.outcome == .staleProfile)
    #expect(!result.profileLinksCommitted)
    #expect(result.purposeOutcomes.map(\.outcome) == [.preserved, .staleProfile])
    #expect(fixture.events == ["preflight", "commit:update"])
    #expect(!fixture.events.contains("prepare:\(fixture.administratorID)"))
    #expect(!fixture.events.contains("delete:\(fixture.administratorID)"))
  }

  @Test
  func administratorReuseFailedCommitDoesNotReportSavedOrCleanOldItem() async throws {
    let fixture = Fixture(existing: [.loginPassword, .administratorPassword])
    fixture.commitResult = .failed
    let request = try fixture.editRequest(
      [.loginPassword: .preserve, .administratorPassword: .preserve],
      administratorUsesLogin: true)

    let result = await fixture.coordinator.save(request)

    #expect(result.outcome == .profileSaveFailed)
    #expect(!result.profileLinksCommitted)
    #expect(result.purposeOutcomes.map(\.outcome) == [.preserved, .profileSaveFailed])
    #expect(fixture.events == ["preflight", "commit:update"])
    #expect(!fixture.events.contains("prepare:\(fixture.administratorID)"))
    #expect(!fixture.events.contains("delete:\(fixture.administratorID)"))
  }

  @Test
  func turningReuseOffRequiresNewAdministratorValue() async throws {
    let fixture = Fixture(sharedAdministrator: true)
    let result = await fixture.coordinator.save(
      try fixture.editRequest(
        [.loginPassword: .preserve, .administratorPassword: .preserve],
        administratorUsesLogin: false))

    #expect(result.outcome == .failed)
    #expect(!result.profileLinksCommitted)
    #expect(fixture.events == ["preflight"])
  }

  @Test
  func turningReuseOffCreatesIndependentAdministratorItem() async throws {
    let fixture = Fixture(sharedAdministrator: true)
    let result = await fixture.coordinator.save(
      try fixture.editRequest(
        [.loginPassword: .preserve, .administratorPassword: .replace("admin-secret")],
        administratorUsesLogin: false))

    #expect(result.profileLinksCommitted)
    #expect(fixture.committedLinks[.loginPassword] == fixture.existingID)
    #expect(fixture.committedLinks[.administratorPassword] == fixture.ids[0])
    #expect(
      fixture.events == [
        "preflight", "claim:\(fixture.ids[0])", "add:\(fixture.ids[0])", "commit:update",
      ])
  }

  @Test
  func failedNewAddIsDeletionOnlyCleanupAndIsNotRetried() async throws {
    let fixture = Fixture()
    fixture.addResults = [.failure(.authenticationDenied)]

    let result = await fixture.coordinator.save(
      try fixture.createRequest([.loginPassword: "secret"]))

    #expect(result.outcome == .authenticationDenied)
    #expect(result.cleanupOutcome == .saved)
    #expect(
      fixture.events == [
        "claim:\(fixture.ids[0])", "add:\(fixture.ids[0])", "prepare:\(fixture.ids[0])",
        "delete:\(fixture.ids[0])", "complete:\(fixture.ids[0])", "commit:create",
      ])
  }

  @Test
  func failedNewAddReportsCleanupFailureWhenExactDeletionFails() async throws {
    let fixture = Fixture()
    fixture.addResults = [.failure(.authenticationDenied)]
    fixture.deleteResults = [.failure(.lockedOrUnavailable)]

    let result = await fixture.coordinator.save(
      try fixture.createRequest([.loginPassword: "secret"]))

    #expect(result.outcome == .keychainCleanupFailed)
    #expect(result.cleanupOutcome == .keychainCleanupFailed)
    #expect(result.profileLinksCommitted)
    #expect(
      fixture.events == [
        "claim:\(fixture.ids[0])", "add:\(fixture.ids[0])", "prepare:\(fixture.ids[0])",
        "delete:\(fixture.ids[0])", "commit:create",
      ])
  }

  @Test
  func restartRepairsClaimInterruptedBeforeKeychainAdd() async throws {
    let fixture = Fixture()
    fixture.pendingWork = try SSHCredentialDeletionCleanupWork(credentialIDs: [fixture.ids[0]])
    fixture.deleteResults = [.failure(.itemMissing)]

    let result = await fixture.coordinator.repairPendingDeletions()

    #expect(result.outcome == .saved)
    #expect(result.cleanupOutcome == .saved)
    #expect(
      fixture.events == [
        "pending", "prepare:\(fixture.ids[0])", "delete:\(fixture.ids[0])",
        "complete:\(fixture.ids[0])",
      ])
  }

  @Test
  func restartRepairsClaimRetainedAfterCreatedItemCommitFailure() async throws {
    let fixture = Fixture()
    fixture.commitResult = .failed
    fixture.deleteResults = [.failure(.lockedOrUnavailable)]
    _ = await fixture.coordinator.save(
      try fixture.createRequest([.loginPassword: "secret"]))
    fixture.pendingWork = try SSHCredentialDeletionCleanupWork(credentialIDs: [fixture.ids[0]])

    let repair = await fixture.coordinator.repairPendingDeletions()

    #expect(repair.outcome == .saved)
    #expect(
      fixture.events == [
        "claim:\(fixture.ids[0])", "add:\(fixture.ids[0])", "commit:create",
        "prepare:\(fixture.ids[0])", "delete:\(fixture.ids[0])", "pending",
        "prepare:\(fixture.ids[0])", "delete:\(fixture.ids[0])", "complete:\(fixture.ids[0])",
      ])
  }

  @Test
  func suspendedSaveDoesNotAllowPendingRepairToDrainItsClaim() async throws {
    let suspension = SecurityOperationSuspension()
    let fixture = Fixture(
      scheduler: SSHCredentialSecurityScheduler(run: { operation in
        await suspension.run(operation)
      }))
    fixture.pendingWork = try SSHCredentialDeletionCleanupWork(credentialIDs: [fixture.ids[0]])
    fixture.prepareResults[fixture.ids[0]] = .preserveReferencedItem
    let request = try fixture.createRequest([.loginPassword: "secret"])

    let save = Task { await fixture.coordinator.save(request) }
    await suspension.waitUntilSuspended()
    let repair = Task { await fixture.coordinator.repairPendingDeletions() }
    for _ in 0..<10 { await Task.yield() }
    await suspension.resume()
    _ = await save.value
    _ = await repair.value

    #expect(
      fixture.events == [
        "claim:\(fixture.ids[0])", "add:\(fixture.ids[0])", "commit:create", "pending",
        "prepare:\(fixture.ids[0])",
      ])
  }

  @Test
  func committedInvalidProfileCleanupRechecksAndPreservesReferencedItem() async throws {
    let fixture = Fixture()
    fixture.prepareResults[fixture.ids[0]] = .preserveReferencedItem
    let work = try SSHCredentialDeletionCleanupWork(credentialIDs: [fixture.ids[0]])

    let result = await fixture.coordinator.cleanupCommittedDeletion(work)

    #expect(result.outcome == .saved)
    #expect(result.cleanupOutcome == .saved)
    #expect(result.profileLinksCommitted)
    #expect(fixture.events == ["prepare:\(fixture.ids[0])"])
  }

  @Test
  func committedInvalidProfileCleanupDeletesExactItemAndRemovesClaim() async throws {
    let fixture = Fixture()
    let work = try SSHCredentialDeletionCleanupWork(credentialIDs: [fixture.ids[0]])

    let result = await fixture.coordinator.cleanupCommittedDeletion(work)

    #expect(result.outcome == .saved)
    #expect(result.cleanupOutcome == .saved)
    #expect(result.profileLinksCommitted)
    #expect(
      fixture.events == [
        "prepare:\(fixture.ids[0])", "delete:\(fixture.ids[0])", "complete:\(fixture.ids[0])",
      ])
  }

  @Test
  func committedInvalidProfileCleanupFailureRetainsClaimForRepair() async throws {
    let fixture = Fixture()
    fixture.deleteResults = [.failure(.lockedOrUnavailable)]
    let work = try SSHCredentialDeletionCleanupWork(credentialIDs: [fixture.ids[0]])

    let result = await fixture.coordinator.cleanupCommittedDeletion(work)

    #expect(result.outcome == .keychainCleanupFailed)
    #expect(result.cleanupOutcome == .keychainCleanupFailed)
    #expect(result.profileLinksCommitted)
    #expect(fixture.events == ["prepare:\(fixture.ids[0])", "delete:\(fixture.ids[0])"])
  }

  @Test
  func referencedPendingClaimIsRemovedWithoutKeychainDeletion() async throws {
    let fixture = Fixture()
    fixture.pendingWork = try SSHCredentialDeletionCleanupWork(credentialIDs: [fixture.ids[0]])
    fixture.prepareResults[fixture.ids[0]] = .preserveReferencedItem

    let result = await fixture.coordinator.repairPendingDeletions()

    #expect(result.outcome == .saved)
    #expect(fixture.events == ["pending", "prepare:\(fixture.ids[0])"])
  }

  @Test
  func cleanupFailureRetainsClaimAndReportsBoundedFailure() async throws {
    let fixture = Fixture()
    fixture.pendingWork = try SSHCredentialDeletionCleanupWork(credentialIDs: [fixture.ids[0]])
    fixture.deleteResults = [.failure(.lockedOrUnavailable)]

    let result = await fixture.coordinator.repairPendingDeletions()

    #expect(result.outcome == .keychainCleanupFailed)
    #expect(fixture.events == ["pending", "prepare:\(fixture.ids[0])", "delete:\(fixture.ids[0])"])
  }

  @Test
  func repairAttemptsLaterPendingClaimsAfterRetainingAnEarlyFailure() async throws {
    let fixture = Fixture()
    fixture.pendingWorks = [
      try SSHCredentialDeletionCleanupWork(
        credentialIDs: [fixture.ids[0], fixture.ids[1], fixture.ids[2]]),
      try SSHCredentialDeletionCleanupWork(credentialIDs: [fixture.administratorID]),
      try SSHCredentialDeletionCleanupWork(credentialIDs: []),
    ]
    fixture.deleteResults = [
      .failure(.lockedOrUnavailable), .success(()), .success(()), .success(()),
    ]

    let result = await fixture.coordinator.repairPendingDeletions()

    #expect(result.outcome == .keychainCleanupFailed)
    #expect(result.cleanupOutcome == .keychainCleanupFailed)
    #expect(fixture.events.filter { $0 == "delete:\(fixture.ids[0])" }.count == 1)
    #expect(fixture.events.contains("complete:\(fixture.ids[0])") == false)
    for id in [fixture.ids[1], fixture.ids[2], fixture.administratorID] {
      #expect(fixture.events.contains("delete:\(id)"))
      #expect(fixture.events.contains("complete:\(id)"))
    }
  }

  @Test
  func deletePurposeUsesCommittedExactCleanupWork() async throws {
    let fixture = Fixture(existing: [.loginPassword])
    fixture.unlinkCleanup = try SSHCredentialDeletionCleanupWork(credentialIDs: [fixture.existingID]
    )

    let result = await fixture.coordinator.deletePurpose(
      profileID: fixture.profileID,
      expectedRevision: try SSHProfileRevision(7),
      purpose: .loginPassword)

    #expect(result.profileLinksCommitted)
    #expect(
      fixture.events == [
        "unlink:login_password", "prepare:\(fixture.existingID)",
        "delete:\(fixture.existingID)", "complete:\(fixture.existingID)",
      ])
  }

  @Test(arguments: [
    (SSHCredentialKeychainError.cancelled, SSHCredentialOutcome.cancelled),
    (.authenticationDenied, .authenticationDenied),
    (.lockedOrUnavailable, .keychainLocked),
    (.itemMissing, .saved),
    (.failed, .failed),
  ])
  func deletePurposePreservesDistinctKeychainOutcome(
    error: SSHCredentialKeychainError,
    expectedPurposeOutcome: SSHCredentialOutcome
  ) async throws {
    let fixture = Fixture(existing: [.loginPassword])
    fixture.unlinkCleanup = try SSHCredentialDeletionCleanupWork(
      credentialIDs: [fixture.existingID])
    fixture.deleteResults = [.failure(error)]

    let result = await fixture.coordinator.deletePurpose(
      profileID: fixture.profileID,
      expectedRevision: try SSHProfileRevision(7),
      purpose: .loginPassword)

    let cleanupSucceeded = error == .itemMissing
    #expect(result.outcome == (cleanupSucceeded ? .saved : .keychainCleanupFailed))
    #expect(result.cleanupOutcome == (cleanupSucceeded ? .saved : .keychainCleanupFailed))
    #expect(result.profileLinksCommitted)
    #expect(result.purposeOutcomes.map(\.outcome) == [expectedPurposeOutcome])
    #expect(fixture.events.filter { $0 == "delete:\(fixture.existingID)" }.count == 1)
    #expect(
      fixture.events.contains("complete:\(fixture.existingID)") == cleanupSucceeded)
  }

  @Test
  func deletingSharedPurposeCommitsWithoutDeletingReferencedItem() async throws {
    let fixture = Fixture(sharedAdministrator: true)
    let result = await fixture.coordinator.deletePurpose(
      profileID: fixture.profileID,
      expectedRevision: try SSHProfileRevision(7),
      purpose: .administratorPassword)

    #expect(result.profileLinksCommitted)
    #expect(fixture.events == ["unlink:administrator_password"])
  }

  @Test
  func diagnosticsContainOnlyAllowlistedAggregateFields() async throws {
    let fixture = Fixture()
    _ = await fixture.coordinator.save(
      try fixture.createRequest([.loginPassword: "diagnostic-secret"]))

    let metadata = try #require(fixture.diagnostics.last)
    #expect(
      Set(metadata.keys) == [
        "operation", "outcome", "duration_ms", "purpose_count", "cleanup_count",
      ])
    #expect(!metadata.description.contains("diagnostic-secret"))
    #expect(!metadata.description.contains(fixture.ids[0].rawValue.uuidString))
  }

  @Test
  func mixedThreePurposeFailureCommitsUnaffectedPurposeOutcomes() async throws {
    let fixture = Fixture(existing: SSHCredentialPurpose.allCases)
    fixture.replaceResults = [
      .success(()), .failure(.cancelled), .failure(.lockedOrUnavailable),
    ]
    let result = await fixture.coordinator.save(
      try fixture.editRequest([
        .loginPassword: .replace("login"),
        .privateKeyPassphrase: .replace("key"),
        .administratorPassword: .replace("admin"),
      ]))

    #expect(result.outcome == .cancelled)
    #expect(result.profileLinksCommitted)
    #expect(result.purposeOutcomes.map(\.outcome) == [.saved, .cancelled, .keychainLocked])
    #expect(fixture.events.filter { $0.hasPrefix("replace:") }.count == 3)
    #expect(fixture.events.filter { $0.hasPrefix("advance:") }.count == 1)
  }

  @Test
  func mixedTwoPurposeFailureReportsEveryTouchedPurpose() async throws {
    let fixture = Fixture(existing: [.loginPassword, .privateKeyPassphrase])
    fixture.replaceResults = [.success(()), .failure(.authenticationDenied)]
    let result = await fixture.coordinator.save(
      try fixture.editRequest([
        .loginPassword: .replace("login"), .privateKeyPassphrase: .replace("key"),
      ]))

    #expect(result.outcome == .authenticationDenied)
    #expect(result.profileLinksCommitted)
    #expect(result.purposeOutcomes.map(\.outcome) == [.saved, .authenticationDenied])
  }

  @Test
  func operationFailuresRemainDistinctAndNeverRetryReplacement() async throws {
    let cases: [(SSHCredentialKeychainError, SSHCredentialOutcome)] = [
      (.cancelled, .cancelled),
      (.authenticationDenied, .authenticationDenied),
      (.lockedOrUnavailable, .keychainLocked),
      (.failed, .failed),
    ]
    for (error, expected) in cases {
      let fixture = Fixture(existing: [.loginPassword])
      fixture.replaceResults = [.failure(error)]
      let result = await fixture.coordinator.save(
        try fixture.editRequest([.loginPassword: .replace("secret")]))
      #expect(result.purposeOutcomes.map(\.outcome) == [expected])
      #expect(fixture.events.filter { $0.hasPrefix("replace:") }.count == 1)
      #expect(fixture.events.contains(where: { $0.hasPrefix("add:") }) == false)
    }
  }

  @Test
  func missingRestorationFailureDoesNotRetrySecretCreation() async throws {
    let fixture = Fixture(existing: [.loginPassword])
    fixture.replaceResults = [.failure(.itemMissing)]
    fixture.addResults = [.failure(.authenticationDenied)]
    let result = await fixture.coordinator.save(
      try fixture.editRequest([.loginPassword: .replace("secret")]))

    #expect(result.purposeOutcomes.map(\.outcome) == [.authenticationDenied])
    #expect(fixture.events.filter { $0.hasPrefix("replace:") }.count == 1)
    #expect(fixture.events.filter { $0.hasPrefix("add:") }.count == 1)
    #expect(fixture.events.contains(where: { $0.hasPrefix("advance:") }) == false)
  }

  @Test
  func pendingClaimFailureStopsBeforeBrandNewKeychainAdd() async throws {
    let fixture = Fixture()
    fixture.claimFails = true
    let result = await fixture.coordinator.save(
      try fixture.createRequest([.loginPassword: "secret"]))

    #expect(result.purposeOutcomes.map(\.outcome) == [.profileSaveFailed])
    #expect(fixture.events == ["claim:\(fixture.ids[0])", "commit:create"])
    #expect(fixture.events.contains(where: { $0.hasPrefix("add:") }) == false)
  }

  @Test
  func successfulAddThenCommitFailureRunsExactClaimedCleanup() async throws {
    let fixture = Fixture()
    fixture.commitResult = .failed
    let result = await fixture.coordinator.save(
      try fixture.createRequest([.loginPassword: "secret"]))

    #expect(result.outcome == .profileSaveFailed)
    #expect(!result.profileLinksCommitted)
    #expect(result.purposeOutcomes.map(\.outcome) == [.profileSaveFailed])
    #expect(
      fixture.events == [
        "claim:\(fixture.ids[0])", "add:\(fixture.ids[0])", "commit:create",
        "prepare:\(fixture.ids[0])", "delete:\(fixture.ids[0])", "complete:\(fixture.ids[0])",
      ])
  }

  @Test
  func successfulAddThenStaleCommitReportsNewPurposeAsStale() async throws {
    let fixture = Fixture()
    fixture.commitResult = .stale

    let result = await fixture.coordinator.save(
      try fixture.createRequest([.loginPassword: "secret"]))

    #expect(result.outcome == .staleProfile)
    #expect(!result.profileLinksCommitted)
    #expect(result.purposeOutcomes.map(\.outcome) == [.staleProfile])
    #expect(
      fixture.events == [
        "claim:\(fixture.ids[0])", "add:\(fixture.ids[0])", "commit:create",
        "prepare:\(fixture.ids[0])", "delete:\(fixture.ids[0])", "complete:\(fixture.ids[0])",
      ])
  }

  @Test
  func duplicateBrandNewAddDiscardsClaimWithoutDeletingExistingItem() async throws {
    let fixture = Fixture()
    fixture.addResults = [.failure(.duplicateItem)]

    let result = await fixture.coordinator.save(
      try fixture.createRequest([.loginPassword: "secret"]))

    #expect(result.outcome == .failed)
    #expect(result.profileLinksCommitted)
    #expect(result.purposeOutcomes.map(\.outcome) == [.failed])
    #expect(
      fixture.events == [
        "claim:\(fixture.ids[0])", "add:\(fixture.ids[0])", "discard:\(fixture.ids[0])",
        "commit:create",
      ])
    #expect(fixture.events.contains(where: { $0.hasPrefix("delete:") }) == false)
  }

  @Test
  func commitFailureKeepsClaimWhenExactCleanupFails() async throws {
    let fixture = Fixture()
    fixture.commitResult = .failed
    fixture.deleteResults = [.failure(.lockedOrUnavailable)]
    let result = await fixture.coordinator.save(
      try fixture.createRequest([.loginPassword: "secret"]))

    #expect(result.outcome == .profileSaveFailed)
    #expect(result.cleanupOutcome == .keychainCleanupFailed)
    #expect(fixture.events.last == "delete:\(fixture.ids[0])")
    #expect(fixture.events.contains("complete:\(fixture.ids[0])") == false)
  }

  @Test
  func profileDeletionRunsDeduplicatedCommittedCleanupOnce() async throws {
    let fixture = Fixture()
    fixture.profileDeleteCleanup = try SSHCredentialDeletionCleanupWork(
      credentialIDs: [fixture.existingID, fixture.administratorID])
    let result = await fixture.coordinator.deleteProfile(
      profileID: fixture.profileID, expectedRevision: try SSHProfileRevision(7))

    #expect(result.profileLinksCommitted)
    #expect(fixture.events.filter { $0.hasPrefix("delete:") }.count == 2)
    #expect(fixture.events.first == "delete-profile")
  }

  @Test
  @MainActor
  func liveSchedulerMovesSecurityWorkOffMainActor() async {
    let result = await SSHCredentialSecurityScheduler.live.run {
      Thread.isMainThread ? .failure(.failed) : .success(())
    }
    guard case .success = result else {
      Issue.record("Security operation ran on the main thread")
      return
    }
  }

  @Test
  func coordinatorSourceHasNoInspectionRetrievalOrSecretSerializationSurface() throws {
    let source = try String(contentsOf: coordinatorSourceURL(), encoding: .utf8)
    for forbidden in ["retrieve(", "inspect(", "exists(", "Codable", "ActionRequest", "OSStatus"] {
      #expect(!source.contains(forbidden))
    }
  }

  private func coordinatorSourceURL() -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent(
        "IbudoServices/SSH/SSHCredentialCoordinator.swift")
  }
}

private actor SecurityOperationSuspension {
  typealias Operation = @Sendable () -> Result<Void, SSHCredentialKeychainError>

  private var operationContinuation: CheckedContinuation<Void, Never>?
  private var suspendedContinuations: [CheckedContinuation<Void, Never>] = []

  func run(_ operation: Operation) async -> Result<Void, SSHCredentialKeychainError> {
    await withCheckedContinuation { continuation in
      operationContinuation = continuation
      let continuations = suspendedContinuations
      suspendedContinuations.removeAll()
      for continuation in continuations {
        continuation.resume()
      }
    }
    return operation()
  }

  func waitUntilSuspended() async {
    guard operationContinuation == nil else { return }
    await withCheckedContinuation { suspendedContinuations.append($0) }
  }

  func resume() {
    operationContinuation?.resume()
    operationContinuation = nil
  }
}

private final class Fixture: @unchecked Sendable {
  enum Mutation {
    case preserve
    case replace(String)
  }
  enum Failure: Error { case expected }

  let profileID = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
  let existingID = SSHCredentialID(UUID(uuidString: "20000000-0000-0000-0000-000000000001")!)
  let administratorID = SSHCredentialID(UUID(uuidString: "20000000-0000-0000-0000-000000000002")!)
  let keyID = SSHCredentialID(UUID(uuidString: "20000000-0000-0000-0000-000000000003")!)
  let ids = (1...3).map {
    SSHCredentialID(UUID(uuidString: "30000000-0000-0000-0000-00000000000\($0)")!)
  }
  var events: [String] = []
  var diagnostics: [[String: String]] = []
  var replaceResults: [Result<Void, SSHCredentialKeychainError>] = []
  var addResults: [Result<Void, SSHCredentialKeychainError>] = []
  var deleteResults: [Result<Void, SSHCredentialKeychainError>] = []
  var commitResult: SSHCredentialStorageMutationOutcome = .committed(
    profile: nil,
    cleanupWork: Fixture.emptyCleanupWork())
  var preflightResult: SSHCredentialPreflightOutcome!
  var pendingWork = Fixture.emptyCleanupWork()
  var pendingWorks: [SSHCredentialDeletionCleanupWork] = []
  var prepareResults: [SSHCredentialID: SSHCredentialCleanupDisposition] = [:]
  var unlinkCleanup = Fixture.emptyCleanupWork()
  var profileDeleteCleanup = Fixture.emptyCleanupWork()
  var committedLinks: [SSHCredentialPurpose: SSHCredentialID] = [:]
  var claimFails = false
  private let scheduler: SSHCredentialSecurityScheduler
  private var generatedIDIndex = 0

  init(
    existing: [SSHCredentialPurpose] = [],
    sharedAdministrator: Bool = false,
    scheduler: SSHCredentialSecurityScheduler = .immediate
  ) {
    self.scheduler = scheduler
    let references =
      existing.map { purpose in
        SSHCredentialLinkedState(
          purpose: purpose,
          reference: SSHCredentialReference(
            id: existingID(for: purpose, sharedAdministrator: sharedAdministrator),
            createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 2)))
      }
      + (sharedAdministrator
        ? [
          SSHCredentialLinkedState(
            purpose: .loginPassword,
            reference: SSHCredentialReference(
              id: existingID, createdAt: Date(timeIntervalSince1970: 1),
              updatedAt: Date(timeIntervalSince1970: 2))),
          SSHCredentialLinkedState(
            purpose: .administratorPassword,
            reference: SSHCredentialReference(
              id: existingID, createdAt: Date(timeIntervalSince1970: 1),
              updatedAt: Date(timeIntervalSince1970: 2))),
        ] : [])
    preflightResult = .available(revision: Self.revision(), references: references)
  }

  lazy var coordinator = SSHCredentialCoordinator(
    storage: SSHCredentialCoordinatorStorage(
      preflight: { [unowned self] _, _ in
        events.append("preflight")
        return preflightResult
      },
      recordPendingDeletion: { [unowned self] id in
        events.append("claim:\(id)")
        if claimFails { throw Failure.expected }
      },
      commit: { [unowned self] operation, links in
        committedLinks = Dictionary(
          uniqueKeysWithValues: links.map { ($0.purpose, $0.credentialID) })
        events.append("commit:\(operation.kind.rawValue)")
        return commitResult
      },
      advanceUpdatedAt: { [unowned self] id in events.append("advance:\(id)") },
      pendingDeletionDrainUpperBound: { [unowned self] in
        events.append("pending")
        let ids = pendingWorks.flatMap(\.credentialIDs) + pendingWork.credentialIDs
        return ids.last.map {
          SSHCredentialPendingDeletionCursor(createdAt: 0, credentialID: $0)
        }
      },
      pendingDeletionWork: { [unowned self] _, _ in
        let work: SSHCredentialDeletionCleanupWork
        if !pendingWorks.isEmpty {
          work = pendingWorks.removeFirst()
        } else {
          work = pendingWork
          pendingWork = Fixture.emptyCleanupWork()
        }
        return SSHCredentialPendingDeletionPage(
          work: work,
          nextCursor: work.credentialIDs.last.map {
            SSHCredentialPendingDeletionCursor(createdAt: 0, credentialID: $0)
          })
      },
      prepareCleanup: { [unowned self] id in
        events.append("prepare:\(id)")
        return prepareResults[id] ?? .deleteItem
      },
      completeCleanup: { [unowned self] id in events.append("complete:\(id)") },
      discardPendingDeletion: { [unowned self] id in events.append("discard:\(id)") },
      unlink: { [unowned self] _, _, purpose in
        events.append("unlink:\(purpose.rawValue)")
        return .committed(profile: nil, cleanupWork: unlinkCleanup)
      },
      deleteProfile: { [unowned self] _, _ in
        events.append("delete-profile")
        return .committed(profile: nil, cleanupWork: profileDeleteCleanup)
      }),
    keychain: SSHCredentialCoordinatorKeychain(
      add: { [unowned self] id, _ in
        events.append("add:\(id)")
        return pop(&addResults)
      },
      replace: { [unowned self] id, _ in
        events.append("replace:\(id)")
        return pop(&replaceResults)
      },
      delete: { [unowned self] id in
        events.append("delete:\(id)")
        return pop(&deleteResults)
      }),
    id: { [unowned self] in
      defer { generatedIDIndex += 1 }
      return ids[generatedIDIndex]
    },
    clock: { Date(timeIntervalSince1970: 10) },
    scheduler: scheduler,
    diagnostics: { [unowned self] in diagnostics.append($0) })

  func createRequest(_ values: [SSHCredentialPurpose: String]) throws
    -> SSHCredentialProfileSaveRequest
  {
    try SSHCredentialProfileSaveRequest(
      operation: .create(draft()),
      credentials: SSHCredentialCoordinationRequest(
        mutations: try values.keys.sorted(by: order).map {
          try SSHCredentialFormMutation(
            purpose: $0, changeIntent: .create, secret: .init(validating: values[$0]!))
        }))
  }

  func editRequest(
    _ mutations: [SSHCredentialPurpose: Mutation], administratorUsesLogin: Bool = false
  ) throws -> SSHCredentialProfileSaveRequest {
    try SSHCredentialProfileSaveRequest(
      operation: .update(
        profileID: profileID, expectedRevision: SSHProfileRevision(7), draft: draft()),
      credentials: SSHCredentialCoordinationRequest(
        mutations: try mutations.keys.sorted(by: order).map { purpose in
          switch mutations[purpose]! {
          case .preserve:
            try SSHCredentialFormMutation(purpose: purpose, changeIntent: .preserve)
          case .replace(let value):
            try SSHCredentialFormMutation(
              purpose: purpose, changeIntent: .replace, secret: .init(validating: value))
          }
        }), administratorUsesLogin: administratorUsesLogin)
  }

  private func draft() throws -> SSHProfileEditableDraft {
    try SSHProfileEditableDraft(displayName: "Profile", address: "example.test")
  }

  private func order(_ lhs: SSHCredentialPurpose, _ rhs: SSHCredentialPurpose) -> Bool {
    SSHCredentialPurpose.allCases.firstIndex(of: lhs)! < SSHCredentialPurpose.allCases.firstIndex(
      of: rhs)!
  }

  private func pop(_ results: inout [Result<Void, SSHCredentialKeychainError>]) -> Result<
    Void, SSHCredentialKeychainError
  > {
    results.isEmpty ? .success(()) : results.removeFirst()
  }

  private func existingID(
    for purpose: SSHCredentialPurpose, sharedAdministrator: Bool
  ) -> SSHCredentialID {
    switch purpose {
    case .loginPassword: existingID
    case .privateKeyPassphrase: keyID
    case .administratorPassword: sharedAdministrator ? existingID : administratorID
    }
  }

  private static func emptyCleanupWork() -> SSHCredentialDeletionCleanupWork {
    do {
      return try SSHCredentialDeletionCleanupWork(credentialIDs: [])
    } catch {
      preconditionFailure("Empty cleanup work must be valid")
    }
  }

  private static func revision() -> SSHProfileRevision {
    do {
      return try SSHProfileRevision(7)
    } catch {
      preconditionFailure("Fixture revision must be valid")
    }
  }
}

extension SSHCredentialID {
  fileprivate var description: String { rawValue.uuidString.lowercased() }
}
