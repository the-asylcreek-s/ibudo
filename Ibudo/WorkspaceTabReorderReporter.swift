import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage

@MainActor
struct WorkspaceTabReorderReporter {
  let traceRecorder: RuntimeTraceRecorder
  let activityStore: any ActivityEventSink

  func record(
    tabID: WorkspaceTabID, beforeTabID: WorkspaceTabID?, workspaceID: WorkspaceID?,
    oldPosition: Int?, newPosition: Int?, changed: Bool
  ) {
    emit(
      tabID: tabID, beforeTabID: beforeTabID, workspaceID: workspaceID,
      destination: beforeTabID == nil ? "end" : "before_tab",
      oldPosition: oldPosition, newPosition: newPosition,
      outcome: changed ? "succeeded" : "unchanged",
      summary: changed
        ? "Moved workspace tab from position \(oldPosition ?? 0) to \(newPosition ?? 0)"
        : "Workspace tab order unchanged")
  }

  func recordCancellation(_ event: WorkspaceTabDragCancellation, workspaceID: WorkspaceID) {
    emit(
      tabID: event.tabID, beforeTabID: event.beforeTabID, workspaceID: workspaceID,
      destination: event.hadDestination
        ? (event.beforeTabID == nil ? "end" : "before_tab") : "none",
      oldPosition: event.oldPosition, newPosition: event.oldPosition,
      outcome: "cancelled", summary: "Workspace tab drag cancelled",
      reason: event.reason.rawValue, proposedPosition: event.proposedPosition)
  }

  private func emit(
    tabID: WorkspaceTabID, beforeTabID: WorkspaceTabID?, workspaceID: WorkspaceID?,
    destination: String, oldPosition: Int?, newPosition: Int?, outcome: String,
    summary: String, reason: String? = nil, proposedPosition: Int? = nil
  ) {
    // Only identities and positions are recorded, never tab titles or terminal content.
    let attributes: [String: RuntimeTraceAttributeValue] = [
      "action.id": .string("workspace_tab.reorder"),
      "workspace.id": workspaceID.map { .string($0.rawValue) } ?? .null,
      "workspace_tab.id": .string(tabID.rawValue),
      "reorder.before_tab_id": beforeTabID.map { .string($0.rawValue) } ?? .null,
      "reorder.destination": .string(destination),
      "reorder.old_position": oldPosition.map { .number(Double($0)) } ?? .null,
      "reorder.new_position": newPosition.map { .number(Double($0)) } ?? .null,
      "reorder.position_base": .number(1),
      "reorder.outcome": .string(outcome),
      "reorder.cancellation_reason": reason.map { .string($0) } ?? .null,
      "reorder.proposed_position": proposedPosition.map { .number(Double($0)) } ?? .null,
    ]
    let span = traceRecorder.startSpan(
      name: outcome == "cancelled" ? "workspace_tab.reorder.cancelled" : "workspace_tab.reorder",
      category: .action, attributes: attributes)
    var metadata: [String: ActivityMetadataValue] = [:]
    for (key, value) in attributes {
      switch value {
      case .string(let value): metadata[key] = .string(value)
      case .number(let value): metadata[key] = .number(value)
      case .bool(let value): metadata[key] = .bool(value)
      case .null: metadata[key] = .null
      }
    }
    let draft = ActivityEventDraft(
      category: .system, eventType: "workspace_tab.reorder.\(outcome)", severity: .info,
      status: outcome == "cancelled" ? .blocked : .succeeded,
      summary: summary, actionID: "workspace_tab.reorder", attentionState: .none,
      context: ActivityEventContext(
        workspaceID: workspaceID, workspaceTabID: tabID, scopeType: .tab, scopeID: tabID.rawValue),
      metadata: metadata, traceID: span.context.traceID, spanID: span.context.spanID)
    if ActivityLaunchRecorder.append(
      draft, store: activityStore, runtimeTraceRecorder: traceRecorder) != nil
    {
      span.addEvent(name: "activity_event.append.failed")
    }
    if outcome == "cancelled" { span.cancel() } else { span.finish(status: .succeeded) }
  }
}
