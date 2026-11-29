import Foundation
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class SSHCredentialProfilesPanelTests: XCTestCase {
  func testLastOpenedClampsFutureDatesAndPreservesPastFormatting() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .abbreviated
    formatter.dateTimeStyle = .named
    let nowText = formatter.localizedString(for: now, relativeTo: now)

    XCTAssertEqual(
      SSHProfilesPanelView.lastOpenedText(at: now.addingTimeInterval(8), now: now), nowText)
    XCTAssertEqual(
      SSHProfilesPanelView.lastOpenedText(at: now.addingTimeInterval(-0.5), now: now), nowText)

    formatter.dateTimeStyle = .numeric
    let past = now.addingTimeInterval(-86_400)
    XCTAssertEqual(
      SSHProfilesPanelView.lastOpenedText(at: past, now: now),
      formatter.localizedString(for: past, relativeTo: now))
  }

  func testConfiguredPurposesProduceAcceptedConditionalDeleteActions() throws {
    let profile = try Self.profile(
      links: [
        Self.link(.loginPassword, id: "11111111-1111-1111-1111-111111111111"),
        Self.link(.administratorPassword, id: "11111111-1111-1111-1111-111111111111"),
      ])
    let presentation = SSHCredentialProfileRowPresentation(profile: profile)

    XCTAssertEqual(
      presentation.deleteActions.map(\.title),
      ["Delete login password", "Delete administrator password"])
    XCTAssertEqual(
      presentation.deleteActions.map(\.request.id.rawValue),
      ["ssh.delete_profile_credential", "ssh.delete_profile_credential"])
    XCTAssertEqual(
      presentation.deleteActions.compactMap { $0.request.payload["purpose"] },
      [.string("login_password"), .string("administrator_password")])
  }

  func testUnconfiguredProfileHasNoCredentialDeleteActions() throws {
    let presentation = SSHCredentialProfileRowPresentation(profile: try Self.profile(links: []))

    XCTAssertTrue(presentation.deleteActions.isEmpty)
  }

  func testEditingSharedLoginAndAdministratorStartsWithExplicitReuseEnabled() throws {
    let sharedID = "44444444-4444-4444-4444-444444444444"
    let profile = try Self.profile(
      links: [
        Self.link(.loginPassword, id: sharedID),
        Self.link(.administratorPassword, id: sharedID),
      ])
    let state = SSHProfilesPanelState()

    state.present(
      .edit(
        profileID: profile.id,
        expectedRevision: try SSHProfileRevision(profile.profileRevision),
        draft: try Self.editableDraft()),
      matching: profile,
      configuredCredentials: [
        .loginPassword: .configured,
        .administratorPassword: .configured,
      ])

    XCTAssertTrue(try XCTUnwrap(state.editor?.credentials).administratorUsesLogin)
  }

  func testCredentialDeleteUsesExactProfileRevisionAndPurpose() throws {
    let profile = try Self.profile(
      links: [Self.link(.privateKeyPassphrase, id: "22222222-2222-2222-2222-222222222222")])

    let request = SSHProfilesPanelActionRequests.deleteCredential(
      profile,
      purpose: .privateKeyPassphrase)

    XCTAssertEqual(request.payload["profile_id"], .string(profile.id.uuidString))
    XCTAssertEqual(request.payload["expected_revision"], .string("7"))
    XCTAssertEqual(request.payload["purpose"], .string("private_key_passphrase"))
  }

  func testProfileDeletionConfirmationWarnsAboutSavedCredentials() throws {
    let profile = try Self.profile(
      links: [Self.link(.loginPassword, id: "33333333-3333-3333-3333-333333333333")])
    let state = SSHProfilesPanelState()
    let request = SSHProfilesPanelActionRequests.delete(profile)

    state.dispatch(request, context: ActionContextSnapshot()) { _, _, _ in
      .requiresConfirmation(
        ActionConfirmationPrompt(
          id: "delete-profile",
          title: "Delete SSH profile",
          message:
            "Delete this exact profile version and its associated saved credentials from this Mac?",
          destructive: true))
    }

    XCTAssertEqual(
      state.pendingConfirmation?.prompt.message,
      "Delete this exact profile version and its associated saved credentials from this Mac?")
  }

  func testBoundedDeletionFailureUsesApprovedCopyWithoutRawDetail() throws {
    let state = SSHProfilesPanelState()
    let result = try SSHCredentialCoordinationResult(
      outcome: .keychainCleanupFailed,
      profileLinksCommitted: true,
      cleanupOutcome: .keychainCleanupFailed,
      touchedPurposes: [.privateKeyPassphrase],
      purposeOutcomes: [
        SSHCredentialPurposeOutcome(
          purpose: .privateKeyPassphrase,
          outcome: .keychainCleanupFailed)
      ])

    state.presentCredentialCoordination(result)

    XCTAssertEqual(
      state.credentialResultMessage,
      "The key passphrase was removed from the profile, but Keychain cleanup failed and remains unfinished."
    )
    XCTAssertFalse(state.credentialResultMessage?.contains("private_key_passphrase") == true)
  }

  func testPerPurposeDeletionFailureDetailSurvivesAggregateCleanupFailure() throws {
    let cases: [(SSHCredentialOutcome, String)] = [
      (
        .cancelled,
        "The login password was removed from the profile, but Keychain cleanup was cancelled and remains unfinished."
      ),
      (
        .authenticationDenied,
        "The login password was removed from the profile, but system authentication was denied and Keychain cleanup remains unfinished."
      ),
      (
        .keychainLocked,
        "The login password was removed from the profile, but the Keychain is locked or unavailable and cleanup remains unfinished."
      ),
      (
        .failed,
        "The login password was removed from the profile, but Keychain cleanup failed and remains unfinished."
      ),
    ]
    for (purposeOutcome, expectedMessage) in cases {
      let state = SSHProfilesPanelState()
      let result = try SSHCredentialCoordinationResult(
        outcome: .keychainCleanupFailed,
        profileLinksCommitted: true,
        cleanupOutcome: .keychainCleanupFailed,
        touchedPurposes: [.loginPassword],
        purposeOutcomes: [
          SSHCredentialPurposeOutcome(
            purpose: .loginPassword,
            outcome: purposeOutcome)
        ])

      state.presentCredentialCoordination(result)

      XCTAssertEqual(
        state.credentialCoordinationResult?.purposeOutcomes.map(\.outcome),
        [purposeOutcome])
      XCTAssertEqual(state.credentialResultMessage, expectedMessage)
      XCTAssertEqual(state.failureMessage, expectedMessage)
      XCTAssertEqual(
        SSHProfilesPanelActionFailurePresentation(state: state)?.message,
        expectedMessage)
    }
  }

  func testCommittedProfileDeletionCleanupFailureCannotBeRetried() async throws {
    let profile = try Self.profile(
      links: [Self.link(.loginPassword, id: "10101010-1010-1010-1010-101010101010")])
    let request = SSHProfilesPanelActionRequests.delete(profile)
    let result = try SSHCredentialCoordinationResult(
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
      deleteProfile: { _, _ in .unavailable },
      deleteInvalidProfile: { _, _ in .unavailable },
      setFavorite: { _, _, _ in .unavailable },
      coordinateProfileDeletion: { _ in result },
      refresh: { .succeeded },
      present: { _ in .succeeded })
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        sshActions: SSHActionHandlers(
          profileActions: profileActions)))
    let state = SSHProfilesPanelState()

    try await state.dispatchAsync(request, context: ActionContextSnapshot()) {
      request, context, confirmation in
      try await dispatcher.dispatchAsync(request, context: context, confirmation: confirmation)
    }
    try await state.confirmPendingAsync(context: ActionContextSnapshot()) {
      request, context, confirmation in
      try await dispatcher.dispatchAsync(request, context: context, confirmation: confirmation)
    }

    XCTAssertEqual(
      state.failureMessage,
      "The profile changed, but saved credential cleanup could not finish.")
    XCTAssertEqual(
      state.credentialResultMessage,
      "Saved credential changes applied, but cleanup could not finish")
    XCTAssertNil(state.failedRequest)
    XCTAssertFalse(state.failedRequestNeedsConfirmation)
    XCTAssertEqual(SSHProfilesPanelActionFailurePresentation(state: state)?.offersRetry, false)
    var retryCount = 0
    try await state.retryFailureAsync(context: ActionContextSnapshot()) { _, _, _ in
      retryCount += 1
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    }
    XCTAssertEqual(retryCount, 0)
  }

  func testCommittedPartialCreateRetainsOnlyFailedPurposeDraft() async throws {
    let editor = SSHProfileEditorState(operation: .create, form: Self.validForm())
    let credentials = try XCTUnwrap(editor.credentials)
    credentials.loginPassword = "saved-secret"
    credentials.privateKeyPassphrase = "locked-secret"
    credentials.administratorPassword = "cancelled-secret"
    let request = try XCTUnwrap(editor.credentialSaveRequest())
    let state = SSHProfilesPanelState(editor: editor)
    let authoritative = try Self.profile(
      links: [Self.link(.loginPassword, id: "88888888-8888-8888-8888-888888888888")],
      id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
      revision: 3)

    await state.performCredentialSave(
      request,
      submission: editor.submission
    ) { _ in
      Self.saveResult(
        try! SSHCredentialCoordinationResult(
          outcome: .keychainLocked,
          profileLinksCommitted: true,
          touchedPurposes: [
            .loginPassword, .privateKeyPassphrase, .administratorPassword,
          ],
          purposeOutcomes: [
            SSHCredentialPurposeOutcome(purpose: .loginPassword, outcome: .saved),
            SSHCredentialPurposeOutcome(purpose: .privateKeyPassphrase, outcome: .keychainLocked),
            SSHCredentialPurposeOutcome(purpose: .administratorPassword, outcome: .cancelled),
          ]), authoritativeProfile: authoritative)
    }

    XCTAssertTrue(state.editor === editor)
    XCTAssertEqual(state.failureMessage, "The Keychain is unavailable.")
    XCTAssertEqual(state.credentialResultMessage, "Keychain unavailable")
    XCTAssertEqual(credentials.loginPassword, "")
    XCTAssertEqual(credentials.privateKeyPassphrase, "locked-secret")
    XCTAssertEqual(credentials.administratorPassword, "")
    guard case .edit(let profileID, let revision, _) = editor.operation else {
      return XCTFail("Expected committed create to become an edit")
    }
    XCTAssertEqual(profileID, authoritative.id)
    XCTAssertEqual(revision.rawValue, 3)
    let retry = try XCTUnwrap(editor.credentialSaveRequest())
    guard case .update(let retryID, let retryRevision, _) = retry.operation else {
      return XCTFail("Expected retry to update the committed profile")
    }
    XCTAssertEqual(retryID, authoritative.id)
    XCTAssertEqual(retryRevision.rawValue, 3)
    XCTAssertEqual(
      retry.credentials.mutations.map(\.purpose),
      [.loginPassword, .privateKeyPassphrase])
    XCTAssertEqual(retry.credentials.mutations.first?.changeIntent, .preserve)
  }

  func testCommittedPartialEditRetainsDeniedPurposeDraft() async throws {
    let profileID = UUID(uuidString: "22222222-3333-4444-5555-666666666666")!
    let editor = try Self.editEditor(profileID: profileID)
    let credentials = try XCTUnwrap(editor.credentials)
    credentials.loginPassword = "replacement-secret"
    let request = try XCTUnwrap(editor.credentialSaveRequest())
    let state = SSHProfilesPanelState(editor: editor)
    let authoritative = try Self.profile(
      links: [Self.link(.loginPassword, id: "99999999-9999-9999-9999-999999999999")],
      id: profileID,
      revision: 8)

    await state.performCredentialSave(
      request,
      submission: editor.submission
    ) { _ in
      Self.saveResult(
        try! SSHCredentialCoordinationResult(
          outcome: .authenticationDenied,
          profileLinksCommitted: true,
          touchedPurposes: [.loginPassword],
          purposeOutcomes: [
            SSHCredentialPurposeOutcome(purpose: .loginPassword, outcome: .authenticationDenied)
          ]), authoritativeProfile: authoritative)
    }

    XCTAssertTrue(state.editor === editor)
    XCTAssertEqual(state.failureMessage, "System authentication was denied.")
    XCTAssertEqual(credentials.loginPassword, "replacement-secret")
    let retry = try XCTUnwrap(editor.credentialSaveRequest())
    guard case .update(let retryID, let retryRevision, _) = retry.operation else {
      return XCTFail("Expected retry to update the committed profile")
    }
    XCTAssertEqual(retryID, profileID)
    XCTAssertEqual(retryRevision.rawValue, 8)
  }

  func testCommittedPartialAdministratorUnshareRetainsDesiredStateAndDraft() async throws {
    let profileID = UUID(uuidString: "23232323-3434-4545-5656-676767676767")!
    let sharedCredentialID = "12121212-1212-1212-1212-121212121212"
    let editor = SSHProfileEditorState(
      operation: .edit(
        profileID: profileID,
        expectedRevision: try SSHProfileRevision(7),
        sourceProvenance: nil),
      draft: try Self.editableDraft(),
      configuredCredentials: [
        .loginPassword: .configured,
        .administratorPassword: .configured,
      ],
      administratorUsesLogin: true)
    let credentials = try XCTUnwrap(editor.credentials)
    credentials.administratorUsesLogin = false
    credentials.administratorPassword = "independent-administrator-secret"
    let request = try XCTUnwrap(editor.credentialSaveRequest())
    let state = SSHProfilesPanelState(editor: editor)
    let authoritative = try Self.profile(
      links: [
        Self.link(.loginPassword, id: sharedCredentialID),
        Self.link(.administratorPassword, id: sharedCredentialID),
      ],
      id: profileID,
      revision: 8)

    await state.performCredentialSave(
      request,
      submission: editor.submission
    ) { _ in
      Self.saveResult(
        try! SSHCredentialCoordinationResult(
          outcome: .authenticationDenied,
          profileLinksCommitted: true,
          touchedPurposes: [.administratorPassword],
          purposeOutcomes: [
            SSHCredentialPurposeOutcome(
              purpose: .administratorPassword,
              outcome: .authenticationDenied)
          ]), authoritativeProfile: authoritative)
    }

    XCTAssertFalse(credentials.administratorUsesLogin)
    XCTAssertEqual(
      credentials.administratorPassword,
      "independent-administrator-secret")
    XCTAssertTrue(editor.isValid)
    let retry = try XCTUnwrap(editor.credentialSaveRequest())
    XCTAssertFalse(retry.administratorUsesLogin)
    XCTAssertEqual(
      retry.credentials.mutations.first {
        $0.purpose == .administratorPassword
      }?.changeIntent,
      .replace)
    guard case .update(_, let revision, _) = retry.operation else {
      return XCTFail("Expected retry against the committed profile")
    }
    XCTAssertEqual(revision.rawValue, 8)
  }

  func testCommittedSaveWithoutAuthoritativeProfileDisablesUnsafeRetry() async throws {
    let editor = SSHProfileEditorState(operation: .create, form: Self.validForm())
    let credentials = try XCTUnwrap(editor.credentials)
    credentials.loginPassword = "denied-secret"
    let request = try XCTUnwrap(editor.credentialSaveRequest())
    let state = SSHProfilesPanelState(editor: editor)

    await state.performCredentialSave(
      request,
      submission: editor.submission
    ) { _ in
      Self.saveResult(
        try! SSHCredentialCoordinationResult(
          outcome: .authenticationDenied,
          profileLinksCommitted: true,
          touchedPurposes: [.loginPassword],
          purposeOutcomes: [
            SSHCredentialPurposeOutcome(purpose: .loginPassword, outcome: .authenticationDenied)
          ]))
    }

    XCTAssertTrue(state.editor === editor)
    XCTAssertEqual(credentials.loginPassword, "denied-secret")
    XCTAssertTrue(editor.credentialSaveRebaseUnavailable)
    XCTAssertFalse(editor.isValid)
    XCTAssertNil(try editor.credentialSaveRequest())
    XCTAssertEqual(state.failureMessage, "The saved profile could not be reloaded safely.")
  }

  func testCommittedLateSaveAdvancesRevisionAndPreservesNewerDrafts() async throws {
    let editor = SSHProfileEditorState(operation: .create, form: Self.validForm())
    let credentials = try XCTUnwrap(editor.credentials)
    credentials.loginPassword = "submitted-secret"
    let request = try XCTUnwrap(editor.credentialSaveRequest())
    let submission = editor.submission
    let state = SSHProfilesPanelState(editor: editor)
    let authoritative = try Self.profile(
      links: [Self.link(.loginPassword, id: "78787878-7878-7878-7878-787878787878")],
      id: UUID(uuidString: "10101010-2020-3030-4040-505050505050")!,
      revision: 4)
    var continuation: CheckedContinuation<SSHProfileEditorCredentialSaveResult, Never>?
    let save = Task {
      await state.performCredentialSave(request, submission: submission) { _ in
        await withCheckedContinuation { continuation = $0 }
      }
    }
    await Task.yield()

    editor.form.displayName = "Newer local name"
    credentials.loginPassword = "newer-secret"
    continuation?.resume(
      returning: Self.saveResult(
        try SSHCredentialCoordinationResult(
          outcome: .saved,
          profileLinksCommitted: true,
          touchedPurposes: [.loginPassword],
          purposeOutcomes: [
            SSHCredentialPurposeOutcome(purpose: .loginPassword, outcome: .saved)
          ]),
        authoritativeProfile: authoritative))
    await save.value

    XCTAssertTrue(state.editor === editor)
    guard case .edit(let profileID, let revision, _) = editor.operation else {
      return XCTFail("Expected committed create to become an edit")
    }
    XCTAssertEqual(profileID, authoritative.id)
    XCTAssertEqual(revision.rawValue, 4)
    XCTAssertEqual(editor.form.displayName, "Newer local name")
    XCTAssertEqual(credentials.loginPassword, "newer-secret")
    let retry = try XCTUnwrap(editor.credentialSaveRequest())
    guard case .update(_, let retryRevision, let draft) = retry.operation else {
      return XCTFail("Expected retry against the committed profile")
    }
    XCTAssertEqual(retryRevision.rawValue, 4)
    XCTAssertEqual(draft.displayName, "Newer local name")
    XCTAssertEqual(
      retry.credentials.mutations.first { $0.purpose == .loginPassword }?.changeIntent,
      .replace)
  }

  func testLateSaveResultDoesNotAffectReplacementEditor() async throws {
    let editor = SSHProfileEditorState(operation: .create, form: Self.validForm())
    let request = try XCTUnwrap(editor.credentialSaveRequest())
    let state = SSHProfilesPanelState(editor: editor)
    var continuation: CheckedContinuation<SSHCredentialCoordinationResult, Never>?
    let save = Task {
      await state.performCredentialSave(request, submission: editor.submission) { _ in
        let result = await withCheckedContinuation { continuation = $0 }
        return Self.saveResult(result)
      }
    }
    await Task.yield()
    let replacementEditor = SSHProfileEditorState(operation: .create, form: Self.validForm())
    state.editor = replacementEditor

    continuation?.resume(returning: Self.savedResult())
    await save.value

    XCTAssertTrue(state.editor === replacementEditor)
    XCTAssertNil(state.credentialCoordinationResult)
    XCTAssertNil(state.failureMessage)
  }

  func testPendingDismissalIsRefusedAndResultReachesOriginalEditor() async throws {
    let editor = SSHProfileEditorState(operation: .create, form: Self.validForm())
    let request = try XCTUnwrap(editor.credentialSaveRequest())
    let state = SSHProfilesPanelState(editor: editor)
    var continuation: CheckedContinuation<SSHCredentialCoordinationResult, Never>?
    let save = Task {
      await state.performCredentialSave(request, submission: editor.submission) { _ in
        let result = await withCheckedContinuation { continuation = $0 }
        return Self.saveResult(result)
      }
    }
    await Task.yield()

    XCTAssertTrue(state.isEditorInteractiveDismissDisabled)
    state.dismissEditor()
    XCTAssertTrue(state.editor === editor)

    let result = try SSHCredentialCoordinationResult(
      outcome: .failed,
      profileLinksCommitted: false,
      touchedPurposes: [],
      purposeOutcomes: [])
    continuation?.resume(returning: result)
    await save.value

    XCTAssertFalse(state.isEditorInteractiveDismissDisabled)
    XCTAssertEqual(state.credentialCoordinationResult, result)
    XCTAssertNotNil(state.failureMessage)
  }

  func testDuplicateSaveIsRejectedWhileSubmissionIsPending() async throws {
    let editor = SSHProfileEditorState(operation: .create, form: Self.validForm())
    let request = try XCTUnwrap(editor.credentialSaveRequest())
    let state = SSHProfilesPanelState(editor: editor)
    var continuation: CheckedContinuation<SSHCredentialCoordinationResult, Never>?
    var calls = 0
    let save = Task {
      await state.performCredentialSave(request, submission: editor.submission) { _ in
        calls += 1
        let result = await withCheckedContinuation { continuation = $0 }
        return Self.saveResult(result)
      }
    }
    await Task.yield()

    await state.performCredentialSave(request, submission: editor.submission) { _ in
      calls += 1
      return Self.saveResult(Self.savedResult())
    }

    XCTAssertEqual(calls, 1)
    XCTAssertTrue(state.mutationPending)
    continuation?.resume(returning: Self.savedResult())
    await save.value
  }

  func testLateCredentialDeletionDoesNotAffectReplacementEditor() async throws {
    let profile = try Self.profile(
      links: [Self.link(.loginPassword, id: "55555555-5555-5555-5555-555555555555")])
    let request = SSHProfilesPanelActionRequests.deleteCredential(
      profile,
      purpose: .loginPassword)
    let state = SSHProfilesPanelState()
    state.dispatch(request, context: ActionContextSnapshot()) { _, _, _ in
      .requiresConfirmation(
        ActionConfirmationPrompt(
          id: "delete-credential",
          title: "Delete login password",
          message: "Delete the saved login password?",
          destructive: true))
    }
    var continuation: CheckedContinuation<ActionDispatchResult, Never>?
    let deletion = Task {
      try? await state.confirmPendingAsync(context: ActionContextSnapshot()) { _, _, _ in
        await withCheckedContinuation { continuation = $0 }
      }
    }
    await Task.yield()
    let replacement = SSHProfileEditorState(operation: .create, form: Self.validForm())
    state.editor = replacement

    continuation?.resume(
      returning: .failed(
        ActionDispatchFailure(
          message: "old deletion failed",
          diagnostic: ActionDispatchDiagnostic(
            actionID: request.id,
            domain: .ssh,
            severity: .error,
            recovery: .degraded,
            message: "old deletion failed",
            diagnosticCode: "old_delete_failed"))))
    await deletion.value

    XCTAssertTrue(state.editor === replacement)
    XCTAssertNil(replacement.failureMessage)
    XCTAssertNil(state.failureMessage)
  }

  func testCapturedCredentialDeletionSurvivesDialogDismissal() async throws {
    let profile = try Self.profile(
      links: [Self.link(.loginPassword, id: "66666666-6666-6666-6666-666666666666")])
    let request = SSHProfilesPanelActionRequests.deleteCredential(
      profile,
      purpose: .loginPassword)
    let state = SSHProfilesPanelState()
    var confirmations: [ActionDispatchConfirmation] = []

    state.dispatch(request, context: ActionContextSnapshot()) { _, _, confirmation in
      confirmations.append(confirmation)
      return .requiresConfirmation(
        ActionConfirmationPrompt(
          id: "delete-credential",
          title: "Delete saved credential",
          message: "Delete the saved login password from this Mac?",
          destructive: true))
    }

    let captured = try XCTUnwrap(state.capturePendingConfirmationForAsyncDispatch())
    state.cancelConfirmation()
    try await state.confirmCapturedAsync(captured, context: ActionContextSnapshot()) {
      _, _, confirmation in
      confirmations.append(confirmation)
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    }

    XCTAssertEqual(confirmations, [.none, .confirmed("delete-credential")])
    XCTAssertNil(state.pendingConfirmation)
    XCTAssertFalse(state.mutationPending)
  }

  func testRealDeletionDispatchDoesNotPresentResultToReplacementEditor() async throws {
    let profile = try Self.profile(
      links: [Self.link(.loginPassword, id: "77777777-7777-7777-7777-777777777777")])
    let request = SSHProfilesPanelActionRequests.delete(profile)
    let state = SSHProfilesPanelState()
    let gate = SSHCredentialResultGate()
    let result = try SSHCredentialCoordinationResult(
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
      deleteProfile: { _, _ in .unavailable },
      deleteInvalidProfile: { _, _ in .unavailable },
      setFavorite: { _, _, _ in .unavailable },
      coordinateProfileDeletion: { _ in
        await gate.wait()
      },
      refresh: { .succeeded },
      present: { _ in .succeeded })
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        sshActions: SSHActionHandlers(profileActions: profileActions)))

    try await state.dispatchAsync(request, context: ActionContextSnapshot()) {
      request, context, confirmation in
      try await dispatcher.dispatchAsync(request, context: context, confirmation: confirmation)
    }
    let deletion = Task {
      try? await state.confirmPendingAsync(context: ActionContextSnapshot()) {
        request, context, confirmation in
        try await dispatcher.dispatchAsync(
          request,
          context: context,
          confirmation: confirmation)
      }
    }
    await gate.waitUntilStarted()
    let replacement = SSHProfileEditorState(operation: .create, form: Self.validForm())
    state.editor = replacement

    await gate.resume(returning: result)
    await deletion.value

    XCTAssertTrue(state.editor === replacement)
    XCTAssertNil(state.credentialCoordinationResult)
    XCTAssertNil(state.credentialResultMessage)
    XCTAssertNil(state.failureMessage)
  }

  func testConfiguredCredentialLoadFailurePreservesExistingEditor() async throws {
    let existing = SSHProfileEditorState(operation: .create, form: Self.validForm())
    let state = SSHProfilesPanelState(editor: existing)
    let profile = try Self.profile(
      links: [Self.link(.loginPassword, id: "66666666-6666-6666-6666-666666666666")])

    let presented = await state.presentLoadingConfiguredCredentials(
      .edit(
        profileID: profile.id,
        expectedRevision: try SSHProfileRevision(profile.profileRevision),
        draft: try Self.editableDraft()),
      matching: profile
    ) { _ in
      throw ConfiguredCredentialLoadFailure.failed
    }

    XCTAssertFalse(presented)
    XCTAssertTrue(state.editor === existing)
    XCTAssertEqual(state.failureMessage, "Saved credential status could not be loaded.")
  }

  func testStaleCachedSharingCannotSeedEditorForAuthoritativeEditRevision() async throws {
    let sharedID = "77777777-7777-7777-7777-777777777777"
    let cachedProfile = try Self.profile(
      links: [
        Self.link(.loginPassword, id: sharedID),
        Self.link(.administratorPassword, id: sharedID),
      ],
      revision: 7)
    let existing = SSHProfileEditorState(operation: .create, form: Self.validForm())
    let state = SSHProfilesPanelState(editor: existing)
    var configuredLoadCount = 0

    let presented = await state.presentLoadingConfiguredCredentials(
      .edit(
        profileID: cachedProfile.id,
        expectedRevision: try SSHProfileRevision(8),
        draft: try Self.editableDraft()),
      matching: cachedProfile
    ) { _ in
      configuredLoadCount += 1
      return [
        .loginPassword: .configured,
        .administratorPassword: .configured,
      ]
    }

    XCTAssertFalse(presented)
    XCTAssertTrue(state.editor === existing)
    XCTAssertEqual(configuredLoadCount, 0)
    XCTAssertEqual(state.failureMessage, "The SSH profile changed. Try editing it again.")
  }

  private static func profile(
    links: [SSHProfileCredentialLink],
    id: UUID = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!,
    revision: UInt64 = 7
  ) throws -> SSHProfile {
    try SSHProfile(
      id: id,
      profileRevision: revision,
      displayName: "Production",
      address: "server.example",
      username: "deploy",
      credentialLinks: links,
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2))
  }

  private static func validForm() -> SSHProfileEditorForm {
    SSHProfileEditorForm(
      displayName: "Production",
      address: "server.example",
      username: "deploy")
  }

  private static func editEditor(profileID: UUID) throws -> SSHProfileEditorState {
    SSHProfileEditorState(
      operation: .edit(
        profileID: profileID,
        expectedRevision: try SSHProfileRevision(7),
        sourceProvenance: nil),
      draft: try editableDraft(),
      configuredCredentials: [.loginPassword: .configured])
  }

  private static func savedResult() -> SSHCredentialCoordinationResult {
    try! SSHCredentialCoordinationResult(
      outcome: .saved,
      profileLinksCommitted: true,
      touchedPurposes: [],
      purposeOutcomes: [])
  }

  private static func saveResult(
    _ result: SSHCredentialCoordinationResult,
    authoritativeProfile: SSHProfile? = nil
  ) -> SSHProfileEditorCredentialSaveResult {
    SSHProfileEditorCredentialSaveResult(
      coordinationResult: result,
      authoritativeProfile: authoritativeProfile)
  }

  private static func link(_ purpose: SSHCredentialPurpose, id: String) -> SSHProfileCredentialLink
  {
    SSHProfileCredentialLink(
      purpose: purpose,
      credentialID: SSHCredentialID(UUID(uuidString: id)!))
  }

  private static func editableDraft() throws -> SSHProfileEditableDraft {
    try SSHProfileEditableDraft(
      displayName: "Production",
      address: "server.example",
      username: "deploy")
  }
}

private enum ConfiguredCredentialLoadFailure: Error {
  case failed
}

private actor SSHCredentialResultGate {
  private var continuation: CheckedContinuation<SSHCredentialCoordinationResult, Never>?
  private var startedContinuation: CheckedContinuation<Void, Never>?
  private var started = false

  func wait() async -> SSHCredentialCoordinationResult {
    started = true
    startedContinuation?.resume()
    startedContinuation = nil
    return await withCheckedContinuation { continuation = $0 }
  }

  func waitUntilStarted() async {
    guard !started else { return }
    await withCheckedContinuation { startedContinuation = $0 }
  }

  func resume(returning result: SSHCredentialCoordinationResult) {
    continuation?.resume(returning: result)
    continuation = nil
  }
}
