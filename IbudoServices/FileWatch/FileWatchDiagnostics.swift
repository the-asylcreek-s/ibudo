import Foundation
import IbudoCore
import IbudoDiagnostics

public struct FileWatchDiagnostics: Sendable, Codable, Equatable {
  public static let maxMessageLength = 256

  public let workspaceID: String
  public let workspaceTabID: String
  public let scopeKind: String
  public let rootPath: String
  public let reason: String
  public let diagnosticCode: String
  public let message: String

  public init(failure: LocalFileWatchFailure) {
    self.workspaceID = failure.scope.workspaceID.rawValue
    self.workspaceTabID = failure.scope.workspaceTabID.rawValue
    self.scopeKind = failure.scope.diagnosticScopeKind
    self.rootPath = LocalFileTreeDiagnostics.displayPath(failure.scope.watchRootPath)
    self.reason = failure.reason.rawValue
    self.diagnosticCode = failure.diagnosticCode
    self.message = Self.displayMessage(failure.message)
  }

  public func traceMetadata() -> [String: String] {
    [
      "workspaceID": workspaceID,
      "workspaceTabID": workspaceTabID,
      "scopeKind": scopeKind,
      "rootPath": rootPath,
      "reason": reason,
      "diagnosticCode": diagnosticCode,
      "message": message,
    ]
  }

  public static func displayMessage(_ message: String) -> String {
    SensitiveDataRedaction().sanitizeNotificationText(message, maxLength: maxMessageLength)
  }

  public static func traceMetadata(
    scope: LocalFileWatchScope,
    event: LocalFileWatchEvent? = nil,
    refreshKey: FileWatchRefreshKey? = nil,
    coalescedCount: Int? = nil,
    durationMS: Int? = nil,
    diagnosticCode: String? = nil
  ) -> [String: RuntimeTraceAttributeValue] {
    var metadata: [String: RuntimeTraceAttributeValue] = [
      "workspace.id": .string(scope.workspaceID.rawValue),
      "workspace_tab.id": .string(scope.workspaceTabID.rawValue),
      "scope.type": .string(scope.activityScopeType.rawValue),
    ]

    if let paneID = scope.paneID {
      metadata["pane.id"] = .string(paneID.rawValue)
    }

    if let event {
      metadata["generation"] = .number(Double(event.generation.rawValue))
      metadata["event.kind"] = .string(event.kind.rawValue)
      metadata["changed_path.count"] = .number(Double(event.changedPaths.count))
    }

    if let refreshKey {
      metadata["refresh.key"] = .string(refreshKey.diagnosticKind)
    }

    if let coalescedCount {
      metadata["coalesced.count"] = .number(Double(coalescedCount))
    }

    if let durationMS {
      metadata["duration.ms"] = .number(Double(durationMS))
    }

    if let diagnosticCode {
      metadata["diagnostic.code"] = .string(diagnosticCode)
    }

    return metadata
  }

  public static func activityContext(for scope: LocalFileWatchScope) -> ActivityEventContext {
    switch scope {
    case .treeRoot(let treeScope):
      ActivityEventContext(
        workspaceID: treeScope.workspaceID,
        workspaceTabID: treeScope.workspaceTabID,
        paneID: treeScope.sourcePaneContentID,
        scopeType: .panel,
        scopeID: PanelModeID.files.rawValue
      )
    case .previewPane(let previewScope):
      ActivityEventContext(
        workspaceID: previewScope.workspaceID,
        workspaceTabID: previewScope.workspaceTabID,
        paneID: previewScope.paneID,
        paneKind: .filePreview,
        scopeType: .pane,
        scopeID: previewScope.paneID.rawValue
      )
    }
  }

  public static func activityMetadata(for failure: LocalFileWatchFailure)
    -> [String: ActivityMetadataValue]
  {
    let diagnostics = FileWatchDiagnostics(failure: failure)
    return [
      "scope_type": .string(failure.scope.activityScopeType.rawValue),
      "root_path": .string(diagnostics.rootPath),
      "reason": .string(diagnostics.reason),
    ]
  }
}

private extension LocalFileWatchScope {
  var diagnosticScopeKind: String {
    switch self {
    case .treeRoot:
      return "treeRoot"
    case .previewPane:
      return "previewPane"
    }
  }

  var activityScopeType: ActivityEventScopeType {
    switch self {
    case .treeRoot:
      return .panel
    case .previewPane:
      return .pane
    }
  }

  var paneID: PaneContentID? {
    switch self {
    case .treeRoot:
      return nil
    case .previewPane(let scope):
      return scope.paneID
    }
  }
}

private extension FileWatchRefreshKey {
  var diagnosticKind: String {
    switch self {
    case .treeDirectory:
      return "tree_directory"
    case .previewPane:
      return "preview_pane"
    }
  }
}
