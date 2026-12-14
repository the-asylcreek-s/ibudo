import CryptoKit
import Foundation
import IbudoCore
import os
import Testing

@testable import IbudoServices

struct ServerSSHProfileExchangeTests {
  @Test(arguments: ["ssh.files.request", "ssh.profiles.create"])
  func rejectedBusyBeginWaitsForCapacityWithoutReplayingSubmit(_ method: String) async throws {
    let transport = ProfileExchangeStub(result: "accepted", busyBegins: 2)
    var exchange = makeExchange(transport)
    let clock = OSAllocatedUnfairLock<ContinuousClock.Instant>(initialState: ContinuousClock.now)
    exchange.now = { clock.withLock { $0 } }
    exchange.sleep = { duration in clock.withLock { $0 = $0.advanced(by: duration) } }
    let result = try await exchange.execute(
      method: method, payload: ExchangeValue(value: "request"), returning: ExchangeValue.self)
    #expect(result.value.value == "accepted")
    #expect(await transport.requestCounts["ssh.exchange.begin"] == 3)
    #expect(await transport.requestCounts["ssh.exchange.submit"] == 1)
    #expect(await transport.activeReceiptCount == 0)
  }

  @Test
  func persistentBusyBeginStopsWithoutSubmitting() async throws {
    let transport = ProfileExchangeStub(result: "", busyBegins: 10_000)
    var exchange = makeExchange(transport)
    let clock = OSAllocatedUnfairLock<ContinuousClock.Instant>(initialState: ContinuousClock.now)
    exchange.busyRetryTimeout = .milliseconds(40)
    exchange.busyRetryDelay = .milliseconds(10)
    exchange.now = { clock.withLock { $0 } }
    exchange.sleep = { duration in clock.withLock { $0 = $0.advanced(by: duration) } }
    do {
      _ = try await exchange.submit(
        method: "ssh.profiles.create", payload: ExchangeValue(value: "request"))
      Issue.record("Expected busy error")
    } catch let ServerServiceError.remote(code, _) {
      #expect(code == "busy")
    }
    let attempts = await transport.requestCounts["ssh.exchange.begin", default: 0]
    #expect(attempts > 1 && attempts <= 41)
    #expect(await transport.requestCounts["ssh.exchange.submit"] == nil)
    #expect(await transport.activeReceiptCount == 0)
  }

  @Test
  func cancelledCapacityWaitDoesNotAllocateOrSubmit() async throws {
    let transport = ProfileExchangeStub(result: "", busyBegins: 10_000)
    let exchange = makeExchange(transport)
    let task = Task {
      try await exchange.submit(
        method: "ssh.profiles.create", payload: ExchangeValue(value: "request"))
    }
    await transport.waitForBegin()
    task.cancel()
    do {
      _ = try await task.value
      Issue.record("Expected cancellation")
    } catch is CancellationError {}
    #expect(await transport.requestCounts["ssh.exchange.begin"] == 1)
    #expect(await transport.requestCounts["ssh.exchange.submit"] == nil)
    #expect(await transport.activeReceiptCount == 0)
  }

  @Test
  func uncertainBeginIsNeverRetried() async throws {
    let transport = ProfileExchangeStub(result: "", failBegin: true)
    do {
      _ = try await makeExchange(transport).submit(
        method: "ssh.profiles.create", payload: ExchangeValue(value: "request"))
      Issue.record("Expected disconnected error")
    } catch ServerServiceError.disconnected {}
    #expect(await transport.requestCounts["ssh.exchange.begin"] == 1)
    #expect(await transport.requestCounts["ssh.exchange.submit"] == nil)
  }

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

  @Test
  func cancellationAfterAcceptedBeginReleasesStagingReceipt() async throws {
    let transport = ProfileExchangeStub(result: "", pauseBegin: true)
    let exchange = makeExchange(transport)
    let task = Task { try await exchange.profiles() }
    await transport.waitForBegin()
    task.cancel()
    await transport.finishBegin()
    do {
      _ = try await task.value
      Issue.record("Expected cancellation")
    } catch is CancellationError {}
    #expect(await transport.requestCounts["ssh.exchange.release"] == 1)
    #expect(await transport.requestCounts["ssh.exchange.append"] == nil)
    #expect(await transport.requestCounts["ssh.exchange.submit"] == nil)
    #expect(await transport.beginTaskWasCancelled == false)
  }

  @Test(arguments: [
    "ssh.profiles.read", "ssh.profiles.recovery", "ssh.profiles.invalidDeletionToken",
    "ssh.files.request",
  ])
  func failedReadResultReleasesReceipt(_ method: String) async throws {
    let transport = ProfileExchangeStub(result: "read", failPage: true)
    let exchange = makeExchange(transport)
    do {
      _ = try await exchange.execute(
        method: method, payload: ExchangeValue(value: "request"), returning: ExchangeValue.self)
      Issue.record("Expected disconnected result")
    } catch ServerServiceError.disconnected {}
    #expect(await transport.requestCounts["ssh.exchange.release"] == 1)
  }

