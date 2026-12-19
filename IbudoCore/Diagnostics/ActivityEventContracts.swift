import Foundation
import os

public enum ActivityEventCategory: String, CaseIterable, Equatable, Sendable {
  case config
  case keymap
  case storage
  case ssh
  case remoteHelper = "remote_helper"
  case git
  case github
  case terminal
  case fileTree = "file_tree"
  case browser
  case system
}

public enum ActivityEventSeverity: String, CaseIterable, Equatable, Sendable {
  case debug
  case info
  case success
  case warning
  case error
  case fatal
}

public enum ActivityEventStatus: String, CaseIterable, Equatable, Sendable {
  case started
  case succeeded
  case failed
  case blocked
  case recovered
}

public enum ActivityAttentionState: String, CaseIterable, Equatable, Sendable {
  case none
  case unread
  case stale
  case cleared
}

public enum ActivityEventScopeType: String, CaseIterable, Equatable, Sendable {
  case app
  case workspace
  case tab
  case pane
  case panel
  case repo
  case host
  case action
}

public enum ActivityMetadataValue: Equatable, Sendable {
  case string(String)
  case number(Double)
  case bool(Bool)
  case null
}

public struct ActivityEventContext: Equatable, Sendable {
  public let workspaceID: WorkspaceID?
  public let workspaceTabID: WorkspaceTabID?
  public let paneID: PaneContentID?
  public let paneIndexAtCreation: Int?
  public let paneKind: PaneKind?
  public let paneTitle: String?
  public let cwd: String?
  public let repoPath: String?
  public var hostAlias: String?
  public let remoteContext: String?
  public let scopeType: ActivityEventScopeType?
  public let scopeID: String?

  public init(
    workspaceID: WorkspaceID? = nil,
    workspaceTabID: WorkspaceTabID? = nil,
    paneID: PaneContentID? = nil,
    paneIndexAtCreation: Int? = nil,
    paneKind: PaneKind? = nil,
    paneTitle: String? = nil,
    cwd: String? = nil,
    repoPath: String? = nil,
    hostAlias: String? = nil,
    remoteContext: String? = nil,
    scopeType: ActivityEventScopeType? = nil,
    scopeID: String? = nil
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.paneID = paneID
    self.paneIndexAtCreation = paneIndexAtCreation
    self.paneKind = paneKind
    self.paneTitle = paneTitle
    self.cwd = cwd
    self.repoPath = repoPath
    self.hostAlias = hostAlias
    self.remoteContext = remoteContext
    self.scopeType = scopeType
    self.scopeID = scopeID
  }
}

public struct ActivityEventDraft: Equatable, Sendable {
  public let id: String
  public let occurredAt: Date
  public let category: ActivityEventCategory
  public let eventType: String
  public let severity: ActivityEventSeverity
  public let status: ActivityEventStatus
  public let summary: String
  public let message: String?
  public let actionID: ActionID?
  public let diagnosticCode: String?
  public let recovery: RecoveryKind?
  public let durationMS: Int?
  public let attentionState: ActivityAttentionState
  public var context: ActivityEventContext
  public let metadata: [String: ActivityMetadataValue]
  public let traceID: String?
  public let spanID: String?

  public init(
    id: String = UUID().uuidString,
    occurredAt: Date = Date(),
    category: ActivityEventCategory,
    eventType: String,
    severity: ActivityEventSeverity,
    status: ActivityEventStatus,
    summary: String,
    message: String? = nil,
    actionID: ActionID? = nil,
    diagnosticCode: String? = nil,
    recovery: RecoveryKind? = nil,
    durationMS: Int? = nil,
    attentionState: ActivityAttentionState = .none,
    context: ActivityEventContext = ActivityEventContext(),
    metadata: [String: ActivityMetadataValue] = [:],
    traceID: String? = nil,
    spanID: String? = nil
  ) {
    self.id = id
    self.occurredAt = occurredAt
    self.category = category
    self.eventType = eventType
    self.severity = severity
    self.status = status
    self.summary = summary
    self.message = message
    self.actionID = actionID
    self.diagnosticCode = diagnosticCode
    self.recovery = recovery
    self.durationMS = durationMS
    self.attentionState = attentionState
    self.context = context
    self.metadata = metadata
    self.traceID = traceID
    self.spanID = spanID
  }
}

public struct ActivityEventRecord: Equatable, Sendable {
  public let draft: ActivityEventDraft

  public init(draft: ActivityEventDraft) {
    self.draft = draft
  }
}

