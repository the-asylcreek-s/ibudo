import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

struct ServerSSHServiceTests {
  @Test
  func nativeProfileRetryResolvesOriginalReceiptAndRejectsDifferentWrite() async throws {
    let transport = SSHServiceStub()
    let backend = ServerSSHProfileActionBackend(
      service: ServerSSHService(client: ServerServiceClient(transport: transport)))
    let operation = ServerSSHProfileActionBackend.Operation.create(
      try SSHProfileEditableDraft(displayName: "Fixture", address: "host"))
    for attempt in [
      operation, .create(try SSHProfileEditableDraft(displayName: "Other", address: "host")),
      operation,
    ] {
      do {
        _ = try await backend.mutate(attempt)
        Issue.record("Expected unresolved receipt")
      } catch {
        guard case ServerServiceError.remote(let code, _) = error else { throw error }
        #expect(code == "ssh_operation_unconfirmed")
      }
    }
    #expect(await transport.mutations.count == 1)
    await transport.resolveCreate()
    #expect(try await backend.mutate(operation).outcome == .unavailable)
    #expect(await transport.mutations.count == 1)
  }

  @Test(arguments: [false, true])
  func pendingNativeProfileWriteIsGivenUpOnceItsReceiptIsGone(expired: Bool) async throws {
    let transport = SSHServiceStub()
    let backend = ServerSSHProfileActionBackend(
      service: ServerSSHService(client: ServerServiceClient(transport: transport)))
    let operation = ServerSSHProfileActionBackend.Operation.create(
      try SSHProfileEditableDraft(displayName: "Fixture", address: "host"))
    _ = try? await backend.mutate(operation)
    if expired { await transport.expireReceipt() } else { await transport.replaceEpoch() }
    // The retry that finds the receipt gone must not send the write again; the
    // one after it is a new decision by the user.
    for (code, writes) in [("ssh_operation_outcome_lost", 1), ("ssh_operation_unconfirmed", 2)] {
      do {
        _ = try await backend.mutate(operation)
        Issue.record("Expected an unresolved write")
      } catch {
        guard case ServerServiceError.remote(let actual, _) = error else { throw error }
        #expect(actual == code)
      }
      #expect(await transport.mutations.count == writes)
    }
  }

  @Test
  func lostCreateReplyDoesNotReplayAndDraftHasNoOwnerMetadata() async throws {
    let transport = SSHServiceStub()
    let service = ServerSSHService(client: ServerServiceClient(transport: transport))
    do {
      _ = try await service.create(SSHProfileEditableDraft(displayName: "Fixture", address: "host"))
      Issue.record("Expected lost response")
    } catch let ServerSSHExchangeError.unconfirmed(operationID) {
      #expect(UUID(uuidString: operationID) != nil)
    }
    let requests = await transport.mutations
    #expect(requests.count == 1)
    let request = try #require(JSONSerialization.jsonObject(with: requests[0]) as? [String: Any])
    let payload = try #require(request["payload"] as? [String: Any])
    let draft = try #require(payload["draft"] as? [String: Any])
    #expect(draft["credentialLinks"] == nil)
    #expect(draft["sourceProvenance"] == nil)
    #expect(draft["profileRevision"] == nil)
    #expect(draft["environment"] == nil)
  }

  @Test
  func profilesPreserveInvalidRowsAndServerOwnership() async throws {
    let transport = SSHServiceStub()
    let service = ServerSSHService(client: ServerServiceClient(transport: transport))
    let result = try await service.profiles()
    #expect(result.cursor.identity.serverID == "owner")
    guard case .invalid(let invalid) = try #require(result.value.first) else {
      Issue.record("Expected invalid profile result")
      return
    }
    #expect(invalid.reasonCodes == [.invalidRevision])
    await transport.replaceServer()
    do {
      _ = try await service.profiles()
      Issue.record("Expected owner replacement refusal")
    } catch { #expect(error as? ServerServiceError == .staleIdentity) }
  }

