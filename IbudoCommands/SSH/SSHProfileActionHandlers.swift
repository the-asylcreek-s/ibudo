import Foundation
import IbudoCore

public enum SSHCredentialCoordinationDispatchCapture {
  @TaskLocal private static var recordResult: (@Sendable (SSHCredentialCoordinationResult) -> Void)?

  @MainActor
  public static func capture<Value: Sendable>(
    _ operation: @MainActor @Sendable () async throws -> Value
  ) async rethrows -> (value: Value, coordinationResult: SSHCredentialCoordinationResult?) {
    let capture = SSHCredentialCoordinationResultCapture()
    let value = try await $recordResult.withValue(capture.record) {
      try await operation()
    }
    return (value, capture.result)
  }

  static func record(_ result: SSHCredentialCoordinationResult) {
    recordResult?(result)
  }
}

private final class SSHCredentialCoordinationResultCapture: @unchecked Sendable {
  private let lock = NSLock()
  private var storedResult: SSHCredentialCoordinationResult?

  var result: SSHCredentialCoordinationResult? {
    lock.withLock { storedResult }
  }

  func record(_ result: SSHCredentialCoordinationResult) {
    lock.withLock {
      precondition(storedResult == nil)
      storedResult = result
    }
  }
}

public enum SSHProfileActionPresentationRequest: Sendable, Equatable {
  case create
  case edit(
    profileID: UUID,
    expectedRevision: SSHProfileRevision,
    draft: SSHProfileEditableDraft
  )
  case recovery(SSHProfileRecoveryEditorIntent)
  case deleteOrReimport(
    profileID: UUID,
    invalidRowToken: SSHInvalidProfileDeletionToken
  )
}

public enum SSHProfileCredentialDeletionTarget: Sendable, Equatable {
  case valid(profileID: UUID, expectedRevision: SSHProfileRevision)
  case invalid(profileID: UUID, token: SSHInvalidProfileDeletionToken)
}

public struct SSHProfileActionHandlers: Sendable {
  public let availability: ActionAvailabilityEvaluator
  public let openCreateProfile: ActionHandler
  public let createProfile: ActionHandler
  public let editProfile: ActionHandler
  public let updateProfile: ActionHandler
  public let recoverProfile: ActionHandler
  public let duplicateProfile: ActionHandler
  public let deleteProfile: ActionHandler
  public let deleteCredential: ActionHandler
  public let deleteProfileAsync: AsyncActionHandler?
  public let deleteCredentialAsync: AsyncActionHandler?
  public let setProfileFavorite: ActionHandler

