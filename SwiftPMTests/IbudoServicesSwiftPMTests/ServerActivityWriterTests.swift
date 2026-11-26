import Foundation
import IbudoCore
import Testing
import os

@testable import IbudoServices

struct ServerActivityWriterTests {
  @Test
  func reclassifiesAndRevealsOriginalIDAfterRedactedAppend() async throws {
    let transport = ActivityWriterTransport()
    let writer = makeWriter(transport)
    writer.submit(
      ActivityEventDraft(
        id: "receipt", category: .git, eventType: "git.fetch", severity: .info,
        status: .started, summary: "Fetch", metadata: ["password": .string("private-value")]))
    writer.submitReclassification(
      ActivityEventReclassification(
        eventID: "receipt", expectedCategory: .git, eventType: "git.fetch",
        severity: .error, status: .failed, summary: "Fetch failed"))
    let revealed = try await writer.readEvent(id: "receipt")
    let requests = await transport.requests
    #expect(requests == ["activity.append", "activity.reclassify", "activity.get"])
    #expect(await transport.appendedSecret == "[redacted]")
    #expect(revealed?.draft.id == "receipt")
    #expect(revealed?.draft.status == .failed)
  }

  @Test
  func reportsRejectedWriteAndContinuesWithNextReceipt() async throws {
    let transport = ActivityWriterTransport()
    let failures = OSAllocatedUnfairLock(initialState: [String]())
    let writer = makeWriter(transport) { method in failures.withLock { $0.append(method) } }
    writer.submit(draft(id: "reject"))
    writer.submit(draft(id: "saved"))
    await writer.drain()
    #expect(failures.withLock { $0 } == ["activity.append"])
    #expect(try await writer.readEvent(id: "saved")?.draft.id == "saved")
  }

  @Test
  func drainWaitsForAnInFlightWriteAndItsQueuedSuccessor() async throws {
    let transport = ActivityWriterTransport(paused: true)
    let writer = makeWriter(transport)
    writer.submit(draft(id: "first"))
    writer.submit(draft(id: "second"))
    await transport.waitForFirstWrite()
    let completed = OSAllocatedUnfairLock(initialState: false)
    let drain = Task {
      await writer.drain()
      completed.withLock { $0 = true }
    }
    await Task.yield()
    #expect(!completed.withLock { $0 })
    await transport.resumeWrites()
    await drain.value
    #expect(await transport.savedIDs == ["first", "second"])
  }

  @Test
  func failedDiagnosticsUsesBoundedOwnerHistory() async throws {
    let transport = ActivityWriterTransport()
    let writer = makeWriter(transport)
    writer.submit(draft(id: "failure", status: .failed))
    writer.submit(draft(id: "success"))
    let reports = try await writer.failedDiagnostics()
    #expect(reports.map(\.status) == [.failed])
    #expect(await transport.diagnosticLimit == FailedActivityDiagnosticsReport.maximumCount)
  }

  private func draft(id: String, status: ActivityEventStatus = .succeeded) -> ActivityEventDraft {
    ActivityEventDraft(
      id: id, category: .git, eventType: "git.fetch", severity: .info,
      status: status, summary: "Fetch")
  }

  private func makeWriter(
    _ transport: ActivityWriterTransport, onFailure: @escaping @Sendable (String) -> Void = { _ in }
  ) -> ServerActivityWriter {
    ServerActivityWriter(
      service: ServerActivityService(
        client: ServerServiceClient(transport: transport),
        owner: ServerIdentity(serverID: "owner", epoch: "epoch")),
      onFailure: onFailure)
  }
}

