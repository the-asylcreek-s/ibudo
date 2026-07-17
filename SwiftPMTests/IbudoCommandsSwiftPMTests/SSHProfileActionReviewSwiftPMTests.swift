import Foundation
@testable import IbudoCommands
import IbudoCore
import Testing

@MainActor
@Suite("SSHProfileActionReviewSwiftPMTests")
struct SSHProfileActionReviewSwiftPMTests {
  private let requestedID = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!
  private let wrongID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

  @Test
  func openCreateMapsEveryTypedPresentationEffect() throws {
    let recorder = try ReviewRecorder()
    let dispatcher = try Self.dispatcher(recorder)
    let request = ActionRequest(id: "ssh.open_create_profile_modal")
    let sensitiveSentinel = "presentation-secret-sentinel"
    let wrongActionID: ActionID = "ssh.injected_wrong_action"

    #expect(dispatcher.dispatch(request, context: .init()).isSucceeded)
    recorder.presentationEffect = .unavailable
    let unavailable = dispatcher.dispatch(request, context: .init())
    #expect(unavailable.unavailableCode == "ssh_profile_presentation_unavailable")
    #expect(unavailable.unavailableReason == "SSH profile presentation is unavailable.")
    #expect(unavailable.unavailableReason?.contains(sensitiveSentinel) == false)
    recorder.presentationEffect = .failed
    let failed = dispatcher.dispatch(request, context: .init())
    #expect(failed.failureCode == "ssh_profile_presentation_failed")
    #expect(failed.failureMessage == "SSH profile presentation failed.")
    #expect(failed.failureActionID == request.id)
    #expect(failed.failureMessage?.contains(sensitiveSentinel) == false)
    #expect(failed.failureActionID != wrongActionID)
    #expect(recorder.presentations == [.create, .create, .create])
  }

  @Test
  func validEditMapsTypedPresentationEffectsAndRejectsWrongCurrentIdentity() throws {
    let recorder = try ReviewRecorder()
    recorder.readResult = .valid(try Self.profile(id: requestedID, revision: 4))
    let dispatcher = try Self.dispatcher(recorder)
    let request = Self.editRequest(requestedID)
    #expect(dispatcher.dispatch(request, context: .init()).isSucceeded)
    recorder.presentationEffect = .unavailable
    let unavailable = dispatcher.dispatch(request, context: .init())
    #expect(unavailable.unavailableCode == "ssh_profile_presentation_unavailable")
    #expect(unavailable.unavailableReason == "SSH profile presentation is unavailable.")
    recorder.presentationEffect = .failed
    let failed = dispatcher.dispatch(request, context: .init())
    #expect(failed.failureCode == "ssh_profile_presentation_failed")
    #expect(failed.failureMessage == "SSH profile presentation failed.")
    #expect(failed.failureActionID == request.id)
    #expect(recorder.presentations.count == 3)

    recorder.presentations.removeAll()
    recorder.readResult = .valid(try Self.profile(id: wrongID, revision: 4))
    recorder.presentationEffect = .succeeded
    let result = dispatcher.dispatch(request, context: .init())
    #expect(result.unavailableCode == "ssh_profile_unavailable")
    #expect(recorder.presentations.isEmpty)
    #expect(recorder.totalMutations == 0)
  }

  @Test
  func invalidEditPreservesRecoveryMissingFailedAndUnavailableDistinctions() throws {
    let recorder = try ReviewRecorder()
    recorder.readResult = .invalid(
      try SSHProfileInvalidResult(profileID: requestedID, reasonCodes: [.emptyAddress])
    )
    let dispatcher = try Self.dispatcher(recorder)
    let request = Self.editRequest(requestedID)

    recorder.recoveryOutcome = .missing
    let missing = dispatcher.dispatch(request, context: .init())
    #expect(missing.unavailableCode == "ssh_profile_unavailable")
    #expect(recorder.refreshCount == 1)
    #expect(recorder.presentations.isEmpty)

    recorder.recoveryOutcome = .failed(.transactionFailed)
    let failed = dispatcher.dispatch(request, context: .init())
    #expect(failed.failureCode == "ssh_profile_transaction_failed")
    #expect(recorder.refreshCount == 1)
    #expect(recorder.presentations.isEmpty)

    recorder.recoveryOutcome = .unavailable
    recorder.invalidTokenOutcome = .succeeded(
      SSHInvalidProfileDeletionIntent(
        profileID: requestedID,
        token: try SSHInvalidProfileDeletionToken(encodedValue: "AQID")
      )
    )
    #expect(dispatcher.dispatch(request, context: .init()).isSucceeded)
    #expect(recorder.presentations.count == 1)
    #expect(recorder.totalMutations == 0)
  }

