import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoServices

enum NativeChangesMutationActivity {
  static func draft(for mutation: NativeChangesMutation, paneID: PaneContentID,
    repositoryID: GitRepositoryID, operationID: GitOperationID,
    completion: GitOperationCompletion?, error: Error?) -> ActivityEventDraft? {
    let failure: Error?
    if let error { failure = error }
    else if case .failed(let error) = completion?.commandStartedDisposition { failure = error }
    else { failure = nil }
    if repositoryID.endpoint == .local {
      switch mutation {
      case .hunk: break
      case .revert:
        guard failure == nil, completion?.commandStartedDisposition == .succeeded else { return nil }
      case .all: return nil
      }
    }
    let failed = failure != nil
    let contractError = failure as? GitContractError
    let uncertain = completion?.outcomeUncertain == true || contractError?.diagnosticCode == "git_outcome_uncertain"
    let actionID: ActionID
    let summary: String
    switch mutation {
    case .hunk(let file, _, _):
      let unstaging = file.lane == .staged
      actionID = unstaging ? "git.unstage_hunk" : "git.stage_hunk"
      if uncertain { summary = "The hunk operation outcome is unknown. Refresh Git status before retrying." }
      else if failed { summary = "Could not \(unstaging ? "unstage" : "stage") the hunk. Refresh the diff before retrying." }
      else { summary = unstaging ? "Unstaged one hunk." : "Staged one hunk." }
    case .revert(let files):
      actionID = files.count == 1 ? "git.revert_file" : "git.revert_all"
      summary = failed ? "Could not revert unstaged changes." : "Reverted unstaged changes in \(files.count) file(s)."
    case .all(let lane):
      actionID = lane == .staged ? "git.unstage_all" : "git.stage_all"
      summary = failed ? "Git operation failed." : "Git operation completed."
    }
    let diagnosticCode = contractError?.diagnosticCode
      ?? (failure is CancellationError ? "git_changes_native_mutation_cancelled" : failed ? "git_changes_native_mutation_failed" : nil)
    var metadata: [String: ActivityMetadataValue] = [
      "operation_id": .string(operationID.rawValue), "request_id": .string(operationID.rawValue),
      "command_start_observed": .bool(completion?.commandStartObserved ?? (completion != nil)),
      "outcome_uncertain": .bool(uncertain)]
    if case .hunk(let file, let hunk, let anchorLine) = mutation {
      if repositoryID.endpoint == .local { metadata["display_name"] = .string(file.displayPath) }
      metadata.merge(GitHunkMutationDiagnostics.metadata(file: file, hunk: hunk,
        anchorLine: anchorLine, repositoryID: repositoryID, surface: "changes_pane"),
        uniquingKeysWith: { _, new in new })
    }
    return ActivityEventDraft(
      id: "changes-mutation:\(operationID.rawValue)", category: .git,
      eventType: "\(actionID.rawValue).\(failed ? "failed" : "succeeded")",
      severity: failed ? .error : .info, status: failed ? .failed : .succeeded,
      summary: summary, actionID: actionID, diagnosticCode: diagnosticCode,
      recovery: failed ? .needsUserAction : nil, attentionState: failed ? .unread : .none,
      context: ActivityEventContext(paneID: paneID, paneKind: .changes,
        repoPath: repositoryID.endpoint == .local ? repositoryID.root : nil,
        scopeType: .pane, scopeID: paneID.rawValue),
      metadata: metadata)
  }

  static func traceAttributes(for event: ActivityEventDraft) -> [String: RuntimeTraceAttributeValue] {
    var attributes = GitHunkMutationDiagnostics.traceAttributes(event.metadata.filter { $0.key.contains(".") })
    attributes["action.id"] = event.actionID.map { .string($0.rawValue) }
    attributes["pane.id"] = event.context.paneID.map { .string($0.rawValue) }
    attributes["pane.kind"] = .string("changes")
    if case .string(let id) = event.metadata["operation_id"] { attributes["operation.id"] = .string(id) }
    if case .string(let id) = event.metadata["request_id"] { attributes["request.id"] = .string(id) }
    if let code = event.diagnosticCode { attributes["diagnostic.code"] = .string(code) }
    return attributes
  }
}