  public init(
    availability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    readProfile: @escaping @Sendable (UUID) throws -> SSHProfileReadResult?,
    readRecoveryIntent:
      @escaping @Sendable (UUID) throws -> SSHProfileRecoveryReadOutcome,
    readInvalidDeletionToken:
      @escaping @Sendable (UUID) throws -> SSHProfileMutationOutcome<
        SSHInvalidProfileDeletionIntent
      >,
    createProfile:
      @escaping @Sendable (SSHProfileEditableDraft) throws -> SSHProfileMutationOutcome<
        SSHProfile
      >,
    updateProfile:
      @escaping @Sendable (UUID, SSHProfileRevision, SSHProfileEditableDraft) throws ->
      SSHProfileMutationOutcome<SSHProfile>,
    recoverProfile:
      @escaping @Sendable (UUID, SSHProfileRecoveryToken, SSHProfileEditableDraft) throws ->
      SSHProfileMutationOutcome<SSHProfile>,
    duplicateProfile:
      @escaping @Sendable (UUID, SSHProfileRevision) throws -> SSHProfileMutationOutcome<
        SSHProfile
      >,
    deleteProfile:
      @escaping @Sendable (UUID, SSHProfileRevision) throws -> SSHProfileMutationOutcome<
        SSHProfileMutationAcknowledgement
      >,
    deleteInvalidProfile:
      @escaping @Sendable (UUID, SSHInvalidProfileDeletionToken) throws ->
      SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement>,
    setFavorite:
      @escaping @Sendable (UUID, SSHProfileRevision, Bool) throws -> SSHProfileMutationOutcome<
        SSHProfile
      >,
    requestCredentialDeletion:
      @escaping @Sendable (UUID, SSHProfileRevision, SSHCredentialPurpose) ->
      SSHProfileActionEffectResult = { _, _, _ in .unavailable },
    coordinateProfileDeletion:
      (@Sendable (SSHProfileCredentialDeletionTarget) async -> SSHCredentialCoordinationResult)? =
      nil,
    coordinateCredentialDeletion:
      (
        @Sendable (UUID, SSHProfileRevision, SSHCredentialPurpose) async ->
          SSHCredentialCoordinationResult
      )? = nil,
    refresh: @escaping @Sendable () -> SSHProfileActionEffectResult,
    present:
      @escaping @Sendable (SSHProfileActionPresentationRequest) -> SSHProfileActionEffectResult
  ) {
    let promptState = SSHProfileActionPromptState()
    let dependencies = Dependencies(
      readProfile: readProfile,
      readRecoveryIntent: readRecoveryIntent,
      readInvalidDeletionToken: readInvalidDeletionToken,
      createProfile: createProfile,
      updateProfile: updateProfile,
      recoverProfile: recoverProfile,
      duplicateProfile: duplicateProfile,
      deleteProfile: deleteProfile,
      deleteInvalidProfile: deleteInvalidProfile,
      setFavorite: setFavorite,
      requestCredentialDeletion: requestCredentialDeletion,
      coordinateProfileDeletion: coordinateProfileDeletion,
      coordinateCredentialDeletion: coordinateCredentialDeletion,
      refresh: refresh,
      present: present,
      promptState: promptState
    )
    self.availability = availability
    self.openCreateProfile = { request, _, confirmation in
      Self.openCreate(request, confirmation: confirmation, dependencies: dependencies)
    }
    self.createProfile = { request, _, confirmation in
      Self.create(request, confirmation: confirmation, dependencies: dependencies)
    }
    self.editProfile = { request, _, confirmation in
      Self.edit(request, confirmation: confirmation, dependencies: dependencies)
    }
    self.updateProfile = { request, _, confirmation in
      Self.update(request, confirmation: confirmation, dependencies: dependencies)
    }
    self.recoverProfile = { request, _, confirmation in
      Self.recover(request, confirmation: confirmation, dependencies: dependencies)
    }
    self.duplicateProfile = { request, _, confirmation in
      Self.duplicate(request, confirmation: confirmation, dependencies: dependencies)
    }
    self.deleteProfile = { request, _, confirmation in
      Self.delete(request, confirmation: confirmation, dependencies: dependencies)
    }
    self.deleteCredential = { request, _, confirmation in
      Self.deleteCredential(request, confirmation: confirmation, dependencies: dependencies)
    }
    self.deleteProfileAsync = coordinateProfileDeletion.map {
      Self.makeDeleteProfileAsync(dependencies: dependencies, coordinate: $0)
    }
    self.deleteCredentialAsync = coordinateCredentialDeletion.map {
      Self.makeDeleteCredentialAsync(dependencies: dependencies, coordinate: $0)
    }
    self.setProfileFavorite = { request, _, confirmation in
      Self.setFavorite(request, confirmation: confirmation, dependencies: dependencies)
    }
  }

  public static let unavailable = SSHProfileActionHandlers(
    availability: { _, _ in .unavailable(unavailableRuntime()) },
    readProfile: { _ in nil },
    readRecoveryIntent: { _ in .unavailable },
    readInvalidDeletionToken: { _ in .unavailable },
    createProfile: { _ in .unavailable },
    updateProfile: { _, _, _ in .unavailable },
    recoverProfile: { _, _, _ in .unavailable },
    duplicateProfile: { _, _ in .unavailable },
    deleteProfile: { _, _ in .unavailable },
    deleteInvalidProfile: { _, _ in .unavailable },
    setFavorite: { _, _, _ in .unavailable },
    refresh: { .succeeded },
    present: { _ in .succeeded }
  )
}

