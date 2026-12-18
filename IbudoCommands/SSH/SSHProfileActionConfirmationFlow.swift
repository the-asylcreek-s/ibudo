import Foundation
import IbudoCore

extension SSHProfileActionHandlers {
  struct Dependencies: Sendable {
    let resumePendingMutation:
      @Sendable (SSHProfileMutationRequest) async throws -> ServerSSHProfileMutationResult?
    let readProfile: @Sendable (UUID) async throws -> SSHProfileReadResult?
    let readRecoveryIntent: @Sendable (UUID) async throws -> SSHProfileRecoveryReadOutcome
    let readInvalidDeletionToken:
      @Sendable (UUID) async throws -> SSHProfileMutationOutcome<SSHInvalidProfileDeletionIntent>
    let createProfile:
      @Sendable (SSHProfileEditableDraft) async throws -> SSHProfileMutationOutcome<SSHProfile>
    let updateProfile:
      @Sendable (UUID, SSHProfileRevision, SSHProfileEditableDraft) async throws ->
        SSHProfileMutationOutcome<SSHProfile>
    let recoverProfile:
      @Sendable (UUID, SSHProfileRecoveryToken, SSHProfileEditableDraft) async throws ->
        SSHProfileMutationOutcome<SSHProfile>
    let duplicateProfile:
      @Sendable (UUID, SSHProfileRevision) async throws -> SSHProfileMutationOutcome<SSHProfile>
    let deleteProfile:
      @Sendable (UUID, SSHProfileRevision) async throws -> SSHProfileMutationOutcome<
        SSHProfileMutationAcknowledgement
      >
    let deleteInvalidProfile:
      @Sendable (UUID, SSHInvalidProfileDeletionToken) async throws -> SSHProfileMutationOutcome<
        SSHProfileMutationAcknowledgement
      >
    let setFavorite:
      @Sendable (UUID, SSHProfileRevision, Bool) async throws -> SSHProfileMutationOutcome<
        SSHProfile
      >
    let requestCredentialDeletion:
      @Sendable (UUID, SSHProfileRevision, SSHCredentialPurpose) -> SSHProfileActionEffectResult
    let coordinateProfileDeletion:
      (@Sendable (SSHProfileCredentialDeletionTarget) async -> SSHCredentialCoordinationResult)?
    let coordinateCredentialDeletion:
      (
        @Sendable (UUID, SSHProfileRevision, SSHCredentialPurpose) async ->
          SSHCredentialCoordinationResult
      )?
    let refresh: @Sendable () -> SSHProfileActionEffectResult
    let present: @Sendable (SSHProfileActionPresentationRequest) -> SSHProfileActionEffectResult
    let promptState: SSHProfileActionPromptState
  }

  enum ConfirmationKind {
    case command
    case delete
    case credentialDelete(SSHCredentialPurpose)
  }
  enum MissingOperationConfirmation {
    case pending(ActionDispatchConfirmation)
    case consumed
  }
  enum RecoveryIntentTerminalOutcome {
    case missing
    case unavailable
    case failed(SSHProfileMutationFailureCode)
  }

  static func confirmationGate(
    _ actionID: ActionID,
    confirmation: ActionDispatchConfirmation,
    expectedID: ActionConfirmationID?,
    kind: ConfirmationKind,
    requestKey: String,
    state: SSHProfileActionPromptState
  ) -> ActionDispatchResult? {
    guard let expectedID else {
      return confirmation == .none ? nil : invalidConfirmation(actionID)
    }
    switch confirmation {
    case .none:
      state.register(confirmationID: expectedID, requestKey: requestKey, domain: .operation)
      return confirmationPrompt(actionID, id: expectedID, kind: kind)
    case .confirmed(let suppliedID)
    where suppliedID == expectedID
      && state.consume(confirmationID: suppliedID, requestKey: requestKey, domain: .operation):
      return nil
    case .confirmed:
      return invalidConfirmation(actionID)
    }
  }

  static func acknowledgeConflict(
    actionID: ActionID,
    confirmation: ActionDispatchConfirmation,
    requestKey: String,
    state: SSHProfileActionPromptState,
    refresh: @Sendable () -> SSHProfileActionEffectResult
  ) -> ActionDispatchResult? {
    guard case .confirmed(let confirmationID) = confirmation,
      state.consume(confirmationID: confirmationID, requestKey: requestKey, domain: .conflict)
    else { return nil }
    return refreshEffectResult(actionID, refresh(), success: succeeded(actionID))
  }

