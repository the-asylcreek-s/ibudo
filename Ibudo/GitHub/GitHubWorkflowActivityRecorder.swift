import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage

struct GitHubWorkflowActivityRecorder {
  let store: ActivityEventStore
  let traceRecorder: RuntimeTraceRecorder

  func begin(actionID: ActionID) -> String {
    let operationID = UUID().uuidString
    _ = try? store.append(
      ActivityEventDraft(
        id: operationID, category: .github, eventType: "\(actionID.rawValue).started",
        severity: .info, status: .started, summary: "GitHub operation started.",
        actionID: actionID,
        metadata: [
          "operation_id": .string(operationID), "result": .string("started"),
        ]
      ))
    return operationID
  }

  func finish(
    operationID: String, actionID: ActionID, outcome: GitHubMutationOutcome,
    diagnosticCode: String? = nil
  ) {
    let presentation = Self.presentation(for: outcome)
    _ = try? store.reclassify(
      GitHubActivityEventReclassification(
        eventID: operationID, eventType: "\(actionID.rawValue).\(outcome.rawValue)",
        severity: presentation.severity, status: presentation.status,
        summary: presentation.summary, diagnosticCode: diagnosticCode,
        metadata: [
          "operation_id": .string(operationID), "result": .string(outcome.rawValue),
        ]
      ))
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

  private static func presentation(
    for outcome: GitHubMutationOutcome
  ) -> (status: ActivityEventStatus, severity: ActivityEventSeverity, summary: String) {
    switch outcome {
    case .applied:
      return (.succeeded, .success, "GitHub operation completed.")
    case .notApplied:
      return (.failed, .error, "GitHub operation was not applied.")
    case .unresolved:
      return (.blocked, .warning, "GitHub operation requires reconciliation.")
    }
  }
}
