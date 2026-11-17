import Foundation
import IbudoCore
import IbudoDiagnostics

extension GitFocusedRepoRuntimeModel {
  enum TraceState {
    case resolving
    case resolved
    case unavailable(GitFocusedRepoUnavailableReason)
    case stale

    var name: String {
      switch self {
      case .resolving:
        "git.focused_repo.resolving"
      case .resolved:
        "git.focused_repo.resolved"
      case .unavailable:
        "git.focused_repo.unavailable"
      case .stale:
        "git.focused_repo.stale_result_discarded"
      }
    }
  }

  func traceState(
    _ traceState: TraceState,
    target: GitFocusedRepoTarget?,
    requestID: GitRequestID?,
    repoRoot: String?
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "panel.mode": .string(PanelModeID.git.rawValue),
      "workspace.id": .string(workspaceID.rawValue),
      "workspace_tab.id": .string(workspaceTabID.rawValue),
    ]
    if let target {
      attributes["pane.id"] = .string(target.sourcePaneContentID.rawValue)
      if target.endpoint == nil || target.endpoint == .local {
        attributes["cwd.path"] = .string(displayPath(target.localCWD))
      }
      attributes["cwd.source"] = .string(target.cwdSource.rawValue)
      if (target.endpoint == nil || target.endpoint == .local), let providerGeneration = target.terminalProviderGeneration {
        attributes["provider.generation"] = .number(Double(providerGeneration))
      }
    }
    if let requestID {
      attributes["request.id"] = .string(requestID.rawValue)
    }
    attributes["context.generation"] = .number(Double(contextGeneration))
    if target?.endpoint == nil || target?.endpoint == .local, let repoRoot {
      attributes["repo.root"] = .string(displayPath(repoRoot))
    }
    if case .unavailable(let reason) = traceState {
      attributes["diagnostic.code"] = .string(reason.rawValue)
    }
    traceRecorder?.startSpan(
      name: traceState.name,
      category: .asyncService,
      attributes: attributes
    ).finish()
  }

  func traceAction(
    _ name: String,
    actionID: ActionID,
    rowPath: String?,
    diagnosticCode: String? = nil,
    refreshSlices: Set<GitRepositoryRefreshSlice>? = nil,
    retargetKind: String? = nil,
    cacheHit: Bool? = nil,
    retainedStaleData: Bool? = nil,
    staleResultReason: String? = nil,
    mutation: GitFocusedRepoMutation? = nil
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "action.id": .string(actionID.rawValue),
      "panel.mode": .string(PanelModeID.git.rawValue),
      "workspace.id": .string(workspaceID.rawValue),
      "workspace_tab.id": .string(workspaceTabID.rawValue),
    ]
    let context = mutation?.context ?? state.resolvedContext
    if let context {
      attributes["pane.id"] = .string(context.sourcePaneContentID.rawValue)
      if context.repositoryID.endpoint == .local {
        attributes["repo.root"] = .string(displayPath(context.repoRoot))
      }
      attributes["request.id"] = .string(context.requestID.rawValue)
      attributes["context.generation"] = .number(Double(context.contextGeneration))
    }
    if context?.repositoryID.endpoint == .local, let rowPath {
      attributes["file.path"] = .string(String(rowPath.prefix(160)))
    }
    if let diagnosticCode {
      attributes["diagnostic.code"] = .string(diagnosticCode)
    }
    if let mutation { attributes["operation.id"] = .string(mutation.operationID.rawValue) }
    if case .hunk(let hunk) = mutation {
      attributes.merge(GitHunkMutationDiagnostics.traceAttributes(GitHunkMutationDiagnostics.metadata(
        file: hunk.file, hunk: hunk.hunk, anchorLine: hunk.anchorLine,
        repositoryID: hunk.context.repositoryID, surface: "git_panel")), uniquingKeysWith: { _, new in new })
      attributes["request.id"] = .string(hunk.requestID.rawValue)
    }
    if let refreshSlices {
      attributes["refresh.slices"] = .string(
        refreshSlices.map(\.rawValue).sorted().joined(separator: ",")
      )
      attributes["refresh.mode"] = .string(
        state.resolvedContext?.snapshot == nil ? "cold_load" : "revalidation"
      )
      attributes["cache.hit"] = .bool(repositoryModel != nil)
      attributes["retargeting"] = .bool(isRetargeting)
    }
    if let retargetKind {
      attributes["retarget.kind"] = .string(retargetKind)
    }
    if let cacheHit {
      attributes["cache.hit"] = .bool(cacheHit)
    }
    if let retainedStaleData {
      attributes["stale_data.retained"] = .bool(retainedStaleData)
    }
    if let staleResultReason {
      attributes["stale_result.reason"] = .string(staleResultReason)
    }
    traceRecorder?.startSpan(name: name, category: .action, attributes: attributes)
      .finish(status: diagnosticCode == nil ? .succeeded : .failed)
  }

  func displayPath(_ path: String) -> String {
    let canonical = URL(fileURLWithPath: path).standardizedFileURL.path
    guard canonical.count > 160 else {
      return canonical
    }
    return "..." + canonical.suffix(157)
  }
}