  @Test(arguments: [
    "ssh.profiles.list", "ssh.profiles.read", "ssh.profiles.recovery",
    "ssh.profiles.invalidDeletionToken", "ssh.import.preview", "ssh.files.request",
  ])
  func repeatedCancelledReadsReleaseSlotsBeforeExpiry(_ method: String) async throws {
    let transport = ProfileExchangeStub(result: "read", runningOnSubmit: true)
    let exchange = makeExchange(transport)
    for count in 1...10 {
      let task = Task {
        if method == "ssh.profiles.list" {
          _ = try await exchange.profiles()
        } else {
          _ = try await exchange.execute(
            method: method, payload: ExchangeValue(value: "request"), returning: ExchangeValue.self)
        }
      }
      await transport.waitForRunningStatus()
      task.cancel()
      do {
        try await task.value
        Issue.record("Expected cancellation")
      } catch is CancellationError {
      } catch {
        Issue.record("Read cancellation retained an unconfirmed receipt: \(error)")
      }
      await transport.finishOperation()
      try #require(await transport.waitForRelease(count: count))
      #expect(await transport.activeReceiptCount == 0)
    }
    #expect(await transport.requestCounts["ssh.exchange.submit"] == 10)
    #expect(await transport.releasedWhileRunning == false)
  }

