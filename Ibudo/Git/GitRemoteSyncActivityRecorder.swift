import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage

struct GitRemoteSyncActivityRecorder: Sendable {
  let store: (any ActivityEventSink)?
  let traceRecorder: RuntimeTraceRecorder

  func begin(
    operationID: GitOperationID, action: GitRemoteSyncAction,
    context: ActivityEventContext = ActivityEventContext()
  ) -> Date {
    let startedAt = Date()
    let actionID = Self.actionID(action)
    try? store?.submit(
      ActivityEventDraft(
        id: operationID.rawValue, occurredAt: startedAt, category: .git,
        eventType: "git.remote.started", severity: .info, status: .started,
        summary: "Git \(Self.actionName(action)) started.", actionID: actionID, context: context,
        metadata: Self.metadata(
          operationID: operationID, action: action, outcome: "started")))
    return startedAt
  }

  func trace(
    _ name: String, operationID: GitOperationID, action: GitRemoteSyncAction,
    status: RuntimeTraceStatus, diagnosticCode: String? = nil,
    refreshSlices: Set<GitRepositoryRefreshSlice>? = nil,
    outcome: GitRemoteSyncOutcome? = nil,
    commandStartDisposition: GitRemoteSyncCommandStartDisposition? = nil
  ) {
    var attributes = Self.traceAttributes(operationID: operationID, action: action)
    if let diagnosticCode { attributes["diagnostic.code"] = .string(diagnosticCode) }
    attributes["outcome"] = .string(outcome.map(Self.outcomeName) ?? "pending")
    attributes["command.start_disposition"] = .string(
      commandStartDisposition?.rawValue ?? "not_started")
    if let refreshSlices {
      attributes["refresh.domains"] = .string(
        refreshSlices.map(\.rawValue).sorted().joined(separator: ","))
    }
    traceRecorder.startSpan(name: name, category: .externalOperation, attributes: attributes)
      .finish(status: status)
  }

  func lifecycleObserver(
    operationID: GitOperationID, action: GitRemoteSyncAction
  ) -> GitRemoteSyncLifecycleObserver {
    let recorder = traceRecorder
    return { event in
      var attributes = Self.traceAttributes(operationID: operationID, action: action)
      attributes["outcome"] = .string(event.outcome.map(Self.outcomeName) ?? "pending")
      if let disposition = event.commandStartDisposition {
        attributes["command.start_disposition"] = .string(
          disposition == .started ? "started" : "not_started")
      }
      if let command = event.command { attributes["command.kind"] = .string(command.rawValue) }
      if let processOutcome = event.processOutcome {
        attributes["process.outcome"] = .string(processOutcome.rawValue)
      }
      if let code = event.diagnosticCode { attributes["diagnostic.code"] = .string(code) }
      let failed =
        event.phase == .commandFailed || event.phase == .preflightRejected
        || event.outcome.map { $0 != .succeeded } == true
      recorder.startSpan(
        name: "git.remote.\(event.phase.rawValue)", category: .externalOperation,
        attributes: attributes, startedAt: event.startedAt
      )
      .finish(status: failed ? .failed : .succeeded)
    }
  }

