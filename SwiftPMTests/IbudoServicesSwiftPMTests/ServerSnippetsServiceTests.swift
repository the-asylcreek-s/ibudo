import CryptoKit
import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

struct ServerSnippetsServiceTests {
  @Test
  func largeRecordsUseBoundedEnvelopesAndCommittedCursor() async throws {
    let body = String(repeating: "line\r\n\0", count: 20_000)
    let transport = ExchangeTransport(body: body)
    let service = ServerSnippetsService(client: ServerServiceClient(transport: transport))
    let created = try await service.create(
      id: SnippetID("arbitrary/id"), draft: SnippetDraft(title: "\u{85} Title \n", body: body))
    #expect(created.value?.body == body)
    #expect(created.value?.title == "Title")
    #expect(created.value?.id == SnippetID("arbitrary/id"))
    #expect(created.cursor.revision == 7)
    let listed = try await service.listSnippets()
    #expect(listed.value.count == 1)
    #expect(listed.value.first?.body == body)
    #expect(listed.cursor.revision == 7)
    #expect(await transport.largestRequest <= 64 * 1_024)
    #expect(await transport.largestResponse <= 2 * 1_024 * 1_024)
    #expect(await transport.appendCount > 1)
    #expect(await transport.pageCount > 1)
  }

  @Test
  func recordTimestampsAcceptWholeSecondAndFractionalAndRejectGarbage() throws {
    func record(created: String, updated: String) throws -> ServerSnippetRecord {
      let json = """
        {"id":"id","title":"t","body":"b","createdAt":"\(created)","updatedAt":"\(updated)"}
        """
      return try JSONDecoder().decode(ServerSnippetRecord.self, from: Data(json.utf8))
    }

    let snippet = try record(created: "2026-11-12T00:00:00Z", updated: "2026-11-12T00:00:00.500Z")
      .snippet()
    #expect(snippet.createdAt == Date(timeIntervalSince1970: 1_794_441_600))
    #expect(snippet.updatedAt == Date(timeIntervalSince1970: 1_794_441_600.5))
    for garbage in ["", "yesterday", "2026-11-12"] {
      #expect(throws: ServerServiceError.invalidResponse) {
        try record(created: "2026-11-12T00:00:00Z", updated: garbage).snippet()
      }
    }
  }

  @Test
  func lostMutationReplyResolvesSameReceiptWithoutReplay() async throws {
    let transport = ExchangeTransport(loseSubmitReply: true)
    let service = ServerSnippetsService(client: ServerServiceClient(transport: transport))
    let result = try await service.create(
      id: "id", draft: SnippetDraft(title: "title", body: "body"))
    #expect(result.value?.body == "body")
    #expect(await transport.submitCount == 1)
    #expect(await transport.statusCount == 1)
  }

  @Test
  func failedResultPreservesOriginalIdentityForRecovery() async throws {
    let transport = ExchangeTransport(failPages: true)
    let service = ServerSnippetsService(client: ServerServiceClient(transport: transport))
    do {
      _ = try await service.create(id: "id", draft: SnippetDraft(title: "title", body: "body"))
      Issue.record("Expected unconfirmed mutation")
    } catch let ServerSnippetMutationError.unconfirmed(operation) {
      #expect(operation.identity == ServerIdentity(serverID: "owner", epoch: "epoch"))
      #expect(await transport.releaseCount == 0)
      await transport.allowPages()
      let result = try await service.mutationResult(operation: operation)
      #expect(try result.value.updatedSnippet()?.body == "body")
      #expect(await transport.submitCount == 1)
    }
  }

  @Test
  func cancellationDuringStagingReleasesWithoutSubmitting() async throws {
    let transport = ExchangeTransport(pauseAppend: true)
    let service = ServerSnippetsService(client: ServerServiceClient(transport: transport))
    let task = Task {
      try await service.create(id: "id", draft: SnippetDraft(title: "title", body: "body"))
    }
    await transport.waitForAppend()
    task.cancel()
    do {
      _ = try await task.value
      Issue.record("Expected cancellation")
    } catch is CancellationError {}
    #expect(await transport.submitCount == 0)
    #expect(await transport.releaseCount == 1)
  }

  @Test
  func cancellationAfterAcceptedBeginReleasesStagingReceipt() async throws {
    let transport = ExchangeTransport(pauseBegin: true)
    let service = ServerSnippetsService(client: ServerServiceClient(transport: transport))
    let task = Task {
      try await service.create(id: "id", draft: SnippetDraft(title: "title", body: "body"))
    }
    await transport.waitForBegin()
    task.cancel()
    await transport.finishBegin()
    do {
      _ = try await task.value
      Issue.record("Expected cancellation")
    } catch is CancellationError {}
    #expect(await transport.releaseCount == 1)
    #expect(await transport.appendCount == 0)
    #expect(await transport.submitCount == 0)
    #expect(await transport.beginTaskWasCancelled == false)
  }

  @Test(arguments: ["list", "read", "create"])
  func cancellationAfterAcceptedSubmitCleansReadsAndPreservesMutations(_ method: String)
    async throws
  {
    let transport = ExchangeTransport(runningOnSubmit: true)
    let service = ServerSnippetsService(client: ServerServiceClient(transport: transport))
    let task = Task {
      switch method {
      case "list": _ = try await service.listSnippets()
      case "read": _ = try await service.snippet(id: "id")
      default:
        _ = try await service.create(id: "id", draft: SnippetDraft(title: "title", body: "body"))
      }
    }
    // The accepted submit and a running status have both returned. The caller
    // is now polling completion rather than staging or fetching result pages.
    await transport.waitForRunningStatus()
    task.cancel()
    do {
      try await task.value
      Issue.record("Expected cancellation or unconfirmed mutation")
    } catch let ServerSnippetMutationError.unconfirmed(operation) {
      #expect(method == "create")
      #expect(operation.identity == ServerIdentity(serverID: "owner", epoch: "epoch"))
    } catch is CancellationError {
      #expect(method != "create")
    }
    await transport.finishOperation()
    if method == "create" {
      #expect(await transport.releaseCount == 0)
    } else {
      await transport.waitForRelease()
      #expect(await transport.releaseCount == 1)
      #expect(await transport.releasedWhileRunning == false)
    }
    #expect(await transport.submitCount == 1)
  }

  @Test
  func epochChangesFailWithoutFallbackOrMutationReplay() async throws {
    let transport = ExchangeTransport(changeEpochOnAppend: true)
    let service = ServerSnippetsService(client: ServerServiceClient(transport: transport))
    do {
      _ = try await service.create(id: "id", draft: SnippetDraft(title: "title", body: "body"))
      Issue.record("Expected stale identity")
    } catch ServerServiceError.staleIdentity {}
    #expect(await transport.submitCount == 0)
  }

  @Test
  func installationChangeDoesNotSilentlyRebind() async throws {
    let transport = ExchangeTransport()
    let service = ServerSnippetsService(client: ServerServiceClient(transport: transport))
    _ = try await service.identity()
    await transport.changeOwner()
    do {
      _ = try await service.listSnippets()
      Issue.record("Expected stale installation")
    } catch ServerServiceError.staleIdentity {}
    #expect(await transport.submitCount == 0)
  }
}

