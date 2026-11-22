import Foundation
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
extension SSHProfilesRuntimeIntegrationTests {
  func testConfirmedValidDeleteFailureRequiresFreshConfirmationBeforeRetryingStorage() async throws
  {
    let profile = try Self.profile(name: "Delete failure")
    let recorder = SSHProfilesFailedConfirmedMutationRecorder(profile: profile)
    let dispatcher = try Self.failedConfirmedMutationDispatcher(recorder: recorder)
    let request = SSHProfilesPanelActionRequests.delete(profile)
    let state = SSHProfilesPanelState()

    try await state.dispatchAsync(request, context: .init()) {
      try await dispatcher.dispatchAsync($0, context: $1, confirmation: $2)
    }
    let firstPrompt = try XCTUnwrap(state.pendingConfirmation?.prompt)
    try await state.confirmPendingAsync(context: .init()) {
      try await dispatcher.dispatchAsync($0, context: $1, confirmation: $2)
    }

    XCTAssertEqual(recorder.validDeleteCount, 1)
    XCTAssertEqual(state.failedRequest, request)
    XCTAssertEqual(state.failureMessage, "SSH profile operation failed.")
    XCTAssertNil(state.pendingConfirmation)
    let replayResult1 = try await dispatcher.dispatchAsync(
      request, context: .init(), confirmation: .confirmed(firstPrompt.id)
    )
    .failureCode
    XCTAssertEqual(
      replayResult1,
      "ssh_invalid_profile_confirmation"
    )
    XCTAssertEqual(recorder.validDeleteCount, 1)

    try await state.retryFailureAsync(context: .init()) {
      try await dispatcher.dispatchAsync($0, context: $1, confirmation: $2)
    }
    let secondPrompt = try XCTUnwrap(state.pendingConfirmation?.prompt)
    XCTAssertEqual(recorder.validDeleteCount, 1)
    XCTAssertEqual(state.failureMessage, "SSH profile operation failed.")

    try await state.confirmPendingAsync(context: .init()) {
      try await dispatcher.dispatchAsync($0, context: $1, confirmation: $2)
    }
    XCTAssertEqual(recorder.validDeleteCount, 2)
    XCTAssertEqual(state.failedRequest, request)
    let replayResult2 = try await dispatcher.dispatchAsync(
      request, context: .init(), confirmation: .confirmed(secondPrompt.id)
    )
    .failureCode
    XCTAssertEqual(
      replayResult2,
      "ssh_invalid_profile_confirmation"
    )
    XCTAssertEqual(recorder.validDeleteCount, 2)

    state.dismissFailure()
    XCTAssertNil(state.failureMessage)
    XCTAssertNil(state.failedRequest)
  }

  func testConfirmedInvalidDeleteFailureRequiresFreshConfirmationBeforeRetryingStorage()
    async throws
  {
    let profileID = UUID()
    let token = try SSHInvalidProfileDeletionToken(encodedValue: "AQID")
    let recorder = try SSHProfilesFailedConfirmedMutationRecorder(
      invalidProfileID: profileID,
      token: token
    )
    let dispatcher = try Self.failedConfirmedMutationDispatcher(recorder: recorder)
    let request = SSHProfilesPanelActionRequests.deleteInvalid(profileID: profileID, token: token)
    let state = SSHProfilesPanelState()

    try await state.dispatchAsync(request, context: .init()) {
      try await dispatcher.dispatchAsync($0, context: $1, confirmation: $2)
    }
    let firstPrompt = try XCTUnwrap(state.pendingConfirmation?.prompt)
    try await state.confirmPendingAsync(context: .init()) {
      try await dispatcher.dispatchAsync($0, context: $1, confirmation: $2)
    }

    XCTAssertEqual(recorder.invalidDeleteCount, 1)
    XCTAssertEqual(state.failedRequest, request)
    let replayResult1 = try await dispatcher.dispatchAsync(
      request, context: .init(), confirmation: .confirmed(firstPrompt.id)
    )
    .failureCode
    XCTAssertEqual(
      replayResult1,
      "ssh_invalid_profile_confirmation"
    )
    XCTAssertEqual(recorder.invalidDeleteCount, 1)

    try await state.retryFailureAsync(context: .init()) {
      try await dispatcher.dispatchAsync($0, context: $1, confirmation: $2)
    }
    let secondPrompt = try XCTUnwrap(state.pendingConfirmation?.prompt)
    XCTAssertEqual(recorder.invalidDeleteCount, 1)

    try await state.confirmPendingAsync(context: .init()) {
      try await dispatcher.dispatchAsync($0, context: $1, confirmation: $2)
    }
    XCTAssertEqual(recorder.invalidDeleteCount, 2)
    XCTAssertEqual(state.failedRequest, request)
    let replayResult2 = try await dispatcher.dispatchAsync(
      request, context: .init(), confirmation: .confirmed(secondPrompt.id)
    )
    .failureCode
    XCTAssertEqual(
      replayResult2,
      "ssh_invalid_profile_confirmation"
    )
    XCTAssertEqual(recorder.invalidDeleteCount, 2)

    state.dismissFailure()
    XCTAssertNil(state.failureMessage)
    XCTAssertNil(state.failedRequest)
  }