  func finish(
    operationID: GitOperationID, action: GitRemoteSyncAction,
    outcome: GitRemoteSyncOutcome, diagnosticCode: String, diagnosticMessage: String,
    refreshReconciliationFailed: Bool,
    commandStartDisposition: GitRemoteSyncCommandStartDisposition,
    startedAt: Date
  ) {
    let presentation = Self.presentation(
      outcome, refreshReconciliationFailed: refreshReconciliationFailed)
    var summary = "Git \(Self.actionName(action)): \(presentation.summary)"
    var message: String?
    let saysWhy =
      switch outcome {
      case .notApplied, .authenticationRequired: true
      default: false
      }
    if saysWhy {
      let reason = [
        GitRemoteSyncNotice.outcomeTitle(outcome, diagnosticCode: diagnosticCode),
        GitRemoteSyncNotice.outcomeDetail(
          outcome: outcome, diagnosticCode: diagnosticCode, diagnosticMessage: diagnosticMessage),
      ].compactMap(\.self).joined(separator: " ")
      summary = "Git \(Self.actionName(action)): \(reason)"
      // A summary keeps 200 characters.
      if summary.count > 200 { message = reason }
    }
    var metadata = Self.metadata(
      operationID: operationID, action: action, outcome: Self.outcomeName(outcome))
    metadata["command_started"] = .bool(commandStartDisposition == .started)
    metadata["duration_ms"] = .number(Date().timeIntervalSince(startedAt) * 1_000)
    try? store?.submitReclassification(
      ActivityEventReclassification(
        eventID: operationID.rawValue, expectedCategory: .git,
        eventType: refreshReconciliationFailed
          ? "git.remote.refresh_reconciliation_failed"
          : "git.remote.\(Self.outcomeName(outcome))",
        severity: presentation.severity, status: presentation.status,
        summary: summary, diagnosticCode: diagnosticCode,
        metadata: metadata, message: message))
  }

  static func actionID(_ action: GitRemoteSyncAction) -> ActionID {
    switch action {
    case .fetch: "git.fetch"
    case .fetchPrune: "git.fetch_prune"
    case .fetchAll: "git.fetch_all"
    case .pull: "git.pull"
    case .pullMerge: "git.pull_merge"
    case .pullRebase: "git.pull_rebase"
    case .push: "git.push"
    case .publish: "git.publish"
    case .deleteRemoteBranch: "git.delete_remote_branch"
    }
  }

  static func actionName(_ action: GitRemoteSyncAction) -> String {
    switch action {
    case .fetch: "fetch"
    case .fetchPrune: "fetch_prune"
    case .fetchAll: "fetch_all"
    case .pull: "pull"
    case .pullMerge: "pull_merge"
    case .pullRebase: "pull_rebase"
    case .push: "push"
    case .publish: "publish"
    case .deleteRemoteBranch: "delete_remote_branch"
    }
  }

  private static func metadata(
    operationID: GitOperationID, action: GitRemoteSyncAction, outcome: String
  ) -> [String: ActivityMetadataValue] {
    [
      "action": .string(actionName(action)),
      "operation_id": .string(operationID.rawValue),
      "outcome": .string(outcome),
    ]
  }

  private static func traceAttributes(
    operationID: GitOperationID, action: GitRemoteSyncAction
  ) -> [String: RuntimeTraceAttributeValue] {
    [
      "action": .string(actionName(action)),
      "operation.id": .string(operationID.rawValue),
    ]
  }

  private static func outcomeName(_ outcome: GitRemoteSyncOutcome) -> String {
    switch outcome {
    case .succeeded: "succeeded"
    case .notApplied: "not_applied"
    case .authenticationRequired: "authentication_required"
    case .needsUserAction: "needs_user_action"
    case .cancelled: "cancelled"
    case .timedOut: "timed_out"
    case .stale: "stale"
    case .unresolved: "unresolved"
    }
  }

  private static func presentation(
    _ outcome: GitRemoteSyncOutcome,
    refreshReconciliationFailed: Bool
  ) -> (status: ActivityEventStatus, severity: ActivityEventSeverity, summary: String) {
    if refreshReconciliationFailed {
      return (
        .blocked, .warning,
        "Remote operation succeeded, but the repository could not be refreshed afterwards."
      )
    }
    switch outcome {
    case .succeeded:
      return (.succeeded, .success, "completed.")
    case .authenticationRequired, .needsUserAction, .unresolved:
      return (.blocked, .warning, "requires user action.")
    case .notApplied, .cancelled, .timedOut, .stale:
      return (.failed, .error, "was not applied.")
    }
  }
}