private actor ActivityWriterTransport: ServerServiceTransport {
  private var events: [String: Data] = [:]
  private(set) var requests: [String] = []
  private(set) var savedIDs: [String] = []
  private(set) var appendedSecret: String?
  private(set) var diagnosticLimit: Int?
  private var paused: Bool
  private var firstWriteStarted: CheckedContinuation<Void, Never>?
  private var writesPaused: CheckedContinuation<Void, Never>?

  init(paused: Bool = false) { self.paused = paused }

  func waitForFirstWrite() async {
    if !requests.isEmpty { return }
    await withCheckedContinuation { firstWriteStarted = $0 }
  }

  func resumeWrites() {
    paused = false
    writesPaused?.resume()
    writesPaused = nil
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let call = try #require(envelope["service"] as? [String: Any])
    let method = try #require(call["method"] as? String)
    let payload = try #require(call["payload"] as? [String: Any])
    let identity = try #require(call["identity"] as? [String: String])
    #expect(identity == ["serverID": "owner", "epoch": "epoch"])
    requests.append(method)
    var response: [String: Any] = [
      "id": try #require(call["id"] as? String), "version": 1, "identity": identity, "revision": 1,
    ]
    switch method {
    case "activity.append":
      firstWriteStarted?.resume()
      firstWriteStarted = nil
      if paused { await withCheckedContinuation { writesPaused = $0 } }
      let id = try #require(payload["id"] as? String)
      if id == "reject" {
        response["error"] = ["code": "storage_unavailable", "message": "Unavailable"]
      } else {
        events[id] = try JSONSerialization.data(withJSONObject: payload)
        savedIDs.append(id)
        appendedSecret = (payload["metadata"] as? [String: Any])?["password"] as? String
        response["result"] = [:] as [String: String]
      }
    case "activity.reclassify":
      let id = try #require(payload["id"] as? String)
      let previous = try #require(events[id])
      var event = try #require(JSONSerialization.jsonObject(with: previous) as? [String: Any])
      event["status"] = payload["status"]
      event["summary"] = payload["summary"]
      events[id] = try JSONSerialization.data(withJSONObject: event)
      response["result"] = [:] as [String: String]
    case "activity.get":
      let id = try #require(payload["id"] as? String)
      let event = try events[id].map { try JSONSerialization.jsonObject(with: $0) }
      response["result"] = ["event": event ?? NSNull()]
    case "activity.history":
      diagnosticLimit = payload["limit"] as? Int
      let filter = try #require(payload["filter"] as? [String: String])
      #expect(filter == ["status": "failed"])
      let rows = try events.values.compactMap { data -> [String: Any]? in
        let row = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return row["status"] as? String == filter["status"] ? row : nil
      }
      response["result"] = ["events": rows, "hasMore": false, "nextOffset": rows.count]
    default:
      Issue.record("Unexpected method \(method)")
      response["error"] = ["code": "unsupported_method", "message": "Unexpected method"]
    }
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": response])
  }
}

@Suite("Local owner process replacement")
struct LocalOwnerProcessReplacementTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["IBUDO_RESTART_TEST_HELPER"] != nil))
  func pinnedStorageServicesSurviveProcessReplacement() async throws {
    let helper = try #require(ProcessInfo.processInfo.environment["IBUDO_RESTART_TEST_HELPER"])
    let state = URL(fileURLWithPath: helper).deletingLastPathComponent().appendingPathComponent(
      "r-\(UUID().uuidString.prefix(6))")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let socket = state.appendingPathComponent("s")
    let client = ServerServiceClient(transport: UnixServerServiceTransport(socketPath: socket.path))
    func start() throws -> Process {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: helper)
      process.arguments = ["-test.run=^TestSSHCredentialFixtureProcess$"]
      var environment = ProcessInfo.processInfo.environment
      environment["IBUDO_CREDENTIAL_FIXTURE_SOCKET"] = socket.path
      process.environment = environment
      try process.run()
      return process
    }
    func stop(_ process: Process) {
      if process.isRunning {
        process.terminate()
        process.waitUntilExit()
      }
      try? FileManager.default.removeItem(at: socket)
    }
    func waitForHandshake() async throws -> ServerHandshake {
      let deadline = ContinuousClock.now + .seconds(5)
      while ContinuousClock.now < deadline {
        if let handshake = try? await client.handshake() { return handshake }
        try await Task.sleep(for: .milliseconds(25))
      }
      throw ServerServiceError.disconnected
    }
    let first = try start()
    defer { stop(first) }
    let before = try await waitForHandshake()
    let owner = before.cursor.identity
    let pinned = try client.pinLocalOwner(before)
    let session = ServerSessionService(client: pinned, identity: owner)
    let snippets = ServerSnippetsService(client: pinned)
    let profiles = ServerSSHService(client: pinned)
    let credentials = ServerSSHCredentialService(client: pinned, owner: owner)
    let activity = ServerActivityService(client: pinned, owner: owner)
    let snippetID = SnippetID("restart-test")
    _ = try await snippets.create(id: snippetID, draft: SnippetDraft(title: "Before", body: "body"))
    let earlier = try await session.read()
    stop(first)
    let second = try start()
    defer { stop(second) }
    let after = try await waitForHandshake()
    #expect(after.cursor.identity.serverID == owner.serverID)
    #expect(after.cursor.identity.epoch != owner.epoch)
    #expect(try await activity.recordingHealth().cursor.identity == after.cursor.identity)
    #expect(try await session.read().value.sessionRevision != earlier.value.sessionRevision)
    #expect(try await snippets.snippet(id: snippetID).value?.title == "Before")
    #expect(try await profiles.profiles().cursor.identity == after.cursor.identity)
    #expect(try await credentials.references(profileID: UUID()).isEmpty)
    #expect(try await ServerStorageStatus.read(client: pinned, owner: owner).schemaVersion == 15)
  }
}