  @Test(arguments: [
    "ssh.profiles.create", "ssh.import.commit",
  ])
  func acceptedCancellationRetainsNonReadReceiptWithoutReplay(_ method: String) async throws {
    let transport = ProfileExchangeStub(result: "accepted", runningOnSubmit: true)
    let exchange = makeExchange(transport)
    let task = Task {
      try await exchange.submit(
        method: method, payload: ExchangeValue(value: "request"),
        beforeSubmit: { id in #expect(id == transport.id) })
    }
    await transport.waitForRunningStatus()
    task.cancel()
    do {
      _ = try await task.value
      Issue.record("Expected unconfirmed operation")
    } catch let ServerSSHExchangeError.unconfirmed(id) {
      #expect(id == transport.id)
      await transport.finishOperation()
      #expect(await transport.requestCounts["ssh.exchange.release"] == nil)
      let receipt = try await exchange.receipt(id: id)
      let result = try await exchange.result(receipt, returning: ExchangeValue.self)
      #expect(result.value.value == "accepted")
      #expect(await transport.requestCounts["ssh.exchange.submit"] == 1)
      #expect(await transport.requestCounts["ssh.exchange.release"] == 1)
    }
  }

  private func makeExchange(_ transport: ProfileExchangeStub) -> SSHProfileExchange {
    SSHProfileExchange(
      client: ServerServiceClient(transport: transport),
      identity: ServerIdentity(serverID: "owner", epoch: "epoch"))
  }

}

struct ServerGitHubServiceExchangeTests {
  @Test
  func createStagesAnOversizedFormWithTheOriginalOperationID() async throws {
    let transport = ProfileExchangeStub(result: """
      {"operationID":"large-create","kind":"create","phase":"admitted","revision":1,
       "running":true,"published":false,"cleanupCompleted":0}
      """, rawResult: true)
    let client = ServerServiceClient(transport: transport)
    let handshake = try await client.handshake()
    let owner = ServerGitHubService(
      client: try client.pinLocalOwner(handshake), handshake: handshake,
      binding: .init(identity: handshake.cursor.identity, repository: .init(root: "/repo", token: "binding")),
      rebind: { _ in throw ServerServiceError.staleIdentity })
    let body = String(repeating: "line / λ\n", count: 10_000)
    let status = try await owner.begin(.create(.init(
      baseRef: "refs/heads/main", headRepository: "owner/repo",
      headRemote: "origin", head: .init(fullRef: "refs/heads/topic", objectID: String(repeating: "a", count: 40)),
      localRef: "refs/heads/topic", title: "Large form", body: body, draft: false,
      metadata: .empty, publish: .init(plan: .publish, expectedRemoteHead: nil))), repository: GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo"),
      operationID: "large-create")
    #expect(status.operationID == "large-create")
    #expect(await transport.requestCounts["github.mutation.begin"] == nil)
    #expect(await transport.requestCounts["ssh.exchange.submit"] == 1)
    #expect(await transport.requestCounts["ssh.exchange.release"] == 1)
    #expect(await transport.stagedMethod == "github.mutation.begin")
    let payload = try #require(JSONSerialization.jsonObject(with: await transport.input) as? [String: Any])
    #expect(payload["operationID"] as? String == "large-create")
    let create = try #require(payload["create"] as? [String: Any])
    #expect(create["baseRef"] as? String == "refs/heads/main")
    #expect(create["body"] as? String == body)
  }
}

private struct ExchangeValue: Codable, Sendable { let value: String }

private actor ProfileExchangeStub: ServerServiceTransport {
  nonisolated let id = UUID().uuidString
  private let result: String
  private let rawResult: Bool
  private(set) var stagedMethod: String?
  private let terminalError: Bool
  private var failPage: Bool
  private let pauseAppend: Bool
  private let pauseBegin: Bool
  private let runningOnSubmit: Bool
  private var busyBegins: Int
  private let failBegin: Bool
  private var beginAccepted = false
  private var beginReply: CheckedContinuation<Void, Never>?
  private var beginWaiters: [CheckedContinuation<Void, Never>] = []
  private var runningStatusStarted = false
  private var runningStatusWaiters: [CheckedContinuation<Void, Never>] = []
  private(set) var beginTaskWasCancelled = false
  private(set) var activeReceiptCount = 0
  private(set) var releasedWhileRunning = false
  private var appendStarted = false
  private var appendWaiters: [CheckedContinuation<Void, Never>] = []
  private var output = Data()
  private var expectedSize = 0
  private var expectedDigest = ""
  private var state = "staging"
  private(set) var input = Data()
  private(set) var requestCounts: [String: Int] = [:]

  init(
    result: String, terminalError: Bool = false, failPage: Bool = false, pauseAppend: Bool = false,
    pauseBegin: Bool = false, runningOnSubmit: Bool = false,
    busyBegins: Int = 0, failBegin: Bool = false, rawResult: Bool = false
  ) {
    self.result = result
    self.rawResult = rawResult
    self.terminalError = terminalError
    self.failPage = failPage
    self.pauseAppend = pauseAppend
    self.pauseBegin = pauseBegin
    self.runningOnSubmit = runningOnSubmit
    self.busyBegins = busyBegins
    self.failBegin = failBegin
  }

  func allowPages() { failPage = false }
  func waitForBegin() async {
    if beginAccepted { return }
    await withCheckedContinuation { beginWaiters.append($0) }
  }
  func finishBegin() {
    beginReply?.resume()
    beginReply = nil
  }
  func waitForRunningStatus() async {
    if runningStatusStarted { return }
    await withCheckedContinuation { runningStatusWaiters.append($0) }
  }
  func finishOperation() {
    state = "completed"
    runningStatusStarted = false
  }
  func waitForRelease(count: Int) async throws -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
    while requestCounts["ssh.exchange.release", default: 0] < count {
      guard ContinuousClock.now < deadline else { return false }
      try await Task.sleep(for: .milliseconds(10))
    }
    return true
  }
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
    case "server.info":
      reply = [
        "hostname": "test", "home": "/home", "os": "darwin",
        "directOwnerGUI": true, "serverOwnedStorage": true,
        "methods": [
          "github.mutation.begin", "github.mutation.progress", "github.mutation.complete",
          "github.mutation.listUnfinished", "github.mutation.recover",
        ],
      ]
    case "ssh.exchange.begin":
      stagedMethod = payload["method"] as? String
      if failBegin { throw ServerServiceError.disconnected }
      if busyBegins > 0 {
        busyBegins -= 1
        beginAccepted = true
        for waiter in beginWaiters { waiter.resume() }
        beginWaiters.removeAll()
        throw ServerServiceError.remote(code: "busy", message: "Exchange slots are full")
      }
      guard activeReceiptCount < 8 else {
        throw ServerServiceError.remote(code: "busy", message: "Exchange slots are full")
      }
      activeReceiptCount += 1
      input = Data()
      output = Data()
      state = "staging"
      runningStatusStarted = false
      expectedSize = try #require(payload["size"] as? Int)
      expectedDigest = try #require(payload["digest"] as? String)
      if pauseBegin {
        beginAccepted = true
        for waiter in beginWaiters { waiter.resume() }
        beginWaiters.removeAll()
        await withCheckedContinuation { beginReply = $0 }
        beginTaskWasCancelled = Task.isCancelled
      }
      reply = receipt()
    case "ssh.exchange.append":
      #expect(payload["offset"] as? Int == input.count)
      let encoded = try #require(payload["data"] as? String)
      let data = try #require(Data(base64Encoded: encoded))
      #expect(data.count <= 32 * 1_024)
      input.append(data)
      appendStarted = true
      for waiter in appendWaiters { waiter.resume() }
      appendWaiters.removeAll()
      if pauseAppend { try await Task.sleep(for: .seconds(10)) }
      reply = receipt()
    case "ssh.exchange.submit":
      #expect(input.count == expectedSize)
      #expect(
        SHA256.hash(data: input).map { String(format: "%02x", $0) }.joined() == expectedDigest)
      output = rawResult ? Data(result.utf8) : try JSONEncoder().encode(ExchangeValue(value: result))
      state = runningOnSubmit ? "running" : "completed"
      throw ServerServiceError.disconnected
    case "ssh.exchange.status":
      if state == "running" {
        runningStatusStarted = true
        for waiter in runningStatusWaiters { waiter.resume() }
        runningStatusWaiters.removeAll()
      }
      reply = receipt()
    case "ssh.exchange.release":
      if state == "running" {
        releasedWhileRunning = true
        throw ServerServiceError.remote(code: "invalid_request", message: "Operation is running")
      }
      activeReceiptCount -= 1
      reply = receipt()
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
      "pageLimit": 262_144,
    ]
    if terminalError && state == "completed" { value["error"] = "storage_bootstrap_required" }
    return value
  }
}
