import Foundation
import IbudoCommands
import IbudoCore
import IbudoAppShell
import IbudoStorage

enum ActivityLaunchRecorder {
  static func draft(
    for diagnostic: ConfigurationDiagnostic,
    id: String = UUID().uuidString,
    occurredAt: Date = Date()
  ) -> ActivityEventDraft {
    ActivityEventDraft(
      id: id,
      occurredAt: occurredAt,
      category: category(for: diagnostic.domain),
      eventType: "\(diagnostic.domain.rawValue).diagnostic",
      severity: severity(for: diagnostic.severity),
      status: status(for: diagnostic.severity),
      summary: diagnostic.summary,
      message: diagnostic.location,
      diagnosticCode: diagnostic.domain.rawValue,
      recovery: diagnostic.recovery,
      context: ActivityEventContext(),
      metadata: ["source_path": .string(diagnostic.sourcePath)]
    )
  }

  static func draft(
    for failure: ActionDispatchFailure,
    context: ActionContextSnapshot,
    id: String = UUID().uuidString,
    occurredAt: Date = Date()
  ) -> ActivityEventDraft {
    ActivityEventDraft(
      id: id,
      occurredAt: occurredAt,
      category: category(for: failure.diagnostic.domain),
      eventType: "command.dispatch.failed",
      severity: severity(for: failure.diagnostic.severity),
      status: .failed,
      summary: failure.message,
      message: failure.diagnostic.message,
      actionID: failure.diagnostic.actionID,
      diagnosticCode: failure.diagnostic.diagnosticCode,
      recovery: failure.diagnostic.recovery,
      context: eventContext(for: context)
    )
  }

  static func draft(
    forUnavailableActionID actionID: ActionID,
    reason: String,
    diagnosticCode: String,
    context: ActionContextSnapshot,
    id: String = UUID().uuidString,
    occurredAt: Date = Date()
  ) -> ActivityEventDraft {
    ActivityEventDraft(
      id: id,
      occurredAt: occurredAt,
      category: .system,
      eventType: "command.dispatch.unavailable",
      severity: .warning,
      status: .blocked,
      summary: reason,
      actionID: actionID,
      diagnosticCode: diagnosticCode,
      recovery: .needsUserAction,
      context: eventContext(for: context)
    )
  }

  static func draft(
    forConfirmationRequiredActionID actionID: ActionID,
    prompt: ActionConfirmationPrompt,
    context: ActionContextSnapshot,
    id: String = UUID().uuidString,
    occurredAt: Date = Date()
  ) -> ActivityEventDraft {
    ActivityEventDraft(
      id: id,
      occurredAt: occurredAt,
      category: .system,
      eventType: "command.dispatch.requires_confirmation",
      severity: .warning,
      status: .blocked,
      summary: prompt.title,
      message: prompt.message,
      actionID: actionID,
      diagnosticCode: "requires_confirmation",
      recovery: .needsUserAction,
      context: eventContext(for: context)
    )
  }

  static func draft(
    for recoveryRecord: DatabaseRecoveryRecord,
    id: String = UUID().uuidString,
    occurredAt: Date = Date()
  ) -> ActivityEventDraft {
    ActivityEventDraft(
      id: id,
      occurredAt: occurredAt,
      category: .storage,
      eventType: "storage.database.recovered",
      severity: .warning,
      status: .recovered,
      summary: "Database recovered",
      diagnosticCode: nil,
      recovery: .autoRecovered,
      metadata: [
        "original_path": .string(recoveryRecord.originalDatabaseURL.path),
        "moved_path": .string(recoveryRecord.movedDatabaseURL.path),
        "metadata_path": .string(recoveryRecord.metadataURL.path),
        "reason": .string(recoveryRecord.reason),
      ]
  )
}

  static func record(
    _ result: ActionDispatchResult,
    request: ActionRequest,
    context: ActionContextSnapshot,
    store: ActivityEventStore,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared
  ) {
    let draft: ActivityEventDraft
    switch result {
    case .succeeded:
      return
    case .failed(let failure):
      draft = ActivityLaunchRecorder.draft(for: failure, context: context)
    case .unavailable(let unavailable):
      draft = ActivityLaunchRecorder.draft(
        forUnavailableActionID: request.id,
        reason: unavailable.reason,
        diagnosticCode: unavailable.diagnosticCode,
        context: context
      )
    case .requiresConfirmation(let prompt):
      draft = ActivityLaunchRecorder.draft(
        forConfirmationRequiredActionID: request.id,
        prompt: prompt,
        context: context
      )
    }

    append(draft, store: store, recorder: recorder)
  }

  static func recordStartup(
    configuration: ConfigurationBootstrapResult?,
    storage: DatabaseBootstrapResult,
    store: ActivityEventStore,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared
  ) {
    for diagnostic in configuration?.diagnostics ?? [] {
      append(draft(for: diagnostic), store: store, recorder: recorder)
    }

    if case .recovered(let recoveryRecord) = storage.recoveryState {
      append(draft(for: recoveryRecord), store: store, recorder: recorder)
    }
  }

  static func append(
    _ draft: ActivityEventDraft,
    store: ActivityEventStore,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared
  ) {
    do {
      try store.append(draft)
    } catch {
      recorder.record(.warning("activity_event.record.failed " + LaunchFailureDetail.format(error)))
    }
  }

  private static func category(for domain: DiagnosticDomain) -> ActivityEventCategory {
    switch domain {
    case .config:
      .config
    case .keymap:
      .keymap
    case .storage:
      .storage
    case .ssh:
      .ssh
    case .remoteHelper:
      .remoteHelper
    case .git:
      .git
    case .github:
      .github
    case .terminal:
      .terminal
    case .fileTree:
      .fileTree
    case .browser:
      .browser
    case .system:
      .system
    }
  }

  private static func severity(for severity: DiagnosticSeverity) -> ActivityEventSeverity {
    switch severity {
    case .info:
      .info
    case .warning:
      .warning
    case .error:
      .error
    case .fatal:
      .fatal
    }
  }

  private static func status(for severity: DiagnosticSeverity) -> ActivityEventStatus {
    switch severity {
    case .info:
      .succeeded
    case .warning, .error, .fatal:
      .failed
    }
  }

  private static func eventContext(for context: ActionContextSnapshot) -> ActivityEventContext {
    let focusedPane = context.focusedPane

    return ActivityEventContext(
      workspaceID: nil,
      workspaceTabID: context.workspaceTab?.id,
      paneID: focusedPane?.id,
      paneIndexAtCreation: focusedPane?.index,
      paneKind: focusedPane?.kind,
      paneTitle: focusedPane?.title,
      cwd: focusedPane?.localCWD ?? context.lastTerminalLikePane?.localCWD,
      repoPath: context.repo?.root,
      remoteContext: focusedPane?.remoteCWD ?? context.lastTerminalLikePane?.remoteCWD,
      scopeType: focusedPane == nil ? .app : .pane,
      scopeID: focusedPane?.id.rawValue
    )
  }
}
