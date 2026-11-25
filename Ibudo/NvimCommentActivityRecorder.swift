import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime

@MainActor
enum NvimCommentActivityRecorder {
  static func recordLocalFailure(
    request: LocalControlRequest, response: LocalControlResponse,
    workspaceStore: WorkspaceStore, activityEventStore: any ActivityEventSink
  ) {
    let address = request.address
    let paneID: PaneContentID?
    if let raw = address?.originPane ?? address?.pane,
      case .pane(let id) = try? LocalControlHandle.parse(raw) {
      paneID = PaneContentID(id)
    } else { paneID = nil }
    let owner = paneID.flatMap { workspaceStore.workspace(containingPaneContentID: $0) }
    let tab = owner?.tabStore.tabs.first { tab in
      tab.paneContents.contains { $0.id == paneID }
    }
    var workspaceID = owner?.workspaceID
    var tabID = tab?.id
    if workspaceID == nil, let raw = address?.originWorkspace ?? address?.workspace,
      case .workspace(let id) = try? LocalControlHandle.parse(raw) { workspaceID = WorkspaceID(id) }
    if tabID == nil, let raw = address?.originWorkspaceTab ?? address?.workspaceTab,
      case .tab(let id) = try? LocalControlHandle.parse(raw) { tabID = WorkspaceTabID(id) }
    // Response diagnostics are app codes; never copy response detail or action payload.
    let code = response.error?.diagnosticCode ?? response.error?.code.rawValue ?? "rejected"
    let knownCodes: Set<String> = [
      "nvim_comment_id_collision", "invalid_nvim_comment", "nvim_path_outside_trusted_context",
      "nvim_instance_missing", "nvim_instance_mismatch", "app_boot_id_mismatch",
      "pane_not_found", "workspace_not_found", "workspace_tab_not_found",
      "origin_workspace_mismatch", "origin_workspace_tab_mismatch", "origin_pane_mismatch",
      "workspace_stale", "workspace_tab_stale", "pane_stale", "unsupported_source_tool",
    ]
    record(
      transport: "local", reason: knownCodes.contains(code) ? code : "comment_rejected",
      context: ActivityEventContext(
        workspaceID: workspaceID, workspaceTabID: tabID, paneID: paneID),
      requestID: request.requestID, activityEventStore: activityEventStore)
  }

  static func recordRemoteFailure(
    _ event: TerminalRuntimeTraceEvent, activityEventStore: any ActivityEventSink,
    spanContext: RuntimeTraceContext
  ) {
    guard event.metadataAttributes["remote_tool_operation"] == "nvim_comment",
      ["rejected", "unavailable"].contains(event.metadataAttributes["remote_tool_result"] ?? "")
    else { return }
    let reason = event.metadataAttributes["diagnostic.code"]
      .flatMap(RemoteToolBridgeDiagnosticReason.init(rawValue:))?.rawValue ?? "comment_rejected"
    record(
      transport: "remote", reason: reason,
      context: ActivityEventContext(workspaceTabID: event.workspaceTabID, paneID: event.paneContentID),
      requestID: event.metadataAttributes["request.id"], activityEventStore: activityEventStore,
      spanContext: spanContext)
  }

  private static func record(
    transport: String, reason: String, context: ActivityEventContext, requestID: String?,
    activityEventStore: any ActivityEventSink, spanContext: RuntimeTraceContext? = nil
  ) {
    let uncertain = reason == "acknowledgement_failed"
    let message = uncertain
      ? "The comment may already be in the draft. Run :IbudoCommentRetry in Neovim; its ID prevents duplicates."
      : "Review the error in Neovim, refresh its Ibudo connection, then run :IbudoCommentRetry."
    var metadata: [String: ActivityMetadataValue] = ["transport": .string(transport)]
    if let requestID { metadata["request.id"] = .string(String(requestID.prefix(128))) }
    _ = ActivityLaunchRecorder.append(ActivityEventDraft(
      category: transport == "remote" ? .ssh : .terminal,
      eventType: "nvim.comment.failed", severity: .warning, status: .failed,
      summary: uncertain ? "Neovim comment acknowledgement failed" : "Neovim comment rejected",
      message: message, actionID: "tool.nvim.add_comment", diagnosticCode: reason,
      recovery: .needsUserAction, context: context, metadata: metadata,
      traceID: spanContext?.traceID, spanID: spanContext?.spanID), store: activityEventStore)
  }
}
