import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage

struct GitHubWorkflowActivityRecorder {
  let store: (any ActivityEventSink)?
  let traceRecorder: RuntimeTraceRecorder

  func begin(actionID: ActionID, operationID: String = UUID().uuidString,
    context: ActivityEventContext = ActivityEventContext(), displayName: String? = nil) -> String {
    try? store?.submit(
      ActivityEventDraft(
        id: operationID, category: .github, eventType: "\(actionID.rawValue).started",
        severity: .info, status: .started, summary: "\(Self.actionName(actionID)) started.",
        actionID: actionID, context: context,
        metadata: [
          "operation_id": .string(operationID), "result": .string("started"),
          "display_name": displayName.map(ActivityMetadataValue.string) ?? .null,
        ]
      ))
    return operationID
  }

  func finish(
    operationID: String, actionID: ActionID, outcome: GitHubMutationOutcome,
    diagnosticCode: String? = nil, message: String? = nil
  ) {
    let presentation = Self.presentation(for: outcome)
    try? store?.submitReclassification(
      ActivityEventReclassification(
        eventID: operationID, expectedCategory: .github, eventType: "\(actionID.rawValue).\(outcome.rawValue)",
        severity: presentation.severity, status: presentation.status,
        summary: "\(Self.actionName(actionID)): \(presentation.summary)", diagnosticCode: diagnosticCode,
        metadata: [
          "operation_id": .string(operationID), "result": .string(outcome.rawValue),
        ], message: message
      ), keepingDisplayName: true)
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "action.id": .string(actionID.rawValue), "operation.id": .string(operationID),
      "result": .string(outcome.rawValue),
    ]
    if let diagnosticCode {
      attributes["diagnostic.code"] = .string(diagnosticCode)
    }
    let span = traceRecorder.startSpan(
      name: "github.action.\(outcome.rawValue)", category: .action,
      attributes: attributes)
    switch outcome {
    case .applied: span.finish(status: .succeeded)
    case .notApplied: span.finish(status: .failed)
    case .unresolved: span.finish(status: .cancelled)
    }
  }

  private static func actionName(_ actionID: ActionID) -> String {
    switch actionID.rawValue {
    case "github.create_pull_request": "Create pull request"
    case "github.checkout_pull_request": "Check out pull request"
    case "github.close_pull_request": "Close pull request"
    case "github.merge_pull_request": "Merge pull request"
    case "github.refresh_pull_requests": "Refresh pull requests"
    case "github.open_create_pull_request_modal": "Prepare pull request"
    case "github.open_merge_pull_request_modal": "Prepare pull request merge"
    default: "GitHub operation"
    }
  }

  private static func presentation(
    for outcome: GitHubMutationOutcome
  ) -> (status: ActivityEventStatus, severity: ActivityEventSeverity, summary: String) {
    switch outcome {
    case .applied:
      return (.succeeded, .success, "completed.")
    case .notApplied:
      return (.failed, .error, "was not applied.")
    case .unresolved:
      return (.blocked, .warning, "requires reconciliation.")
    }
  }
}

@MainActor
extension GitHubWorkflowCoordinator {
  func beginActivity(actionID: ActionID, targetID: String? = nil, operationID: String = UUID().uuidString) -> String {
    let target = targetID.flatMap { targets[$0] }
    return activityRecorder.begin(actionID: actionID, operationID: operationID,
      context: ActivityEventContext(workspaceTabID: target?.workspaceTabID,
        repoPath: target.flatMap { $0.localRepositoryID.endpoint == .local ? $0.localRepositoryID.root : nil },
        scopeType: .repo),
      displayName: target?.pullRequest.map { "Pull request #\($0.id.number)" })
  }

  func finishActivity(
    operationID: String, actionID: ActionID, outcome: GitHubMutationOutcome,
    diagnosticCode: String? = nil, message: String? = nil
  ) {
    activityRecorder.finish(
      operationID: operationID, actionID: actionID, outcome: outcome,
      diagnosticCode: diagnosticCode, message: message)
  }
}