  @Test
  func recoveryMissingMapsTypedRefreshUnavailableAndFailureWithoutMutation() throws {
    let recorder = try ReviewRecorder()
    recorder.readResult = .invalid(
      try SSHProfileInvalidResult(profileID: requestedID, reasonCodes: [.emptyAddress])
    )
    recorder.recoveryOutcome = .missing
    let dispatcher = try Self.dispatcher(recorder)
    let request = try Self.recoveryRequest(requestedID, token: "AQID")
    recorder.refreshEffect = .unavailable
    let unavailable = dispatcher.dispatch(request, context: .init())
    #expect(unavailable.unavailableCode == "ssh_profile_refresh_unavailable")
    #expect(unavailable.unavailableReason == "SSH profile refresh is unavailable.")

    recorder.refreshEffect = .failed
    let failed = dispatcher.dispatch(request, context: .init())
    #expect(failed.failureCode == "ssh_profile_refresh_failed")
    #expect(failed.failureMessage == "SSH profile refresh failed.")
    #expect(failed.failureActionID == request.id)
    #expect(recorder.recoveredTokens.isEmpty)
    #expect(recorder.presentations.isEmpty)
  }

  @Test
  func mutationSuccessMissingAndConflictAcknowledgementMapTypedRefreshEffects() throws {
    let recorder = try ReviewRecorder()
    recorder.readResult = .valid(try Self.profile(id: requestedID, revision: 3))
    let dispatcher = try Self.dispatcher(recorder)
    let create = try Self.createRequest()
    recorder.refreshEffect = .unavailable
    let unavailable = dispatcher.dispatch(create, context: .init())
    #expect(unavailable.unavailableCode == "ssh_profile_refresh_unavailable")
    #expect(unavailable.unavailableReason == "SSH profile refresh is unavailable.")
    #expect(recorder.createdDrafts.count == 1)

    recorder.updateOutcome = .missing
    recorder.refreshEffect = .failed
    let update = try Self.updateRequest(requestedID, revision: 3)
    let failed = dispatcher.dispatch(update, context: .init())
    #expect(failed.failureCode == "ssh_profile_refresh_failed")
    #expect(failed.failureMessage == "SSH profile refresh failed.")
    #expect(failed.failureActionID == update.id)
    #expect(recorder.updatedRevisions.count == 1)

    recorder.readResult = .valid(try Self.profile(id: requestedID, revision: 4))
    recorder.refreshEffect = .succeeded
    guard case .requiresConfirmation(let conflict) = dispatcher.dispatch(
      update,
      context: .init()
    ) else {
      Issue.record("Expected current-state conflict")
      return
    }
    recorder.refreshEffect = .unavailable
    let conflictRefresh = dispatcher.dispatch(
      update,
      context: .init(),
      confirmation: .confirmed(conflict.id)
    )
    #expect(conflictRefresh.unavailableCode == "ssh_profile_refresh_unavailable")
    #expect(conflictRefresh.unavailableReason == "SSH profile refresh is unavailable.")
    #expect(recorder.updatedRevisions.count == 1)
  }

  @Test
  func forgedConflictAcknowledgementCannotRefreshAndRegisteredAcknowledgementIsOneShot() throws {
    let recorder = try ReviewRecorder()
    recorder.readResult = .valid(try Self.profile(id: requestedID, revision: 8))
    let dispatcher = try Self.dispatcher(recorder)
    let request = try Self.updateRequest(requestedID, revision: 7)
    let draft = try Self.draft()
    let revision = try SSHProfileRevision(7)
    let forged = SSHProfileActionConfirmation.conflictID(
      actionID: "ssh.update_profile",
      profileID: requestedID,
      revision: revision,
      draft: draft
    )

    #expect(
      dispatcher.dispatch(
        request,
        context: .init(),
        confirmation: .confirmed(forged)
      ).failureCode == "ssh_invalid_profile_confirmation"
    )
    #expect(recorder.refreshCount == 0)
    #expect(recorder.updatedRevisions.isEmpty)