actor ExchangeTransport: ServerServiceTransport {
  private let id = UUID().uuidString
  private var owner = "owner"
  private var epoch = "epoch"
  private var input = Data()
  private var output = Data()
  private var expectedSize = 0
  private var digest = ""
  private var method = ""
  private var state = "staging"
  private let body: String
  private let namespace: String
  private let result: Data?
  private let shortPage: Bool
  private var loseFirstPage: Bool
  private let loseSubmitReply: Bool
  private var failPages: Bool
  private let pauseAppend: Bool
  private let pauseBegin: Bool
  private var beginAccepted = false
  private var beginReply: CheckedContinuation<Void, Never>?
  private var beginWaiters: [CheckedContinuation<Void, Never>] = []
  private(set) var beginTaskWasCancelled = false
  private let changeEpochOnAppend: Bool
  private let runningOnSubmit: Bool
  private var runningStatusWaiters: [CheckedContinuation<Void, Never>] = []
  private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
  private(set) var releasedWhileRunning = false
  private var appendStarted = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private(set) var largestRequest = 0
  private(set) var largestResponse = 0
  private(set) var appendCount = 0
  private(set) var pageCount = 0
  private(set) var submitCount = 0
  private(set) var statusCount = 0
  private(set) var releaseCount = 0

  init(
    body: String = "body", loseSubmitReply: Bool = false, failPages: Bool = false,
    pauseAppend: Bool = false, changeEpochOnAppend: Bool = false, runningOnSubmit: Bool = false,
    pauseBegin: Bool = false, namespace: String = "snippets", result: Data? = nil,
    shortPage: Bool = false, loseFirstPage: Bool = false
  ) {
    self.body = body
    self.namespace = namespace
    self.result = result
    self.shortPage = shortPage
    self.loseFirstPage = loseFirstPage
    self.loseSubmitReply = loseSubmitReply
    self.failPages = failPages
    self.pauseAppend = pauseAppend
    self.pauseBegin = pauseBegin
    self.changeEpochOnAppend = changeEpochOnAppend
    self.runningOnSubmit = runningOnSubmit
  }
  func allowPages() { failPages = false }
  func waitForBegin() async {
    if beginAccepted { return }
    await withCheckedContinuation { beginWaiters.append($0) }
  }
  func finishBegin() {
    beginReply?.resume()
    beginReply = nil
  }
  func finishOperation() { state = "completed" }
  func waitForRunningStatus() async {
    if statusCount > 0 { return }
    await withCheckedContinuation { runningStatusWaiters.append($0) }
  }
  func waitForRelease() async {
    if releaseCount > 0 { return }
    await withCheckedContinuation { releaseWaiters.append($0) }
  }
  func changeOwner() { owner = "other-owner" }
  func waitForAppend() async {
    if appendStarted { return }
    await withCheckedContinuation { waiters.append($0) }
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    try Task.checkCancellation()
    largestRequest = max(largestRequest, request.count)
    let envelope = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try #require(envelope["service"] as? [String: Any])
    let operation = try #require(service["method"] as? String)
    let requestID = try #require(service["id"] as? String)
    let payload = try #require(service["payload"] as? [String: Any])
    if operation.contains(".exchange.") && !operation.hasSuffix(".begin") {
      #expect(payload["id"] as? String == id)
    }
    var reply: [String: Any]
    switch operation {
    case "server.info":
      reply = ["hostname": "host", "home": "/home", "os": "darwin", "methods": []]
    case "\(namespace).exchange.begin":
      input = Data()
      output = Data()
      state = "staging"
      expectedSize = try #require(payload["size"] as? Int)
      digest = try #require(payload["digest"] as? String)
      method = try #require(payload["method"] as? String)
      if pauseBegin {
        beginAccepted = true
        beginWaiters.forEach { $0.resume() }
        beginWaiters.removeAll()
        await withCheckedContinuation { beginReply = $0 }
        beginTaskWasCancelled = Task.isCancelled
      }
      reply = receipt()
    case "\(namespace).exchange.append":
      #expect(payload["offset"] as? Int == input.count)
      let encoded = try #require(payload["data"] as? String)
      let chunk = try #require(Data(base64Encoded: encoded))
      #expect(chunk.count <= 32 * 1_024)
      input.append(chunk)
      appendCount += 1
      appendStarted = true
      waiters.forEach { $0.resume() }
      waiters.removeAll()
      if pauseAppend { try await Task.sleep(for: .seconds(10)) }
      if changeEpochOnAppend { epoch = "new-epoch" }
      reply = receipt()
    case "\(namespace).exchange.submit":
      submitCount += 1
      #expect(input.count == expectedSize)
      #expect(SHA256.hash(data: input).map { String(format: "%02x", $0) }.joined() == digest)
      let record: [String: Any] = [
        "id": "arbitrary/id", "title": "Title", "body": body,
        "createdAt": "2026-11-12T00:00:00Z", "updatedAt": "2026-11-12T00:00:00.123Z",
      ]
      output = try result ?? JSONSerialization.data(
        withJSONObject: method == "list" ? record : ["snippet": record, "deleted": false])
      if method == "list" { output.append(10) }
      state = runningOnSubmit ? "running" : "completed"
      if loseSubmitReply { throw ServerServiceError.disconnected }
      reply = receipt()
    case "\(namespace).exchange.status":
      statusCount += 1
      runningStatusWaiters.forEach { $0.resume() }
      runningStatusWaiters.removeAll()
      reply = receipt()
    case "\(namespace).exchange.release":
      releaseCount += 1
      releasedWhileRunning = state == "running"
      releaseWaiters.forEach { $0.resume() }
      releaseWaiters.removeAll()
      reply = receipt()
    case "\(namespace).exchange.page":
      pageCount += 1
      if failPages || loseFirstPage {
        loseFirstPage = false
        throw ServerServiceError.disconnected
      }
      let offset = try #require(payload["offset"] as? Int)
      reply = [
        "id": id, "offset": offset, "size": output.count,
        "data": output.subdata(in: offset..<min(offset + 32 * 1_024, output.count - (shortPage ? 1 : 0)))
          .base64EncodedString(),
      ]
    case "\(namespace).list", "\(namespace).read":
      // These suites exercise the staged exchange, which a too-large direct reply selects.
      return try JSONSerialization.data(withJSONObject: [
        "type": "service",
        "service": [
          "version": 1, "id": requestID, "identity": ["serverID": owner, "epoch": epoch],
          "revision": 99, "error": ["code": "too_large", "message": "too_large"],
        ],
      ])
    default: throw ServerServiceError.unsupported
    }
    let data = try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "version": 1, "id": requestID, "identity": ["serverID": owner, "epoch": epoch],
        "revision": 99, "result": reply,
      ],
    ])
    largestResponse = max(largestResponse, data.count)
    return data
  }

  private func receipt() -> [String: Any] {
    [
      "id": id, "state": state, "received": input.count, "size": output.count, "revision": 7,
      "pageLimit": 262_144,
    ]
  }
}