public struct ActivityEventFilter: Equatable, Sendable {
  public let category: ActivityEventCategory?
  public let severity: ActivityEventSeverity?
  public let status: ActivityEventStatus?
  public let actionID: ActionID?
  public let paneID: PaneContentID?
  public let repoPath: String?
  public let hostAlias: String?
  public let since: Date?
  public let until: Date?

  public init(
    category: ActivityEventCategory? = nil,
    severity: ActivityEventSeverity? = nil,
    status: ActivityEventStatus? = nil,
    actionID: ActionID? = nil,
    paneID: PaneContentID? = nil,
    repoPath: String? = nil,
    hostAlias: String? = nil,
    since: Date? = nil,
    until: Date? = nil
  ) {
    self.category = category
    self.severity = severity
    self.status = status
    self.actionID = actionID
    self.paneID = paneID
    self.repoPath = repoPath
    self.hostAlias = hostAlias
    self.since = since
    self.until = until
  }
}

public struct ActivityRetentionPolicy: Equatable, Sendable {
  public let maxEvents: Int
  public let maxAgeDays: Int

  public static let `default` = ActivityRetentionPolicy(maxEvents: 10_000, maxAgeDays: 30)

  public init(maxEvents: Int, maxAgeDays: Int) {
    self.maxEvents = maxEvents
    self.maxAgeDays = maxAgeDays
  }
}

public struct ActivityRetentionResult: Equatable, Sendable {
  public let prunedByAge: Int
  public let prunedByCount: Int

  public init(prunedByAge: Int, prunedByCount: Int) {
    self.prunedByAge = prunedByAge
    self.prunedByCount = prunedByCount
  }
}

public struct ActivityEventReclassification: Equatable, Sendable {
  public let eventID: String
  public let expectedCategory: ActivityEventCategory
  public let eventType: String
  public let severity: ActivityEventSeverity
  public let status: ActivityEventStatus
  public let summary: String
  public let diagnosticCode: String?
  public let metadata: [String: ActivityMetadataValue]
  public let message: String?
  public let recovery: RecoveryKind?
  public let durationMS: Int?

  public init(
    eventID: String, expectedCategory: ActivityEventCategory, eventType: String,
    severity: ActivityEventSeverity, status: ActivityEventStatus, summary: String,
    diagnosticCode: String? = nil, metadata: [String: ActivityMetadataValue] = [:],
    message: String? = nil, recovery: RecoveryKind? = nil, durationMS: Int? = nil
  ) {
    self.eventID = eventID
    self.expectedCategory = expectedCategory
    self.eventType = eventType
    self.severity = severity
    self.status = status
    self.summary = summary
    self.diagnosticCode = diagnosticCode
    self.metadata = metadata
    self.message = message
    self.recovery = recovery
    self.durationMS = durationMS
  }
}

/// Activity producers can submit from synchronous callbacks. Reads observe writes
/// submitted before the read began.
public protocol ActivityEventSink: Sendable {
  func submit(_ draft: ActivityEventDraft) throws
  func submitReclassification(_ update: ActivityEventReclassification, keepingDisplayName: Bool) throws
  func readEvent(id: String) async throws -> ActivityEventRecord?
  func failedDiagnostics() async throws -> [FailedActivityDiagnosticsReport]
  func drain() async
}

extension ActivityEventSink {
  public func submitReclassification(_ update: ActivityEventReclassification) throws {
    try submitReclassification(update, keepingDisplayName: false)
  }

  /// Waits for pending writes for at most `timeout`. Quit uses this so a stalled server cannot hold it.
  /// Returns false when the deadline passed first.
  @discardableResult
  public func drain(within timeout: Duration) async -> Bool {
    await withCheckedContinuation { continuation in
      let settled = OSAllocatedUnfairLock(initialState: false)
      let finish: @Sendable (Bool) -> Void = { drained in
        let first = settled.withLock { done in
          defer { done = true }
          return !done
        }
        if first { continuation.resume(returning: drained) }
      }
      Task { await drain(); finish(true) }
      Task {
        try? await Task.sleep(for: timeout)
        finish(false)
      }
    }
  }
}

extension ActivityEventReclassification {
  public func retainingDisplayName(from record: ActivityEventRecord?) -> Self {
    var metadata = self.metadata
    metadata["display_name"] = record?.draft.metadata["display_name"] ?? .null
    return Self(
      eventID: eventID, expectedCategory: expectedCategory, eventType: eventType, severity: severity,
      status: status, summary: summary, diagnosticCode: diagnosticCode, metadata: metadata,
      message: message, recovery: recovery, durationMS: durationMS)
  }
}
