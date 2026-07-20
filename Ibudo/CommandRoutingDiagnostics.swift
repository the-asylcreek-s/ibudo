import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics

@MainActor
extension CommandRoutingLaunchBootstrap {
  static func recordDispatchResult(
    _ result: ActionDispatchResult,
    request: ActionRequest,
    context: ActionContextSnapshot,
    traceContext: RuntimeTraceContext? = nil,
    recorder: AppLifecycleRecording,
    recordActivity: CommandRoutingActivityRecorder
  ) {
    guard !SSHSecretInsertionActionID.contains(request.id) else { return }
    let draft: ActivityEventDraft?
    switch result {
    case .succeeded:
      return
    case .unavailable(let unavailable):
      recordDispatchLifecycleWarning(result, request: request, recorder: recorder)
      draft = ActivityLaunchRecorder.draft(
        forUnavailableActionID: request.id,
        reason: unavailable.reason,
        diagnosticCode: unavailable.diagnosticCode,
        context: context,
        traceContext: traceContext
      )
    case .requiresConfirmation(let prompt):
      recordDispatchLifecycleWarning(result, request: request, recorder: recorder)
      draft = ActivityLaunchRecorder.draft(
        forConfirmationRequiredActionID: request.id,
        prompt: prompt,
        context: context,
        traceContext: traceContext
      )
    case .failed(let failure):
      recordDispatchLifecycleWarning(result, request: request, recorder: recorder)
      draft = ActivityLaunchRecorder.draft(
        for: failure, context: context, traceContext: traceContext)
    }

    if let draft {
      recordActivity(draft)
    }
  }

  static func recordDispatchLifecycleWarning(
    _ result: ActionDispatchResult,
    request: ActionRequest,
    recorder: AppLifecycleRecording
  ) {
    guard !SSHSecretInsertionActionID.contains(request.id) else { return }
    switch result {
    case .succeeded:
      return
    case .unavailable(let unavailable):
      let message =
        "command_routing.dispatch.unavailable " + "action_id=\(request.id.rawValue) "
        + "diagnostic_code=\(unavailable.diagnosticCode)"
      recorder.record(.warning(message))
    case .requiresConfirmation:
      let message =
        "command_routing.dispatch.requires_confirmation " + "action_id=\(request.id.rawValue)"
      recorder.record(.warning(message))
    case .failed(let failure):
      let message =
        "command_routing.dispatch.failed " + "action_id=\(failure.diagnostic.actionID.rawValue) "
        + "diagnostic_code=\(failure.diagnostic.diagnosticCode)"
      recorder.record(.warning(message))
    }
  }

  static func recordShortcutDiagnostics(
    _ runtime: CommandRoutingRuntime,
    recorder: AppLifecycleRecording
  ) {
    for diagnostic in runtime.diagnostics {
      recorder.record(.warning(shortcutDiagnosticMessage(diagnostic)))
    }

    for diagnostic in runtime.conflictDiagnostics {
      recorder.record(.warning(shortcutConflictMessage(diagnostic)))
    }
  }

  private static func shortcutDiagnosticMessage(
    _ diagnostic: ShortcutResolutionDiagnostic
  ) -> String {
    switch diagnostic {
    case .unknownActionID(let actionID, let context, let shortcut):
      return shortcutDiagnosticMessage(
        actionID: actionID,
        context: context,
        shortcut: shortcut,
        diagnosticCode: "unknown_action_id"
      )
    case .unknownLeaderActionID(let actionID, let context, let sequence):
      return leaderDiagnosticMessage(
        actionID: actionID,
        context: context,
        sequence: sequence,
        diagnosticCode: "invalid_leader_action_id"
      )
    case .invalidPayload(let actionID, let context, let shortcut, let failure):
      return shortcutDiagnosticMessage(
        actionID: actionID,
        context: context,
        shortcut: shortcut,
        diagnosticCode: shortcutDiagnosticCode(for: failure)
      )
    case .invalidLeaderPayload(let actionID, let context, let sequence, _):
      return leaderDiagnosticMessage(
        actionID: actionID,
        context: context,
        sequence: sequence,
        diagnosticCode: "invalid_leader_payload"
      )
    case .ineligibleActionID(let actionID, let context, let shortcut):
      return shortcutDiagnosticMessage(
        actionID: actionID,
        context: context,
        shortcut: shortcut,
        diagnosticCode: "ineligible_action_id"
      )
    case .ineligibleLeaderActionID(let actionID, let context, let sequence):
      return leaderDiagnosticMessage(
        actionID: actionID,
        context: context,
        sequence: sequence,
        diagnosticCode: "ineligible_leader_action_id"
      )
    case .deprecatedAlias(let alias, let canonicalID, let context, let shortcut):
      return "command_routing.shortcut.invalid action_id=\(canonicalID.rawValue) "
        + "context=\(context.rawValue) shortcut=\(shortcut.normalized) "
        + "diagnostic_code=deprecated_alias alias=\(alias.rawValue)"
    case .deprecatedLeaderAlias(let alias, let canonicalID, let context, let sequence):
      return "command_routing.leader.invalid action_id=\(canonicalID.rawValue) "
        + "context=\(context.rawValue) leader_sequence=\(leaderSequenceLabel(sequence)) "
        + "diagnostic_code=deprecated_leader_alias alias=\(alias.rawValue)"
    }
  }

