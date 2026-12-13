import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

struct ServerActivityServiceTests {
  @Test
  func recordingHealthKeepsOwnerAndTraceFailuresAndRedactsUnknownCodes() async throws {
    let transport = ActivityTransport(events: [])
    let service = ServerActivityService(client: ServerServiceClient(transport: transport))
    let result = try await service.recordingHealth()
    #expect(
      result.value
        == OwnerActivityRecordingHealth(
          failureCount: 5, lastFailure: .unknown, pendingCount: 2, droppedCount: 3,
          traceFailureCount: 4))
    #expect(result.cursor.identity.serverID == "owner")
    #expect(await transport.offsets.isEmpty)
  }

  @Test
  func recordingHealthRejectsMissingTraceCounterAndNegativeCounts() async throws {
    let transport = ActivityTransport(events: [])
    let service = ServerActivityService(client: ServerServiceClient(transport: transport))
    await transport.configureHealth(missingTrace: true)
    await #expect(throws: DecodingError.self) { try await service.recordingHealth() }
    await transport.configureHealth(negativePending: true)
    await #expect(throws: DecodingError.self) { try await service.recordingHealth() }
  }

  @Test
  func recordingHealthPropagatesReadFailureAndRejectsChangedOwner() async throws {
    let transport = ActivityTransport(events: [])
    let service = ServerActivityService(client: ServerServiceClient(transport: transport))
    await transport.configureHealth(failed: true)
    await #expect(throws: ServerServiceError.unsupported) { try await service.recordingHealth() }
    await transport.configureHealth()
    _ = try await service.recordingHealth()
    await transport.changeInstallation()
    await #expect(throws: ServerServiceError.staleIdentity) { try await service.recordingHealth() }
  }

  @Test
  func recordingHealthRejectsEpochMismatchDuringRead() async throws {
    let transport = ActivityTransport(events: [])
    let service = ServerActivityService(client: ServerServiceClient(transport: transport))
    await transport.configureHealth(changeEpoch: true)
    await #expect(throws: ServerServiceError.staleIdentity) { try await service.recordingHealth() }
  }

  @Test
  func byteLimitedPagesFillRequestedPrefixAndPreserveOrderAndFields() async throws {
    let transport = ActivityTransport(events: [
      .init(id: "a", second: 3, messageBytes: 800_000),
      .init(id: "z", second: 3, messageBytes: 800_000, retainedPath: true),
      .init(id: "older", second: 1, messageBytes: 800_000),
    ])
    let service = ServerActivityService(client: ServerServiceClient(transport: transport))
    let result = try await service.history(limit: 3)
    #expect(result.value.map(\.draft.id) == ["z", "a", "older"])
    #expect(result.value.first?.draft.context.paneID == PaneContentID("pane"))
    #expect(result.value.first?.draft.context.hostAlias == "remote")
    #expect(result.value.first?.draft.attentionState == .unread)
    #expect(result.value.first?.draft.traceID == "trace")
    #expect(
      ActivityHistoryEntry(record: result.value[0]).retainedRemotePath
        == "/tmp/ibudo-paste-20261112-000000-AbCdEf1234/image.png")
    #expect(await transport.offsets == [0, 2])
    #expect(await transport.largestResponse < 2 * 1_024 * 1_024)
  }

  @Test
  func forwardsEveryFilterAndInclusiveDateBounds() async throws {
    let transport = ActivityTransport(events: [])
    let service = ServerActivityService(client: ServerServiceClient(transport: transport))
    let date = Date(timeIntervalSince1970: 1_794_441_600.125)
    _ = try await service.history(
      limit: 100_001,
      filter: ActivityEventFilter(
        category: .ssh, severity: .warning, status: .failed, actionID: "action", paneID: "pane",
        repoPath: "/repo", hostAlias: "remote", since: date, until: date),
      eventType: "terminal.notification")
    #expect(await transport.requestedLimits == [10_000])
    let filter = await transport.lastFilter
    #expect(filter["eventType"] == "terminal.notification")
    #expect(filter["category"] == "ssh")
    #expect(filter["severity"] == "warning")
    #expect(filter["status"] == "failed")
    #expect(filter["actionID"] == "action")
    #expect(filter["paneID"] == "pane")
    #expect(filter["repoPath"] == "/repo")
    #expect(filter["hostAlias"] == "remote")
    #expect(filter["since"] == "2026-11-12T00:00:00.125Z")
    #expect(filter["until"] == filter["since"])
  }

  @Test
  func mixedTimestampPrecisionPreservesServerOrderingAcrossPages() async throws {
    let transport = ActivityTransport(
      events: [
        .init(id: "z", second: 0),
        .init(id: "a", second: 0, timestamp: "2026-11-12T00:00:00Z"),
        .init(id: "y", second: 0),
      ], pageCount: 1)
    let service = ServerActivityService(client: ServerServiceClient(transport: transport))
    let result = try await service.history(limit: 3)
    #expect(result.value.map(\.draft.id) == ["a", "z", "y"])
    #expect(result.value[0].draft.occurredAt < result.value[1].draft.occurredAt)
    #expect(await transport.offsets == [0, 1, 2])
  }

  @Test
  func unfilteredObserverWakesOnActivityChangesInsteadOfPolling() async throws {
    let transport = ActivityTransport(events: [.init(id: "old", second: 1)])
    let snapshots = ActivitySnapshots()
    let service = ServerActivityService(client: ServerServiceClient(transport: transport))
    let task = Task {
      try await service.observeHistory(limit: 10) { await snapshots.append($0) }
    }
    await snapshots.waitForCount(1)
    await transport.waitForChangesWaiter()
    // Nothing changed, so the observer stays parked on the wait without rereading history.
    #expect(await transport.offsets == [0])
    #expect(await transport.waitDomains == [["activity"]])

    // A wait that times out reads again, so events the owner does not announce still arrive.
    await transport.expireWaits()
    await transport.waitForChangesWaiter()
    #expect(await transport.offsets == [0, 0])
    #expect(await snapshots.values.count == 1)

    await transport.replace([.init(id: "new", second: 2), .init(id: "old", second: 1)])
    await transport.commit()
    await snapshots.waitForCount(2)
    await transport.waitForChangesWaiter()
    await transport.replace([.init(id: "new", second: 2, status: "failed", summary: "Completed")])
    await transport.commit()
    await snapshots.waitForCount(3)

    let values = await snapshots.values
    #expect(values.map { $0.map(\.draft.id) } == [["old"], ["new", "old"], ["new"]])
    #expect(values.last?.first?.draft.summary == "Completed")
    #expect(values.last?.first?.draft.status == .failed)
    #expect(await transport.offsets == [0, 0, 0, 0])
    task.cancel()
    await expectCancellation(task)
  }

  @Test
  func revealFetchesOlderRecordAndRemovesItWhenPruned() async throws {
    let transport = ActivityTransport(events: [
      .init(id: "recent", second: 2), .init(id: "revealed", second: 1),
    ])
    let service = ServerActivityService(client: ServerServiceClient(transport: transport))
    let revealed = try await service.history(limit: 1, includingEventID: "revealed")
    #expect(revealed.value.map(\.draft.id) == ["recent", "revealed"])
    await transport.replace([.init(id: "recent", second: 2)])
    let pruned = try await service.history(limit: 1, includingEventID: "revealed")
    #expect(pruned.value.map(\.draft.id) == ["recent"])
    #expect(await transport.getIDs == ["revealed", "revealed"])
  }

  @Test
  func installationChangeRejectsRebindingAndEpochChangeReplacesSnapshot() async throws {
    let transport = ActivityTransport(events: [.init(id: "old", second: 1)])
    let service = ServerActivityService(client: ServerServiceClient(transport: transport))
    _ = try await service.history(limit: 1)
    await transport.changeEpoch()
    await transport.replace([.init(id: "new", second: 2)])
    let replacement = try await service.history(limit: 1)
    #expect(replacement.value.map(\.draft.id) == ["new"])
    #expect(replacement.cursor.identity.epoch == "new-epoch")
    await transport.changeInstallation()
    await #expect(throws: ServerServiceError.staleIdentity) { try await service.history(limit: 1) }
  }

  @Test
  func newEpochObservedElsewhereRejectsLateOldOwnerSnapshot() async throws {
    let transport = ActivityTransport(events: [.init(id: "old", second: 1)], pauseHistory: true)
    let service = ServerActivityService(client: ServerServiceClient(transport: transport))
    let oldRead = Task { try await service.history(limit: 1) }
    await transport.waitForHistory()
    await transport.changeEpoch()
    _ = try await service.history(limit: 1)
    await transport.resumeHistory()
    await #expect(throws: ServerServiceError.staleIdentity) { try await oldRead.value }
  }

  @Test
  func cancellationAfterDelayedPageDoesNotFetchMoreOrDeliver() async throws {
    let transport = ActivityTransport(
      events: [
        .init(id: "a", second: 2), .init(id: "b", second: 1),
      ], pageCount: 1, pauseHistory: true)
    let service = ServerActivityService(client: ServerServiceClient(transport: transport))
    let snapshots = ActivitySnapshots()
    let task = Task {
      try await service.observeHistory(limit: 2) { await snapshots.append($0) }
    }
    await transport.waitForHistory()
    task.cancel()
    await transport.resumeHistory()
    await expectCancellation(task)
    #expect(await snapshots.values.isEmpty)
    #expect(await transport.offsets == [0])
  }

  @Test
  func epochMismatchBetweenPagesRetriesCompletePrefixWithoutPartialDelivery() async throws {
    let transport = ActivityTransport(
      events: [
        .init(id: "a", second: 2), .init(id: "b", second: 1),
      ], pageCount: 1, replaceEpochOnSecondPage: true)
    let snapshots = ActivitySnapshots()
    let service = ServerActivityService(client: ServerServiceClient(transport: transport))
    let task = Task {
      try await service.observeHistory(limit: 2) { await snapshots.append($0) }
    }
    await snapshots.waitForCount(1)
    #expect(await transport.offsets == [0, 1, 0, 1])
    #expect(await snapshots.values.count == 1)
    #expect(await snapshots.values.first?.map(\.draft.id) == ["a", "b"])
    task.cancel()
    await expectCancellation(task)
  }

  @Test
  func requiredEnumAndDateFailWhileMalformedMetadataAndOptionalEnumsRemainTolerant() async throws {
    let transport = ActivityTransport(events: [
      .init(id: "event", second: 1, malformedMetadata: true)
    ])
    let service = ServerActivityService(client: ServerServiceClient(transport: transport))
    let result = try await service.history(limit: 1)
    #expect(result.value[0].draft.metadata.isEmpty)
    #expect(result.value[0].draft.recovery == nil)
    #expect(result.value[0].draft.context.paneKind == nil)
    #expect(result.value[0].draft.context.scopeType == nil)
    await transport.replace([.init(id: "event", second: 1, category: "unknown")])
    await #expect(throws: ServerServiceError.invalidResponse) {
      try await service.history(limit: 1)
    }
    await transport.replace([.init(id: "event", second: 1, invalidDate: true)])
    await #expect(throws: ServerServiceError.invalidResponse) {
      try await service.history(limit: 1)
    }
  }

  @Test(arguments: ["server", "client", "unknown", ""])
  func producerProjectionUsesFixedHumanLabels(_ kind: String) {
    var metadata: [String: ActivityMetadataValue] = [
      "producer_kind": .string(kind), "producer_instance": .string("private-id"),
    ]
    if kind == "server" {
      metadata["owning_server"] = .string("private-owner")
      metadata["epoch"] = .string("private-id")
    }
    #expect(
      producerLabel(metadata)
        == (kind == "server" ? "Owner server" : kind == "client" ? "Client" : "Legacy"))
  }

  @Test(arguments: ["producer_kind", "producer_instance", "owning_server", "epoch"])
  func incompleteOrInconsistentServerAttributionIsLegacy(_ key: String) {
    let complete: [String: ActivityMetadataValue] = [
      "producer_kind": .string("server"), "producer_instance": .string("private-epoch"),
      "owning_server": .string("private-owner"), "epoch": .string("private-epoch"),
    ]
    var metadata = complete
    metadata.removeValue(forKey: key)
    #expect(producerLabel(metadata) == "Legacy")
    metadata[key] = .string("")
    #expect(producerLabel(metadata) == "Legacy")
    metadata[key] = .string(" \n")
    #expect(producerLabel(metadata) == "Legacy")
    metadata = complete
    metadata["producer_instance"] = .string("different-epoch")
    #expect(producerLabel(metadata) == "Legacy")
  }

  @Test
  func incompleteOrContradictoryClientAttributionIsLegacy() {
    var metadata: [String: ActivityMetadataValue] = ["producer_kind": .string("client")]
    #expect(producerLabel(metadata) == "Legacy")
    metadata["producer_instance"] = .string("")
    #expect(producerLabel(metadata) == "Legacy")
    metadata["producer_instance"] = .string("private-client")
    metadata["owning_server"] = .string("private-owner")
    #expect(producerLabel(metadata) == "Legacy")
    metadata.removeValue(forKey: "owning_server")
    metadata["epoch"] = .string("private-epoch")
    #expect(producerLabel(metadata) == "Legacy")
    #expect(producerLabel([:]) == "Legacy")
  }

  private func producerLabel(_ metadata: [String: ActivityMetadataValue]) -> String {
    ActivityHistoryEntry(
      record: ActivityEventRecord(
        draft: ActivityEventDraft(
          category: .system, eventType: "test", severity: .info, status: .succeeded,
          summary: "test", metadata: metadata))
    ).producerLabel
  }

  private func expectCancellation(_ task: Task<Void, any Error>) async {
    do {
      try await task.value
      Issue.record("Expected cancellation")
    } catch is CancellationError {} catch { Issue.record("Unexpected error: \(error)") }
  }
}

