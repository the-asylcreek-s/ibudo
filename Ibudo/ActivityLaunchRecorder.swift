import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage

enum ActivityLaunchRecorder {
  static func draft(
    for diagnostic: ConfigurationDiagnostic,
    traceContext: RuntimeTraceContext? = nil,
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
      metadata: ["source_path": .string(diagnostic.sourcePath),
        "display_name": .string(diagnostic.sourcePath)],
      traceID: traceContext?.traceID,
      spanID: traceContext?.spanID
    )
  }

  static func isRemoteGit(_ context: ActionContextSnapshot, actionID: ActionID?) -> Bool {
    guard actionID?.rawValue.hasPrefix("git.") == true else { return false }
    if case .ssh = context.repo?.repositoryID.endpoint { return true }
    return context.selectedPane?.resolvedTerminalContext?.paneKind == .sshTerminal
  }

  private static func isGitRemoteAction(_ actionID: ActionID) -> Bool {
    switch actionID.rawValue {
    case "git.fetch", "git.fetch_prune", "git.fetch_all", "git.pull", "git.pull_merge",
      "git.pull_rebase", "git.push", "git.publish":
      true
    default: false
    }
  }

  static func draft(
    for failure: ActionDispatchFailure,
    context: ActionContextSnapshot,
    traceContext: RuntimeTraceContext? = nil,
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
      summary: isRemoteGit(context, actionID: failure.diagnostic.actionID) ? "Git operation failed." : failure.message,
      message: isRemoteGit(context, actionID: failure.diagnostic.actionID) ? "Git operation failed." : failure.diagnostic.message,
      actionID: failure.diagnostic.actionID,
      diagnosticCode: failure.diagnostic.diagnosticCode,
      recovery: failure.diagnostic.recovery,
      context: eventContext(for: context, actionID: failure.diagnostic.actionID),
      traceID: traceContext?.traceID,
      spanID: traceContext?.spanID
    )
  }

  static func draft(
    forUnavailableActionID actionID: ActionID,
    reason: String,
    diagnosticCode: String,
    context: ActionContextSnapshot,
    traceContext: RuntimeTraceContext? = nil,
    id: String = UUID().uuidString,
    occurredAt: Date = Date()
  ) -> ActivityEventDraft {
    if isGitRemoteAction(actionID) {
      return ActivityEventDraft(
        id: id, occurredAt: occurredAt, category: .git,
        eventType: "git.remote.not_applied", severity: .warning, status: .blocked,
        summary: isRemoteGit(context, actionID: actionID) ? "Git operation is unavailable." : reason, actionID: actionID, diagnosticCode: diagnosticCode,
        recovery: .needsUserAction,
        context: eventContext(for: context, actionID: actionID),
        traceID: traceContext?.traceID, spanID: traceContext?.spanID)
    }
    return ActivityEventDraft(
      id: id,
      occurredAt: occurredAt,
      category: .system,
      eventType: "command.dispatch.unavailable",
      severity: .warning,
      status: .blocked,
      summary: isRemoteGit(context, actionID: actionID) ? "Git operation is unavailable." : reason,
      actionID: actionID,
      diagnosticCode: diagnosticCode,
      recovery: .needsUserAction,
      context: eventContext(for: context, actionID: actionID),
      traceID: traceContext?.traceID,
      spanID: traceContext?.spanID
    )
  }

  static func draft(
    forConfirmationRequiredActionID actionID: ActionID,
    prompt: ActionConfirmationPrompt,
    context: ActionContextSnapshot,
    traceContext: RuntimeTraceContext? = nil,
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
      summary: isRemoteGit(context, actionID: actionID) ? "Git confirmation required." : prompt.title,
      message: isRemoteGit(context, actionID: actionID) ? nil : prompt.message,
      actionID: actionID,
      diagnosticCode: "requires_confirmation",
      recovery: .needsUserAction,
      context: eventContext(for: context, actionID: actionID),
      traceID: traceContext?.traceID,
      spanID: traceContext?.spanID
    )
  }

  @discardableResult
  static func record(
    _ result: ActionDispatchResult,
    request: ActionRequest,
    context: ActionContextSnapshot,
    store: any ActivityEventSink,
    traceContext: RuntimeTraceContext? = nil,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared,
    target: RemoteServersRuntime.ActionTarget? = RemoteServersRuntime.actionTarget
  ) -> Error? {
    var forwardedGraph: ForwardedWorkspaceGraph?
    if let target, !target.isLocal, !RemoteServersRuntime.appWideActionIDs.contains(request.id) {
      // Successes stay out of this Mac's Activity; failures name that server. The owner records
      // its own git mutations.
      guard case .forwarded(let graph) = target, case .failed = result,
        !request.id.rawValue.hasPrefix("git.")
      else { return nil }
      forwardedGraph = graph
    }
    func attributed(_ draft: ActivityEventDraft) -> ActivityEventDraft {
      forwardedGraph.map { draft.withHostAlias($0.serverName) } ?? draft
    }
    if let draft = ComposerActionReporting.activity(
      result, request: request, context: context, trace: traceContext)
    {
      return append(
        attributed(draft), store: store, runtimeTraceRecorder: runtimeTraceRecorder,
        recorder: recorder)
    }
    let draft: ActivityEventDraft
    switch result {
    case .succeeded:
      return nil
    case .failed(let failure):
      draft = ActivityLaunchRecorder.draft(
        for: failure,
        context: context,
        traceContext: traceContext
      )
    case .unavailable(let unavailable):
      draft = ActivityLaunchRecorder.draft(
        forUnavailableActionID: request.id,
        reason: unavailable.reason,
        diagnosticCode: unavailable.diagnosticCode,
        context: context,
        traceContext: traceContext
      )
    case .requiresConfirmation(let prompt):
      draft = ActivityLaunchRecorder.draft(
        forConfirmationRequiredActionID: request.id,
        prompt: prompt,
        context: context,
        traceContext: traceContext
      )
    }

    return append(
      attributed(draft),
      store: store,
      runtimeTraceRecorder: runtimeTraceRecorder,
      recorder: recorder
    )
  }

  static func recordStartup(
    configuration: ConfigurationBootstrapResult?,
    store: any ActivityEventSink,
    configurationTraceContext: RuntimeTraceContext? = nil,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared
  ) {
    for diagnostic in configuration?.diagnostics ?? [] {
      _ = append(
        draft(for: diagnostic, traceContext: configurationTraceContext),
        store: store,
        runtimeTraceRecorder: runtimeTraceRecorder,
        recorder: recorder
      )
    }
  }

  @discardableResult
  static func append(
    _ draft: ActivityEventDraft,
    store: any ActivityEventSink,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared
  ) -> Error? {
    let span = runtimeTraceRecorder?.startSpan(
      name: "storage.activity_event.append",
      category: .storage,
      attributes: [
        "activity_event.type": .string(draft.eventType),
        "activity_event.category": .string(draft.category.rawValue),
      ]
    )

    do {
      try store.submit(draft)
      span?.finish(status: .succeeded)
      return nil
    } catch {
      span?.fail(error: error)
      recorder.record(.warning("activity_event.record.failed " + LaunchFailureDetail.format(error)))
      return error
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

  private static func eventContext(
    for context: ActionContextSnapshot,
    actionID: ActionID? = nil
  ) -> ActivityEventContext {
    let hasRemoteRepository = context.repo.map { $0.repositoryID.endpoint != .local } ?? false
    if hasRemoteRepository || isRemoteGit(context, actionID: actionID) {
      return ActivityEventContext(
        workspaceID: context.workspace?.id, workspaceTabID: context.workspaceTab?.id,
        paneID: context.commandDeliveryTargetPane?.id ?? context.lastTerminalLikePane?.id,
        paneKind: context.commandDeliveryTargetPane?.kind,
        scopeType: .action, scopeID: actionID?.rawValue)
    }
    let targetPane = context.commandDeliveryTargetPane
    let workspaceTab = context.workspaceTab
    let usesTabScope = actionID?.rawValue.hasPrefix("workspace_tab.") == true
    let fallbackPane = context.lastTerminalLikePane
    let cwdUsesSSHFallback =
      targetPane?.localCWD == nil
      && fallbackPane?.localCWD != nil
      && fallbackPane?.resolvedTerminalContext?.paneKind == .sshTerminal
    let remoteUsesSSHFallback =
      targetPane?.remoteCWD == nil
      && fallbackPane?.remoteCWD != nil
      && fallbackPane?.resolvedTerminalContext?.paneKind == .sshTerminal

    let scopeType =
      !usesTabScope && targetPane != nil
      ? ActivityEventScopeType.pane
      : (workspaceTab != nil ? .tab : .app)
    let scopeID =
      !usesTabScope
      ? targetPane?.id.rawValue ?? workspaceTab?.id.rawValue
      : workspaceTab?.id.rawValue

    return SSHActivityContextPrivacy.sanitize(
      ActivityEventContext(
        workspaceID: nil,
        workspaceTabID: workspaceTab?.id,
        paneID: targetPane?.id,
        paneIndexAtCreation: targetPane?.index,
        paneKind: targetPane?.kind,
        paneTitle: targetPane?.title,
        cwd: boundedContextPath(targetPane?.localCWD ?? fallbackPane?.localCWD),
        repoPath: boundedContextPath(context.repo?.root),
        remoteContext: boundedContextPath(targetPane?.remoteCWD ?? fallbackPane?.remoteCWD),
        scopeType: scopeType,
        scopeID: scopeID
      ),
      cwdUsesSSHFallback: cwdUsesSSHFallback,
      remoteUsesSSHFallback: remoteUsesSSHFallback
    )
  }

  private static func boundedContextPath(_ path: String?) -> String? {
    path.map(boundedContextPath)
  }

  private static func boundedContextPath(_ path: String) -> String {
    let value = path.hasPrefix("/") ? URL(fileURLWithPath: path).standardizedFileURL.path : path
    guard value.count > 160 else {
      return value
    }
    return "..." + value.suffix(157)
  }
}

enum SSHActivityContextPrivacy {
  static func sanitize(
    _ context: ActivityEventContext,
    cwdUsesSSHFallback: Bool = false,
    remoteUsesSSHFallback: Bool = false
  ) -> ActivityEventContext {
    let isSSHPane = context.paneKind == .sshTerminal
    guard isSSHPane || cwdUsesSSHFallback || remoteUsesSSHFallback else { return context }
    return ActivityEventContext(
      workspaceID: context.workspaceID,
      workspaceTabID: context.workspaceTabID,
      paneID: context.paneID,
      paneIndexAtCreation: context.paneIndexAtCreation,
      paneKind: context.paneKind,
      paneTitle: isSSHPane ? nil : context.paneTitle,
      cwd: isSSHPane || cwdUsesSSHFallback ? nil : context.cwd,
      repoPath: isSSHPane ? nil : context.repoPath,
      hostAlias: isSSHPane || remoteUsesSSHFallback ? nil : context.hostAlias,
      remoteContext: isSSHPane || remoteUsesSSHFallback ? nil : context.remoteContext,
      scopeType: context.scopeType,
      scopeID: context.scopeID
    )
  }
}

extension ActivityEventDraft {
  fileprivate func withHostAlias(_ hostAlias: String) -> ActivityEventDraft {
    ActivityEventDraft(
      id: id, occurredAt: occurredAt, category: category, eventType: eventType, severity: severity,
      status: status, summary: summary, message: message, actionID: actionID,
      diagnosticCode: diagnosticCode, recovery: recovery, durationMS: durationMS,
      attentionState: attentionState,
      context: ActivityEventContext(
        workspaceID: context.workspaceID, workspaceTabID: context.workspaceTabID,
        paneID: context.paneID, paneIndexAtCreation: context.paneIndexAtCreation,
        paneKind: context.paneKind, paneTitle: context.paneTitle, cwd: context.cwd,
        repoPath: context.repoPath, hostAlias: hostAlias, remoteContext: context.remoteContext,
        scopeType: context.scopeType, scopeID: context.scopeID),
      metadata: metadata, traceID: traceID, spanID: spanID)
  }
}