extension GitFocusedRepoRuntimeModel {
  func recordMutationActivity(_ mutation: GitFocusedRepoMutation, execution: GitFocusedRepoMutationExecution) {
    let isLocal = mutation.context.repositoryID.endpoint == .local
    if isLocal {
      switch mutation {
      case .hunk: break // Outcomes belong to the operation, even after the sidebar retargets.
      case .commit(let value) where value.amend: break
      case .revert:
        guard case .succeeded(let completion) = execution,
          completion.commandStartedDisposition == .succeeded else { return }
      default: return
      }
    }
    let error: GitContractError?
    let commandStarted: Bool
    let uncertain: Bool
    switch execution {
    case .failed(let failure):
      error = failure
      commandStarted = false
      uncertain = failure.diagnosticCode == "git_outcome_uncertain"
    case .succeeded(let completion):
      if case .failed(let failure) = completion.commandStartedDisposition { error = failure }
      else { error = nil }
      commandStarted = completion.commandStartObserved ?? true
      uncertain = completion.outcomeUncertain
    }
    let recordsActionOutcome: Bool = switch mutation {
    case .hunk: true
    case .commit(let value): value.amend
    default: false
    }
    if recordsActionOutcome {
      traceAction("\(mutation.actionID.rawValue).\(error == nil ? "succeeded" : "failed")",
        actionID: mutation.actionID, rowPath: mutation.rowPath,
        diagnosticCode: error?.diagnosticCode, mutation: mutation)
    }
    let requestID: GitRequestID
    switch mutation {
    case .file(let value): requestID = value.requestID
    case .fileBatch(let value): requestID = value.requestID
    case .bulk(let value): requestID = value.requestID
    case .revert(let value): requestID = value.requestID
    case .hunk(let value): requestID = value.requestID
    case .commit(let value): requestID = value.requestID
    }
    let context = mutation.context
    if uncertain {
      uncertainFailuresByRepository[context.repositoryID] = GitFocusedRepoInlineFailure(
        actionID: mutation.actionID, diagnosticCode: "git_outcome_uncertain",
        message: "The Git operation outcome is unknown.", recovery: "Refresh Git status before another operation.")
    }
    let summary: String
    if case .revert(let value) = mutation {
      summary = error == nil ? "Reverted unstaged changes in \(value.files.count) file(s)." : "Could not revert unstaged changes."
    } else if case .hunk(let value) = mutation {
      if uncertain {
        summary = "The hunk \(value.file.lane == .staged ? "unstaging" : "staging") outcome is unknown. Refresh Git status before retrying."
      } else if error != nil {
        summary = mutation.failureMessage
      } else {
        summary = value.file.lane == .staged ? "Unstaged one hunk." : "Staged one hunk."
      }
    } else if case .commit(let value) = mutation, value.amend {
      summary = error == nil ? "Amended the last commit." : mutation.failureMessage
    } else { summary = error == nil ? "Git operation completed." : "Git operation failed." }
    var metadata: [String: ActivityMetadataValue] = [
      "operation_id": .string(mutation.operationID.rawValue), "request_id": .string(requestID.rawValue),
      "command_start_observed": .bool(commandStarted), "outcome_uncertain": .bool(uncertain)]
    if case .hunk(let value) = mutation {
      if context.repositoryID.endpoint == .local { metadata["display_name"] = .string(value.file.displayPath) }
      metadata.merge(GitHunkMutationDiagnostics.metadata(file: value.file, hunk: value.hunk,
        anchorLine: value.anchorLine, repositoryID: context.repositoryID, surface: "git_panel"),
        uniquingKeysWith: { _, new in new })
    }
    recordActivity?(ActivityEventDraft(
      category: .git, eventType: "\(mutation.actionID.rawValue).\(error == nil ? "succeeded" : "failed")",
      severity: error == nil ? .info : .error, status: error == nil ? .succeeded : .failed,
      summary: summary,
      actionID: mutation.actionID, diagnosticCode: error?.diagnosticCode,
      recovery: error == nil ? nil : .needsUserAction, attentionState: error == nil ? .none : .unread,
      context: ActivityEventContext(workspaceID: context.workspaceID, workspaceTabID: context.workspaceTabID,
        paneID: context.sourcePaneContentID,
        paneTitle: context.repositoryID.endpoint == .local ? context.sourcePaneTitle : nil,
        repoPath: context.repositoryID.endpoint == .local ? context.repoRoot : nil, scopeType: .panel, scopeID: PanelModeID.git.rawValue),
      metadata: metadata))
  }
}

#if DEBUG
extension GitFocusedRepoRuntimeModel {
  func traceRetargetDifference(from old: GitFocusedRepoTarget?, to next: GitFocusedRepoTarget) {
    let fields: [(String, Bool)] = [
      ("endpoint", old?.endpoint != next.endpoint), ("execution_id", old?.executionID != next.executionID),
      ("workspace", old?.workspaceID != next.workspaceID), ("tab", old?.workspaceTabID != next.workspaceTabID),
      ("pane", old?.sourcePaneContentID != next.sourcePaneContentID), ("cwd", old?.localCWD != next.localCWD),
      ("cwd_source", old?.cwdSource != next.cwdSource),
      ("provider_generation", old?.terminalProviderGeneration != next.terminalProviderGeneration)]
    traceRecorder?.startSpan(name: "debug.git_reset.retarget", category: .action, attributes: [
      "pane.id": .string(next.sourcePaneContentID.rawValue),
      "changed.fields": .string(fields.filter(\.1).map(\.0).joined(separator: ",")),
      "context.generation.old": .number(Double(contextGeneration)),
      "context.generation.new": .number(Double(contextGeneration + 1)),
      "provider.generation.old": .number(Double(old?.terminalProviderGeneration ?? 0)),
      "provider.generation.new": .number(Double(next.terminalProviderGeneration ?? 0))
    ]).finish(status: .succeeded)
  }
}
#endif