private struct ActivityFixture: Sendable {
  let id: String
  let second: Int
  var status = "succeeded"
  var summary = "Activity"
  var messageBytes = 0
  var retainedPath = false
  var malformedMetadata = false
  var category = "system"
  var invalidDate = false
  var timestamp: String?

  var occurredAt: String {
    invalidDate ? "invalid" : timestamp ?? String(format: "2026-11-12T00:00:%02d.125Z", second)
  }

  var json: [String: Any] {
    var metadata: [String: Any] = [
      "producer_kind": "server", "flag": true, "count": 2, "empty": NSNull(),
    ]
    if retainedPath {
      metadata["image_paste_remote_path"] = "/tmp/ibudo-paste-20261112-000000-AbCdEf1234/image.png"
    }
    if malformedMetadata { metadata["nested"] = ["invalid": true] }
    return [
      "id": id,
      "occurredAt": occurredAt,
      "category": category, "eventType": "test", "severity": "info", "status": status,
      "summary": summary, "message": String(repeating: "x", count: messageBytes),
      "attentionState": "unread", "recovery": "unknown", "traceID": "trace", "metadata": metadata,
      "context": [
        "paneID": "pane", "hostAlias": "remote", "paneKind": "unknown", "scopeType": "unknown",
      ],
    ]
  }
}

