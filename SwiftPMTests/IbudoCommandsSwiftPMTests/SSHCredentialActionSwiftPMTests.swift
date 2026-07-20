import Foundation
import IbudoCore
import Testing

@testable import IbudoCommands

@Suite("SSHCredentialActionSwiftPMTests")
struct SSHCredentialActionSwiftPMTests {
  private let profileID = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!

  @Test
  func catalogRegistersPurposeDeletionAndPayloadFreeSecretInsertion() throws {
    let registry = try ActionRegistry.builtIns()
    let descriptor = try #require(registry.descriptor(for: "ssh.delete_profile_credential"))

    #expect(descriptor.category == .ssh)
    #expect(descriptor.context == .workspace)
    #expect(
      descriptor.payloadSchema.fields == [
        "profile_id": ActionPayloadField(.string),
        "expected_revision": ActionPayloadField(.string),
        "purpose": ActionPayloadField(.string),
      ])
    let insertionDescriptors = registry.allDescriptors().filter {
      $0.id.rawValue.hasPrefix("ssh_profile.insert_")
        || $0.id.rawValue.hasPrefix("ssh.insert_")
    }
    #expect(
      Set(insertionDescriptors.map(\.id)) == [
        SSHSecretInsertionActionID.loginPassword,
        SSHSecretInsertionActionID.privateKeyPassphrase,
        SSHSecretInsertionActionID.administratorPassword,
      ])
    #expect(insertionDescriptors.allSatisfy { $0.payloadSchema.fields.isEmpty })
  }

  @Test
  func transientBridgeConsumesExactAuthorizationOnce() throws {
    let draft = try Self.draft(localCommand: "printf authorized")
    let snapshot = SSHCredentialSaveAuthorizationSnapshot.update(
      actionID: "ssh.update_profile",
      profileID: profileID,
      expectedRevision: try SSHProfileRevision(7),
      draft: draft
    )
    let request = BoundSaveRequest(value: "unique-secret-sentinel", snapshot: snapshot)
    let bridge = SSHCredentialSaveAuthorizationBridge<BoundSaveRequest>(snapshot: \.snapshot)

    let initial = bridge.begin(
      request: request,
      currentDraft: try Self.draft(localCommand: nil)
    )
    guard case .requiresConfirmation(let prompt) = initial else {
      Issue.record("Expected LocalCommand confirmation")
      return
    }

    #expect(bridge.confirm(snapshot: snapshot, confirmationID: prompt.id) == request)
    #expect(bridge.confirm(snapshot: snapshot, confirmationID: prompt.id) == nil)
  }

  @Test
  func transientBridgeRejectsMismatchAndInvalidationWithoutReleasingRequest() throws {
    let draft = try Self.draft(localCommand: "printf authorized")
    let snapshot = SSHCredentialSaveAuthorizationSnapshot.update(
      actionID: "ssh.update_profile",
      profileID: profileID,
      expectedRevision: try SSHProfileRevision(7),
      draft: draft
    )
    let request = BoundSaveRequest(value: "unique-secret-sentinel", snapshot: snapshot)
    let bridge = SSHCredentialSaveAuthorizationBridge<BoundSaveRequest>(snapshot: \.snapshot)
    let result = bridge.begin(
      request: request,
      currentDraft: try Self.draft(localCommand: nil)
    )
    guard case .requiresConfirmation(let prompt) = result else {
      Issue.record("Expected LocalCommand confirmation")
      return
    }
    let stale = SSHCredentialSaveAuthorizationSnapshot.update(
      actionID: "ssh.update_profile",
      profileID: profileID,
      expectedRevision: try SSHProfileRevision(8),
      draft: draft
    )

    #expect(bridge.confirm(snapshot: stale, confirmationID: prompt.id) == nil)
    #expect(bridge.confirm(snapshot: snapshot, confirmationID: prompt.id) == nil)
  }

  @Test
  func unchangedLocalCommandAuthorizesWithoutConfirmation() throws {
    let draft = try Self.draft(localCommand: "printf unchanged")
    let snapshot = SSHCredentialSaveAuthorizationSnapshot.update(
      actionID: "ssh.update_profile",
      profileID: profileID,
      expectedRevision: try SSHProfileRevision(7),
      draft: draft
    )
    let request = BoundSaveRequest(value: "ephemeral", snapshot: snapshot)
    let bridge = SSHCredentialSaveAuthorizationBridge<BoundSaveRequest>(snapshot: \.snapshot)

    #expect(
      bridge.begin(request: request, currentDraft: draft)
        == .authorized(request)
    )
  }

  @Test
  @MainActor
  func coordinationPresentationReceivesCompleteBoundedResult() async throws {
    let profile = try Self.draft(localCommand: nil).makeProfile(
      id: profileID,
      profileRevision: 7,
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2))
    let result = try SSHCredentialCoordinationResult(
      outcome: .keychainCleanupFailed,
      profileLinksCommitted: true,
      cleanupOutcome: .keychainCleanupFailed,
      touchedPurposes: [.loginPassword, .administratorPassword],
      purposeOutcomes: [
        SSHCredentialPurposeOutcome(purpose: .loginPassword, outcome: .saved),
        SSHCredentialPurposeOutcome(
          purpose: .administratorPassword,
          outcome: .authenticationDenied),
      ])
    let profileActions = SSHProfileActionHandlers(
      readProfile: { _ in .valid(profile) },
      readRecoveryIntent: { _ in .unavailable },
      readInvalidDeletionToken: { _ in .unavailable },
      createProfile: { _ in .unavailable },
      updateProfile: { _, _, _ in .unavailable },
      recoverProfile: { _, _, _ in .unavailable },
      duplicateProfile: { _, _ in .unavailable },
      deleteProfile: { _, _ in .unavailable },
      deleteInvalidProfile: { _, _ in .unavailable },
      setFavorite: { _, _, _ in .unavailable },
      coordinateProfileDeletion: { _ in result },
      refresh: { .succeeded },
      present: { _ in .succeeded })
    let request = ActionRequest(
      id: "ssh.delete_profile",
      payload: [
        "profile_id": .string(profileID.uuidString),
        "expected_revision": .string("7"),
      ])

    let pending = try await profileActions.deleteProfileAsync?(
      request,
      ActionContextSnapshot(),
      .none,
      { operation in operation() })
    guard case .requiresConfirmation(let prompt) = pending else {
      Issue.record("Expected deletion confirmation")
      return
    }
    let captured = try await SSHCredentialCoordinationDispatchCapture.capture {
      try await profileActions.deleteProfileAsync?(
        request,
        ActionContextSnapshot(),
        .confirmed(prompt.id),
        { operation in operation() })
    }

    #expect(captured.coordinationResult == result)
  }

  @MainActor
  @Test
  func confirmedProfileDeletionConsumesAuthorizationBeforeAwaitedCleanupResult() async throws {
    let credentialID = SSHCredentialID(
      UUID(uuidString: "11111111-2222-3333-4444-555555555555")!)
    let profile = try Self.draft(localCommand: nil).makeProfile(
      id: profileID,
      profileRevision: 7,
      credentialLinks: [
        SSHProfileCredentialLink(purpose: .loginPassword, credentialID: credentialID)
      ],
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2))
    let calls = CallCounter()
    let cleanupFailure = try SSHCredentialCoordinationResult(
      outcome: .keychainCleanupFailed,
      profileLinksCommitted: true,
      cleanupOutcome: .keychainCleanupFailed,
      touchedPurposes: [],
      purposeOutcomes: [])
    let profileActions = SSHProfileActionHandlers(
      readProfile: { _ in .valid(profile) },
      readRecoveryIntent: { _ in .unavailable },
      readInvalidDeletionToken: { _ in .unavailable },
      createProfile: { _ in .unavailable },
      updateProfile: { _, _, _ in .unavailable },
      recoverProfile: { _, _, _ in .unavailable },
      duplicateProfile: { _, _ in .unavailable },
      deleteProfile: { _, _ in
        Issue.record("Legacy deletion must not run")
        return .unavailable
      },
      deleteInvalidProfile: { _, _ in .unavailable },
      setFavorite: { _, _, _ in .unavailable },
      coordinateProfileDeletion: { target in
        calls.increment()
        #expect(
          target
            == .valid(
              profileID: self.profileID,
              expectedRevision: try! SSHProfileRevision(7)))
        return cleanupFailure
      },
      refresh: { .succeeded },
      present: { _ in .succeeded })
    let actions = SSHActionHandlers(
      profileActions: profileActions,
      openPicker: {},
      createPane: { _ in .unavailable(ActionUnavailable(reason: "", diagnosticCode: "")) })
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(shellActions: .unavailable, sshActions: actions))
    let request = ActionRequest(
      id: "ssh.delete_profile",
      payload: [
        "profile_id": .string(profileID.uuidString),
        "expected_revision": .string("7"),
      ])
    let initial = try await dispatcher.dispatchAsync(
      request,
      context: ActionContextSnapshot())
    guard case .requiresConfirmation(let prompt) = initial else {
      Issue.record("Expected exact deletion confirmation")
      return
    }

    let confirmed = try await dispatcher.dispatchAsync(
      request,
      context: ActionContextSnapshot(),
      confirmation: .confirmed(prompt.id))
    guard case .failed(let cleanupFailureResult) = confirmed else {
      Issue.record("Expected truthful cleanup failure")
      return
    }
    #expect(cleanupFailureResult.diagnostic.diagnosticCode == "keychain_cleanup_failed")
    #expect(calls.value == 1)

    _ = try await dispatcher.dispatchAsync(
      request,
      context: ActionContextSnapshot(),
      confirmation: .confirmed(prompt.id))
    #expect(calls.value == 1)
  }

  private static func draft(localCommand: String?) throws -> SSHProfileEditableDraft {
    try SSHProfileEditableDraft(
      displayName: "Host",
      address: "host.example",
      permitLocalCommand: localCommand == nil ? nil : .yes,
      localCommand: localCommand
    )
  }
}

private struct BoundSaveRequest: Sendable, Equatable {
  let value: String
  let snapshot: SSHCredentialSaveAuthorizationSnapshot
}

private final class CallCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  var value: Int { lock.withLock { count } }

  func increment() {
    lock.withLock { count += 1 }
  }
}