extension SSHProfileActionHandlers {
  private static func makeDeleteProfileAsync(
    dependencies: Dependencies,
    coordinate:
      @escaping @Sendable (SSHProfileCredentialDeletionTarget) async ->
      SSHCredentialCoordinationResult
  ) -> AsyncActionHandler {
    { request, _, confirmation, execute in
      let authorized = execute {
        delete(request, confirmation: confirmation, dependencies: dependencies)
      }
      guard case .succeeded = authorized, case .confirmed = confirmation else {
        return authorized
      }
      let profileID = try actionProfileID(from: request)
      let coordinationTarget: SSHProfileCredentialDeletionTarget
      switch try deleteTarget(from: request) {
      case .valid(let revision):
        coordinationTarget = .valid(profileID: profileID, expectedRevision: revision)
      case .invalid(let token):
        coordinationTarget = .invalid(profileID: profileID, token: token)
      }
      let result = await coordinate(coordinationTarget)
      SSHCredentialCoordinationDispatchCapture.record(result)
      return coordinationResult(request.id, result)
    }
  }

  private static func makeDeleteCredentialAsync(
    dependencies: Dependencies,
    coordinate:
      @escaping @Sendable (UUID, SSHProfileRevision, SSHCredentialPurpose) async ->
      SSHCredentialCoordinationResult
  ) -> AsyncActionHandler {
    { request, _, confirmation, execute in
      let authorized = execute {
        deleteCredential(request, confirmation: confirmation, dependencies: dependencies)
      }
      guard case .succeeded = authorized, case .confirmed = confirmation else {
        return authorized
      }
      let result = await coordinate(
        try actionProfileID(from: request),
        try actionRevision(from: request),
        try actionCredentialPurpose(from: request))
      SSHCredentialCoordinationDispatchCapture.record(result)
      return coordinationResult(request.id, result)
    }
  }
}

extension SSHProfileActionHandlers {
  enum DeleteTarget {
    case valid(SSHProfileRevision)
    case invalid(SSHInvalidProfileDeletionToken)
  }

  fileprivate static func openCreate(
    _ request: ActionRequest,
    confirmation: ActionDispatchConfirmation,
    dependencies: Dependencies
  ) -> ActionDispatchResult {
    guard confirmation == .none else { return invalidConfirmation(request.id) }
    return presentationEffectResult(
      request.id,
      dependencies.present(.create),
      success: succeeded(request.id)
    )
  }

  fileprivate static func create(
    _ request: ActionRequest,
    confirmation: ActionDispatchConfirmation,
    dependencies: Dependencies
  ) -> ActionDispatchResult {
    do {
      let draft = try actionDraft(from: request)
      let expectedConfirmation =
        SSHCommandConfirmationSnapshotInput.create(draft: draft)
          .requiresAcknowledgement
        ? SSHProfileActionConfirmation.commandID(actionID: request.id, draft: draft)
        : nil
      if let result = confirmationGate(
        request.id,
        confirmation: confirmation,
        expectedID: expectedConfirmation,
        kind: .command,
        requestKey: expectedConfirmation ?? request.id.rawValue,
        state: dependencies.promptState
      ) {
        return result
      }
      let outcome = try dependencies.createProfile(draft)
      switch outcome {
      case .succeeded:
        return refreshEffectResult(
          request.id,
          dependencies.refresh(),
          success: succeeded(request.id)
        )
      case .unavailable:
        return unavailableMutation()
      case .failed(let code):
        return mutationFailure(request.id, code)
      case .missing, .stale:
        return failure(request.id, "SSH profile could not be created.", "ssh_profile_create_failed")
      }
    } catch {
      return actionFailure(request.id, error)
    }
  }