  func testConfirmedCommandDuplicateFailureRequiresFreshConfirmationBeforeRetryingStorage()
    async throws
  {
    let profile = try SSHProfile(
      displayName: "Command duplicate failure",
      address: "duplicate.example.com",
      supportedOptions: try SSHProfileOptions(
        permitLocalCommand: .yes,
        localCommand: "echo ready"
      ),
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
    let recorder = SSHProfilesFailedConfirmedMutationRecorder(profile: profile)
    let dispatcher = try Self.failedConfirmedMutationDispatcher(recorder: recorder)
    let request = SSHProfilesPanelActionRequests.duplicate(profile)
    let state = SSHProfilesPanelState()

    try await state.dispatchAsync(request, context: .init()) {
      try await dispatcher.dispatchAsync($0, context: $1, confirmation: $2)
    }
    let firstPrompt = try XCTUnwrap(state.pendingConfirmation?.prompt)
    try await state.confirmPendingAsync(context: .init()) {
      try await dispatcher.dispatchAsync($0, context: $1, confirmation: $2)
    }

    XCTAssertEqual(recorder.duplicateCount, 1)
    XCTAssertEqual(state.failedRequest, request)
    let replayResult1 = try await dispatcher.dispatchAsync(
      request, context: .init(), confirmation: .confirmed(firstPrompt.id)
    )
    .failureCode
    XCTAssertEqual(
      replayResult1,
      "ssh_invalid_profile_confirmation"
    )
    XCTAssertEqual(recorder.duplicateCount, 1)

    try await state.retryFailureAsync(context: .init()) {
      try await dispatcher.dispatchAsync($0, context: $1, confirmation: $2)
    }
    let secondPrompt = try XCTUnwrap(state.pendingConfirmation?.prompt)
    XCTAssertEqual(recorder.duplicateCount, 1)

    try await state.confirmPendingAsync(context: .init()) {
      try await dispatcher.dispatchAsync($0, context: $1, confirmation: $2)
    }
    XCTAssertEqual(recorder.duplicateCount, 2)
    XCTAssertEqual(state.failedRequest, request)
    let replayResult2 = try await dispatcher.dispatchAsync(
      request, context: .init(), confirmation: .confirmed(secondPrompt.id)
    )
    .failureCode
    XCTAssertEqual(
      replayResult2,
      "ssh_invalid_profile_confirmation"
    )
    XCTAssertEqual(recorder.duplicateCount, 2)

    state.dismissFailure()
    XCTAssertNil(state.failureMessage)
    XCTAssertNil(state.failedRequest)
  }

  private static func failedConfirmedMutationDispatcher(
    recorder: SSHProfilesFailedConfirmedMutationRecorder
  ) throws -> ActionDispatcher {
    let profileActions = SSHProfileActionHandlers(
      readProfile: recorder.readProfile,
      readRecoveryIntent: { _ in .unavailable },
      readInvalidDeletionToken: recorder.readInvalidDeletionToken,
      createProfile: { _ in .unavailable },
      updateProfile: { _, _, _ in .unavailable },
      recoverProfile: { _, _, _ in .unavailable },
      duplicateProfile: recorder.duplicate,
      deleteProfile: recorder.deleteValid,
      deleteInvalidProfile: recorder.deleteInvalid,
      setFavorite: { _, _, _ in .unavailable },
      refresh: { .succeeded },
      present: { _ in .succeeded }
    )
    return ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        sshActions: SSHActionHandlers(
          profileActions: profileActions
        )
      )
    )
  }
}

private final class SSHProfilesFailedConfirmedMutationRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private let readResult: SSHProfileReadResult
  private let invalidDeletionIntent: SSHInvalidProfileDeletionIntent?
  private var validDeletes = 0
  private var invalidDeletes = 0
  private var duplicates = 0

  init(profile: SSHProfile) {
    readResult = .valid(profile)
    invalidDeletionIntent = nil
  }

  init(invalidProfileID: UUID, token: SSHInvalidProfileDeletionToken) throws {
    readResult = .invalid(
      try SSHProfileInvalidResult(profileID: invalidProfileID, reasonCodes: [.emptyAddress])
    )
    invalidDeletionIntent = SSHInvalidProfileDeletionIntent(
      profileID: invalidProfileID,
      token: token
    )
  }

  var validDeleteCount: Int { lock.withLock { validDeletes } }
  var invalidDeleteCount: Int { lock.withLock { invalidDeletes } }
  var duplicateCount: Int { lock.withLock { duplicates } }

  func readProfile(_ profileID: UUID) -> SSHProfileReadResult? {
    switch readResult {
    case .valid(let profile): profile.id == profileID ? readResult : nil
    case .invalid(let invalid): invalid.profileID == profileID ? readResult : nil
    }
  }

  func readInvalidDeletionToken(
    _ profileID: UUID
  ) -> SSHProfileMutationOutcome<SSHInvalidProfileDeletionIntent> {
    guard let invalidDeletionIntent, invalidDeletionIntent.profileID == profileID else {
      return .unavailable
    }
    return .succeeded(invalidDeletionIntent)
  }

  func duplicate(
    _ profileID: UUID,
    _ revision: SSHProfileRevision
  ) -> SSHProfileMutationOutcome<SSHProfile> {
    lock.withLock { duplicates += 1 }
    return .failed(.transactionFailed)
  }

  func deleteValid(
    _ profileID: UUID,
    _ revision: SSHProfileRevision
  ) -> SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> {
    lock.withLock { validDeletes += 1 }
    return .failed(.transactionFailed)
  }

  func deleteInvalid(
    _ profileID: UUID,
    _ token: SSHInvalidProfileDeletionToken
  ) -> SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> {
    lock.withLock { invalidDeletes += 1 }
    return .failed(.transactionFailed)
  }
}

extension ActionDispatchResult {
  fileprivate var failureCode: String? {
    guard case .failed(let failure) = self else { return nil }
    return failure.diagnostic.diagnosticCode
  }
}
