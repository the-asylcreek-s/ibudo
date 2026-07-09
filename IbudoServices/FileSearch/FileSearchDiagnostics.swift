import Foundation
import IbudoCore

public enum FileSearchResultState: String, Sendable, Codable, Equatable {
  case ready
  case limited
  case unavailable
  case failed
}

public struct FileSearchDiagnostics: Sendable, Codable, Equatable {
  public static let maxPathLength = 256
  public static let maxMessageLength = 256

  public var workspaceID: String
  public var workspaceTabID: String
  public var sourcePaneContentID: String
  public var rootGeneration: Int
  public var indexGeneration: Int
  public var contentRevision: Int
  public var rootPath: String
  public var recordCount: Int
  public var skippedCount: Int
  public var skippedPathCount: Int
  public var limitedCount: Int
  public var maxDepthVisited: Int
  public var elapsedMilliseconds: Int
  public var limitReasons: [String]
  public var resultState: FileSearchResultState
  public var status: String
  public var executedOnMainThread: Bool
  public var message: String

  public init(
    rootIdentity: FileSearchRootIdentity,
    status: FileSearchIndexStatus,
    summary: FileSearchIndexSummary,
    resultState: FileSearchResultState,
    executedOnMainThread: Bool,
    skippedPathCount: Int = 0,
    message: String = ""
  ) {
    self.workspaceID = rootIdentity.workspaceID.rawValue
    self.workspaceTabID = rootIdentity.workspaceTabID.rawValue
    self.sourcePaneContentID = rootIdentity.sourcePaneContentID.rawValue
    self.rootGeneration = rootIdentity.rootGeneration.rawValue
    self.indexGeneration = rootIdentity.indexGeneration.rawValue
    self.contentRevision = rootIdentity.contentRevision.rawValue
    self.rootPath = Self.displayPath(rootIdentity.rootPath)
    self.recordCount = summary.indexedCount
    self.skippedCount = summary.skippedCount
    self.skippedPathCount = max(0, skippedPathCount)
    self.limitedCount = summary.limitedCount
    self.maxDepthVisited = summary.maxDepthVisited
    self.elapsedMilliseconds = summary.elapsedMilliseconds
    self.limitReasons = Self.displayLimitReasons(summary.limitReasons)
    self.resultState = resultState
    self.status = Self.displayStatus(status)
    self.executedOnMainThread = executedOnMainThread
    self.message = Self.displayMessage(message)
  }

  public static func displayPath(_ path: String) -> String {
    LocalFileTreeDiagnostics.displayPath(path)
  }

  public static func displayMessage(_ message: String) -> String {
    SensitiveDataRedaction().sanitizeNotificationText(message, maxLength: maxMessageLength)
  }

  public func traceMetadata(queryLength: Int? = nil) -> [String: String] {
    var metadata = [
      "workspace.id": workspaceID,
      "workspace_tab.id": workspaceTabID,
      "pane.id": sourcePaneContentID,
      "root.generation": "\(rootGeneration)",
      "index.generation": "\(indexGeneration)",
      "content.revision": "\(contentRevision)",
      "root.path": rootPath,
      "record.count": "\(recordCount)",
      "skipped.count": "\(skippedCount)",
      "skipped_path.count": "\(skippedPathCount)",
      "limited.count": "\(limitedCount)",
      "max_depth.visited": "\(maxDepthVisited)",
      "duration.ms": "\(elapsedMilliseconds)",
      "limit.reasons": limitReasons.joined(separator: ","),
      "result.state": resultState.rawValue,
      "status": status,
      "executed_on_main_thread": "\(executedOnMainThread)",
    ]

    if let queryLength {
      metadata["query.length"] = "\(max(0, queryLength))"
    }

    return metadata
  }

  private static func displayLimitReasons(_ reasons: Set<FileSearchLimitReason>) -> [String] {
    reasons.map(\.rawValue).sorted()
  }

  private static func displayStatus(_ status: FileSearchIndexStatus) -> String {
    switch status {
    case .idle:
      return "idle"
    case .queued:
      return "queued"
    case .indexing:
      return "indexing"
    case .ready:
      return "ready"
    case .stale:
      return "stale"
    case .limited:
      return "limited"
    case .failed(let reason, _):
      return "failed.\(reason.rawValue)"
    case .unavailable(let reason):
      return "unavailable.\(reason.rawValue)"
    }
  }
}