private actor ActivityTransport: ServerServiceTransport {
  private var missingTraceHealth = false
  private var negativePendingHealth = false
  private var failedHealth = false
  private var changedEpochHealth = false
  private var events: [ActivityFixture]
  private let pageCount: Int
  private var owner = "owner"
  private var epoch = "epoch"
  private var pauseHistory: Bool
  private var replaceEpochOnSecondPage: Bool
  private var historyPaused = false
  private var historyContinuation: CheckedContinuation<Void, Never>?
  private var historyWaiters: [CheckedContinuation<Void, Never>] = []
  private(set) var offsets: [Int] = []
  private(set) var requestedLimits: [Int] = []
  private(set) var getIDs: [String] = []
  private(set) var lastFilter: [String: String] = [:]
  private(set) var largestResponse = 0
  private(set) var waitDomains: [[String]] = []
  private var revision: UInt64 = 0
  private var expiringWait = false
  private var changeWaiters: [CheckedContinuation<Void, Never>] = []
  private var waiterObservers: [CheckedContinuation<Void, Never>] = []

  init(
    events: [ActivityFixture], pageCount: Int = 10_000, pauseHistory: Bool = false,
    replaceEpochOnSecondPage: Bool = false
  ) {
    self.events = events
    self.pageCount = pageCount
    self.pauseHistory = pauseHistory
    self.replaceEpochOnSecondPage = replaceEpochOnSecondPage
  }
  func configureHealth(
    missingTrace: Bool = false, negativePending: Bool = false,
    failed: Bool = false, changeEpoch: Bool = false
  ) {
    missingTraceHealth = missingTrace
    negativePendingHealth = negativePending
    failedHealth = failed
    changedEpochHealth = changeEpoch
  }
  func replace(_ events: [ActivityFixture]) { self.events = events }
  func commit() {
    revision += 1
    wakeChangeWaiters()
  }
  func waitForChangesWaiter() async {
    if !changeWaiters.isEmpty { return }
    await withCheckedContinuation { waiterObservers.append($0) }
  }
  /// The owner's wait timer fires without a change.
  func expireWaits() {
    expiringWait = true
    wakeChangeWaiters()
  }
  private func wakeChangeWaiters() {
    changeWaiters.forEach { $0.resume() }
    changeWaiters.removeAll()
  }
  private func waitForRevision(after: UInt64) async throws {
    while revision <= after {
      try Task.checkCancellation()
      if expiringWait {
        expiringWait = false
        return
      }
      await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
          changeWaiters.append(continuation)
          waiterObservers.forEach { $0.resume() }
          waiterObservers.removeAll()
        }
      } onCancel: {
        Task { await self.wakeChangeWaiters() }
      }
    }
  }
  func changeEpoch() { epoch = "new-epoch" }
  func changeInstallation() { owner = "different-installation" }
  func waitForHistory() async {
    if historyPaused { return }
    await withCheckedContinuation { historyWaiters.append($0) }
  }
  func resumeHistory() {
    historyContinuation?.resume()
    historyContinuation = nil
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try #require(envelope["service"] as? [String: Any])
    let method = try #require(service["method"] as? String)
    let payload = try #require(service["payload"] as? [String: Any])
    let requestID = try #require(service["id"] as? String)
    var result: [String: Any]
    switch method {
    case "server.info":
      result = ["hostname": "host", "home": "/home", "os": "darwin", "methods": []]
    case "activity.health":
      if failedHealth { throw ServerServiceError.unsupported }
      if changedEpochHealth { changeEpoch() }
      result = [
        "failures": 5, "lastCode": "PRIVATE_SENTINEL", "pending": negativePendingHealth ? -1 : 2,
        "dropped": 3,
      ]
      if !missingTraceHealth { result["traceFailures"] = 4 }
    case "activity.history":
      let offset = try #require(payload["offset"] as? Int)
      let limit = try #require(payload["limit"] as? Int)
      offsets.append(offset)
      requestedLimits.append(limit)
      lastFilter = payload["filter"] as? [String: String] ?? [:]
      if offset > 0 && replaceEpochOnSecondPage {
        replaceEpochOnSecondPage = false
        changeEpoch()
      }
      let ordered = events.sorted {
        $0.occurredAt == $1.occurredAt ? $0.id > $1.id : $0.occurredAt > $1.occurredAt
      }
      var page: [[String: Any]] = []
      var bytes = 128
      for event in ordered.dropFirst(offset).prefix(min(limit, pageCount)) {
        let record = event.json
        let size = try JSONSerialization.data(withJSONObject: record).count
        if bytes + size > 1_900_000 { break }
        page.append(record)
        bytes += size
      }
      let next = offset + page.count
      result = ["events": page, "nextOffset": next, "hasMore": next < events.count]
    case "changes.wait":
      waitDomains.append(payload["domains"] as? [String] ?? [])
      try await waitForRevision(after: try #require(payload["after"] as? NSNumber).uint64Value)
      result = [:]
    case "activity.get":
      let id = try #require(payload["id"] as? String)
      getIDs.append(id)
      result = ["event": events.first(where: { $0.id == id })?.json as Any? ?? NSNull()]
    default: throw ServerServiceError.unsupported
    }
    let data = try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "version": 1, "id": requestID,
        "identity": ["serverID": owner, "epoch": epoch], "revision": revision, "result": result,
      ],
    ])
    largestResponse = max(largestResponse, data.count)
    if method == "activity.history" && pauseHistory {
      pauseHistory = false
      historyPaused = true
      historyWaiters.forEach { $0.resume() }
      historyWaiters.removeAll()
      await withCheckedContinuation { historyContinuation = $0 }
    }
    return data
  }
}

