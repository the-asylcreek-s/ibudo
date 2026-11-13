import Foundation
import IbudoCore
import Testing

@testable import IbudoCommands

@MainActor
struct SSHProfileAsyncActionSwiftPMTests {
  @Test(arguments: [false, true])
  func retryResolvesAcceptedReceiptBeforeChangedOrDeletedProfileRead(delete: Bool) async throws {
    let profile = try SSHProfile(
      displayName: "Fixture", address: "host", createdAt: Date(), updatedAt: Date())
    let fixture = try ProfileMutationReceiptFixture(profile: profile)
    let handlers = SSHProfileActionHandlers(
      resumePendingMutation: { await fixture.resume($0) },
      readProfile: { _ in await fixture.read() },
      readRecoveryIntent: { _ in .unavailable },
      readInvalidDeletionToken: { _ in .unavailable },
      createProfile: { _ in .unavailable },
      updateProfile: { _, _, _ in try await fixture.write() },
      recoverProfile: { _, _, _ in .unavailable },
      duplicateProfile: { _, _ in .unavailable },
      deleteProfile: { _, _ in try await fixture.delete() },
      deleteInvalidProfile: { _, _ in .unavailable },
      setFavorite: { _, _, _ in .unavailable },
      refresh: { .succeeded }, present: { _ in .succeeded })
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(sshActions: SSHActionHandlers(profileActions: handlers))
    )
    let draft = try SSHProfileEditableDraft(displayName: "Changed", address: "host")
    var payload: [String: ActionPayload] = [
      "profile_id": .string(profile.id.uuidString), "expected_revision": .string("1"),
    ]
    if !delete { payload["draft"] = .string(try SSHProfileActionDraftPayload.encode(draft)) }
    let request = ActionRequest(
      id: delete ? "ssh.delete_profile" : "ssh.update_profile", payload: payload)
    var result = try await dispatcher.dispatchAsync(request, context: .init())
    if case .requiresConfirmation(let prompt) = result {
      result = try await dispatcher.dispatchAsync(
        request, context: .init(), confirmation: .confirmed(prompt.id))
    }
    guard case .failed(let failure) = result else {
      Issue.record("Expected lost write result")
      return
    }
    #expect(failure.diagnostic.recovery == RecoveryKind.retryable)
    #expect(await fixture.writes == 1)
    let reads = await fixture.reads
    let resumed = try await dispatcher.dispatchAsync(request, context: .init())
    guard case .succeeded = resumed else {
      Issue.record("Receipt was hidden behind current-state preflight")
      return
    }
    #expect(await fixture.writes == 1)
    #expect(await fixture.reads == reads)
  }

  @Test(arguments: [false, true])
  func cancelledInvalidEditDoesNotPresentAfterRecoveryOrDeletionTokenRead(deletion: Bool)
    async throws
  {
    let gate = ProfileReadGate()
    let recorder = try ReviewRecorder()
    let profile = try SSHProfile(
      displayName: "Fixture", address: "host", createdAt: Date(), updatedAt: Date())
    let invalid = try SSHProfileInvalidResult(profileID: profile.id, reasonCodes: [.emptyAddress])
    let intent = SSHProfileRecoveryEditorIntent(
      profileID: profile.id, token: try SSHProfileRecoveryToken(encodedValue: "AQID"),
      values: try SSHProfileRecoveryEditorValues(displayName: "Host", address: "host"))
    let handlers = SSHProfileActionHandlers(
      readProfile: { _ in .invalid(invalid) },
      readRecoveryIntent: { _ in
        if deletion { return .unavailable }
        _ = await gate.read(profile)
        return .available(intent)
      },
      readInvalidDeletionToken: { _ in
        _ = await gate.read(profile)
        return .succeeded(
          SSHInvalidProfileDeletionIntent(
            profileID: profile.id, token: try SSHInvalidProfileDeletionToken(encodedValue: "AQID")))
      },
      createProfile: { _ in .unavailable }, updateProfile: { _, _, _ in .unavailable },
      recoverProfile: { _, _, _ in .unavailable }, duplicateProfile: { _, _ in .unavailable },
      deleteProfile: { _, _ in .unavailable }, deleteInvalidProfile: { _, _ in .unavailable },
      setFavorite: { _, _, _ in .unavailable }, refresh: recorder.refresh, present: recorder.present
    )
    let task = Task {
      try await handlers.editProfile(
        ActionRequest(
          id: "ssh.edit_profile", payload: ["profile_id": .string(profile.id.uuidString)]), .init(),
        .none, { $0() })
    }
    await gate.waitUntilReading()
    task.cancel()
    await gate.resume()
    _ = try await task.value
    #expect(recorder.presentations.isEmpty)
  }
  @Test
  func suspendedProfileReadLeavesPresentationResponsiveAndCancellationDoesNotOpenEditor()
    async throws
  {
    let gate = ProfileReadGate()
    let recorder = try ReviewRecorder()
    let profile = try SSHProfile(
      displayName: "Fixture", address: "host", createdAt: Date(), updatedAt: Date())
    let handlers = SSHProfileActionHandlers(
      readProfile: { _ in await gate.read(profile) },
      readRecoveryIntent: { _ in .unavailable },
      readInvalidDeletionToken: { _ in .unavailable },
      createProfile: { _ in .unavailable },
      updateProfile: { _, _, _ in .unavailable },
      recoverProfile: { _, _, _ in .unavailable },
      duplicateProfile: { _, _ in .unavailable },
      deleteProfile: { _, _ in .unavailable },
      deleteInvalidProfile: { _, _ in .unavailable },
      setFavorite: { _, _, _ in .unavailable },
      refresh: recorder.refresh,
      present: recorder.present)
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(sshActions: SSHActionHandlers(profileActions: handlers))
    )
    let edit = Task {
      try await dispatcher.dispatchAsync(
        ActionRequest(
          id: "ssh.edit_profile", payload: ["profile_id": .string(profile.id.uuidString)]),
        context: .init())
    }
    await gate.waitUntilReading()
    guard
      case .succeeded = dispatcher.dispatch(
        ActionRequest(id: "ssh.open_create_profile_modal"), context: .init())
    else {
      Issue.record("Presentation blocked by suspended read")
      return
    }
    #expect(recorder.presentations == [.create])
    edit.cancel()
    await gate.resume()
    _ = try await edit.value
    #expect(recorder.presentations == [.create])
    #expect(recorder.totalMutations == 0)
  }
}