  fileprivate static func edit(
    _ request: ActionRequest,
    confirmation: ActionDispatchConfirmation,
    dependencies: Dependencies
  ) -> ActionDispatchResult {
    guard confirmation == .none else { return invalidConfirmation(request.id) }
    do {
      let profileID = try actionProfileID(from: request)
      guard let result = try dependencies.readProfile(profileID) else {
        return missingFailure(request.id)
      }
      switch result {
      case .valid(let profile):
        guard profile.id == profileID else { return unavailableMutation() }
        let revision = try SSHProfileRevision(profile.profileRevision)
        return presentationEffectResult(
          request.id,
          dependencies.present(
            .edit(
              profileID: profileID,
              expectedRevision: revision,
              draft: try draft(from: profile)
            )),
          success: succeeded(request.id)
        )
      case .invalid(let invalid):
        guard invalid.profileID == profileID else { return unavailableMutation() }
        return try presentInvalidEdit(
          request.id,
          profileID: profileID,
          dependencies: dependencies
        )
      }
    } catch {
      return actionFailure(request.id, error)
    }
  }

  fileprivate static func presentInvalidEdit(
    _ actionID: ActionID,
    profileID: UUID,
    dependencies: Dependencies
  ) throws -> ActionDispatchResult {
    switch try dependencies.readRecoveryIntent(profileID) {
    case .available(let intent):
      guard intent.profileID == profileID else { return unavailableMutation() }
      return presentationEffectResult(
        actionID,
        dependencies.present(.recovery(intent)),
        success: succeeded(actionID)
      )
    case .unavailable:
      switch try dependencies.readInvalidDeletionToken(profileID) {
      case .succeeded(let intent):
        guard intent.profileID == profileID else { return unavailableMutation() }
        return presentationEffectResult(
          actionID,
          dependencies.present(
            .deleteOrReimport(profileID: profileID, invalidRowToken: intent.token)
          ),
          success: succeeded(actionID)
        )
      case .missing:
        return refreshEffectResult(actionID, dependencies.refresh(), success: unavailableMutation())
      case .stale, .unavailable:
        return unavailableMutation()
      case .failed(let code):
        return mutationFailure(actionID, code)
      }
    case .missing:
      return refreshEffectResult(actionID, dependencies.refresh(), success: unavailableMutation())
    case .failed(let code):
      return mutationFailure(actionID, code)
    }
  }

  fileprivate static func update(
    _ request: ActionRequest,
    confirmation: ActionDispatchConfirmation,
    dependencies: Dependencies
  ) -> ActionDispatchResult {
    do {
      let profileID = try actionProfileID(from: request)
      let revision = try actionRevision(from: request)
      let draft = try actionDraft(from: request)
      let conflictID = SSHProfileActionConfirmation.conflictID(
        actionID: request.id,
        profileID: profileID,
        revision: revision,
        draft: draft
      )
      if let result = acknowledgeConflict(
        actionID: request.id,
        confirmation: confirmation,
        requestKey: conflictID,
        state: dependencies.promptState,
        refresh: dependencies.refresh
      ) {
        return result
      }
      guard let result = try dependencies.readProfile(profileID) else {
        return missingCurrentResult(
          request.id,
          confirmation: .pending(confirmation),
          requestKey: conflictID,
          dependencies: dependencies
        )
      }
      if case .invalid(let invalid) = result {
        guard invalid.profileID == profileID else { return unavailableMutation() }
        return directConflict(
          request.id,
          confirmation: confirmation,
          conflictID: conflictID,
          state: dependencies.promptState
        )
      }
      guard case .valid(let current) = result else { return unavailableMutation() }
      guard current.id == profileID else { return unavailableMutation() }
      guard current.profileRevision == revision.rawValue else {
        return directConflict(
          request.id,
          confirmation: confirmation,
          conflictID: conflictID,
          state: dependencies.promptState
        )
      }
      let previous = try self.draft(from: current)
      let snapshot = SSHCommandConfirmationSnapshotInput.update(
        expectedRevision: revision,
        previous: previous,
        draft: draft
      )
      let operationID =
        snapshot.requiresAcknowledgement
        ? SSHProfileActionConfirmation.commandID(
          actionID: request.id,
          profileID: profileID,
          revision: revision,
          draft: draft
        )
        : nil
      if let result = confirmationGate(
        request.id,
        confirmation: confirmation,
        expectedID: operationID,
        kind: .command,
        requestKey: conflictID,
        state: dependencies.promptState
      ) {
        return result
      }
      let outcome = try dependencies.updateProfile(profileID, revision, draft)
      return mutationResult(
        request.id,
        outcome: outcome,
        conflictID: conflictID,
        requestKey: conflictID,
        state: dependencies.promptState,
        refresh: dependencies.refresh
      )
    } catch {
      return actionFailure(request.id, error)
    }
  }

