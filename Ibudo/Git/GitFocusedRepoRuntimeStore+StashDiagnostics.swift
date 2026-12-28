import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices

struct GitStashMutationEvidence {
  let requestID: GitRequestID
  let sourceFingerprint: String
  let presentationGeneration: Int?
  let originatingReceipt: GitSidebarRefreshReceipt?
  let startedAt: ContinuousClock.Instant
  var displayName: String? = nil
}

@MainActor
extension GitFocusedRepoRuntimeStore {
  func prepareOrPerformStashAction(
    _ request: GitStashActionRequest,
    target: GitFocusedRepoStashActionTarget,
    service: GitStashMutationService,
    model: GitFocusedRepoRuntimeModel,
    resolved: GitFocusedRepoContext,
    evidence: GitStashMutationEvidence
  ) async -> ActionDispatchResult {
    do {
      let preflight = try await service.prepare(request)
      guard let originatingReceipt = evidence.originatingReceipt,
        matchesCurrentFollowedReceipt(originatingReceipt)
      else {
        if let confirmationID = preflight.confirmationID {
          _ = await service.cancelConfirmation(confirmationID)
        }
        return await finishStashMutationDispatch(
          .refused(stashAuthorizationStale(repoRoot: resolved.repoRoot)),
          actionID: request.action.actionID,
          operationID: request.operationID,
          model: model,
          resolved: resolved,
          evidence: evidence,
          originatingPresentationGeneration: target.presentationGeneration
        )
      }
      if preflight.requiresConfirmation, let confirmationID = preflight.confirmationID {
        issuedStashConfirmations[confirmationID.rawValue] = GitFocusedRepoIssuedStashConfirmation(
          service: service,
          action: request.action,
          target: target
        )
        recordStashTrace(
          actionID: request.action.actionID,
          operationID: request.operationID,
          evidence: evidence,
          context: resolved,
          confirmationPhase: "prompt_required",
          refreshSlices: [],
          result: "requires_confirmation",
          diagnosticCode: nil
        )
        return .requiresConfirmation(
          stashConfirmationPrompt(
            action: request.action,
            target: target,
            confirmationID: confirmationID
          ))
      }
      GitBellRun(
        stash: request.action.actionID, operationID: request.operationID, context: resolved
      ).began()
      return await finishStashMutationDispatch(
        await service.perform(
          request,
          authorization: stashMutationAuthorization(for: originatingReceipt)
        ),
        actionID: request.action.actionID,
        operationID: request.operationID,
        model: model,
        resolved: resolved,
        evidence: evidence,
        originatingPresentationGeneration: target.presentationGeneration
      )
    } catch {
      let failure =
        error as? GitContractError
        ?? GitContractError(
          code: .commandFailed,
          repoRoot: resolved.repoRoot,
          operationFamily: .stash,
          diagnosticCode: "git_stash_preflight_failed",
          retrySuitability: .retryable,
          message: "Git stash preflight failed."
        )
      return await finishStashMutationDispatch(
        .refused(failure),
        actionID: request.action.actionID,
        operationID: request.operationID,
        model: model,
        resolved: resolved,
        evidence: evidence,
        originatingPresentationGeneration: target.presentationGeneration
      )
    }
  }

  func stashOriginReceipt(_ context: GitFocusedRepoContext) -> GitSidebarRefreshReceipt? {
    model(for: context.workspaceTabID)?.sidebarReceipt(for: context)
  }