  static func directConflict(
    _ actionID: ActionID,
    confirmation: ActionDispatchConfirmation,
    conflictID: ActionConfirmationID,
    state: SSHProfileActionPromptState
  ) -> ActionDispatchResult {
    if case .confirmed(let confirmationID) = confirmation,
      !state.consume(confirmationID: confirmationID, requestKey: conflictID, domain: .operation)
    {
      return invalidConfirmation(actionID)
    }
    return conflictPrompt(actionID, id: conflictID, requestKey: conflictID, state: state)
  }

  static func missingCurrentResult(
    _ actionID: ActionID,
    confirmation: MissingOperationConfirmation,
    requestKey: String,
    dependencies: Dependencies
  ) -> ActionDispatchResult {
    if case .pending(let pending) = confirmation,
      terminateIssuedOperation(
        pending,
        requestKey: requestKey,
        state: dependencies.promptState
      ) == nil
    {
      return invalidConfirmation(actionID)
    }
    return refreshEffectResult(
      actionID,
      dependencies.refresh(),
      success: missingFailure(actionID)
    )
  }

  static func recoveryIntentTerminalResult(
    _ actionID: ActionID,
    outcome: RecoveryIntentTerminalOutcome,
    confirmation: ActionDispatchConfirmation,
    conflictID: ActionConfirmationID,
    dependencies: Dependencies
  ) -> ActionDispatchResult {
    guard
      let consumedIssuedOperation = terminateIssuedOperation(
        confirmation,
        requestKey: conflictID,
        state: dependencies.promptState
      )
    else { return invalidConfirmation(actionID) }
    switch outcome {
    case .missing:
      return refreshEffectResult(
        actionID,
        dependencies.refresh(),
        success: unavailableMutation()
      )
    case .unavailable where consumedIssuedOperation:
      return conflictPrompt(
        actionID,
        id: conflictID,
        requestKey: conflictID,
        state: dependencies.promptState
      )
    case .unavailable:
      return unavailableMutation()
    case .failed(let code):
      return mutationFailure(actionID, code)
    }
  }

  static func terminateIssuedOperation(
    _ confirmation: ActionDispatchConfirmation,
    requestKey: String,
    state: SSHProfileActionPromptState
  ) -> Bool? {
    switch confirmation {
    case .none:
      return false
    case .confirmed(let confirmationID):
      return state.consume(
        confirmationID: confirmationID,
        requestKey: requestKey,
        domain: .operation
      ) ? true : nil
    }
  }

  static func confirmationPrompt(
    _ actionID: ActionID,
    id: ActionConfirmationID,
    kind: ConfirmationKind
  ) -> ActionDispatchResult {
    switch kind {
    case .command:
      return .requiresConfirmation(
        ActionConfirmationPrompt(
          id: id,
          title: "Confirm SSH command",
          message:
            "LocalCommand or ProxyCommand can run a command on the Mac that opens the connection. Confirm this exact change.",
          destructive: false
        )
      )
    case .delete:
      return .requiresConfirmation(
        ActionConfirmationPrompt(
          id: id,
          title: "Delete SSH profile",
          message:
            "Delete this exact profile version and its associated saved credentials?",
          destructive: true
        )
      )
    case .credentialDelete(let purpose):
      return .requiresConfirmation(
        ActionConfirmationPrompt(
          id: id,
          title: "Delete saved credential",
          message: "Delete the saved \(purpose.confirmationLabel) from this Mac?",
          destructive: true
        )
      )
    }
  }

  static func conflictPrompt(
    _ actionID: ActionID,
    id: ActionConfirmationID,
    requestKey: String,
    state: SSHProfileActionPromptState
  ) -> ActionDispatchResult {
    state.register(confirmationID: id, requestKey: requestKey, domain: .conflict)
    return .requiresConfirmation(
      ActionConfirmationPrompt(
        id: id,
        title: "SSH profile changed",
        message: "The profile changed. Acknowledge this conflict to refresh.",
        destructive: false
      )
    )
  }
}

extension SSHCredentialPurpose {
  fileprivate var confirmationLabel: String {
    switch self {
    case .loginPassword: "login password"
    case .privateKeyPassphrase: "key passphrase"
    case .administratorPassword: "administrator password"
    }
  }
}
