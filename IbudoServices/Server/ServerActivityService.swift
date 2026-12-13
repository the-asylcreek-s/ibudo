import Foundation
import IbudoCore

/// Reads the shared owner's history and wakes on its `activity` revisions instead of polling.
public actor ServerActivityService {
  public let client: ServerServiceClient
  private let pinnedOwner: ServerIdentity?
  private var owner: ServerIdentity?
  private var ownerGeneration = 0

  public init(client: ServerServiceClient, owner: ServerIdentity? = nil) {
    self.client = client
    pinnedOwner = owner
  }

  public func recordingHealth() async throws -> ServerServiceResult<OwnerActivityRecordingHealth> {
    let identity = try await identity()
    let generation = ownerGeneration
    let result = try await client.executeForLocalOwner(
      method: "activity.health", payload: HealthRequest(), identity: identity,
      returning: RecordingHealth.self)
    try checkOwner(identity, generation: generation)
    let value = result.value
    return ServerServiceResult(
      value: OwnerActivityRecordingHealth(
        failureCount: value.failures,
        lastFailure: value.lastCode.map {
          OwnerActivityRecordingHealth.FailureCode(rawValue: $0) ?? .unknown
        },
        pendingCount: value.pending, droppedCount: value.dropped,
        traceFailureCount: value.traceFailures),
      cursor: result.cursor)
  }

  public func history(
    limit: Int, filter: ActivityEventFilter = ActivityEventFilter(), includingEventID: String? = nil,
    eventType: String? = nil
  ) async throws -> ServerServiceResult<[ActivityEventRecord]> {
    let identity = try await identity()
    return try await client.withLocalOwnerEpoch(identity) { current in
      try await history(
        identity: current, limit: limit, filter: filter, includingEventID: includingEventID,
        eventType: eventType)
    }
  }

  private func history(
    identity: ServerIdentity, limit: Int, filter: ActivityEventFilter, includingEventID: String?,
    eventType: String?
  ) async throws -> ServerServiceResult<[ActivityEventRecord]> {
    let generation = ownerGeneration
    let limit = max(1, min(10_000, limit))
    var offset = 0
    var records: [String: ActivityEventRecord] = [:]
    var orderedIDs: [String] = []
    var cursor = ServerChangeCursor(identity: identity, revision: 0)
    while records.count < limit && offset < 10_000 {
      let requested = limit - records.count
      let result = try await client.execute(
        method: "activity.history",
        payload: HistoryRequest(limit: requested, offset: offset, filter: Filter(filter, eventType: eventType)),
        identity: identity, returning: Page.self)
      try checkOwner(identity, generation: generation)
      let page = result.value
      guard page.events.count <= requested,
        page.nextOffset == offset + page.events.count,
        page.nextOffset <= 10_000,
        !page.hasMore || page.nextOffset > offset
      else { throw ServerServiceError.invalidResponse }
      for event in page.events {
        let record = try event.record()
        if records[record.draft.id] == nil { orderedIDs.append(record.draft.id) }
        records[record.draft.id] = record
      }
      // Keep the first page's cursor for change-driven reads so commits during paging
      // still wake the observer.
      if offset == 0 { cursor = result.cursor }
      offset = page.nextOffset
      if !page.hasMore { break }
    }
    // SQLite orders the persisted timestamp strings, including legacy precision differences.
    var snapshot = orderedIDs.compactMap { records[$0] }
    if let id = includingEventID, records[id] == nil {
      let result = try await client.execute(
        method: "activity.get", payload: GetRequest(id: id), identity: identity,
        returning: GetReply.self)
      try checkOwner(identity, generation: generation)
      if let event = result.value.event {
        guard event.id == id else { throw ServerServiceError.invalidResponse }
        snapshot.append(try event.record())
      }
    }
    try checkOwner(identity, generation: generation)
    return ServerServiceResult(value: snapshot, cursor: cursor)
  }

  /// The caller owns observation lifetime. Cancellation stops paging, delivery, and polling.
  public func observeHistory(
    limit: Int, filter: ActivityEventFilter = ActivityEventFilter(),
    includingEventID: String? = nil, eventType: String? = nil, includeUnchanged: Bool = false,
    receive: @Sendable ([ActivityEventRecord]) async -> Void
  ) async throws {
    var previous: [ActivityEventRecord]?
    while true {
      try Task.checkCancellation()
      let result: ServerServiceResult<[ActivityEventRecord]>
      do {
        result = try await history(
          limit: limit, filter: filter, includingEventID: includingEventID, eventType: eventType)
      } catch ServerServiceError.staleIdentity {
        // A process replacement can interrupt a page sequence. Restart the complete prefix once;
        // the pinned installation check still rejects a different owner.
        result = try await history(
          limit: limit, filter: filter, includingEventID: includingEventID, eventType: eventType)
      }
      try Task.checkCancellation()
      if includeUnchanged || previous != result.value {
        await receive(result.value)
        previous = result.value
      }
      try Task.checkCancellation()
      do {
        if eventType != nil {
          while try await client.waitForChanges(after: result.cursor, domains: [.activity])
            == result.cursor
          {
            try Task.checkCancellation()
          }
        } else {
          // The owner raises `activity` for GUI writes and terminal notifications but not for
          // every event it records itself, so a wait that times out reads again, not parks.
          _ = try await client.waitForChanges(after: result.cursor, domains: [.activity])
        }
      } catch ServerServiceError.staleIdentity {
        // A replaced process ends the wait. Read the history again from the new owner.
        continue
      }
    }
  }

  private func identity() async throws -> ServerIdentity {
    try Task.checkCancellation()
    if let pinnedOwner {
      return try await client.withLocalOwnerEpoch(pinnedOwner) { $0 }
    }
    let identity = try await client.handshake(expectedServerID: owner?.serverID).cursor.identity
    try Task.checkCancellation()
    // Another handshake can finish while this actor is suspended.
    if let owner, owner.serverID != identity.serverID { throw ServerServiceError.staleIdentity }
    if owner != identity {
      owner = identity
      ownerGeneration += 1
    }
    return identity
  }

  private func checkOwner(_ identity: ServerIdentity, generation: Int) throws {
    try Task.checkCancellation()
    guard pinnedOwner?.serverID == identity.serverID || (owner == identity && ownerGeneration == generation) else {
      throw ServerServiceError.staleIdentity
    }
  }

  public func event(id: String) async throws -> ActivityEventRecord? {
    let identity = try await identity()
    let generation = ownerGeneration
    let result = try await client.executeForLocalOwner(
      method: "activity.get", payload: GetRequest(id: id), identity: identity, returning: GetReply.self)
    try checkOwner(identity, generation: generation)
    guard let event = result.value.event else { return nil }
    guard event.id == id else { throw ServerServiceError.invalidResponse }
    return try event.record()
  }

  public func acknowledgeTerminalNotifications(paneID: PaneContentID, throughID: String) async throws {
    let owner = try await identity()
    let _: ServerServiceResult<WriteReply> = try await client.execute(
      method: "activity.acknowledge_terminal_notifications",
      payload: NotificationAcknowledgement(paneID: paneID.rawValue, throughID: throughID),
      identity: owner)
  }

  private struct NotificationAcknowledgement: Encodable, Sendable {
    let paneID: String
    let throughID: String
  }

  /// Tells the owner the user has seen the done and error records up to each `throughUpdatedAt`.
  /// An owner that does not advertise the method has nothing to acknowledge.
  public func acknowledgeProgramStatus(
    _ panes: [(paneID: PaneContentID, throughUpdatedAt: Int64)]
  ) async throws {
    guard !panes.isEmpty else { return }
    let owner = try await identity()
    let handshake = try await client.handshake(expectedServerID: owner.serverID)
    guard handshake.info.methods.contains(Self.acknowledgeProgramStatusMethod) else { return }
    let _: ServerServiceResult<WriteReply> = try await client.execute(
      method: Self.acknowledgeProgramStatusMethod,
      payload: ProgramStatusAcknowledgement(
        panes: panes.map { .init(paneID: $0.paneID.rawValue, throughUpdatedAt: $0.throughUpdatedAt) }),
      identity: owner)
  }

  static let acknowledgeProgramStatusMethod = "terminal.acknowledge_program_status"

  private struct ProgramStatusAcknowledgement: Encodable, Sendable {
    struct Pane: Encodable, Sendable {
      let paneID: String
      let throughUpdatedAt: Int64
    }
    let panes: [Pane]
  }

  func write<Payload: Encodable & Sendable>(method: String, payload: Payload) async throws {
    guard let pinnedOwner else { throw ServerServiceError.staleIdentity }
    let _: ServerServiceResult<WriteReply> = try await client.executeForLocalOwner(
      method: method, payload: payload, identity: pinnedOwner)
  }

  private struct WriteReply: Decodable, Sendable {}
  private struct HealthRequest: Encodable, Sendable {}
  private struct RecordingHealth: Decodable, Sendable {
    let failures: UInt64
    let lastCode: String?
    let pending: UInt64
    let dropped: UInt64
    let traceFailures: UInt64
  }

  private struct HistoryRequest: Encodable, Sendable {
    let limit: Int
    let offset: Int
    let filter: Filter
  }
  private struct GetRequest: Encodable, Sendable { let id: String }
  private struct GetReply: Decodable, Sendable { let event: ServerActivityRecord? }
  private struct Page: Decodable, Sendable {
    let events: [ServerActivityRecord]
    let hasMore: Bool
    let nextOffset: Int
  }

  private struct Filter: Encodable, Sendable {
    let eventType: String?
    let category: String?
    let severity: String?
    let status: String?
    let actionID: String?
    let paneID: String?
    let repoPath: String?
    let hostAlias: String?
    let since: String?
    let until: String?

    init(_ filter: ActivityEventFilter, eventType: String?) {
      self.eventType = eventType
      category = filter.category?.rawValue
      severity = filter.severity?.rawValue
      status = filter.status?.rawValue
      actionID = filter.actionID?.rawValue
      paneID = filter.paneID?.rawValue
      repoPath = filter.repoPath
      hostAlias = filter.hostAlias
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      since = filter.since.map(formatter.string(from:))
      until = filter.until.map(formatter.string(from:))
    }
  }
}