private actor ProfileMutationReceiptFixture {
  private let original: SSHProfile
  private let committed: ServerSSHProfileMutationResult
  private var pending = false
  private(set) var writes = 0
  private(set) var reads = 0

  init(profile: SSHProfile) throws {
    original = profile
    struct Reply: Encodable {
      let outcome = "succeeded"
      let profile: SSHProfile
    }
    committed = try JSONDecoder().decode(
      ServerSSHProfileMutationResult.self, from: JSONEncoder().encode(Reply(profile: profile)))
  }

  func read() -> SSHProfileReadResult? {
    reads += 1
    return pending ? nil : .valid(original)
  }
  func resume(_ request: SSHProfileMutationRequest) -> ServerSSHProfileMutationResult? {
    guard pending else { return nil }
    pending = false
    return committed
  }
  func write() throws -> SSHProfileMutationOutcome<SSHProfile> {
    writes += 1
    pending = true
    throw ServerServiceError.remote(code: "ssh_operation_unconfirmed", message: "lost")
  }
  func delete() throws -> SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> {
    writes += 1
    pending = true
    throw ServerServiceError.remote(code: "ssh_operation_unconfirmed", message: "lost")
  }
}

private actor ProfileReadGate {
  private var reader: CheckedContinuation<Void, Never>?
  private var waiter: CheckedContinuation<Void, Never>?

  func read(_ profile: SSHProfile) async -> SSHProfileReadResult {
    await withCheckedContinuation { continuation in
      reader = continuation
      waiter?.resume()
      waiter = nil
    }
    return .valid(profile)
  }

  func waitUntilReading() async {
    if reader != nil { return }
    await withCheckedContinuation { waiter = $0 }
  }

  func resume() {
    reader?.resume()
    reader = nil
  }
}
