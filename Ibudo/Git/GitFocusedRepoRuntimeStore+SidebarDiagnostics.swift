import Foundation
import IbudoAppShell
import IbudoCore
import IbudoDiagnostics

extension GitFocusedRepoRuntimeStore {
  func recordSidebarDiagnostic(_ context: GitFocusedRepoContext, _ event: GitSidebarDiagnostic) {
    let name = "git.sidebar.\(event.operation.rawValue).\(event.outcome.rawValue)"
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "workspace.id": .string(context.workspaceID.rawValue),
      "workspace_tab.id": .string(context.workspaceTabID.rawValue),
      "pane.id": .string(context.sourcePaneContentID.rawValue),
      "context.generation": .number(Double(context.contextGeneration)),
      "request.id": .string(event.requestID),
      "diff.lane": .string(event.lane?.rawValue ?? "all"),
      "endpoint.kind": .string(context.repositoryID.endpoint == .local ? "local" : "ssh"),
      "cache.hit": .bool(event.cacheHit),
      "stale_data.retained": .bool(event.retainedStaleData),
      "duration_ms": .number(event.durationMilliseconds),
    ]
    if let count = event.count { attributes["result.count"] = .number(Double(count)) }
    if let reason = event.reason { attributes["diagnostic.code"] = .string(reason) }
    if let fetch = event.fetchMilliseconds { attributes["syntax.fetch_ms"] = .number(fetch) }
    for side in event.syntaxSides {
      let prefix = "syntax.\(side.name)."
      attributes[prefix + "lines"] = .number(Double(side.lines))
      attributes[prefix + "total_ms"] = .number(side.totalMilliseconds)
      if let timing = side.timing {
        attributes[prefix + "queue_ms"] = .number(timing.queueMilliseconds)
        attributes[prefix + "engine_ms"] = .number(timing.engineMilliseconds)
        attributes[prefix + "cold_language"] = .bool(timing.coldLanguage)
        attributes[prefix + "cached"] = .bool(timing.cached)
      }
    }
    if context.repositoryID.endpoint == .local, let path = event.path {
      attributes["file.path"] = .string(String(path.prefix(160)))
    }
    let status: RuntimeTraceStatus = switch event.outcome {
    case .failed: .failed
    case .cancelled, .stale: .cancelled
    default: .succeeded
    }
    traceRecorder?.startSpan(name: name, category: .action, attributes: attributes, startedAt: event.startedAt)
      .finish(status: status)
    // Background completion from an old tab/repository remains diagnostic, never a current Activity alert.
    guard event.outcome == .failed, event.needsAttention, (try? sidebarBundle(context)) != nil else { return }
    let summary: String = switch event.operation {
    case .statistics: "Could not refresh diff counts."
    case .load: "Could not load a sidebar diff."
    case .syntax: "Syntax highlighting is unavailable for a diff."
    case .contextExpansion: "Could not expand hidden diff lines."
    case .commentContext: "Could not load the comment's source range."
    case .commentAdd, .commentUpdate, .commentRemove: "Could not update a diff comment."
    default: "Could not update the diff preview."
    }
    recordActivity?(ActivityEventDraft(category: .git, eventType: name, severity: .error, status: .failed,
      summary: summary, message: "Refresh the diff and retry.", diagnosticCode: event.reason ?? name,
      recovery: .needsUserAction, attentionState: .unread,
      context: ActivityEventContext(workspaceID: context.workspaceID, workspaceTabID: context.workspaceTabID,
        paneID: context.sourcePaneContentID,
        paneTitle: context.repositoryID.endpoint == .local ? context.sourcePaneTitle : nil,
        repoPath: context.repositoryID.endpoint == .local ? context.repoRoot : nil, scopeType: .panel, scopeID: PanelModeID.git.rawValue),
      metadata: ["request_id": .string(event.requestID), "diff_lane": .string(event.lane?.rawValue ?? "all")]))
  }
}