  func nativeTargetStale() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The selected Git item is no longer current. Refresh and use the current row.",
      diagnosticCode: "git_captured_source_stale"
    )
  }

  func stashOperationPending() -> ActionUnavailable {
    ActionUnavailable(
      reason: "A stash operation is already in progress for this repository.",
      diagnosticCode: "git_stash_operation_pending"
    )
  }

  func stashFinalPreflightChanged(_ error: GitContractError) -> Bool {
    [
      "git_stash_confirmation_required",
      "git_stash_confirmation_stale",
      "git_stash_confirmation_mismatch",
      "git_stash_confirmation_replayed",
      "git_stash_selector_stale",
      "git_stash_authorization_stale",
    ].contains(error.diagnosticCode)
  }

  func stashAuthorizationStale(repoRoot: String) -> GitContractError {
    GitContractError(
      code: .commandFailed,
      repoRoot: repoRoot,
      operationFamily: .stash,
      diagnosticCode: "git_stash_authorization_stale",
      retrySuitability: .retryAfterUserAction,
      message: "The followed repository changed before Git could start."
    )
  }

  func stashRefusalTitle(_ action: GitStashActionKind) -> String {
    switch action {
    case .apply: "Stash was not applied"
    case .pop: "Stash was not popped"
    case .drop: "Stash was not dropped"
    }
  }

  func stashConfirmationPrompt(
    action: GitStashActionKind,
    target: GitFocusedRepoStashActionTarget,
    confirmationID: GitStashConfirmationID
  ) -> ActionConfirmationPrompt {
    let name = action.rawValue.capitalized
    let subject = String(target.entry.subject.prefix(80))
    return ActionConfirmationPrompt(
      id: confirmationID.rawValue,
      title: "\(name) Stash",
      message: "\(name) \(target.entry.ref): \(subject)?",
      destructive: action == .drop
    )
  }

  func publishStashFailure(
    model: GitFocusedRepoRuntimeModel,
    operationID: GitOperationID,
    actionID: ActionID,
    error: GitContractError,
    finished: Bool = false
  ) {
    let hasConflicts = error.diagnosticCode == "git_stash_conflicts"
    model.publishStashFailure(
      operationID: operationID,
      actionID: actionID,
      diagnosticCode: error.diagnosticCode,
      title: finished
        ? stashFinishedTitle(actionID)
        : hasConflicts ? error.message : stashFailureTitle(actionID),
      message: finished
        ? error.message
        : hasConflicts
          ? "Resolve the conflicts in the Diff tab."
          : error.diagnosticCode == "git_stash_failed"
            ? error.message
            : "Review the current repository state and try again."
    )
  }

  func stashFinishedTitle(_ actionID: ActionID) -> String {
    switch actionID.rawValue {
    case "git.apply_stash": "Stash was applied"
    case "git.pop_stash": "Stash was popped"
    case "git.drop_stash": "Stash was dropped"
    default: "Stash was created"
    }
  }

  func stashFailureTitle(_ actionID: ActionID) -> String {
    switch actionID.rawValue {
    case "git.apply_stash": "Stash was not applied"
    case "git.pop_stash": "Stash was not popped"
    case "git.drop_stash": "Stash was not dropped"
    default: "Stash was not created"
    }
  }

  func recordStashActivity(
    actionID: ActionID,
    operationID: GitOperationID,
    evidence: GitStashMutationEvidence,
    succeeded: Bool,
    error: GitContractError?,
    finished: Bool = false,
    context: GitFocusedRepoContext
  ) {
    let operation: String = switch actionID.rawValue {
    case "git.apply_stash": "Apply stash"
    case "git.pop_stash": "Pop stash"
    case "git.drop_stash": "Drop stash"
    default: "Create stash"
    }
    recordActivity?(
      ActivityEventDraft(
        category: .git,
        eventType: "\(actionID.rawValue).\(succeeded ? "succeeded" : "failed")",
        severity: succeeded ? .info : .error,
        status: succeeded ? .succeeded : .failed,
        summary: error?.diagnosticCode == "git_stash_conflicts"
          ? "\(operation): applied with conflicts. The stash was kept."
          : finished
            ? "\(operation): completed, but the repository could not be refreshed afterwards."
            : "\(operation): \(succeeded ? "completed" : "failed").",
        actionID: actionID,
        diagnosticCode: error?.diagnosticCode,
        recovery: succeeded ? nil : .retryable,
        attentionState: succeeded ? .none : .unread,
        context: ActivityEventContext(
          workspaceID: context.workspaceID,
          workspaceTabID: context.workspaceTabID,
          paneID: context.sourcePaneContentID,
          paneTitle: context.repositoryID.endpoint == .local ? context.sourcePaneTitle : nil,
          repoPath: context.repositoryID.endpoint == .local ? context.repoRoot : nil,
          scopeType: .panel,
          scopeID: PanelModeID.git.rawValue
        ),
        metadata: [
          "repository_identity": .string(
            DiffPaneRuntimeDiagnostic.repositoryIdentity(for: context.repoRoot)),
          "surface_receipt": .string(
            "\(context.workspaceTabID.rawValue):\(context.sourcePaneContentID.rawValue)"),
          "source_kind": .string("stash"),
          "opaque_source_fingerprint": .string(evidence.sourceFingerprint),
          "operation_family": .string(GitOperationFamily.stash.rawValue),
          "display_name": context.repositoryID.endpoint == .local
            ? evidence.displayName.map(ActivityMetadataValue.string) ?? .null : .null,
          "operation_id": .string(operationID.rawValue),
          "request_id": .string(evidence.requestID.rawValue),
          "context_generation": .number(Double(context.contextGeneration)),
          "presentation_generation": .number(Double(evidence.presentationGeneration ?? -1)),
          "duration_ms": .number(stashDurationMilliseconds(since: evidence.startedAt)),
        ]
      ))
  }

  func recordStashTrace(
    actionID: ActionID,
    operationID: GitOperationID,
    evidence: GitStashMutationEvidence,
    context: GitFocusedRepoContext,
    confirmationPhase: String,
    refreshSlices: Set<GitRepositoryRefreshSlice>,
    result: String,
    diagnosticCode: String?
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "repository.identity": .string(
        DiffPaneRuntimeDiagnostic.repositoryIdentity(for: context.repoRoot)),
      "surface.receipt": .string(
        "\(context.workspaceTabID.rawValue):\(context.sourcePaneContentID.rawValue)"),
      "source.kind": .string("stash"),
      "source.fingerprint": .string(evidence.sourceFingerprint),
      "operation.family": .string(GitOperationFamily.stash.rawValue),
      "request.id": .string(evidence.requestID.rawValue),
      "operation.id": .string(operationID.rawValue),
      "context.generation": .number(Double(context.contextGeneration)),
      "presentation.generation": .number(Double(evidence.presentationGeneration ?? -1)),
      "confirmation.phase": .string(confirmationPhase),
      "refresh.slices": .string(
        refreshSlices.map(\.rawValue).sorted().joined(separator: ",")),
      "duration.ms": .number(stashDurationMilliseconds(since: evidence.startedAt)),
      "result": .string(result),
    ]
    if let diagnosticCode {
      attributes["diagnostic.code"] = .string(diagnosticCode)
    }
    let span = traceRecorder?.startSpan(
      name: "git.stash.mutation",
      category: .action,
      attributes: attributes
    )
    switch result {
    case "started", "requires_confirmation", "succeeded":
      span?.finish(status: .succeeded)
    case "cancelled":
      span?.cancel()
    default:
      span?.finish(status: .failed)
    }
  }

  private func stashDurationMilliseconds(since startedAt: ContinuousClock.Instant) -> Double {
    let components = startedAt.duration(to: .now).components
    let milliseconds =
      Double(components.seconds) * 1_000
      + Double(components.attoseconds) / 1_000_000_000_000_000
    return max(milliseconds, 0.001)
  }

  /// Ends the bell's run too, and marks the failure as told so the palette does not repeat it.
  func toldStashFailure(
    _ error: GitContractError, actionID: ActionID, operationID: GitOperationID,
    model: GitFocusedRepoRuntimeModel, context: GitFocusedRepoContext, finished: Bool = false
  ) -> ActionDispatchFailure {
    let run = GitBellRun(stash: actionID, operationID: operationID, context: context)
    let shown = model.panelShowsFailure(actionID, error.diagnosticCode)
    var failure = stashFailure(actionID: actionID, error: error, finished: finished)
    failure.isAlreadyTold =
      if finished {
        run.report(stashFinishedTitle(actionID), detail: error.message, shownElsewhere: shown)
      } else if error.diagnosticCode == "git_stash_conflicts" {
        run.report("Stash applied with conflicts", detail: error.message, shownElsewhere: shown)
      } else if stashFinalPreflightChanged(error) {
        run.report(run.failedTitle, detail: stashRepositoryChanged, shownElsewhere: shown)
      } else {
        run.failed(error, shownElsewhere: shown)
      }
    return failure
  }

  var stashRepositoryChanged: String {
    "The repository changed before Git could start. Review the current changes and try again."
  }

  func stashFailure(
    actionID: ActionID,
    error: GitContractError,
    finished: Bool = false
  ) -> ActionDispatchFailure {
    let message = finished
      ? "\(stashFinishedTitle(actionID)). \(error.message)"
      : error.diagnosticCode == "git_stash_conflicts" ? error.message : nil
    return stashFailure(
      actionID: actionID, diagnosticCode: error.diagnosticCode, message: message)
  }

  func stashFailure(
    actionID: ActionID,
    diagnosticCode: String,
    message: String? = nil
  ) -> ActionDispatchFailure {
    let message = message ?? "Git stash operation failed."
    return ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID,
        domain: .git,
        severity: .error,
        recovery: .retryable,
        message: message,
        diagnosticCode: diagnosticCode
      )
    )
  }
}
