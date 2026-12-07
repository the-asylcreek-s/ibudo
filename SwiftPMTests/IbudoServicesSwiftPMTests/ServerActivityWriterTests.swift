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
}