  fileprivate static func recover(
    _ request: ActionRequest,
    confirmation: ActionDispatchConfirmation,
    dependencies: Dependencies
  ) -> ActionDispatchResult {
    do {
      let profileID = try actionProfileID(from: request)
      let token = try actionRecoveryToken(from: request)
      let draft = try actionDraft(from: request)
      let conflictID = SSHProfileActionConfirmation.conflictID(
        actionID: request.id,
        profileID: profileID,
        token: token.encodedValue,
        draft: draft
      )
      if let result = acknowledgeConflict(
        actionID: request.id,
        confirmation: confirmation,
        requestKey: conflictID,
        state: dependencies.promptState,
        refresh: dependencies.refresh
      ) {
        return result
      }
      guard let current = try dependencies.readProfile(profileID) else {
        return missingCurrentResult(
          request.id,
          confirmation: .pending(confirmation),
          requestKey: conflictID,
          dependencies: dependencies
        )
      }
      if case .valid(let profile) = current {
        guard profile.id == profileID else { return unavailableMutation() }
        return directConflict(
          request.id,
          confirmation: confirmation,
          conflictID: conflictID,
          state: dependencies.promptState
        )
      }
      guard case .invalid(let invalid) = current, invalid.profileID == profileID else {
        return unavailableMutation()
      }
      let intent: SSHProfileRecoveryEditorIntent
      switch try dependencies.readRecoveryIntent(profileID) {
      case .available(let value):
        intent = value
      case .missing:
        return recoveryIntentTerminalResult(
          request.id,
          outcome: .missing,
          confirmation: confirmation,
          conflictID: conflictID,
          dependencies: dependencies
        )
      case .failed(let code):
        return recoveryIntentTerminalResult(
          request.id,
          outcome: .failed(code),
          confirmation: confirmation,
          conflictID: conflictID,
          dependencies: dependencies
        )
      case .unavailable:
        return recoveryIntentTerminalResult(
          request.id,
          outcome: .unavailable,
          confirmation: confirmation,
          conflictID: conflictID,
          dependencies: dependencies
        )
      }
      guard intent.profileID == profileID, intent.token == token else {
        return directConflict(
          request.id,
          confirmation: confirmation,
          conflictID: conflictID,
          state: dependencies.promptState
        )
      }
      let operationID =
        draft.executableLocalCommand == nil
        ? nil
        : SSHProfileActionConfirmation.commandID(
          actionID: request.id,
          profileID: profileID,
          token: token.encodedValue,
          draft: draft
        )
      if let result = confirmationGate(
        request.id,
        confirmation: confirmation,
        expectedID: operationID,
        kind: .command,
        requestKey: conflictID,
        state: dependencies.promptState
      ) {
        return result
      }
      let outcome = try dependencies.recoverProfile(profileID, token, draft)
      return mutationResult(
        request.id,
        outcome: outcome,
        conflictID: conflictID,
        requestKey: conflictID,
        state: dependencies.promptState,
        refresh: dependencies.refresh
      )
    } catch {
      return actionFailure(request.id, error)
    }
  }