  @Test
  func concurrentInitialHandshakesCannotReplacePinnedOwner() async throws {
    let transport = ConcurrentSSHHandshakeStub()
    let service = ServerSSHService(client: ServerServiceClient(transport: transport))
    let first = Task { try await service.identity() }
    await transport.waitForRequests(1)
    let second = Task { try await service.identity() }
    await transport.waitForRequests(2)
    try await transport.release(0, owner: "first-owner")
    #expect(try await first.value.serverID == "first-owner")
    try await transport.release(1, owner: "replacement")
    do {
      _ = try await second.value
      Issue.record("Concurrent handshake replaced the pinned owner")
    } catch { #expect(error as? ServerServiceError == .staleIdentity) }
  }

  @Test
  func protectedLinkedDeletionReportsLocalAuthenticationRequired() async throws {
    let service = ServerSSHService(client: ServerServiceClient(transport: SSHServiceStub()))
    let result = try await service.delete(id: UUID(), revision: SSHProfileRevision(2))
    #expect(result.outcome == .localAuthenticationRequired)
    #expect(result.profile == nil)
  }
}

private actor SSHServiceStub: ServerServiceTransport {
  private var owner = "owner"
  private var epoch = "epoch"
  private var resolvedCreate = false
  private var expired = false
  private(set) var mutations: [Data] = []
  private var operationID = UUID().uuidString
  private var operation = ""
  private var input = Data()
  private var output = Data()
  private var state = "staging"

  func replaceServer() { owner = "replacement" }
  func replaceEpoch() { epoch = "replacement-epoch" }
  func expireReceipt() { expired = true }
  func resolveCreate() {
    resolvedCreate = true
    state = "completed"
    output = Data("{\"outcome\":\"unavailable\"}".utf8)
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    #expect(request.count <= 64 * 1_024)
    let envelope = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try #require(envelope["service"] as? [String: Any])
    let method = try #require(service["method"] as? String)
    let id = try #require(service["id"] as? String)
    let payload = try #require(service["payload"] as? [String: Any])
    var result: [String: Any]
    switch method {
    case "server.info":
      result = ["hostname": "owner", "home": "/owner", "os": "darwin", "methods": []]
    case "ssh.profiles.list":
      result = [
        "profiles": [["invalid": ["_0": ["reasonCodes": ["invalid_revision"]]]]]
      ]
    case "ssh.exchange.begin":
      operation = try #require(payload["method"] as? String)
      input = Data()
      state = "staging"
      result = receipt()
    case "ssh.exchange.append":
      let encoded = try #require(payload["data"] as? String)
      input.append(try #require(Data(base64Encoded: encoded)))
      result = receipt()
    case "ssh.exchange.submit":
      state = "running"
      if operation == "ssh.profiles.create" {
        mutations.append(
          try JSONSerialization.data(withJSONObject: [
            "method": operation, "payload": JSONSerialization.jsonObject(with: input),
          ]))
        throw ServerServiceError.disconnected
      }
      if operation == "ssh.profiles.list" {
        output = try JSONSerialization.data(withJSONObject: [
          "invalid": ["_0": ["reasonCodes": ["invalid_revision"]]]
        ])
        output.append(10)
      } else {
        output = try JSONSerialization.data(withJSONObject: [
          "outcome": "local_authentication_required"
        ])
      }
      state = "completed"
      result = receipt()
    case "ssh.exchange.status":
      if expired {
        expired = false
        return try JSONSerialization.data(withJSONObject: [
          "type": "service",
          "service": [
            "version": 1, "id": id, "identity": ["serverID": owner, "epoch": epoch],
            "revision": 1, "error": ["code": "missing_operation", "message": "Missing"],
          ],
        ])
      }
      guard resolvedCreate else { throw ServerServiceError.disconnected }
      result = receipt()
    case "ssh.exchange.page":
      let offset = try #require(payload["offset"] as? Int)
      result = [
        "id": operationID, "offset": offset, "size": output.count,
        "data": output.subdata(in: offset..<min(offset + 32 * 1_024, output.count))
          .base64EncodedString(),
      ]
    case "ssh.exchange.release": result = receipt()
    default: throw ServerServiceError.unsupported
    }
    return try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "version": 1, "id": id, "identity": ["serverID": owner, "epoch": epoch],
        "revision": 1, "result": result,
      ],
    ])
  }

  private func receipt() -> [String: Any] {
    [
      "id": operationID, "state": state, "received": input.count, "size": output.count,
      "revision": 1, "pageLimit": 262_144,
    ]
  }
}

private actor ConcurrentSSHHandshakeStub: ServerServiceTransport {
  private var pending: [(String, CheckedContinuation<Data, any Error>)] = []
  private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

  func waitForRequests(_ count: Int) async {
    if pending.count >= count { return }
    await withCheckedContinuation { waiters.append((count, $0)) }
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try #require(envelope["service"] as? [String: Any])
    let id = try #require(service["id"] as? String)
    return try await withCheckedThrowingContinuation { continuation in
      pending.append((id, continuation))
      for (count, waiter) in waiters where pending.count >= count { waiter.resume() }
      waiters.removeAll { pending.count >= $0.0 }
    }
  }

  func release(_ index: Int, owner: String) throws {
    let (id, continuation) = pending[index]
    let result: [String: Any] = [
      "hostname": owner, "home": "/owner", "os": "darwin", "methods": [],
    ]
    let data = try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "version": 1, "id": id, "identity": ["serverID": owner, "epoch": "epoch"],
        "revision": 1, "result": result,
      ],
    ])
    continuation.resume(returning: data)
  }
}
