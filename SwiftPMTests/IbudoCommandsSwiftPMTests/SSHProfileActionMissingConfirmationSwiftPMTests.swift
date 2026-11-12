import Foundation
import IbudoCore
import Testing

@testable import IbudoCommands

@MainActor
@Suite("SSH profile issued confirmation termination")
struct SSHProfileActionMissingConfirmationSwiftPMTests {
  private let profileID = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!

  @Test
  func issuedOperationConfirmationIsConsumedWhenCurrentRowDisappears() async throws {
    for scenario in try Self.scenarios(profileID: profileID) {
      let dispatcher = try Self.dispatcher(scenario.recorder)
      guard
        case .requiresConfirmation(let prompt) = try await dispatcher.dispatchAsync(
          scenario.request,
          context: .init()
        )
      else {
        Issue.record("Expected operation confirmation for \(scenario.request.id.rawValue)")
        continue
      }
      scenario.recorder.readResult = nil
      let missing = try await dispatcher.dispatchAsync(
        scenario.request,
        context: .init(),
        confirmation: .confirmed(prompt.id)
      )
      #expect(Self.failureCode(missing) == "ssh_profile_missing")
      #expect(scenario.recorder.refreshCount == 1)
      #expect(scenario.recorder.totalMutations == 0)

      try scenario.restore()
      let replay = try await dispatcher.dispatchAsync(
        scenario.request,
        context: .init(),
        confirmation: .confirmed(prompt.id)
      )
      #expect(Self.failureCode(replay) == "ssh_invalid_profile_confirmation")
      #expect(scenario.recorder.refreshCount == 1)
      #expect(scenario.recorder.totalMutations == 0)
    }
  }

  @Test
  func forgedConfirmationOnMissingRowCannotRefreshOrMutate() async throws {
    let scenarios = try Self.scenarios(profileID: profileID)
    for (index, scenario) in scenarios.enumerated() {
      let sourceDispatcher = try Self.dispatcher(scenario.recorder)
      guard
        case .requiresConfirmation(let prompt) = try await sourceDispatcher.dispatchAsync(
          scenario.request,
          context: .init()
        )
      else {
        Issue.record("Expected source operation confirmation")
        continue
      }
      let missingRecorder = try ReviewRecorder()
      missingRecorder.readResult = nil
      let missingDispatcher = try Self.dispatcher(missingRecorder)
      let forged = try await missingDispatcher.dispatchAsync(
        scenario.request,
        context: .init(),
        confirmation: .confirmed(prompt.id)
      )
      #expect(Self.failureCode(forged) == "ssh_invalid_profile_confirmation")
      #expect(missingRecorder.refreshCount == 0)
      #expect(missingRecorder.totalMutations == 0)

      if index < 3 {
        let unconfirmed = try await missingDispatcher.dispatchAsync(
          scenario.request, context: .init())
        #expect(Self.failureCode(unconfirmed) == "ssh_profile_missing")
        #expect(missingRecorder.refreshCount == 1)
        #expect(missingRecorder.totalMutations == 0)
      }
    }
  }

  @Test
  func issuedRecoveryConfirmationTerminatesAcrossInterReadOutcomes() async throws {
    for outcome in RecoveryTerminalOutcome.allCases {
      let recorder = try Self.recoveryRecorder(profileID: profileID)
      let request = try Self.recoveryRequest(profileID)
      let dispatcher = try Self.dispatcher(recorder)
      guard
        case .requiresConfirmation(let operationPrompt) = try await dispatcher.dispatchAsync(
          request,
          context: .init()
        )
      else {
        Issue.record("Expected recovery operation confirmation")
        continue
      }
      try outcome.apply(to: recorder, profileID: profileID)
      let result = try await dispatcher.dispatchAsync(
        request,
        context: .init(),
        confirmation: .confirmed(operationPrompt.id)
      )
      switch outcome {
      case .missing:
        #expect(Self.unavailableCode(result) == "ssh_profile_unavailable")
        #expect(recorder.refreshCount == 1)
      case .failed:
        #expect(Self.failureCode(result) == "ssh_profile_transaction_failed")
        #expect(recorder.refreshCount == 0)
      case .unavailable, .wrongIdentity:
        guard case .requiresConfirmation(let conflictPrompt) = result else {
          Issue.record("Expected retained recovery conflict")
          continue
        }
        #expect(recorder.refreshCount == 0)
        #expect(
          try await dispatcher.dispatchAsync(
            request,
            context: .init(),
            confirmation: .confirmed(conflictPrompt.id)
          ).isSucceeded
        )
        #expect(recorder.refreshCount == 1)
      }
      #expect(recorder.totalMutations == 0)
      recorder.recoveryOutcome = .available(try Self.recoveryIntent(id: profileID))
      let replay = try await dispatcher.dispatchAsync(
        request,
        context: .init(),
        confirmation: .confirmed(operationPrompt.id)
      )
      #expect(Self.failureCode(replay) == "ssh_invalid_profile_confirmation")
      #expect(recorder.refreshCount == (outcome == .failed ? 0 : 1))
      #expect(recorder.totalMutations == 0)
    }
  }

  @Test
  func forgedRecoveryConfirmationCannotUseTerminalInterReadOutcome() async throws {
    let sourceRecorder = try Self.recoveryRecorder(profileID: profileID)
    let request = try Self.recoveryRequest(profileID)
    let sourceDispatcher = try Self.dispatcher(sourceRecorder)
    guard
      case .requiresConfirmation(let prompt) = try await sourceDispatcher.dispatchAsync(
        request,
        context: .init()
      )
    else {
      Issue.record("Expected source recovery confirmation")
      return
    }

    for outcome in RecoveryTerminalOutcome.allCases {
      let recorder = try Self.recoveryRecorder(profileID: profileID)
      try outcome.apply(to: recorder, profileID: profileID)
      let forged = try await Self.dispatcher(recorder).dispatchAsync(
        request,
        context: .init(),
        confirmation: .confirmed(prompt.id)
      )
      #expect(Self.failureCode(forged) == "ssh_invalid_profile_confirmation")
      #expect(recorder.refreshCount == 0)
      #expect(recorder.presentations.isEmpty)
      #expect(recorder.totalMutations == 0)
    }

    let presentationRecorder = try Self.recoveryRecorder(profileID: profileID)
    presentationRecorder.recoveryOutcome = .unavailable
    presentationRecorder.invalidTokenOutcome = .succeeded(
      try Self.deletionIntent(id: profileID)
    )
    #expect(
      try await Self.dispatcher(presentationRecorder).dispatchAsync(
        Self.editRequest(profileID),
        context: .init()
      ).isSucceeded
    )
    #expect(presentationRecorder.presentations.count == 1)
    guard case .deleteOrReimport(let presentedID, _) = presentationRecorder.presentations.first
    else {
      Issue.record("Expected Delete/Re-import-only presentation")
      return
    }
    #expect(presentedID == profileID)
  }
}