  fileprivate static func duplicate(
    _ request: ActionRequest,
    confirmation: ActionDispatchConfirmation,
    dependencies: Dependencies
  ) -> ActionDispatchResult {
    do {
      let profileID = try actionProfileID(from: request)
      let revision = try actionRevision(from: request)
      let requestConflictID = SSHProfileActionConfirmation.conflictID(
        actionID: request.id,
        profileID: profileID,
        revision: revision
      )
      if let result = acknowledgeConflict(
        actionID: request.id,
        confirmation: confirmation,
        requestKey: requestConflictID,
        state: dependencies.promptState,
        refresh: dependencies.refresh
      ) {
        return result
      }
      guard let result = try dependencies.readProfile(profileID) else {
        return missingCurrentResult(
          request.id,
          confirmation: .pending(confirmation),
          requestKey: requestConflictID,
          dependencies: dependencies
        )
      }
      if case .invalid(let invalid) = result {
        guard invalid.profileID == profileID else { return unavailableMutation() }
        return directConflict(
          request.id,
          confirmation: confirmation,
          conflictID: requestConflictID,
          state: dependencies.promptState
        )
      }
      guard case .valid(let current) = result else { return unavailableMutation() }
      guard current.id == profileID else { return unavailableMutation() }
      guard current.profileRevision == revision.rawValue else {
        return directConflict(
          request.id,
          confirmation: confirmation,
          conflictID: requestConflictID,
          state: dependencies.promptState
        )
      }
      let currentDraft = try draft(from: current)
      let transactionConflictID = SSHProfileActionConfirmation.conflictID(
        actionID: request.id,
        profileID: profileID,
        revision: revision,
        draft: currentDraft
      )
      let operationID =
        currentDraft.executableLocalCommand == nil
        ? nil
        : SSHProfileActionConfirmation.commandID(
          actionID: request.id,
          profileID: profileID,
          revision: revision,
          draft: currentDraft
        )
      if let result = confirmationGate(
        request.id,
        confirmation: confirmation,
        expectedID: operationID,
        kind: .command,
        requestKey: requestConflictID,
        state: dependencies.promptState
      ) {
        return result
      }
      let outcome = try dependencies.duplicateProfile(profileID, revision)
      return mutationResult(
        request.id,
        outcome: outcome,
        conflictID: transactionConflictID,
        requestKey: requestConflictID,
        state: dependencies.promptState,
        refresh: dependencies.refresh
      )
    } catch {
      return actionFailure(request.id, error)
    }
  }

  fileprivate static func delete(
    _ request: ActionRequest,
    confirmation: ActionDispatchConfirmation,
    dependencies: Dependencies
  ) -> ActionDispatchResult {
    do {
      let profileID = try actionProfileID(from: request)
      let target = try deleteTarget(from: request)
      let revision: SSHProfileRevision?
      let token: String?
      switch target {
      case .valid(let value):
        revision = value
        token = nil
      case .invalid(let value):
        revision = nil
        token = value.encodedValue
      }
      let conflictID = SSHProfileActionConfirmation.conflictID(
        actionID: request.id,
        profileID: profileID,
        revision: revision,
        token: token
      )
      if let result = acknowledgeConflict(
        actionID: request.id,
        confirmation: confirmation,
        requestKey: conflictID,
        state: dependencies.promptState,
        refresh: dependencies.refresh
      ) {
        return result
      }
      let operationID = SSHProfileActionConfirmation.deleteID(
        actionID: request.id,
        profileID: profileID,
        revision: revision,
        token: token
      )
      if let result = confirmationGate(
        request.id,
        confirmation: confirmation,
        expectedID: operationID,
        kind: .delete,
        requestKey: conflictID,
        state: dependencies.promptState
      ) {
        return result
      }
      return try deleteConfirmed(
        request.id,
        profileID: profileID,
        target: target,
        conflictID: conflictID,
        requestKey: conflictID,
        dependencies: dependencies
      )
    } catch {
      return actionFailure(request.id, error)
    }
  }

