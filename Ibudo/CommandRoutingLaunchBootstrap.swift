import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoStorage

typealias CommandRoutingActivityRecorder = @Sendable (ActivityEventDraft) -> Void

@MainActor
protocol CommandRoutingMonitoring: AnyObject {
  func install()
}

extension AppShortcutMonitor: CommandRoutingMonitoring {}

typealias CommandRoutingMonitorFactory =
  @MainActor
(
  @escaping (NSEvent, ShortcutKeyEvent) -> ShortcutRouteDecision,
  @escaping (NSEvent) -> Bool
) -> CommandRoutingMonitoring

typealias CommandRoutingRouteContextProvider = @MainActor (NSEvent) -> ShortcutRouteContext
typealias CommandRoutingWindowNumberProvider = () -> Int?

struct CommandRoutingRuntime {
  let shortcutMap: EffectiveShortcutMap
  let router: ShortcutRouter
  let dispatcher: ActionDispatcher
  let diagnostics: [ShortcutResolutionDiagnostic]
  let conflictDiagnostics: [ShortcutConflictDiagnostic]
}

enum CommandRoutingLaunchBootstrap {
  static func runtime(configuration: ConfigurationBootstrapResult?) throws -> CommandRoutingRuntime
  {
    try runtime(configuration: configuration, shellActions: .unavailable)
  }

  static func runtime(
    configuration: ConfigurationBootstrapResult?,
    shellActions: ShellActionHandlers
  ) throws -> CommandRoutingRuntime {
    let registry = try ActionRegistry.builtIns(shellActions: shellActions)
    return runtime(configuration: configuration, registry: registry)
  }

  static func runtime(
    configuration: ConfigurationBootstrapResult?,
    registry: ActionRegistry
  ) -> CommandRoutingRuntime {
    let buildResult = EffectiveShortcutMap.build(
      keymap: configuration?.keymap ?? .defaults,
      registry: registry
    )

    return CommandRoutingRuntime(
      shortcutMap: buildResult.map,
      router: ShortcutRouter(map: buildResult.map),
      dispatcher: ActionDispatcher(registry: registry),
      diagnostics: buildResult.diagnostics,
      conflictDiagnostics: buildResult.conflictDiagnostics
    )
  }

  static func runtime(
    load: () throws -> CommandRoutingRuntime,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared
  ) -> CommandRoutingRuntime? {
    do {
      let runtime = try load()
      recordShortcutDiagnostics(runtime, recorder: recorder)
      return runtime
    } catch {
      recorder.record(.warning("command_routing.bootstrap.failed \(failureDetail(error))"))
      return nil
    }
  }

  @MainActor
  static func install(
    runtime: CommandRoutingRuntime?,
    mainWindow: NSWindow? = nil,
    monitorStore: CommandRoutingMonitorStore = .shared,
    routeContext: @escaping CommandRoutingRouteContextProvider =
      AppShellRouteContextProvider.routeContext,
    windowNumberProvider: @escaping CommandRoutingWindowNumberProvider = {
      MainActor.assumeIsolated {
        (NSApp.mainWindow ?? NSApp.keyWindow)?.windowNumber
      }
    },
    makeMonitor: CommandRoutingMonitorFactory = { route, eventFilter in
      AppShortcutMonitor(route: route, eventFilter: eventFilter)
    },
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared,
    recordActivity: @escaping CommandRoutingActivityRecorder = { _ in }
  ) {
    guard let runtime else {
      return
    }

    guard monitorStore.monitor == nil else {
      return
    }

    let eventFilter = mainWindowEventFilter(
      initialWindowNumber: mainWindow?.windowNumber,
      windowNumberProvider: windowNumberProvider
    )
    let monitor = makeMonitor(
      { event, keyEvent in
        let routeContextSnapshot = routeContext(event)
        let decision = runtime.router.route(
          keyEvent,
          context: routeContextSnapshot
        )

        if case .dispatch(let request, let context) = decision {
          let result = runtime.dispatcher.dispatch(request, context: context)
          recordDispatchResult(
            result,
            request: request,
            context: context,
            recorder: recorder,
            recordActivity: recordActivity
          )
        }

        return decision
      },
      eventFilter
    )

    monitor.install()
    monitorStore.monitor = monitor
  }

  private static func mainWindowEventFilter(
    initialWindowNumber: Int?,
    windowNumberProvider: @escaping CommandRoutingWindowNumberProvider
  ) -> (NSEvent) -> Bool {
    { event in
      guard let expectedWindowNumber = windowNumberProvider() ?? initialWindowNumber else {
        return true
      }

      return expectedWindowNumber != 0 && event.windowNumber == expectedWindowNumber
    }
  }

  static func failureDetail(_ error: Error) -> String {
    LaunchFailureDetail.format(error)
  }

  static func recordDispatchResult(
    _ result: ActionDispatchResult,
    request: ActionRequest,
    context: ActionContextSnapshot,
    recorder: AppLifecycleRecording,
    recordActivity: CommandRoutingActivityRecorder
  ) {
    let draft: ActivityEventDraft?
    switch result {
    case .succeeded:
      return
    case .unavailable(let unavailable):
      let message =
        "command_routing.dispatch.unavailable " + "action_id=\(request.id.rawValue) "
        + "diagnostic_code=\(unavailable.diagnosticCode)"
      recorder.record(.warning(message))
      draft = ActivityLaunchRecorder.draft(
        forUnavailableActionID: request.id,
        reason: unavailable.reason,
        diagnosticCode: unavailable.diagnosticCode,
        context: context
      )
    case .requiresConfirmation(let prompt):
      let message =
        "command_routing.dispatch.requires_confirmation " + "action_id=\(request.id.rawValue)"
      recorder.record(.warning(message))
      draft = ActivityLaunchRecorder.draft(
        forConfirmationRequiredActionID: request.id,
        prompt: prompt,
        context: context
      )
    case .failed(let failure):
      let message =
        "command_routing.dispatch.failed " + "action_id=\(failure.diagnostic.actionID.rawValue) "
        + "diagnostic_code=\(failure.diagnostic.diagnosticCode)"
      recorder.record(.warning(message))
      draft = ActivityLaunchRecorder.draft(for: failure, context: context)
    }

    if let draft {
      recordActivity(draft)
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
    case .invalidPayload(let actionID, let context, let shortcut, let failure):
      return shortcutDiagnosticMessage(
        actionID: actionID,
        context: context,
        shortcut: shortcut,
        diagnosticCode: shortcutDiagnosticCode(for: failure)
      )
    case .deprecatedAlias(let alias, let canonicalID, let context, let shortcut):
      return "command_routing.shortcut.invalid action_id=\(canonicalID.rawValue) "
        + "context=\(context.rawValue) shortcut=\(shortcut.normalized) "
        + "diagnostic_code=deprecated_alias alias=\(alias.rawValue)"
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
    }
  }

}

@MainActor
final class CommandRoutingMonitorStore {
  static let shared = CommandRoutingMonitorStore()

  var monitor: CommandRoutingMonitoring?
}