    guard case .requiresConfirmation(let prompt) = dispatcher.dispatch(
      request,
      context: .init()
    ) else {
      Issue.record("Expected registered conflict")
      return
    }
    #expect(
      dispatcher.dispatch(
        request,
        context: .init(),
        confirmation: .confirmed(prompt.id)
      ).isSucceeded
    )
    #expect(recorder.refreshCount == 1)
    #expect(
      dispatcher.dispatch(
        request,
        context: .init(),
        confirmation: .confirmed(prompt.id)
      ).failureCode == "ssh_invalid_profile_confirmation"
    )
    #expect(recorder.refreshCount == 1)
  }

  @Test
  func currentIdentityMismatchBlocksEveryProfileActionAndCommandConfirmationBypass() throws {
    let wrongProfile = try Self.profile(id: wrongID, revision: 5)
    let recorder = try ReviewRecorder()
    recorder.readResult = .valid(wrongProfile)
    let dispatcher = try Self.dispatcher(recorder)
    let update = try Self.updateRequest(
      requestedID,
      revision: 5,
      draft: Self.draft(permitLocalCommand: .yes, localCommand: "identity-command-sentinel")
    )
    let requests = [
      Self.editRequest(requestedID),
      update,
      Self.revisionRequest("ssh.duplicate_profile", requestedID, revision: 5),
      Self.favoriteRequest(requestedID, revision: 5),
    ]

    for request in requests {
      let result = dispatcher.dispatch(request, context: .init())
      #expect(result.unavailableCode == "ssh_profile_unavailable")
    }
    let delete = Self.revisionRequest("ssh.delete_profile", requestedID, revision: 5)
    guard case .requiresConfirmation(let deletePrompt) = dispatcher.dispatch(
      delete,
      context: .init()
    ) else {
      Issue.record("Expected delete confirmation")
      return
    }
    #expect(
      dispatcher.dispatch(
        delete,
        context: .init(),
        confirmation: .confirmed(deletePrompt.id)
      ).unavailableCode == "ssh_profile_unavailable"
    )
    #expect(recorder.presentations.isEmpty)
    #expect(recorder.totalMutations == 0)
  }

  @Test
  func invalidTokenAndRecoveryIntentIdentityMismatchCannotPresentOrMutate() throws {
    let recorder = try ReviewRecorder()
    recorder.readResult = .invalid(
      try SSHProfileInvalidResult(profileID: requestedID, reasonCodes: [.emptyAddress])
    )
    recorder.recoveryOutcome = .available(
      SSHProfileRecoveryEditorIntent(
        profileID: wrongID,
        token: try SSHProfileRecoveryToken(encodedValue: "AQID"),
        values: try SSHProfileRecoveryEditorValues(displayName: "Host", address: " ")
      )
    )
    let dispatcher = try Self.dispatcher(recorder)
    #expect(
      dispatcher.dispatch(Self.editRequest(requestedID), context: .init()).unavailableCode
        == "ssh_profile_unavailable"
    )

    recorder.recoveryOutcome = .unavailable
    recorder.invalidTokenOutcome = .succeeded(
      SSHInvalidProfileDeletionIntent(
        profileID: wrongID,
        token: try SSHInvalidProfileDeletionToken(encodedValue: "AQID")
      )
    )
    #expect(
      dispatcher.dispatch(Self.editRequest(requestedID), context: .init()).unavailableCode
        == "ssh_profile_unavailable"
    )
    #expect(recorder.presentations.isEmpty)
    #expect(recorder.totalMutations == 0)
  }

  @Test
  func updateLocalCommandTransitionMatrixMatchesCorePolicyAtHandlerBoundary() throws {
    let cases: [(SSHYesNo?, String?, SSHYesNo?, String?, Bool)] = [
      (nil, nil, .yes, "introduced", true),
      (.no, nil, .yes, "enabled", true),
      (.yes, "old", .yes, "changed", true),
      (.yes, "same", .yes, "same", false),
      (.yes, "old", .no, nil, false),
      (.yes, "old", nil, nil, false),
    ]
    for (previousPermit, previousCommand, nextPermit, nextCommand, requiresPrompt) in cases {
      let recorder = try ReviewRecorder()
      recorder.readResult = .valid(
        try Self.profile(
          id: requestedID,
          revision: 2,
          permitLocalCommand: previousPermit,
          localCommand: previousCommand
        )
      )
      let dispatcher = try Self.dispatcher(recorder)
      let request = try Self.updateRequest(
        requestedID,
        revision: 2,
        draft: Self.draft(permitLocalCommand: nextPermit, localCommand: nextCommand)
      )
      let result = dispatcher.dispatch(request, context: .init())
      #expect(result.requiresConfirmation == requiresPrompt)
      #expect(recorder.updatedRevisions.count == (requiresPrompt ? 0 : 1))
    }
  }

  @Test
  func sameIDValidBackedActionsTreatCurrentInvalidRowAsStale() throws {
    let invalid = try SSHProfileInvalidResult(
      profileID: requestedID,
      reasonCodes: [.invalidRevision]
    )
    let requests = [
      try Self.updateRequest(requestedID, revision: 4),
      Self.revisionRequest("ssh.duplicate_profile", requestedID, revision: 4),
    ]
    for request in requests {
      let recorder = try ReviewRecorder()
      recorder.readResult = .invalid(invalid)
      let dispatcher = try Self.dispatcher(recorder)
      try Self.expectConflictRefreshOnly(request, dispatcher: dispatcher, recorder: recorder)
    }

    let favoriteRecorder = try ReviewRecorder()
    favoriteRecorder.readResult = .invalid(invalid)
    let favoriteResult = try Self.dispatcher(favoriteRecorder).dispatch(
      Self.favoriteRequest(requestedID, revision: 4),
      context: .init()
    )
    #expect(favoriteResult.failureCode == "ssh_profile_conflict")
    #expect(favoriteRecorder.refreshCount == 1)
    #expect(favoriteRecorder.totalMutations == 0)

    let deleteRecorder = try ReviewRecorder()
    deleteRecorder.readResult = .invalid(invalid)
    let deleteDispatcher = try Self.dispatcher(deleteRecorder)
    let delete = Self.revisionRequest("ssh.delete_profile", requestedID, revision: 4)
    guard case .requiresConfirmation(let deletePrompt) = deleteDispatcher.dispatch(
      delete,
      context: .init()
    ) else {
      Issue.record("Expected exact delete confirmation")
      return
    }
    guard case .requiresConfirmation(let conflictPrompt) = deleteDispatcher.dispatch(
      delete,
      context: .init(),
      confirmation: .confirmed(deletePrompt.id)
    ) else {
      Issue.record("Expected same-ID kind conflict")
      return
    }
    #expect(deleteRecorder.refreshCount == 0)
    #expect(deleteRecorder.totalMutations == 0)
    #expect(
      deleteDispatcher.dispatch(
        delete,
        context: .init(),
        confirmation: .confirmed(conflictPrompt.id)
      ).isSucceeded
    )
    #expect(deleteRecorder.refreshCount == 1)
    #expect(deleteRecorder.totalMutations == 0)
  }

  @Test
  func sameIDInvalidBackedActionsTreatCurrentValidRowAsStale() throws {
    let current = try Self.profile(id: requestedID, revision: 6)

    let recoveryRecorder = try ReviewRecorder()
    recoveryRecorder.readResult = .valid(current)
    let recoveryDispatcher = try Self.dispatcher(recoveryRecorder)
    try Self.expectConflictRefreshOnly(
      Self.recoveryRequest(requestedID, token: "AQID"),
      dispatcher: recoveryDispatcher,
      recorder: recoveryRecorder
    )

    let deleteRecorder = try ReviewRecorder()
    deleteRecorder.readResult = .valid(current)
    let deleteDispatcher = try Self.dispatcher(deleteRecorder)
    let invalidDelete = Self.invalidDeleteRequest(requestedID, token: "AQID")
    guard case .requiresConfirmation(let deletePrompt) = deleteDispatcher.dispatch(
      invalidDelete,
      context: .init()
    ) else {
      Issue.record("Expected exact invalid-row delete confirmation")
      return
    }
    guard case .requiresConfirmation(let conflictPrompt) = deleteDispatcher.dispatch(
      invalidDelete,
      context: .init(),
      confirmation: .confirmed(deletePrompt.id)
    ) else {
      Issue.record("Expected same-ID kind conflict")
      return
    }
    #expect(deleteRecorder.refreshCount == 0)
    #expect(deleteRecorder.totalMutations == 0)
    #expect(
      deleteDispatcher.dispatch(
        invalidDelete,
        context: .init(),
        confirmation: .confirmed(conflictPrompt.id)
      ).isSucceeded
    )
    #expect(deleteRecorder.refreshCount == 1)
    #expect(deleteRecorder.totalMutations == 0)
  }

  @Test
  func editAlwaysPresentsTheCurrentlyResolvedSameIDRowKind() throws {
    let recorder = try ReviewRecorder()
    recorder.readResult = .valid(try Self.profile(id: requestedID, revision: 2))
    let dispatcher = try Self.dispatcher(recorder)
    let request = Self.editRequest(requestedID)
    #expect(dispatcher.dispatch(request, context: .init()).isSucceeded)

    recorder.readResult = .invalid(
      try SSHProfileInvalidResult(profileID: requestedID, reasonCodes: [.emptyAddress])
    )
    let sourceID = "/Users/example/.ssh/config"
    let provenance = try SSHProfileSourceProvenance(
      sourceID: sourceID,
      hostSelector: "host",
      declaration: try SSHSourceSpan(sourceID: sourceID, startLine: 1, endLine: 2),
      contributingSpans: [],
      importerVersion: 1
    )
    let recoveryIntent = SSHProfileRecoveryEditorIntent(
      profileID: requestedID,
      token: try SSHProfileRecoveryToken(encodedValue: "AQID"),
      values: try SSHProfileRecoveryEditorValues(displayName: "Host", address: " "),
      sourceProvenance: provenance
    )
    recorder.recoveryOutcome = .available(recoveryIntent)
    #expect(dispatcher.dispatch(request, context: .init()).isSucceeded)

    recorder.recoveryOutcome = .unavailable
    let deletionIntent = SSHInvalidProfileDeletionIntent(
      profileID: requestedID,
      token: try SSHInvalidProfileDeletionToken(encodedValue: "BAUG")
    )
    recorder.invalidTokenOutcome = .succeeded(deletionIntent)
    #expect(dispatcher.dispatch(request, context: .init()).isSucceeded)

    recorder.readResult = .valid(try Self.profile(id: requestedID, revision: 3))
    #expect(dispatcher.dispatch(request, context: .init()).isSucceeded)
    #expect(recorder.presentations.count == 4)
    guard case .edit(_, let firstRevision, _) = recorder.presentations[0],
      case .recovery(let presentedRecovery) = recorder.presentations[1],
      case .deleteOrReimport(let deleteID, let deleteToken) = recorder.presentations[2],
      case .edit(_, let finalRevision, _) = recorder.presentations[3]
    else {
      Issue.record("Expected current valid, recovery, delete, and valid presentations")
      return
    }
    let expectedFirstRevision = try SSHProfileRevision(2)
    let expectedFinalRevision = try SSHProfileRevision(3)
    #expect(firstRevision == expectedFirstRevision)
    #expect(presentedRecovery == recoveryIntent)
    #expect(deleteID == requestedID)
    #expect(deleteToken == deletionIntent.token)
    #expect(finalRevision == expectedFinalRevision)
    #expect(recorder.refreshCount == 0)
    #expect(recorder.totalMutations == 0)
  }

  @Test
  func issuedCommandConfirmationsBecomeConflictsWhenCurrentStateChanges() throws {
    let updateRecorder = try ReviewRecorder()
    updateRecorder.readResult = .valid(try Self.profile(id: requestedID, revision: 4))
    try Self.expectIssuedOperationBecomesConflict(
      Self.updateRequest(
        requestedID,
        revision: 4,
        draft: Self.draft(permitLocalCommand: .yes, localCommand: "updated-command")
      ),
      recorder: updateRecorder
    ) {
      updateRecorder.readResult = .valid(try Self.profile(id: requestedID, revision: 5))
    }

    let duplicateRecorder = try ReviewRecorder()
    duplicateRecorder.readResult = .valid(
      try Self.profile(
        id: requestedID,
        revision: 4,
        permitLocalCommand: .yes,
        localCommand: "original-command"
      )
    )
    try Self.expectIssuedOperationBecomesConflict(
      Self.revisionRequest("ssh.duplicate_profile", requestedID, revision: 4),
      recorder: duplicateRecorder
    ) {
      duplicateRecorder.readResult = .valid(
        try Self.profile(
          id: requestedID,
          revision: 5,
          permitLocalCommand: .yes,
          localCommand: "changed-command"
        )
      )
    }

    let recoveryRecorder = try ReviewRecorder()
    recoveryRecorder.readResult = .invalid(
      try SSHProfileInvalidResult(profileID: requestedID, reasonCodes: [.emptyAddress])
    )
    recoveryRecorder.recoveryOutcome = .available(
      try Self.recoveryIntent(requestedID, token: "AQID", address: "old.example.com")
    )
    try Self.expectIssuedOperationBecomesConflict(
      Self.recoveryRequest(
        requestedID,
        token: "AQID",
        draft: Self.draft(permitLocalCommand: .yes, localCommand: "recovery-command")
      ),
      recorder: recoveryRecorder
    ) {
      recoveryRecorder.recoveryOutcome = .available(
        try Self.recoveryIntent(requestedID, token: "BAUG", address: "new.example.com")
      )
    }
  }

  @Test
  func issuedDeleteConfirmationsBecomeConflictsWhenRevisionOrTokenChanges() throws {
    let validRecorder = try ReviewRecorder()
    validRecorder.readResult = .valid(try Self.profile(id: requestedID, revision: 4))
    try Self.expectIssuedOperationBecomesConflict(
      Self.revisionRequest("ssh.delete_profile", requestedID, revision: 4),
      recorder: validRecorder
    ) {
      validRecorder.readResult = .valid(try Self.profile(id: requestedID, revision: 5))
    }

    let invalidRecorder = try ReviewRecorder()
    invalidRecorder.readResult = .invalid(
      try SSHProfileInvalidResult(profileID: requestedID, reasonCodes: [.emptyAddress])
    )
    invalidRecorder.invalidTokenOutcome = .succeeded(
      try Self.deletionIntent(requestedID, token: "AQID")
    )
    try Self.expectIssuedOperationBecomesConflict(
      Self.invalidDeleteRequest(requestedID, token: "AQID"),
      recorder: invalidRecorder
    ) {
      invalidRecorder.invalidTokenOutcome = .succeeded(
        try Self.deletionIntent(requestedID, token: "BAUG")
      )
    }
  }

  @Test
  func operationConfirmationsRequireIssuanceAndAreOneShot() throws {
    let request = try Self.updateRequest(
      requestedID,
      revision: 4,
      draft: Self.draft(permitLocalCommand: .yes, localCommand: "one-shot-command")
    )
    let sourceRecorder = try ReviewRecorder()
    sourceRecorder.readResult = .valid(try Self.profile(id: requestedID, revision: 4))
    let sourceDispatcher = try Self.dispatcher(sourceRecorder)
    guard case .requiresConfirmation(let prompt) = sourceDispatcher.dispatch(
      request,
      context: .init()
    ) else {
      Issue.record("Expected operation confirmation")
      return
    }

    let recorder = try ReviewRecorder()
    recorder.readResult = .valid(try Self.profile(id: requestedID, revision: 4))
    let dispatcher = try Self.dispatcher(recorder)
    #expect(
      dispatcher.dispatch(
        request,
        context: .init(),
        confirmation: .confirmed(prompt.id)
      ).failureCode == "ssh_invalid_profile_confirmation"
    )
    #expect(recorder.totalMutations == 0)
    guard case .requiresConfirmation(let issued) = dispatcher.dispatch(
      request,
      context: .init()
    ) else {
      Issue.record("Expected issued operation confirmation")
      return
    }
    #expect(
      dispatcher.dispatch(
        request,
        context: .init(),
        confirmation: .confirmed(issued.id)
      ).isSucceeded
    )
    #expect(recorder.updatedRevisions.count == 1)
    #expect(recorder.refreshCount == 1)
    #expect(
      dispatcher.dispatch(
        request,
        context: .init(),
        confirmation: .confirmed(issued.id)
      ).failureCode == "ssh_invalid_profile_confirmation"
    )
    #expect(recorder.updatedRevisions.count == 1)
    #expect(recorder.refreshCount == 1)
  }
}