extension SSHProfileActionMissingConfirmationSwiftPMTests {
  fileprivate enum RecoveryTerminalOutcome: CaseIterable, Equatable {
    case missing
    case unavailable
    case failed
    case wrongIdentity

    @MainActor
    func apply(to recorder: ReviewRecorder, profileID: UUID) throws {
      switch self {
      case .missing:
        recorder.recoveryOutcome = .missing
      case .unavailable:
        recorder.recoveryOutcome = .unavailable
      case .failed:
        recorder.recoveryOutcome = .failed(.transactionFailed)
      case .wrongIdentity:
        recorder.recoveryOutcome = .available(
          try SSHProfileActionMissingConfirmationSwiftPMTests.recoveryIntent(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
          )
        )
      }
    }
  }

  fileprivate struct Scenario {
    let request: ActionRequest
    let recorder: ReviewRecorder
    let restore: () throws -> Void
  }

  fileprivate static func scenarios(profileID: UUID) throws -> [Scenario] {
    let updateRecorder = try ReviewRecorder()
    updateRecorder.readResult = .valid(try profile(id: profileID, revision: 4))
    let update = Scenario(
      request: try updateRequest(profileID, revision: 4),
      recorder: updateRecorder,
      restore: {
        updateRecorder.readResult = .valid(try profile(id: profileID, revision: 4))
      }
    )

    let duplicateRecorder = try ReviewRecorder()
    duplicateRecorder.readResult = .valid(
      try profile(id: profileID, revision: 4, localCommand: "duplicate-command")
    )
    let duplicate = Scenario(
      request: revisionRequest("ssh.duplicate_profile", profileID, revision: 4),
      recorder: duplicateRecorder,
      restore: {
        duplicateRecorder.readResult = .valid(
          try profile(id: profileID, revision: 4, localCommand: "duplicate-command")
        )
      }
    )

    let recoveryRecorder = try ReviewRecorder()
    recoveryRecorder.readResult = .invalid(try invalidProfile(id: profileID))
    recoveryRecorder.recoveryOutcome = .available(try recoveryIntent(id: profileID))
    let recovery = Scenario(
      request: try recoveryRequest(profileID),
      recorder: recoveryRecorder,
      restore: {
        recoveryRecorder.readResult = .invalid(try invalidProfile(id: profileID))
        recoveryRecorder.recoveryOutcome = .available(try recoveryIntent(id: profileID))
      }
    )

    let validDeleteRecorder = try ReviewRecorder()
    validDeleteRecorder.readResult = .valid(try profile(id: profileID, revision: 4))
    let validDelete = Scenario(
      request: revisionRequest("ssh.delete_profile", profileID, revision: 4),
      recorder: validDeleteRecorder,
      restore: {
        validDeleteRecorder.readResult = .valid(try profile(id: profileID, revision: 4))
      }
    )

    let invalidDeleteRecorder = try ReviewRecorder()
    invalidDeleteRecorder.readResult = .invalid(try invalidProfile(id: profileID))
    invalidDeleteRecorder.invalidTokenOutcome = .succeeded(try deletionIntent(id: profileID))
    let invalidDelete = Scenario(
      request: invalidDeleteRequest(profileID),
      recorder: invalidDeleteRecorder,
      restore: {
        invalidDeleteRecorder.readResult = .invalid(try invalidProfile(id: profileID))
        invalidDeleteRecorder.invalidTokenOutcome = .succeeded(try deletionIntent(id: profileID))
      }
    )
    return [update, duplicate, recovery, validDelete, invalidDelete]
  }