private actor ActivitySnapshots {
  private(set) var values: [[ActivityEventRecord]] = []
  private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []
  func append(_ records: [ActivityEventRecord]) {
    values.append(records)
    let ready = waiters.filter { $0.0 <= values.count }
    waiters.removeAll { $0.0 <= values.count }
    ready.forEach { $0.1.resume() }
  }
  func waitForCount(_ count: Int) async {
    if values.count >= count { return }
    await withCheckedContinuation { waiters.append((count, $0)) }
  }
}

struct ProgramStatusAcknowledgementTests {
  private struct Body: Decodable {
    struct Pane: Decodable {
      let paneID: String
      let throughUpdatedAt: Int64
    }
    let panes: [Pane]
  }

  @Test
  func sendsEachPaneWithItsThroughTimestamp() async throws {
    let transport = AcknowledgementTransport(advertises: true)
    let service = ServerActivityService(client: ServerServiceClient(transport: transport))

    try await service.acknowledgeProgramStatus([("p1", 100), ("p2", 7)])

    let sent = await transport.acknowledgements
    #expect(sent.count == 1)
    let body = try JSONDecoder().decode(Body.self, from: try #require(sent.first))
    #expect(body.panes.map(\.paneID) == ["p1", "p2"])
    #expect(body.panes.map(\.throughUpdatedAt) == [100, 7])
  }

  @Test
  func staysSilentWhenTheOwnerDoesNotAdvertiseTheMethod() async throws {
    let transport = AcknowledgementTransport(advertises: false)
    let service = ServerActivityService(client: ServerServiceClient(transport: transport))

    try await service.acknowledgeProgramStatus([("p1", 100)])

    #expect(await transport.acknowledgements.isEmpty)
  }
}

private actor AcknowledgementTransport: ServerServiceTransport {
  private let advertises: Bool
  private(set) var acknowledgements: [Data] = []

  init(advertises: Bool) { self.advertises = advertises }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try #require(envelope["service"] as? [String: Any])
    let method = try #require(service["method"] as? String)
    let result: [String: Any]
    switch method {
    case "server.info":
      result = [
        "hostname": "host", "home": "/home", "os": "darwin",
        "methods": advertises ? ["terminal.acknowledge_program_status"] : [],
      ]
    case "terminal.acknowledge_program_status":
      acknowledgements.append(
        try JSONSerialization.data(withJSONObject: try #require(service["payload"])))
      result = [:]
    default: throw ServerServiceError.unsupported
    }
    return try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "version": 1, "id": try #require(service["id"] as? String),
        "identity": ["serverID": "owner", "epoch": "epoch"], "revision": 0, "result": result,
      ],
    ])
  }
}