  fileprivate static func deleteConfirmed(
    _ actionID: ActionID,
    profileID: UUID,
    target: DeleteTarget,
    conflictID: ActionConfirmationID,
    requestKey: String,
    dependencies: Dependencies
  ) throws -> ActionDispatchResult {
    guard let current = try dependencies.readProfile(profileID) else {
      return missingCurrentResult(
        actionID,
        confirmation: .consumed,
        requestKey: requestKey,
        dependencies: dependencies
      )
    }
    let outcome: SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement>
    switch (target, current) {
    case (.valid(let revision), .valid(let profile)):
      guard profile.id == profileID else { return unavailableMutation() }
      guard profile.profileRevision == revision.rawValue else {
        return conflictPrompt(
          actionID,
          id: conflictID,
          requestKey: requestKey,
          state: dependencies.promptState
        )
      }
      if dependencies.coordinateProfileDeletion != nil {
        return succeeded(actionID)
      }
      outcome = try dependencies.deleteProfile(profileID, revision)
    case (.invalid(let token), .invalid(let invalid)):
      guard invalid.profileID == profileID else { return unavailableMutation() }
      switch try dependencies.readInvalidDeletionToken(profileID) {
      case .succeeded(let intent):
        guard intent.profileID == profileID else { return unavailableMutation() }
        guard intent.token == token else {
          return conflictPrompt(
            actionID,
            id: conflictID,
            requestKey: requestKey,
            state: dependencies.promptState
          )
        }
      case .missing:
        return refreshEffectResult(
          actionID,
          dependencies.refresh(),
          success: missingFailure(actionID)
        )
      case .stale:
        return conflictPrompt(
          actionID,
          id: conflictID,
          requestKey: requestKey,
          state: dependencies.promptState
        )
      case .unavailable:
        return unavailableMutation()
      case .failed(let code):
        return mutationFailure(actionID, code)
      }
      if dependencies.coordinateProfileDeletion != nil {
        return succeeded(actionID)
      }
      outcome = try dependencies.deleteInvalidProfile(profileID, token)
    case (.valid, .invalid(let invalid)):
      guard invalid.profileID == profileID else { return unavailableMutation() }
      return conflictPrompt(
        actionID,
        id: conflictID,
        requestKey: requestKey,
        state: dependencies.promptState
      )
    case (.invalid, .valid(let profile)):
      guard profile.id == profileID else { return unavailableMutation() }
      return conflictPrompt(
        actionID,
        id: conflictID,
        requestKey: requestKey,
        state: dependencies.promptState
      )
    }
    return acknowledgementResult(
      actionID,
      outcome: outcome,
      conflictID: conflictID,
      requestKey: requestKey,
      state: dependencies.promptState,
      refresh: dependencies.refresh
    )
  }

  fileprivate static func deleteCredential(
    _ request: ActionRequest,
    confirmation: ActionDispatchConfirmation,
    dependencies: Dependencies
  ) -> ActionDispatchResult {
    do {
      let profileID = try actionProfileID(from: request)
      let revision = try actionRevision(from: request)
      let purpose = try actionCredentialPurpose(from: request)
      let confirmationID = SSHProfileActionConfirmation.deleteID(
        actionID: request.id,
        profileID: profileID,
        revision: revision,
        token: purpose.rawValue)
      if let result = confirmationGate(
        request.id,
        confirmation: confirmation,
        expectedID: confirmationID,
        kind: .credentialDelete(purpose),
        requestKey: confirmationID,
        state: dependencies.promptState
      ) {
        return result
      }
      guard case .valid(let profile) = try dependencies.readProfile(profileID),
        profile.id == profileID,
        profile.profileRevision == revision.rawValue,
        profile.credentialLinks.contains(where: { $0.purpose == purpose })
      else { return conflictFailure(request.id) }
      return presentationEffectResult(
        request.id,
        dependencies.requestCredentialDeletion(profileID, revision, purpose),
        success: succeeded(request.id))
    } catch {
      return actionFailure(request.id, error)
    }
  }