private extension SSHProfileActionReviewSwiftPMTests {
  static func dispatcher(_ recorder: ReviewRecorder) throws -> ActionDispatcher {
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
          profileActions: profileActions,
          openPicker: {},
          createPane: { _ in .succeeded }
        )
      )
    )
  }

  static func draft(
    permitLocalCommand: SSHYesNo? = nil,
    localCommand: String? = nil
  ) throws -> SSHProfileEditableDraft {
    try SSHProfileEditableDraft(
      displayName: "Production",
      address: "prod.example.com",
      username: "deploy",
      port: 2222,
      identityFilePaths: ["~/.ssh/id_ed25519"],
      tags: ["critical", "europe"],
      isFavorite: true,
      identitiesOnly: .yes,
      addKeysToAgent: .confirm,
      setEnv: [try SSHEnvironmentAssignment(name: "REGION", value: "west")],
      permitLocalCommand: permitLocalCommand,
      localCommand: localCommand
    )
  }

  static func profile(
    id: UUID,
    revision: UInt64,
    permitLocalCommand: SSHYesNo? = nil,
    localCommand: String? = nil
  ) throws -> SSHProfile {
    try draft(permitLocalCommand: permitLocalCommand, localCommand: localCommand).makeProfile(
      id: id,
      profileRevision: revision,
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
  }

  static func editRequest(_ id: UUID) -> ActionRequest {
    ActionRequest(id: "ssh.edit_profile", payload: ["profile_id": .string(id.uuidString)])
  }

  static func createRequest() throws -> ActionRequest {
    ActionRequest(
      id: "ssh.create_profile",
      payload: ["draft": .string(try SSHProfileActionDraftPayload.encode(draft()))]
    )
  }

  static func updateRequest(
    _ id: UUID,
    revision: UInt64,
    draft: SSHProfileEditableDraft? = nil
  ) throws -> ActionRequest {
    ActionRequest(
      id: "ssh.update_profile",
      payload: [
        "profile_id": .string(id.uuidString),
        "expected_revision": .string(String(revision)),
        "draft": .string(try SSHProfileActionDraftPayload.encode(draft ?? Self.draft())),
      ]
    )
  }

  static func recoveryRequest(
    _ id: UUID,
    token: String,
    draft: SSHProfileEditableDraft? = nil
  ) throws -> ActionRequest {
    ActionRequest(
      id: "ssh.recover_profile",
      payload: [
        "profile_id": .string(id.uuidString),
        "recovery_token": .string(token),
        "draft": .string(try SSHProfileActionDraftPayload.encode(draft ?? Self.draft())),
      ]
    )
  }

  static func recoveryIntent(
    _ id: UUID,
    token: String,
    address: String
  ) throws -> SSHProfileRecoveryEditorIntent {
    SSHProfileRecoveryEditorIntent(
      profileID: id,
      token: try SSHProfileRecoveryToken(encodedValue: token),
      values: try SSHProfileRecoveryEditorValues(displayName: "Host", address: address)
    )
  }

  static func deletionIntent(
    _ id: UUID,
    token: String
  ) throws -> SSHInvalidProfileDeletionIntent {
    SSHInvalidProfileDeletionIntent(
      profileID: id,
      token: try SSHInvalidProfileDeletionToken(encodedValue: token)
    )
  }

  static func revisionRequest(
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

  static func favoriteRequest(_ id: UUID, revision: UInt64) -> ActionRequest {
    ActionRequest(
      id: "ssh.set_profile_favorite",
      payload: [
        "profile_id": .string(id.uuidString),
        "expected_revision": .string(String(revision)),
        "is_favorite": .bool(false),
      ]
    )
  }

  static func invalidDeleteRequest(_ id: UUID, token: String) -> ActionRequest {
    ActionRequest(
      id: "ssh.delete_profile",
      payload: [
        "profile_id": .string(id.uuidString),
        "invalid_row_token": .string(token),
      ]
    )
  }

  static func expectConflictRefreshOnly(
    _ request: ActionRequest,
    dispatcher: ActionDispatcher,
    recorder: ReviewRecorder
  ) throws {
    guard case .requiresConfirmation(let conflictPrompt) = dispatcher.dispatch(
      request,
      context: .init()
    ) else {
      Issue.record("Expected same-ID kind conflict")
      return
    }
    #expect(recorder.refreshCount == 0)
    #expect(recorder.totalMutations == 0)
    #expect(
      dispatcher.dispatch(
        request,
        context: .init(),
        confirmation: .confirmed(conflictPrompt.id)
      ).isSucceeded
    )
    #expect(recorder.refreshCount == 1)
    #expect(recorder.totalMutations == 0)
    #expect(
      dispatcher.dispatch(
        request,
        context: .init(),
        confirmation: .confirmed(conflictPrompt.id)
      ).failureCode == "ssh_invalid_profile_confirmation"
    )
    #expect(recorder.refreshCount == 1)
  }

  static func expectIssuedOperationBecomesConflict(
    _ request: ActionRequest,
    recorder: ReviewRecorder,
    mutateCurrentState: () throws -> Void
  ) throws {
    let dispatcher = try Self.dispatcher(recorder)
    guard case .requiresConfirmation(let operationPrompt) = dispatcher.dispatch(
      request,
      context: .init()
    ) else {
      Issue.record("Expected operation confirmation")
      return
    }
    try mutateCurrentState()
    guard case .requiresConfirmation(let conflictPrompt) = dispatcher.dispatch(
      request,
      context: .init(),
      confirmation: .confirmed(operationPrompt.id)
    ) else {
      Issue.record("Expected stale conflict confirmation")
      return
    }
    #expect(recorder.refreshCount == 0)
    #expect(recorder.totalMutations == 0)
    #expect(
      dispatcher.dispatch(
        request,
        context: .init(),
        confirmation: .confirmed(conflictPrompt.id)
      ).isSucceeded
    )
    #expect(recorder.refreshCount == 1)
    #expect(recorder.totalMutations == 0)
  }

}

