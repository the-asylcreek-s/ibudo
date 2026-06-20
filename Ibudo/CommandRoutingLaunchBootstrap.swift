import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage

typealias CommandRoutingActivityRecorder = (ActivityEventDraft) -> Void
typealias CommandRoutingActivityAppender = (
  _ result: ActionDispatchResult,
  _ request: ActionRequest,
  _ context: ActionContextSnapshot,
  _ traceContext: RuntimeTraceContext?
) -> Error?
typealias CommandRoutingConfirmationRequester =
  @MainActor (ActionConfirmationPrompt, ActionRequest, ActionContextSnapshot) -> Bool
typealias ActionObservationSuppressor =
  @MainActor (ActionRequest, () -> ActionDispatchResult) -> ActionDispatchResult

@MainActor
protocol CommandRoutingMonitoring: AnyObject {
  func install()
}

extension AppShortcutMonitor: CommandRoutingMonitoring {}

typealias CommandRoutingMonitorFactory =
  @MainActor (
    @escaping (NSEvent, ShortcutKeyEvent) -> ShortcutRouteDecision,
    @escaping (NSEvent) -> Bool
  ) -> CommandRoutingMonitoring

typealias CommandRoutingRouteContextProvider = @MainActor (NSEvent) -> ShortcutRouteContext
typealias CommandRoutingWindowNumberProvider = () -> Int?

struct ShortcutKeyboardEventIdentity: Equatable {
  let shortcut: Shortcut
  let windowNumber: Int
  let timestamp: TimeInterval

  init(event: NSEvent, shortcut: Shortcut) {
    self.shortcut = shortcut
    self.windowNumber = event.windowNumber
    self.timestamp = event.timestamp
  }
}

private struct KeyboardMenuFallbackIdentity: Hashable {
  let keyCode: UInt16
  let charactersIgnoringModifiers: String
  let modifierFlags: UInt
  let timestamp: TimeInterval

  init?(event: NSEvent) {
    guard event.type == .keyDown else { return nil }
    keyCode = event.keyCode
    charactersIgnoringModifiers = (event.charactersIgnoringModifiers ?? "").lowercased()
    modifierFlags =
      event.modifierFlags
      .intersection(.deviceIndependentFlagsMask)
      .subtracting([.capsLock, .function, .numericPad])
      .rawValue
    timestamp = event.timestamp
  }
}

@MainActor
private final class KeyboardMenuFallbackSuppressor {
  private let limit: Int
  private var handled = Set<KeyboardMenuFallbackIdentity>()
  private var orderedHandled = [KeyboardMenuFallbackIdentity]()

  init(limit: Int = 32) {
    self.limit = limit
  }

  func recordHandled(_ event: NSEvent) {
    guard let identity = KeyboardMenuFallbackIdentity(event: event) else { return }
    if !handled.insert(identity).inserted {
      return
    }

    orderedHandled.append(identity)
    if orderedHandled.count > limit {
      let removeCount = orderedHandled.count - limit
      let obsolete = orderedHandled.prefix(removeCount)
      for identity in obsolete {
        handled.remove(identity)
      }
      orderedHandled.removeFirst(removeCount)
    }
  }

  func consumeIfHandled(_ event: NSEvent) -> Bool {
    guard let identity = KeyboardMenuFallbackIdentity(event: event) else { return false }
    return handled.remove(identity) != nil
  }

  func reset() {
    handled.removeAll()
    orderedHandled.removeAll()
  }
}

final class ShortcutKeyboardDispatchDeduplicator: @unchecked Sendable {
  private let limit: Int
  private var identities: [ShortcutKeyboardEventIdentity] = []
  private let lock = NSLock()

  init(limit: Int = 32) {
    self.limit = limit
  }

  func claim(event: NSEvent, keyEvent: ShortcutKeyEvent) -> Bool {
    let identity = ShortcutKeyboardEventIdentity(event: event, shortcut: keyEvent.shortcut)
    lock.lock()
    defer { lock.unlock() }

    if identities.contains(identity) {
      return false
    }

    identities.append(identity)
    if identities.count > limit {
      identities.removeFirst(identities.count - limit)
    }

    return true
  }
}

