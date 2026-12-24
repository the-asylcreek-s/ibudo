import IbudoCore

extension SSHProfileActionHandlers {
  static func coordinationResult(
    _ actionID: ActionID,
    _ result: SSHCredentialCoordinationResult
  ) -> ActionDispatchResult {
    switch result.outcome {
    case .saved, .preserved:
      return succeeded(actionID)
    case .staleProfile:
      return failure(actionID, "SSH profile changed.", "ssh_profile_conflict")
    case .keychainCleanupFailed:
      return failure(
        actionID,
        "The profile changed, but saved credential cleanup could not finish.",
        "keychain_cleanup_failed")
    case .cancelled:
      return failure(actionID, "Saved credential deletion was cancelled.", "credential_cancelled")
    case .authenticationDenied:
      return failure(
        actionID,
        "System authentication was denied.",
        "credential_authentication_denied")
    case .keychainLocked:
      return failure(actionID, "The Keychain is unavailable.", "credential_keychain_locked")
    case .itemMissing:
      return failure(actionID, "The saved credential is missing.", "credential_item_missing")
    case .profileSaveFailed:
      return failure(actionID, "The SSH profile could not be changed.", "ssh_profile_change_failed")
    case .failed:
      return failure(actionID, "SSH credential operation failed.", "ssh_credential_failed")
    }
  }

  static func presentationEffectResult(
    _ actionID: ActionID,
    _ effect: SSHProfileActionEffectResult,
    success: ActionDispatchResult
  ) -> ActionDispatchResult {
    effectResult(actionID, effect, purpose: .presentation, success: success)
  }

  static func refreshEffectResult(
    _ actionID: ActionID,
    _ effect: SSHProfileActionEffectResult,
    success: ActionDispatchResult
  ) -> ActionDispatchResult {
    effectResult(actionID, effect, purpose: .refresh, success: success)
  }

  static func succeeded(_ actionID: ActionID) -> ActionDispatchResult {
    .succeeded(ActionDispatchReceipt(actionID: actionID))
  }

  static func unavailableRuntime() -> ActionUnavailable {
    ActionUnavailable(
      reason: "SSH profile runtime is not available.",
      diagnosticCode: "missing_ssh_profile_runtime"
    )
  }

  static func unavailableMutation() -> ActionDispatchResult {
    .unavailable(
      ActionUnavailable(
        reason: "SSH profile operation is unavailable.",
        diagnosticCode: "ssh_profile_unavailable"
      )
    )
  }

  static func invalidConfirmation(_ actionID: ActionID) -> ActionDispatchResult {
    failure(
      actionID,
      "SSH profile confirmation is invalid.",
      "ssh_invalid_profile_confirmation"
    )
  }

  static func missingFailure(_ actionID: ActionID) -> ActionDispatchResult {
    failure(actionID, "SSH profile is missing.", "ssh_profile_missing")
  }

  static func conflictFailure(_ actionID: ActionID) -> ActionDispatchResult {
    failure(actionID, "SSH profile changed.", "ssh_profile_conflict")
  }

  static func mutationFailure(
    _ actionID: ActionID,
    _ code: SSHProfileMutationFailureCode
  ) -> ActionDispatchResult {
    switch code {
    case .persistenceUnavailable:
      return failure(
        actionID,
        "SSH profile persistence is unavailable.",
        "ssh_profile_persistence_unavailable"
      )
    case .transactionFailed:
      return failure(
        actionID,
        "SSH profile operation failed.",
        "ssh_profile_transaction_failed"
      )
    }
  }

  static func actionFailure(_ actionID: ActionID, _ error: Error) -> ActionDispatchResult {
    switch error {
    case ServerServiceError.remote(let code, _) where code == "ssh_operation_unconfirmed":
      return failure(
        actionID, "The profile change is unconfirmed. Retry to check its original receipt.", code,
        recovery: .retryable)
    case ServerServiceError.remote(let code, _) where code == "ssh_operation_outcome_lost":
      return failure(
        actionID,
        "The profile change could not be confirmed. Check the profile list before trying again.",
        code)
    case ServerServiceError.remote(let code, _) where code == "ssh_operation_pending":
      return failure(actionID, "An SSH profile change is in progress.", code)
    case ServerServiceError.remote(let code, _) where code == "ssh_previous_operation_resolved":
      return failure(
        actionID, "The previous change finished. Refresh profiles before making another change.",
        code)
    case ServerServiceError.remote(let code, _) where code == "local_authentication_required":
      return failure(actionID, "Manage saved credentials on the owning Mac.", code)
    case let codec as SSHProfileActionDraftCodecError:
      return failure(actionID, "SSH profile draft is invalid.", codec.rawValue)
    case SSHProfileActionPayloadError.invalidRevision:
      return failure(actionID, "SSH profile revision is invalid.", "ssh_invalid_revision")
    case SSHProfileActionPayloadError.invalidDeleteTarget:
      return failure(actionID, "SSH delete target is invalid.", "ssh_invalid_delete_target")
    case SSHProfileActionPayloadError.invalidProfileID:
      return failure(actionID, "SSH profile ID is invalid.", "ssh_invalid_profile_id")
    case SSHProfileActionPayloadError.invalidRecoveryToken:
      return failure(actionID, "SSH recovery token is invalid.", "ssh_invalid_recovery_token")
    default:
      return failure(actionID, "SSH profile operation failed.", "ssh_profile_action_failed")
    }
  }

  static func failure(
    _ actionID: ActionID,
    _ message: String,
    _ diagnosticCode: String,
    recovery: RecoveryKind = .needsUserAction
  ) -> ActionDispatchResult {
    .failed(
      ActionDispatchFailure(
        message: message,
        diagnostic: ActionDispatchDiagnostic(
          actionID: actionID,
          domain: .ssh,
          severity: .error,
          recovery: recovery,
          message: message,
          diagnosticCode: diagnosticCode
        )
      )
    )
  }
}

extension SSHProfileActionHandlers {
  fileprivate enum EffectPurpose {
    case presentation
    case refresh

    var unavailable: ActionUnavailable {
      switch self {
      case .presentation:
        return ActionUnavailable(
          reason: "SSH profile presentation is unavailable.",
          diagnosticCode: "ssh_profile_presentation_unavailable"
        )
      case .refresh:
        return ActionUnavailable(
          reason: "SSH profile refresh is unavailable.",
          diagnosticCode: "ssh_profile_refresh_unavailable"
        )
      }
    }

    var failure: (message: String, diagnosticCode: String) {
      switch self {
      case .presentation:
        return ("SSH profile presentation failed.", "ssh_profile_presentation_failed")
      case .refresh:
        return ("SSH profile refresh failed.", "ssh_profile_refresh_failed")
      }
    }
  }

  fileprivate static func effectResult(
    _ actionID: ActionID,
    _ effect: SSHProfileActionEffectResult,
    purpose: EffectPurpose,
    success: ActionDispatchResult
  ) -> ActionDispatchResult {
    switch effect {
    case .succeeded:
      return success
    case .unavailable:
      return .unavailable(purpose.unavailable)
    case .failed:
      let bounded = purpose.failure
      return failure(actionID, bounded.message, bounded.diagnosticCode)
    }
  }
}