final class ReviewRecorder: @unchecked Sendable {
  private let lock = NSLock()
  var readResult: SSHProfileReadResult?
  var recoveryOutcome: SSHProfileRecoveryReadOutcome = .unavailable
  var invalidTokenOutcome: SSHProfileMutationOutcome<SSHInvalidProfileDeletionIntent> = .unavailable
  var presentationEffect: SSHProfileActionEffectResult = .succeeded
  var refreshEffect: SSHProfileActionEffectResult = .succeeded
  var createOutcome: SSHProfileMutationOutcome<SSHProfile>
  var updateOutcome: SSHProfileMutationOutcome<SSHProfile>
  var recoverOutcome: SSHProfileMutationOutcome<SSHProfile>
  var duplicateOutcome: SSHProfileMutationOutcome<SSHProfile>
  var deleteOutcome: SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> = .succeeded(.init())
  var deleteInvalidOutcome: SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> = .succeeded(.init())
  var favoriteOutcome: SSHProfileMutationOutcome<SSHProfile>
  var presentations: [SSHProfileActionPresentationRequest] = []
  private(set) var createdDrafts: [SSHProfileEditableDraft] = []
  private(set) var updatedRevisions: [SSHProfileRevision] = []
  private(set) var recoveredTokens: [SSHProfileRecoveryToken] = []
  private(set) var duplicatedRevisions: [SSHProfileRevision] = []
  private(set) var deletedValidRevisions: [SSHProfileRevision] = []
  private(set) var deletedInvalidTokens: [SSHInvalidProfileDeletionToken] = []
  private(set) var favoriteRevisions: [SSHProfileRevision] = []
  private(set) var refreshCount = 0

