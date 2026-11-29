import IbudoCommands
import IbudoCore
import IbudoDiagnostics

/// Only identity and bounded structural metadata leave the composer action path.
enum ComposerActionReporting {
  static func contains(_ id: ActionID) -> Bool {
    ["composer.copy", "composer.clear", "composer.comment.open", "composer.comment.delete"].contains(id.rawValue)
  }

  static func outcome(_ result: ActionDispatchResult) -> String {
    switch result {
    case .succeeded: "succeeded"
    case .unavailable: "unavailable"
    case .failed: "failed"
    case .requiresConfirmation: "requires_confirmation"
    }
  }

  static func resultAttributes(_ result: ActionDispatchResult) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = ["action.result": .string(outcome(result))]
    if let code = diagnosticCode(result) { attributes["diagnostic.code"] = .string(code) }
    return attributes
  }

  static func diagnosticCode(_ result: ActionDispatchResult) -> String? {
    let code: String
    switch result {
    case .failed(let failure): code = failure.diagnostic.diagnosticCode
    case .unavailable(let reason): code = reason.diagnosticCode
    case .succeeded, .requiresConfirmation: return nil
    }
    let safe = ["no_workspace_tab", "composer_empty_draft", "composer_copy_failed",
      "composer_comment_unavailable", "composer_comment_source_unavailable", "composer_comment_open_failed"]
    return safe.contains(code) ? code : "composer_action_rejected"
  }

  @MainActor
  static func attributes(
    _ request: ActionRequest, context: ActionContextSnapshot, runtime: IbudoRuntime?,
    target: RemoteServersRuntime.ActionTarget? = nil
  ) -> [String: RuntimeTraceAttributeValue] {
    guard contains(request.id) else { return [:] }
    guard let tabID = context.workspaceTab?.id else {
      return ["composer.source_kind": .string("unavailable")]
    }
    let draft: ComposerDraft? = switch target ?? runtime?.remoteServers.routedActionTarget {
    case .local:
      runtime?.tabStore(containing: tabID)?.tabs.first(where: { $0.id == tabID })?
        .composerState.composerDraft
    case .forwarded(let graph):
      graph.composerProjection(for: tabID)?.composerDraft
    case .unavailable, nil:
      nil
    }
    guard let draft else { return ["composer.source_kind": .string("unavailable")] }
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "composer.comment_count": .number(Double(min(draft.sourceComments.count, 1_000_000))),
      "composer.has_body": .bool(!draft.bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty),
    ]
    if case .string(let id)? = request.payload["comment_id"],
      let comment = draft.sourceComments.first(where: { $0.id.rawValue == id }) {
      let kind: String = switch comment.location {
      case .ownerFile: "owner"
      case .local: "local"
      case .remote: "remote"
      }
      attributes["composer.source_kind"] = .string(kind + (comment.diffSide == nil ? "_file" : "_diff"))
    } else {
      attributes["composer.source_kind"] = .string(request.id.rawValue.hasPrefix("composer.comment.") ? "unavailable" : "draft")
    }
    return attributes
  }

  static func activity(
    _ result: ActionDispatchResult, request: ActionRequest, context: ActionContextSnapshot,
    trace: RuntimeTraceContext?
  ) -> ActivityEventDraft? {
    guard contains(request.id) else { return nil }
    let title: String
    switch request.id.rawValue {
    case "composer.copy": title = "Copy Composer"
    case "composer.clear": title = "Clear Composer"
    case "composer.comment.open": title = "Open Comment Source"
    default: title = "Delete Comment"
    }
    let succeeded = outcome(result) == "succeeded"
    return ActivityEventDraft(
      category: .system, eventType: "\(request.id.rawValue).\(outcome(result))",
      severity: succeeded ? .info : .warning,
      status: succeeded ? .succeeded : (outcome(result) == "failed" ? .failed : .blocked),
      summary: "\(title): \(outcome(result))", actionID: request.id, diagnosticCode: diagnosticCode(result),
      context: ActivityEventContext(
        workspaceTabID: context.workspaceTab?.id, scopeType: .action, scopeID: request.id.rawValue),
      metadata: ["result": .string(outcome(result))], traceID: trace?.traceID, spanID: trace?.spanID)
  }
}