struct CommandRoutingRuntime {
  private let registry: ActionRegistry
  let shortcutMap: EffectiveShortcutMap
  let router: ShortcutRouter
  let dispatcher: ActionDispatcher
  let keyboardDispatchDeduplicator: ShortcutKeyboardDispatchDeduplicator
  let diagnostics: [ShortcutResolutionDiagnostic]
  let conflictDiagnostics: [ShortcutConflictDiagnostic]
  private let actionObservationSuppressor: ActionObservationSuppressor?

  init(
    registry: ActionRegistry,
    shortcutMap: EffectiveShortcutMap,
    router: ShortcutRouter,
    dispatcher: ActionDispatcher,
    keyboardDispatchDeduplicator: ShortcutKeyboardDispatchDeduplicator,
    diagnostics: [ShortcutResolutionDiagnostic],
    conflictDiagnostics: [ShortcutConflictDiagnostic],
    actionObservationSuppressor: ActionObservationSuppressor? = nil
  ) {
    self.registry = registry
    self.shortcutMap = shortcutMap
    self.router = router
    self.dispatcher = dispatcher
    self.keyboardDispatchDeduplicator = keyboardDispatchDeduplicator
    self.diagnostics = diagnostics
    self.conflictDiagnostics = conflictDiagnostics
    self.actionObservationSuppressor = actionObservationSuppressor
  }

  func descriptor(for id: ActionID) -> ActionDescriptor? {
    registry.descriptor(for: id)
  }

  @MainActor
  func dispatchSuppressingActionMediatedObservations(
    _ request: ActionRequest,
    perform: () -> ActionDispatchResult
  ) -> ActionDispatchResult {
    guard let actionObservationSuppressor else {
      return perform()
    }
    return actionObservationSuppressor(request, perform)
  }
}

