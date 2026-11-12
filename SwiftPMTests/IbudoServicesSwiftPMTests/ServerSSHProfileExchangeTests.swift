import CryptoKit
import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

struct ServerSSHProfileExchangeTests {
  @Test
  func largePayloadAndResultUseBoundedPagesAndResolveLostSubmit() async throws {
    let value = String(repeating: "λ", count: 1_100_000)
    let transport = ProfileExchangeStub(result: value)
    let exchange = SSHProfileExchange(
      client: ServerServiceClient(transport: transport),
      identity: ServerIdentity(serverID: "owner", epoch: "epoch"))
    let draft = ExchangeValue(value: String(repeating: "draft", count: 30_000))
    let result = try await exchange.execute(
      method: "ssh.profiles.read", payload: draft, returning: ExchangeValue.self)
    #expect(result.value.value == value)
    #expect(result.cursor.revision == 7)
    let requests = await transport.requestCounts
    #expect(requests["ssh.exchange.submit"] == 1)
    #expect(requests["ssh.exchange.status"] == 1)
    #expect(try #require(requests["ssh.exchange.append"]) > 1)
    #expect(try #require(requests["ssh.exchange.page"]) > 1)
    #expect(requests["ssh.exchange.release"] == 1)
    #expect(
      try JSONDecoder().decode(ExchangeValue.self, from: await transport.input).value == draft.value
    )
  }
  @Test
  func terminalErrorsReleaseReceipts() async throws {
    let transport = ProfileExchangeStub(result: "", terminalError: true)
    let exchange = makeExchange(transport)
    for _ in 0..<10 {
      do {
        _ = try await exchange.execute(
          method: "ssh.profiles.read", payload: ExchangeValue(value: "request"),
          returning: ExchangeValue.self)
        Issue.record("Expected storage error")
      } catch let ServerServiceError.remote(code, _) {
        #expect(code == "storage_bootstrap_required")
      }
    }
    #expect(await transport.requestCounts["ssh.exchange.release"] == 10)
  }

  @Test
  func lostResultRetainsReceiptAndResumesWithoutSubmit() async throws {
    let transport = ProfileExchangeStub(result: "committed", failPage: true)
    let exchange = makeExchange(transport)
    do {
      _ = try await exchange.execute(
        method: "ssh.profiles.create", payload: ExchangeValue(value: "request"),
        returning: ExchangeValue.self)
      Issue.record("Expected unconfirmed result")
    } catch let ServerSSHExchangeError.unconfirmed(id) {
      #expect(await transport.requestCounts["ssh.exchange.release"] == nil)
      await transport.allowPages()
      let receipt = try await exchange.receipt(id: id)
      let result = try await exchange.result(receipt, returning: ExchangeValue.self)
      #expect(result.value.value == "committed")
      #expect(await transport.requestCounts["ssh.exchange.submit"] == 1)
      #expect(await transport.requestCounts["ssh.exchange.release"] == 1)
    }
  }

  @Test
  func stagingCancellationReleasesOutsideCancelledTask() async throws {
    let transport = ProfileExchangeStub(result: "", pauseAppend: true)
    let exchange = makeExchange(transport)
    let task = Task {
      try await exchange.execute(
        method: "ssh.profiles.create", payload: ExchangeValue(value: "request"),
        returning: ExchangeValue.self)
    }
    await transport.waitForAppend()
    task.cancel()
    do {
      _ = try await task.value
      Issue.record("Expected cancellation")
    } catch is CancellationError {}
    #expect(await transport.requestCounts["ssh.exchange.release"] == 1)
    #expect(await transport.requestCounts["ssh.exchange.submit"] == nil)
  }

  private func makeExchange(_ transport: ProfileExchangeStub) -> SSHProfileExchange {
    SSHProfileExchange(
      client: ServerServiceClient(transport: transport),
      identity: ServerIdentity(serverID: "owner", epoch: "epoch"))
  }

}

private struct ExchangeValue: Codable, Sendable { let value: String }

private actor ProfileExchangeStub: ServerServiceTransport {
  private let id = UUID().uuidString
  private let result: String
  private let terminalError: Bool
  private var failPage: Bool
  private let pauseAppend: Bool
  private var appendStarted = false
  private var appendWaiters: [CheckedContinuation<Void, Never>] = []
  private var output = Data()
  private var expectedSize = 0
  private var expectedDigest = ""
  private var state = "staging"
  private(set) var input = Data()
  private(set) var requestCounts: [String: Int] = [:]

  init(
    result: String, terminalError: Bool = false, failPage: Bool = false, pauseAppend: Bool = false
  ) {
    self.result = result
    self.terminalError = terminalError
    self.failPage = failPage
    self.pauseAppend = pauseAppend
  }

  func allowPages() { failPage = false }
  func waitForAppend() async {
    if appendStarted { return }
    await withCheckedContinuation { appendWaiters.append($0) }
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    try Task.checkCancellation()
    #expect(request.count <= 64 * 1_024)
    let envelope = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try #require(envelope["service"] as? [String: Any])
    let method = try #require(service["method"] as? String)
    let requestID = try #require(service["id"] as? String)
    let payload = try #require(service["payload"] as? [String: Any])
    requestCounts[method, default: 0] += 1
    var reply: [String: Any]
    switch method {
    case "ssh.exchange.begin":
      input = Data()
      output = Data()
      state = "staging"
      expectedSize = try #require(payload["size"] as? Int)
      expectedDigest = try #require(payload["digest"] as? String)
      reply = receipt()
    case "ssh.exchange.append":
      #expect(payload["offset"] as? Int == input.count)
      let encoded = try #require(payload["data"] as? String)
      let data = try #require(Data(base64Encoded: encoded))
      #expect(data.count <= 32 * 1_024)
      input.append(data)
      appendStarted = true
      appendWaiters.forEach { $0.resume() }
      appendWaiters.removeAll()
      if pauseAppend { try await Task.sleep(for: .seconds(10)) }
      reply = receipt()
    case "ssh.exchange.submit":
      #expect(input.count == expectedSize)
      #expect(
        SHA256.hash(data: input).map { String(format: "%02x", $0) }.joined() == expectedDigest)
      output = try JSONEncoder().encode(ExchangeValue(value: result))
      state = "completed"
      throw ServerServiceError.disconnected
    case "ssh.exchange.status", "ssh.exchange.release": reply = receipt()
    case "ssh.exchange.page":
      if failPage { throw ServerServiceError.disconnected }
      let offset = try #require(payload["offset"] as? Int)
      reply = [
        "id": id, "offset": offset, "size": output.count,
        "data": output.subdata(in: offset..<min(offset + 32 * 1_024, output.count))
          .base64EncodedString(),
      ]
    default: throw ServerServiceError.unsupported
    }
    return try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "version": 1, "id": requestID, "identity": ["serverID": "owner", "epoch": "epoch"],
        "revision": 99, "result": reply,
      ],
    ])
  }

  private func receipt() -> [String: Any] {
    var value: [String: Any] = [
      "id": id, "state": state, "received": input.count, "size": output.count, "revision": 7,
    ]
    if terminalError && state == "completed" { value["error"] = "storage_bootstrap_required" }
    return value
  }
}
