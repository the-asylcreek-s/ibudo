import Foundation
import IbudoCore
import Testing

@testable import IbudoCommands

struct LocalControlActionStateSwiftPMTests {
  @Test
  func confirmationBindsActionPayloadTargetAndFreshness() throws {
    let original = binding()
    let variants = [
      binding(actionID: "workspace.rename"),
      binding(payload: ["workspace_id": .string("other")]),
      binding(target: ["workspace": "workspace:other"]),
      binding(bootID: "other"),
      binding(generation: 2),
    ]
    var confirmations = LocalControlConfirmations()
    for variant in variants {
      let token = confirmations.issue(binding: original, confirmation: .confirmed("prompt"))
      let challenge = try confirmations.take(token).get()
      #expect(challenge.matches(original))
      #expect(!challenge.matches(variant))
      #expect(challenge.confirmation == .confirmed("prompt"))
    }
  }

  @Test
  func confirmationDistinguishesCanonicallyEquivalentPayloadStrings() {
    let original = binding(payload: ["name": .string("é")])
    let variant = binding(payload: ["name": .string("e\u{301}")])
    #expect(original != variant)
  }

  @Test
  func newChallengeSupersedesOutstandingTokenForSameActionAndTarget() throws {
    var confirmations = LocalControlConfirmations()
    let attemptA = confirmations.issue(binding: binding(), confirmation: .confirmed("prompt"))
    let other = confirmations.issue(
      binding: binding(target: ["workspace": "workspace:other"]), confirmation: .none)
    let attemptB = confirmations.issue(
      binding: binding(payload: [:]), confirmation: .confirmed("prompt"))
    #expect(
      throws: LocalControlRequestError(
        code: .invalidConfirmation, diagnosticCode: "confirmation_token_unknown_or_used"
      )
    ) {
      try confirmations.take(attemptA).get()
    }
    _ = try confirmations.take(attemptB).get()
    _ = try confirmations.take(other).get()
  }

  @Test
  func confirmationIsSingleUseAndExpires() throws {
    let now = ContinuousClock.now
    var confirmations = LocalControlConfirmations()
    let token = confirmations.issue(binding: binding(), confirmation: .none, now: now)
    _ = try confirmations.take(token, now: now).get()
    if case .failure(let error) = confirmations.take(token, now: now) {
      #expect(error.diagnosticCode == "confirmation_token_unknown_or_used")
    } else {
      Issue.record("Reused token was accepted")
    }

    let expiring = confirmations.issue(binding: binding(), confirmation: .none, now: now)
    let deadline = now.advanced(by: .seconds(LocalControlConfirmations.ttlSeconds))
    if case .failure(let error) = confirmations.take(expiring, now: deadline) {
      #expect(error.diagnosticCode == "confirmation_token_expired")
    } else {
      Issue.record("Expired token was accepted")
    }
  }

  @Test
  func operationTransitionsAndEvictsOldestCompletedEntry() throws {
    var operations = LocalControlOperations(capacity: 2)
    let firstID = operations.start()
    let first = try #require(firstID)
    let secondID = operations.start()
    let second = try #require(secondID)
    #expect(operations.status(first) == .pending)
    let atCapacity = operations.start()
    #expect(atCapacity == nil)

    let failure = LocalControlErrorDetail(code: .actionUnavailable, detail: "Workspace is busy.")
    operations.finish(second, status: .failed(failure))
    let receipt: [String: LocalControlJSONValue] = [
      "receipt": .object(["action_id": .string("workspace_tab.create")]),
      "created_handles": .object(["workspace_tab": .string("tab:new")]),
      "transfer_id": .string("transfer-1"),
    ]
    operations.finish(first, status: .succeeded(receipt))
    #expect(operations.status(second) == .failed(failure))
    #expect(operations.status(first) == .succeeded(receipt))

    let thirdID = operations.start()
    let third = try #require(thirdID)
    #expect(operations.status(second) == nil)
    #expect(operations.status(first) == .succeeded(receipt))
    #expect(operations.status(third) == .pending)
  }

  @Test
  func decodesConfirmationAndOperationID() throws {
    let id = UUID()
    let run = try request(
      """
      {"kind":"action.run","action_id":"workspace.delete","confirmation_token":"\(id)","background":true}
      """)
    #expect(run.confirmationToken == id)
    #expect(run.runInBackground)
    let status = try request(
      """
      {"kind":"operation.status","operation_id":"\(id)"}
      """)
    #expect(status.intent == .endpoint(.operationStatus))
    #expect(status.operationID == id)
    #expect(throws: LocalControlRequestError.self) {
      try request(#"{"kind":"operation.status"}"#)
    }
  }

  @Test(arguments: ["42", "null", #""not-a-uuid""#, "true", "{}", "[]"])
  func malformedConfirmationTokenUsesInvalidConfirmation(_ rawToken: String) {
    #expect(
      throws: LocalControlRequestError(
        code: .invalidConfirmation, diagnosticCode: "confirmation_token_malformed"
      )
    ) {
      try request(
        """
        {"kind":"action.run","action_id":"workspace.delete","confirmation_token":\(rawToken)}
        """)
    }
  }

  private func request(_ intent: String) throws -> LocalControlRequest {
    try LocalControlRequest.decode(
      from: Data(
        """
        {"protocol":"ibudo-control","schema_version":1,"request_id":"testing",
         "source":{"kind":"helper","tool":"test"},"intent":\(intent)}
        """.utf8))
  }

  private func binding(
    actionID: ActionID = "workspace.delete",
    payload: [String: ActionPayload] = ["workspace_id": .string("test")],
    target: [String: String] = ["workspace": "workspace:test"],
    bootID: String = "boot",
    generation: Int = 1
  ) -> LocalControlConfirmationBinding {
    LocalControlConfirmationBinding(
      request: ActionRequest(id: actionID, payload: payload), target: target,
      appBootID: bootID, generation: generation)
  }
}
