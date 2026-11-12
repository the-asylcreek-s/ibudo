import IbudoCore

extension SSHProfileActionHandlers {
  @MainActor
  static func resumePending(
    _ request: ActionRequest,
    confirmation: ActionDispatchConfirmation,
    dependencies: Dependencies
  ) async -> ActionDispatchResult? {
    // A retry checks an already-authorized operation. It must precede revision
    // reads, since that very operation may have changed or deleted the profile.
    guard confirmation == .none else { return nil }
    do {
      let operation: SSHProfileMutationRequest
      switch request.id.rawValue {
      case "ssh.create_profile": operation = .create(try actionDraft(from: request))
      case "ssh.update_profile":
        operation = .update(
          try actionProfileID(from: request), try actionRevision(from: request),
          try actionDraft(from: request))
      case "ssh.recover_profile":
        operation = .recover(
          try actionProfileID(from: request), try actionRecoveryToken(from: request),
          try actionDraft(from: request))
      case "ssh.duplicate_profile":
        operation = .duplicate(
          try actionProfileID(from: request), try actionRevision(from: request))
      case "ssh.set_profile_favorite":
        operation = .favorite(
          try actionProfileID(from: request), try actionRevision(from: request),
          try actionFavorite(from: request))
      case "ssh.delete_profile":
        let id = try actionProfileID(from: request)
        switch try deleteTarget(from: request) {
        case .valid(let revision): operation = .delete(id, revision)
        case .invalid(let token): operation = .deleteInvalid(id, token)
        }
      default: return nil
      }
      guard let result = try await dependencies.resumePendingMutation(operation) else { return nil }
      switch result.outcome {
      case .succeeded:
        return refreshEffectResult(
          request.id, dependencies.refresh(), success: succeeded(request.id))
      case .missing:
        return refreshEffectResult(
          request.id, dependencies.refresh(), success: missingFailure(request.id))
      case .stale:
        return refreshEffectResult(
          request.id, dependencies.refresh(), success: conflictFailure(request.id))
      case .unavailable: return unavailableMutation()
      case .localAuthenticationRequired:
        return failure(
          request.id, "Manage saved credentials on the owning Mac.", "local_authentication_required"
        )
      }
    } catch {
      return actionFailure(request.id, error)
    }
  }
}
