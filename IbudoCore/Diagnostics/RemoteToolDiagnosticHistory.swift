import Foundation

/// App-wide evidence without ownership identifiers or request payloads.
public struct RemoteToolDiagnosticHistory: Sendable {
  public struct Entry: Equatable, Sendable {
    public let occurredAt: Date
    public let operation: RemoteToolBridgeDiagnosticOperation
    public let result: RemoteToolBridgeDiagnosticResult
    public let reason: RemoteToolBridgeDiagnosticReason?
    public let toolKind: RemoteToolKind?
    public let count: Int?
    public let durationMilliseconds: Int?
    public let activeConnectionGenerationCount: Int?
  }

  public static let maximumCount = 100
  public private(set) var entries: [Entry] = []

  public init() {}

  public mutating func append(_ event: RemoteToolBridgeDiagnosticEvent, now: Date = Date(), activeConnectionGenerationCount: Int? = nil) {
    entries.append(Entry(
      occurredAt: now, operation: event.operation, result: event.result,
      reason: event.reason, toolKind: event.toolKind, count: event.count,
      durationMilliseconds: event.durationMilliseconds,
      activeConnectionGenerationCount: activeConnectionGenerationCount.map { min(max($0, 0), 100_000) }))
    if entries.count > Self.maximumCount { entries.removeFirst(entries.count - Self.maximumCount) }
  }
}