  init() throws {
    let fallback = try SSHProfile(
      displayName: "Fallback",
      address: "fallback.example.com",
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1)
    )
    createOutcome = .succeeded(fallback)
    updateOutcome = .succeeded(fallback)
    recoverOutcome = .succeeded(fallback)
    duplicateOutcome = .succeeded(fallback)
    favoriteOutcome = .succeeded(fallback)
  }

  var totalMutations: Int {
    createdDrafts.count + updatedRevisions.count + recoveredTokens.count
      + duplicatedRevisions.count + deletedValidRevisions.count
      + deletedInvalidTokens.count + favoriteRevisions.count
  }

  func readProfile(_ id: UUID) throws -> SSHProfileReadResult? { lock.withLock { readResult } }
  func readRecoveryIntent(_ id: UUID) throws -> SSHProfileRecoveryReadOutcome {
    lock.withLock { recoveryOutcome }
  }
  func readInvalidDeletionToken(
    _ id: UUID
  ) throws -> SSHProfileMutationOutcome<SSHInvalidProfileDeletionIntent> {
    lock.withLock { invalidTokenOutcome }
  }
  func createProfile(_ draft: SSHProfileEditableDraft) throws -> SSHProfileMutationOutcome<SSHProfile> {
    lock.withLock { createdDrafts.append(draft); return createOutcome }
  }
  func updateProfile(
    _ id: UUID,
    _ revision: SSHProfileRevision,
    _ draft: SSHProfileEditableDraft
  ) throws -> SSHProfileMutationOutcome<SSHProfile> {
    lock.withLock { updatedRevisions.append(revision); return updateOutcome }
  }
  func recoverProfile(
    _ id: UUID,
    _ token: SSHProfileRecoveryToken,
    _ draft: SSHProfileEditableDraft
  ) throws -> SSHProfileMutationOutcome<SSHProfile> {
    lock.withLock { recoveredTokens.append(token); return recoverOutcome }
  }
  func duplicateProfile(
    _ id: UUID,
    _ revision: SSHProfileRevision
  ) throws -> SSHProfileMutationOutcome<SSHProfile> {
    lock.withLock { duplicatedRevisions.append(revision); return duplicateOutcome }
  }
  func deleteProfile(
    _ id: UUID,
    _ revision: SSHProfileRevision
  ) throws -> SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> {
    lock.withLock { deletedValidRevisions.append(revision); return deleteOutcome }
  }
  func deleteInvalidProfile(
    _ id: UUID,
    _ token: SSHInvalidProfileDeletionToken
  ) throws -> SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> {
    lock.withLock { deletedInvalidTokens.append(token); return deleteInvalidOutcome }
  }
  func setFavorite(
    _ id: UUID,
    _ revision: SSHProfileRevision,
    _ isFavorite: Bool
  ) throws -> SSHProfileMutationOutcome<SSHProfile> {
    lock.withLock { favoriteRevisions.append(revision); return favoriteOutcome }
  }
  func refresh() -> SSHProfileActionEffectResult {
    lock.withLock { refreshCount += 1; return refreshEffect }
  }
  func present(_ request: SSHProfileActionPresentationRequest) -> SSHProfileActionEffectResult {
    lock.withLock { presentations.append(request); return presentationEffect }
  }
}

private extension ActionDispatchResult {
  var isSucceeded: Bool {
    guard case .succeeded = self else { return false }
    return true
  }
  var requiresConfirmation: Bool {
    guard case .requiresConfirmation = self else { return false }
    return true
  }
  var failureCode: String? {
    guard case .failed(let failure) = self else { return nil }
    return failure.diagnostic.diagnosticCode
  }
  var unavailableCode: String? {
    guard case .unavailable(let unavailable) = self else { return nil }
    return unavailable.diagnosticCode
  }
  var unavailableReason: String? {
    guard case .unavailable(let unavailable) = self else { return nil }
    return unavailable.reason
  }
  var failureMessage: String? {
    guard case .failed(let failure) = self else { return nil }
    return failure.message
  }
  var failureActionID: ActionID? {
    guard case .failed(let failure) = self else { return nil }
    return failure.diagnostic.actionID
  }
}