@MainActor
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
    registry: ActionRegistry,
    dispatcher: ActionDispatcher? = nil,
    actionObservationSuppressor: ActionObservationSuppressor? = nil
  ) -> CommandRoutingRuntime {
    let buildResult = EffectiveShortcutMap.build(
      keymap: configuration?.keymap ?? .defaults,
      registry: registry
    )

    return CommandRoutingRuntime(
      registry: registry,
      shortcutMap: buildResult.map,
      router: ShortcutRouter(map: buildResult.map),
      dispatcher: dispatcher ?? ActionDispatcher(registry: registry),
      keyboardDispatchDeduplicator: ShortcutKeyboardDispatchDeduplicator(),
      diagnostics: buildResult.diagnostics,
      conflictDiagnostics: buildResult.conflictDiagnostics,
      actionObservationSuppressor: actionObservationSuppressor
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
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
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
    recordActivity: @escaping CommandRoutingActivityRecorder = { _ in },
    appendActivity: @escaping CommandRoutingActivityAppender = { _, _, _, _ in nil },
    confirmAction: @escaping CommandRoutingConfirmationRequester = { _, _, _ in false },
    postDispatchObserver: ActionPostDispatchObserver? = nil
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
        return dispatchShortcutEvent(
          event: event,
          keyEvent: keyEvent,
          runtime: runtime,
          routeContext: routeContextSnapshot,
          runtimeTraceRecorder: runtimeTraceRecorder,
          recorder: recorder,
          recordActivity: recordActivity,
          appendActivity: appendActivity,
          confirmAction: confirmAction,
          postDispatchObserver: postDispatchObserver
        )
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

  @MainActor
  static func dispatchNativeKeyEquivalent(
    event: NSEvent,
    keyEvent: ShortcutKeyEvent,
    runtime: CommandRoutingRuntime,
    routeContext: ShortcutRouteContext,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared,
    recordActivity: @escaping CommandRoutingActivityRecorder = { _ in },
    appendActivity: @escaping CommandRoutingActivityAppender = { _, _, _, _ in nil },
    confirmAction: @escaping CommandRoutingConfirmationRequester = { _, _, _ in false },
    postDispatchObserver: ActionPostDispatchObserver? = nil
  ) -> Bool {
    var actionContext = routeContext.actionContext
    if actionContext.focusedWindowID == nil {
      let eventWindowNumber = event.windowNumber
      if eventWindowNumber != 0 {
        actionContext.focusedWindowID = String(eventWindowNumber)
      }
    }

    let routeContext = ShortcutRouteContext(
      activeContexts: routeContext.activeContexts,
      shortcutRecorderActive: routeContext.shortcutRecorderActive,
      modalState: routeContext.modalState,
      commandPaletteOpen: routeContext.commandPaletteOpen,
      composerFocused: routeContext.composerFocused,
      nativeTextInputFocused: routeContext.nativeTextInputFocused,
      firstResponderHasMarkedText: routeContext.firstResponderHasMarkedText,
      terminalFocused: routeContext.terminalFocused,
      actionContext: actionContext
    )

    let decision = dispatchShortcutEvent(
      event: event,
      keyEvent: keyEvent,
      runtime: runtime,
      routeContext: routeContext,
      runtimeTraceRecorder: runtimeTraceRecorder,
      recorder: recorder,
      recordActivity: recordActivity,
      appendActivity: appendActivity,
      confirmAction: confirmAction,
      postDispatchObserver: postDispatchObserver
    )

    if case .dispatch = decision {
      return true
    }
    return false
  }

  @MainActor
  static func shouldDeferTerminalKeyEquivalentToHost(event: NSEvent) -> Bool {
    guard let keyEvent = ShortcutEventAdapter.keyEvent(from: event) else {
      return false
    }

    let hostDecision = HostShortcutPolicy().resolve(
      HostShortcutRequest(
        keyEvent: keyEvent,
        routeContext: ShortcutRouteContext(
          activeContexts: [],
          terminalFocused: true,
          actionContext: ActionContextSnapshot()
        ),
        routeDecision: .terminalPassthrough,
        source: .terminalKeyEquivalentQuery
      )
    )

    return shouldDeferTerminalKeyEquivalentToHost(hostDecision)
  }

  @MainActor
  static func shouldDeferTerminalKeyEquivalentToHost(
    event: NSEvent,
    runtime: CommandRoutingRuntime,
    routeContext: ShortcutRouteContext
  ) -> Bool {
    guard let keyEvent = ShortcutEventAdapter.keyEvent(from: event) else {
      return false
    }

    let routeDecision = runtime.router.route(keyEvent, context: routeContext)
    let hostDecision = HostShortcutPolicy().resolve(
      HostShortcutRequest(
        keyEvent: keyEvent,
        routeContext: routeContext,
        routeDecision: routeDecision,
        source: .terminalKeyEquivalentQuery
      )
    )

    return shouldDeferTerminalKeyEquivalentToHost(hostDecision)
  }

  private static func shouldDeferTerminalKeyEquivalentToHost(
    _ hostDecision: HostShortcutDecision
  ) -> Bool {
    switch hostDecision {
    case .terminalInput:
      return false
    case .dispatch, .consume, .appKit, .nativeInput:
      return true
    }
  }

  @MainActor
  static func dispatchNativeKeyEquivalent(
    event: NSEvent,
    runtime: CommandRoutingRuntime,
    routeContext: ShortcutRouteContext,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared,
    recordActivity: @escaping CommandRoutingActivityRecorder = { _ in },
    appendActivity: @escaping CommandRoutingActivityAppender = { _, _, _, _ in nil },
    confirmAction: @escaping CommandRoutingConfirmationRequester = { _, _, _ in false },
    postDispatchObserver: ActionPostDispatchObserver? = nil
  ) -> Bool {
    guard let keyEvent = ShortcutEventAdapter.keyEvent(from: event) else {
      return false
    }

    return dispatchNativeKeyEquivalent(
      event: event,
      keyEvent: keyEvent,
      runtime: runtime,
      routeContext: routeContext,
      runtimeTraceRecorder: runtimeTraceRecorder,
      recorder: recorder,
      recordActivity: recordActivity,
      appendActivity: appendActivity,
      confirmAction: confirmAction,
      postDispatchObserver: postDispatchObserver
    )
  }

  @MainActor
  static func consumeKeyboardMenuFallbackIfHandled(_ event: NSEvent?) -> Bool {
    guard let event else { return false }
    return keyboardMenuFallbackSuppressor.consumeIfHandled(event)
  }

  @discardableResult
  static func dispatchShortcutEvent(
    event: NSEvent,
    keyEvent: ShortcutKeyEvent,
    runtime: CommandRoutingRuntime,
    routeContext: ShortcutRouteContext,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared,
    recordActivity: @escaping CommandRoutingActivityRecorder = { _ in },
    appendActivity: @escaping CommandRoutingActivityAppender = { _, _, _, _ in nil },
    confirmAction: @escaping CommandRoutingConfirmationRequester = { _, _, _ in false },
    postDispatchObserver: ActionPostDispatchObserver? = nil
  ) -> ShortcutRouteDecision {
    let decision = runtime.router.route(keyEvent, context: routeContext)
    guard case .dispatch(let request, let context) = decision else {
      return decision
    }

    guard runtime.keyboardDispatchDeduplicator.claim(event: event, keyEvent: keyEvent) else {
      return decision
    }

    _ = dispatchUserActionWithConfirmation(
      request,
      context: context,
      runtime: runtime,
      source: "shortcut",
      tracing: ActionDispatchTraceContext(
        runtimeTraceRecorder: runtimeTraceRecorder,
        recorder: recorder,
        appendActivity: { result, request, context, traceContext in
          recordDispatchResult(
            result,
            request: request,
            context: context,
            traceContext: traceContext,
            recorder: recorder,
            recordActivity: recordActivity
          )
          return appendActivity(result, request, context, traceContext)
        }
      ),
      confirmAction: confirmAction,
      postDispatchObserver: postDispatchObserver
    )

    keyboardMenuFallbackSuppressor.recordHandled(event)
    return decision
  }

  @discardableResult
  static func dispatchUserActionWithConfirmation(
    _ request: ActionRequest,
    context: ActionContextSnapshot,
    runtime: CommandRoutingRuntime,
    source: String,
    tracing: ActionDispatchTraceContext = ActionDispatchTraceContext(),
    confirmAction: CommandRoutingConfirmationRequester = { _, _, _ in false },
    postDispatchObserver: ActionPostDispatchObserver? = nil
  ) -> ActionDispatchResult {
    let result = runtime.dispatchSuppressingActionMediatedObservations(request) {
      RuntimeLaunchBootstrap.dispatchWithTrace(
        request,
        context: context,
        runtime: runtime,
        source: source,
        tracing: tracing
      )
    }
    postDispatchObserver?(request, result)

    guard case .requiresConfirmation(let prompt) = result else {
      return result
    }

    guard confirmAction(prompt, request, context) else {
      return result
    }

    let confirmedResult = runtime.dispatchSuppressingActionMediatedObservations(request) {
      RuntimeLaunchBootstrap.dispatchWithTrace(
        request,
        context: context,
        runtime: runtime,
        source: source,
        confirmation: .confirmed(prompt.id),
        tracing: tracing
      )
    }
    postDispatchObserver?(request, confirmedResult)
    return confirmedResult
  }

  @MainActor
  static func resetForTesting() {
    CommandRoutingMonitorStore.shared.monitor = nil
    keyboardMenuFallbackSuppressor.reset()
  }

  private static let keyboardMenuFallbackSuppressor = KeyboardMenuFallbackSuppressor()

  static func recordDispatchResult(
    _ result: ActionDispatchResult,
    request: ActionRequest,
    context: ActionContextSnapshot,
    traceContext: RuntimeTraceContext? = nil,
    recorder: AppLifecycleRecording,
    recordActivity: CommandRoutingActivityRecorder
  ) {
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
    case .invalidPayload(let actionID, let context, let shortcut, let failure):
      return shortcutDiagnosticMessage(
        actionID: actionID,
        context: context,
        shortcut: shortcut,
        diagnosticCode: shortcutDiagnosticCode(for: failure)
      )
    case .ineligibleActionID(let actionID, let context, let shortcut):
      return shortcutDiagnosticMessage(
        actionID: actionID,
        context: context,
        shortcut: shortcut,
        diagnosticCode: "ineligible_action_id"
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