  fileprivate static func dispatcher(_ recorder: ReviewRecorder) throws -> ActionDispatcher {
    let profileActions = SSHProfileActionHandlers(
      readProfile: recorder.readProfile,
      readRecoveryIntent: recorder.readRecoveryIntent,
      readInvalidDeletionToken: recorder.readInvalidDeletionToken,
      createProfile: recorder.createProfile,
      updateProfile: recorder.updateProfile,
      recoverProfile: recorder.recoverProfile,
      duplicateProfile: recorder.duplicateProfile,
      deleteProfile: recorder.deleteProfile,
      deleteInvalidProfile: recorder.deleteInvalidProfile,
      setFavorite: recorder.setFavorite,
      refresh: recorder.refresh,
      present: recorder.present
    )
    return ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        sshActions: SSHActionHandlers(
          profileActions: profileActions
        )
      )
    )
  }

  fileprivate static func draft(localCommand: String) throws -> SSHProfileEditableDraft {
    try SSHProfileEditableDraft(
      displayName: "Production",
      address: "prod.example.com",
      username: "deploy",
      permitLocalCommand: .yes,
      localCommand: localCommand
    )
  }

  fileprivate static func profile(
    id: UUID,
    revision: UInt64,
    localCommand: String? = nil
  ) throws -> SSHProfile {
    let profileDraft =
      try localCommand.map(draft(localCommand:))
      ?? SSHProfileEditableDraft(displayName: "Production", address: "prod.example.com")
    return try profileDraft.makeProfile(
      id: id,
      profileRevision: revision,
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
  }

  fileprivate static func invalidProfile(id: UUID) throws -> SSHProfileInvalidResult {
    try SSHProfileInvalidResult(profileID: id, reasonCodes: [.emptyAddress])
  }

  fileprivate static func recoveryIntent(id: UUID) throws -> SSHProfileRecoveryEditorIntent {
    SSHProfileRecoveryEditorIntent(
      profileID: id,
      token: try SSHProfileRecoveryToken(encodedValue: "AQID"),
      values: try SSHProfileRecoveryEditorValues(displayName: "Host", address: "host.example.com")
    )
  }

  fileprivate static func recoveryRecorder(profileID: UUID) throws -> ReviewRecorder {
    let recorder = try ReviewRecorder()
    recorder.readResult = .invalid(try invalidProfile(id: profileID))
    recorder.recoveryOutcome = .available(try recoveryIntent(id: profileID))
    return recorder
  }

  fileprivate static func editRequest(_ id: UUID) -> ActionRequest {
    ActionRequest(id: "ssh.edit_profile", payload: ["profile_id": .string(id.uuidString)])
  }

  fileprivate static func deletionIntent(id: UUID) throws -> SSHInvalidProfileDeletionIntent {
    SSHInvalidProfileDeletionIntent(
      profileID: id,
      token: try SSHInvalidProfileDeletionToken(encodedValue: "AQID")
    )
  }

  fileprivate static func updateRequest(_ id: UUID, revision: UInt64) throws -> ActionRequest {
    ActionRequest(
      id: "ssh.update_profile",
      payload: [
        "profile_id": .string(id.uuidString),
        "expected_revision": .string(String(revision)),
        "draft": .string(
          try SSHProfileActionDraftPayload.encode(draft(localCommand: "update-command"))
        ),
      ]
    )
  }

  fileprivate static func recoveryRequest(_ id: UUID) throws -> ActionRequest {
    ActionRequest(
      id: "ssh.recover_profile",
      payload: [
        "profile_id": .string(id.uuidString),
        "recovery_token": .string("AQID"),
        "draft": .string(
          try SSHProfileActionDraftPayload.encode(draft(localCommand: "recovery-command"))
        ),
      ]
    )
  }

  fileprivate static func revisionRequest(
    _ actionID: ActionID,
    _ id: UUID,
    revision: UInt64
  ) -> ActionRequest {
    ActionRequest(
      id: actionID,
      payload: [
        "profile_id": .string(id.uuidString),
        "expected_revision": .string(String(revision)),
      ]
    )
  }

  fileprivate static func invalidDeleteRequest(_ id: UUID) -> ActionRequest {
    ActionRequest(
      id: "ssh.delete_profile",
      payload: [
        "profile_id": .string(id.uuidString),
        "invalid_row_token": .string("AQID"),
      ]
    )
  }

  fileprivate static func failureCode(_ result: ActionDispatchResult) -> String? {
    guard case .failed(let failure) = result else { return nil }
    return failure.diagnostic.diagnosticCode
  }

  fileprivate static func unavailableCode(_ result: ActionDispatchResult) -> String? {
    guard case .unavailable(let unavailable) = result else { return nil }
    return unavailable.diagnosticCode
  }
}

extension ActionDispatchResult {
  fileprivate var isSucceeded: Bool {
    guard case .succeeded = self else { return false }
    return true
  }
}