  private static func shortcutDiagnosticMessage(
    actionID: ActionID,
    context: KeymapContext,
    shortcut: Shortcut,
    diagnosticCode: String
  ) -> String {
    "command_routing.shortcut.invalid action_id=\(actionID.rawValue) "
      + "context=\(context.rawValue) shortcut=\(shortcut.normalized) "
      + "diagnostic_code=\(diagnosticCode)"
  }

  private static func leaderDiagnosticMessage(
    actionID: ActionID,
    context: KeymapContext,
    sequence: LeaderSequence,
    diagnosticCode: String
  ) -> String {
    "command_routing.leader.invalid action_id=\(actionID.rawValue) "
      + "context=\(context.rawValue) leader_sequence=\(leaderSequenceLabel(sequence)) "
      + "diagnostic_code=\(diagnosticCode)"
  }

  private static func shortcutDiagnosticCode(
    for failure: ActionRequestValidationFailure
  ) -> String {
    switch failure {
    case .unknownActionID:
      "unknown_action_id"
    case .unknownPayloadKey:
      "unknown_payload_key"
    case .wrongPayloadType:
      "wrong_payload_type"
    case .missingRequiredPayload:
      "missing_required_payload"
    }
  }

  private static func shortcutConflictMessage(
    _ diagnostic: ShortcutConflictDiagnostic
  ) -> String {
    switch diagnostic {
    case .conflict(
      let shortcut,
      let leftContext,
      let rightContext,
      let leftActionID,
      let rightActionID
    ):
      return "command_routing.shortcut.conflict shortcut=\(shortcut.normalized) "
        + "left_context=\(leftContext.rawValue) right_context=\(rightContext.rawValue) "
        + "left_action_id=\(leftActionID.rawValue) right_action_id=\(rightActionID.rawValue)"
    case .leaderConflict(
      let sequence,
      let leftContext,
      let rightContext,
      let leftActionID,
      let rightActionID
    ):
      return "command_routing.leader.conflict leader_sequence=\(leaderSequenceLabel(sequence)) "
        + "left_context=\(leftContext.rawValue) right_context=\(rightContext.rawValue) "
        + "left_action_id=\(leftActionID.rawValue) right_action_id=\(rightActionID.rawValue) "
        + "diagnostic_code=exact_leader_conflict"
    case .shortcutConflictWithConfiguredLeader(
      let shortcut,
      let regularContext,
      let leaderContext,
      let regularActionID,
      let leaderActionID,
      let leaderSequence
    ):
      return "command_routing.shortcut.conflict shortcut=\(shortcut.normalized) "
        + "regular_context=\(regularContext.rawValue) leader_context=\(leaderContext.rawValue) "
        + "regular_action_id=\(regularActionID.rawValue) "
        + "leader_action_id=\(leaderActionID.rawValue) "
        + "leader_sequence=\(leaderSequenceLabel(leaderSequence)) "
        + "diagnostic_code=configured_leader_shortcut_conflict"
    }
  }

  private static func leaderSequenceLabel(_ sequence: LeaderSequence) -> String {
    sequence.keys.joined(separator: ",")
  }
}

extension ActionDispatchResult {
  var filePreviewActionResult: FilePreviewActionResult {
    switch self {
    case .succeeded:
      return .succeeded
    case .unavailable(let unavailable):
      return .unavailable(unavailable)
    case .failed(let failure):
      return .failed(failure)
    case .requiresConfirmation:
      return .failed(
        ActionDispatchFailure(
          message: "File preview action unexpectedly required confirmation.",
          diagnostic: ActionDispatchDiagnostic(
            actionID: "file_tree.open_preview",
            domain: .fileTree,
            severity: .error,
            recovery: .needsUserAction,
            message: "File preview action unexpectedly required confirmation.",
            diagnosticCode: "file_tree_preview_confirmation_unsupported"
          )
        ))
    }
  }
}
