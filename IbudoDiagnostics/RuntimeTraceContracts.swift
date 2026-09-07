import Foundation
import IbudoCore

public enum RuntimeTraceCategory: String, CaseIterable, Equatable, Sendable {
  case startup
  case action
  case palette
  case storage
  case configuration
  case paneLifecycle = "pane_lifecycle"
  case asyncService = "async_service"
  case externalOperation = "external_operation"
  case diagnostics
  case remoteTool = "remote_tool"
}

public enum RuntimeTraceStatus: String, CaseIterable, Equatable, Sendable {
  case succeeded
  case failed
  case cancelled
}

public enum RuntimeTraceAttributeValue: Equatable, Sendable {
  case string(String)
  case number(Double)
  case bool(Bool)
  case null
}

public struct RuntimeTraceContext: Equatable, Sendable {
  public let traceID: String
  public let spanID: String
  public let parentSpanID: String?

  public init(traceID: String, spanID: String, parentSpanID: String? = nil) {
    self.traceID = traceID
    self.spanID = spanID
    self.parentSpanID = parentSpanID
  }

  public func child(spanID: String) -> RuntimeTraceContext {
    RuntimeTraceContext(traceID: traceID, spanID: spanID, parentSpanID: self.spanID)
  }
}

public struct RuntimeTraceEvent: Equatable, Sendable {
  public let name: String
  public let occurredAt: Date
  public let attributes: [String: RuntimeTraceAttributeValue]

  public init(
    name: String,
    occurredAt: Date = Date(),
    attributes: [String: RuntimeTraceAttributeValue] = [:]
  ) {
    self.name = name
    self.occurredAt = occurredAt
    self.attributes = attributes
  }
}

public struct RuntimeTraceError: Equatable, Sendable {
  public let summary: String
  public let detail: String?

  public init(summary: String, detail: String? = nil) {
    self.summary = summary
    self.detail = detail
  }
}

public struct RuntimeTraceSpanRecord: Equatable, Sendable {
  public let name: String
  public let category: RuntimeTraceCategory
  public let context: RuntimeTraceContext
  public let startedAt: Date
  public let endedAt: Date
  public let status: RuntimeTraceStatus
  public let attributes: [String: RuntimeTraceAttributeValue]
  public let events: [RuntimeTraceEvent]
  public let error: RuntimeTraceError?

  public var durationMS: Int {
    max(0, Int((endedAt.timeIntervalSince(startedAt) * 1_000).rounded()))
  }

  public init(
    name: String,
    category: RuntimeTraceCategory,
    context: RuntimeTraceContext,
    startedAt: Date,
    endedAt: Date,
    status: RuntimeTraceStatus,
    attributes: [String: RuntimeTraceAttributeValue] = [:],
    events: [RuntimeTraceEvent] = [],
    error: RuntimeTraceError? = nil
  ) {
    self.name = name
    self.category = category
    self.context = context
    self.startedAt = startedAt
    self.endedAt = endedAt
    self.status = status
    self.attributes = attributes
    self.events = events
    self.error = error
  }
}

public struct RuntimeTraceWriterLimits: Equatable, Sendable {
  public let activeFileMaxBytes: Int
  public let pendingLineLimit: Int
  public let rotatedFileHardLimit: Int

  public static let `default` = RuntimeTraceWriterLimits(
    activeFileMaxBytes: 8 * 1_024 * 1_024,
    pendingLineLimit: 1_024,
    rotatedFileHardLimit: 16
  )

  public init(activeFileMaxBytes: Int, pendingLineLimit: Int, rotatedFileHardLimit: Int) {
    self.activeFileMaxBytes = max(1, activeFileMaxBytes)
    self.pendingLineLimit = max(1, pendingLineLimit)
    self.rotatedFileHardLimit = max(1, rotatedFileHardLimit)
  }
}

public struct RuntimeTraceRedactionLimits: Equatable, Sendable {
  public let stringValueMaxLength: Int
  public let attributeJSONMaxBytes: Int
  public let eventAttributeJSONMaxBytes: Int
  public let eventCountLimit: Int

  public static let `default` = RuntimeTraceRedactionLimits(
    stringValueMaxLength: 2_000,
    attributeJSONMaxBytes: 16 * 1_024,
    eventAttributeJSONMaxBytes: 8 * 1_024,
    eventCountLimit: 64
  )

  public init(
    stringValueMaxLength: Int,
    attributeJSONMaxBytes: Int,
    eventAttributeJSONMaxBytes: Int,
    eventCountLimit: Int
  ) {
    self.stringValueMaxLength = max(1, stringValueMaxLength)
    self.attributeJSONMaxBytes = max(2, attributeJSONMaxBytes)
    self.eventAttributeJSONMaxBytes = max(2, eventAttributeJSONMaxBytes)
    self.eventCountLimit = max(0, eventCountLimit)
  }
}

public struct RuntimeTraceRetentionPolicy: Equatable, Sendable {
  public let retentionDays: Int
  public let rotatedFileHardLimit: Int

  public static let `default` = RuntimeTraceRetentionPolicy(
    retentionDays: 7, rotatedFileHardLimit: 16)

  public init(retentionDays: Int, rotatedFileHardLimit: Int = 16) {
    self.retentionDays = max(0, retentionDays)
    self.rotatedFileHardLimit = max(1, rotatedFileHardLimit)
  }
}