  fileprivate static func setFavorite(
    _ request: ActionRequest,
    confirmation: ActionDispatchConfirmation,
    dependencies: Dependencies
  ) -> ActionDispatchResult {
    guard confirmation == .none else { return invalidConfirmation(request.id) }
    do {
      let profileID = try actionProfileID(from: request)
      let revision = try actionRevision(from: request)
      let isFavorite = try actionFavorite(from: request)
      guard let result = try dependencies.readProfile(profileID) else {
        return refreshEffectResult(
          request.id,
          dependencies.refresh(),
          success: missingFailure(request.id)
        )
      }
      if case .invalid(let invalid) = result {
        guard invalid.profileID == profileID else { return unavailableMutation() }
        return refreshEffectResult(
          request.id,
          dependencies.refresh(),
          success: conflictFailure(request.id)
        )
      }
      guard case .valid(let current) = result else { return unavailableMutation() }
      guard current.id == profileID else { return unavailableMutation() }
      guard current.profileRevision == revision.rawValue else {
        return refreshEffectResult(
          request.id,
          dependencies.refresh(),
          success: conflictFailure(request.id)
        )
      }
      let outcome = try dependencies.setFavorite(profileID, revision, isFavorite)
      switch outcome {
      case .succeeded:
        return refreshEffectResult(
          request.id,
          dependencies.refresh(),
          success: succeeded(request.id)
        )
      case .missing:
        return refreshEffectResult(
          request.id,
          dependencies.refresh(),
          success: missingFailure(request.id)
        )
      case .stale:
        return refreshEffectResult(
          request.id,
          dependencies.refresh(),
          success: conflictFailure(request.id)
        )
      case .unavailable:
        return unavailableMutation()
      case .failed(let code):
        return mutationFailure(request.id, code)
      }
    } catch {
      return actionFailure(request.id, error)
    }
  }
}

extension SSHProfileActionHandlers {
  fileprivate static func mutationResult(
    _ actionID: ActionID,
    outcome: SSHProfileMutationOutcome<SSHProfile>,
    conflictID: ActionConfirmationID,
    requestKey: String,
    state: SSHProfileActionPromptState,
    refresh: @Sendable () -> SSHProfileActionEffectResult
  ) -> ActionDispatchResult {
    switch outcome {
    case .succeeded:
      return refreshEffectResult(actionID, refresh(), success: succeeded(actionID))
    case .missing:
      return refreshEffectResult(actionID, refresh(), success: missingFailure(actionID))
    case .stale:
      return conflictPrompt(
        actionID,
        id: conflictID,
        requestKey: requestKey,
        state: state
      )
    case .unavailable:
      return unavailableMutation()
    case .failed(let code):
      return mutationFailure(actionID, code)
    }
  }

  fileprivate static func acknowledgementResult(
    _ actionID: ActionID,
    outcome: SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement>,
    conflictID: ActionConfirmationID,
    requestKey: String,
    state: SSHProfileActionPromptState,
    refresh: @Sendable () -> SSHProfileActionEffectResult
  ) -> ActionDispatchResult {
    switch outcome {
    case .succeeded:
      return refreshEffectResult(actionID, refresh(), success: succeeded(actionID))
    case .missing:
      return refreshEffectResult(actionID, refresh(), success: missingFailure(actionID))
    case .stale:
      return conflictPrompt(
        actionID,
        id: conflictID,
        requestKey: requestKey,
        state: state
      )
    case .unavailable:
      return unavailableMutation()
    case .failed(let code):
      return mutationFailure(actionID, code)
    }
  }

}
