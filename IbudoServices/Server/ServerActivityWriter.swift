import Foundation
import IbudoCore
import os

/// One writer per owner workspace. Chaining tasks under the lock preserves
/// submission order across the app's synchronous callbacks.
public final class ServerActivityWriter: ActivityEventSink {
  public static let methods: Set<String> = ["activity.append", "activity.reclassify"]

  private static let producerInstance = UUID().uuidString
  private let service: ServerActivityService
  private let redactor = ActivityEventRedactor()
  private let onFailure: @Sendable (String) -> Void
  private let tail = OSAllocatedUnfairLock(initialState: Optional<Task<Void, Never>>.none)

  public init(service: ServerActivityService, onFailure: @escaping @Sendable (String) -> Void) {
    self.service = service
    self.onFailure = onFailure
  }

  public func submit(_ draft: ActivityEventDraft) {
    enqueue(method: "activity.append") { [self] method in
      let draft = try redactor.sanitize(draft)
      let record = try ServerActivityRecord(draft: draft, metadata: metadata(draft))
      try await service.write(method: method, payload: Append(record: record))
    }
  }

  public func submitReclassification(
    _ update: ActivityEventReclassification, keepingDisplayName: Bool = false
  ) {
    enqueue(method: "activity.reclassify") { [self] method in
      let update =
        keepingDisplayName
        ? try await update.retainingDisplayName(from: service.event(id: update.eventID))
        : update
      let draft = try redactor.sanitize(
        ActivityEventDraft(
          id: update.eventID, category: update.expectedCategory, eventType: update.eventType,
          severity: update.severity, status: update.status, summary: update.summary,
          message: update.message, diagnosticCode: update.diagnosticCode, recovery: update.recovery,
          durationMS: update.durationMS, metadata: update.metadata))
      try await service.write(
        method: method, payload: Reclassification(draft, metadata: metadata(draft)))
    }
  }

  public func drain() async {
    await tail.withLock { $0 }?.value
  }

  public func readEvent(id: String) async throws -> ActivityEventRecord? {
    await drain()
    return try await service.event(id: id)
  }

  public func failedDiagnostics() async throws -> [FailedActivityDiagnosticsReport] {
    await drain()
    return try await service.history(
      limit: FailedActivityDiagnosticsReport.maximumCount,
      filter: ActivityEventFilter(status: .failed)
    ).value.map(FailedActivityDiagnosticsReport.init(event:))
  }

  private func enqueue(method: String, write: @escaping @Sendable (String) async throws -> Void) {
    tail.withLock { current in
      let previous = current
      current = Task.detached { [onFailure] in
        await previous?.value
        do { try await write(method) } catch { onFailure(method) }
      }
    }
  }

  private func metadata(_ draft: ActivityEventDraft) throws -> ServerActivityRecord.Metadata {
    try ServerActivityRecord.Metadata(draft.metadata, byteLimit: redactor.limits.metadataJSONBytes)
  }

  private struct Append: Encodable, Sendable {
    let record: ServerActivityRecord
    func encode(to encoder: any Encoder) throws {
      try record.encode(to: encoder)
      var values = encoder.container(keyedBy: CodingKeys.self)
      try values.encode(producerInstance, forKey: .producerInstance)
    }
    enum CodingKeys: String, CodingKey { case producerInstance }
  }

  private struct Reclassification: Encodable, Sendable {
    let id: String
    let expectedCategory: String
    let eventType: String
    let severity: String
    let status: String
    let summary: String
    let diagnosticCode: String?
    let metadata: ServerActivityRecord.Metadata
    let message: String?
    let recovery: String?
    let durationMS: Int?

    init(_ draft: ActivityEventDraft, metadata: ServerActivityRecord.Metadata) {
      id = draft.id
      expectedCategory = draft.category.rawValue
      eventType = draft.eventType
      severity = draft.severity.rawValue
      status = draft.status.rawValue
      summary = draft.summary
      diagnosticCode = draft.diagnosticCode
      self.metadata = metadata
      message = draft.message
      recovery = draft.recovery?.rawValue
      durationMS = draft.durationMS
    }
  }
}
