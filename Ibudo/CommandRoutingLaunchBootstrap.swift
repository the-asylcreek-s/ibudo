import AppKit
import Bonsplit
import Foundation
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime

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

@MainActor
protocol CommandRoutingLeaderTimeoutHandle: AnyObject, Sendable {
  func cancel()
}

@MainActor
protocol CommandRoutingLeaderTimeoutScheduling: AnyObject, Sendable {
  func schedule(
    afterMilliseconds milliseconds: Int,
    fire: @escaping @MainActor () -> Void
  ) -> CommandRoutingLeaderTimeoutHandle
}

@MainActor
private final class TaskLeaderTimeoutHandle: CommandRoutingLeaderTimeoutHandle, @unchecked Sendable
{
  private let task: Task<Void, Never>

  init(task: Task<Void, Never>) {
    self.task = task
  }

  func cancel() {
    task.cancel()
  }
}

@MainActor
private final class TaskLeaderTimeoutScheduler: CommandRoutingLeaderTimeoutScheduling,
  @unchecked Sendable
{
  func schedule(
    afterMilliseconds milliseconds: Int,
    fire: @escaping @MainActor () -> Void
  ) -> CommandRoutingLeaderTimeoutHandle {
    let task = Task { @MainActor in
      let nanoseconds = UInt64(max(milliseconds, 0)) * 1_000_000
      do {
        try await Task.sleep(nanoseconds: nanoseconds)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      fire()
    }
    return TaskLeaderTimeoutHandle(task: task)
  }
}

@MainActor
final class CommandRoutingLeaderRoutingState: @unchecked Sendable {
  private var session = LeaderRoutingSession()
  private var pendingRouteContext: ShortcutRouteContext?
  private var timeoutHandle: CommandRoutingLeaderTimeoutHandle?
  private var timeoutGeneration = 0
  private var lifecycleObservers: [NSObjectProtocol] = []

  func route(
    router: ShortcutRouter,
    event: ShortcutKeyEvent,
    context: ShortcutRouteContext
  ) -> ShortcutRouteResult {
    if !pendingTakeoverSurfaceIsActive(context),
      let cancellationContext = staleContextBeforePendingFollowUp(context)
    {
      let cancellationResult = cancelPending(router: router, because: cancellationContext)
      let routedResult = router.route(event, context: context, session: &session)
      let result = ShortcutRouteResult(
        decision: routedResult.decision,
        effects: cancellationResult.effects + routedResult.effects,
        pendingState: routedResult.pendingState
      )
      updatePendingContext(after: result, context: context)
      return result
    }

    let result = router.route(event, context: context, session: &session)
    updatePendingContext(after: result, context: context)
    return result
  }

  func previewRoute(
    router: ShortcutRouter,
    event: ShortcutKeyEvent,
    context: ShortcutRouteContext
  ) -> ShortcutRouteDecision {
    if !pendingTakeoverSurfaceIsActive(context),
      let cancellationContext = staleContextBeforePendingFollowUp(context)
    {
      var previewSession = session
      _ = router.cancelPendingLeader(because: cancellationContext, session: &previewSession)
      return router.route(event, context: context, session: &previewSession).decision
    }

    var previewSession = session
    return router.route(event, context: context, session: &previewSession).decision
  }

  func timeout(
    router: ShortcutRouter,
    actionContext: ActionContextSnapshot
  ) -> ShortcutRouteResult {
    let result = router.timeout(session: &session, actionContext: actionContext)
    pendingRouteContext = result.pendingState == nil ? nil : pendingRouteContext
    cancelTimeout()
    return result
  }

  func cancelPending(
    router: ShortcutRouter,
    because context: LeaderRoutingCancellationContext
  ) -> ShortcutRouteResult {
    let result = router.cancelPendingLeader(because: context, session: &session)
    updatePendingContext(after: result, context: pendingRouteContext)
    return result
  }

  func cancelPendingIfContextChanged(
    router: ShortcutRouter,
    context: ShortcutRouteContext
  ) -> ShortcutRouteResult? {
    guard let cancellationContext = cancellationContextBeforeTimeout(context) else {
      return nil
    }
    return cancelPending(router: router, because: cancellationContext)
  }

  func scheduleTimeout(
    milliseconds: Int,
    scheduler: CommandRoutingLeaderTimeoutScheduling,
    fire: @escaping @MainActor () -> Void
  ) {
    timeoutGeneration += 1
    let generation = timeoutGeneration
    timeoutHandle?.cancel()
    timeoutHandle = scheduler.schedule(afterMilliseconds: milliseconds) { [weak self] in
      guard let self, self.timeoutGeneration == generation else { return }
      self.timeoutHandle = nil
      fire()
    }
  }

  func cancelTimeout() {
    timeoutGeneration += 1
    timeoutHandle?.cancel()
    timeoutHandle = nil
  }

  func installLifecycleCancellation(router: ShortcutRouter) {
    guard lifecycleObservers.isEmpty else { return }
    let center = NotificationCenter.default
    lifecycleObservers = [
      center.addObserver(
        forName: NSApplication.didResignActiveNotification,
        object: NSApp,
        queue: nil
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          _ = self?.cancelPending(router: router, because: .appDeactivated)
          self?.cancelTimeout()
        }
      },
      center.addObserver(
        forName: NSWindow.didBecomeKeyNotification,
        object: nil,
        queue: nil
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          _ = self?.cancelPending(router: router, because: .keyWindowChanged)
          self?.cancelTimeout()
        }
      },
    ]
  }

  private func updatePendingContext(
    after result: ShortcutRouteResult,
    context: ShortcutRouteContext?
  ) {
    pendingRouteContext = result.pendingState == nil ? nil : context
  }

  private func staleContextBeforePendingFollowUp(
    _ context: ShortcutRouteContext
  ) -> LeaderRoutingCancellationContext? {
    guard session.pendingState != nil, let pendingRouteContext else {
      return nil
    }

    if context.activeContexts != pendingRouteContext.activeContexts {
      return .activeContextsChanged
    }
    if context.composerFocused != pendingRouteContext.composerFocused
      || context.paneKeyboardFocused != pendingRouteContext.paneKeyboardFocused
      || context.terminalFocused != pendingRouteContext.terminalFocused
      || context.actionContext.focusedWindowID != pendingRouteContext.actionContext.focusedWindowID
      || context.actionContext.keyboardOwnerPane
        != pendingRouteContext.actionContext.keyboardOwnerPane
    {
      return .focusChanged
    }
    return nil
  }

  private func cancellationContextBeforeTimeout(
    _ context: ShortcutRouteContext
  ) -> LeaderRoutingCancellationContext? {
    if let staleContext = staleContextBeforePendingFollowUp(context) {
      return staleContext
    }
    if context.shortcutRecorderActive {
      return .shortcutRecorderActivated
    }
    if context.modalState == .active {
      return .modalActivated
    }
    if context.commandPaletteOpen {
      return .commandPaletteActivated
    }
    if context.nativeTextInputFocused {
      return .nativeTextInputFocused
    }
    if context.firstResponderHasMarkedText {
      return .firstResponderMarkedText
    }
    return nil
  }

  private func pendingTakeoverSurfaceIsActive(_ context: ShortcutRouteContext) -> Bool {
    guard session.pendingState != nil else { return false }
    return context.shortcutRecorderActive
      || context.modalState == .active
      || context.commandPaletteOpen
      || context.composerFocused
      || context.nativeTextInputFocused
      || context.firstResponderHasMarkedText
  }
}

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
    return handled.contains(identity)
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
  let leaderRoutingState: CommandRoutingLeaderRoutingState
  let leaderTimeoutScheduler: CommandRoutingLeaderTimeoutScheduling
  let diagnostics: [ShortcutResolutionDiagnostic]
  let conflictDiagnostics: [ShortcutConflictDiagnostic]
  private let actionObservationSuppressor: ActionObservationSuppressor?

  @MainActor
  init(
    registry: ActionRegistry,
    shortcutMap: EffectiveShortcutMap,
    router: ShortcutRouter,
    dispatcher: ActionDispatcher,
    keyboardDispatchDeduplicator: ShortcutKeyboardDispatchDeduplicator,
    leaderRoutingState: CommandRoutingLeaderRoutingState = CommandRoutingLeaderRoutingState(),
    leaderTimeoutScheduler: CommandRoutingLeaderTimeoutScheduling = TaskLeaderTimeoutScheduler(),
    diagnostics: [ShortcutResolutionDiagnostic],
    conflictDiagnostics: [ShortcutConflictDiagnostic],
    actionObservationSuppressor: ActionObservationSuppressor? = nil
  ) {
    self.registry = registry
    self.shortcutMap = shortcutMap
    self.router = router
    self.dispatcher = dispatcher
    self.keyboardDispatchDeduplicator = keyboardDispatchDeduplicator
    self.leaderRoutingState = leaderRoutingState
    self.leaderTimeoutScheduler = leaderTimeoutScheduler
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
    leaderRoutingState: CommandRoutingLeaderRoutingState = CommandRoutingLeaderRoutingState(),
    leaderTimeoutScheduler: CommandRoutingLeaderTimeoutScheduling = TaskLeaderTimeoutScheduler(),
    actionObservationSuppressor: ActionObservationSuppressor? = nil
  ) -> CommandRoutingRuntime {
    let buildResult = EffectiveShortcutMap.build(
      keymap: configuration?.keymap ?? .defaults,
      configuredLeader: ConfiguredLeaderShortcut(
        shortcut: configuration?.config.keymap.leader ?? IbudoConfig.defaults.keymap.leader,
        timeoutMilliseconds: configuration?.config.keymap.leaderTimeoutMilliseconds
          ?? IbudoConfig.defaults.keymap.leaderTimeoutMilliseconds
      ),
      registry: registry
    )

    return CommandRoutingRuntime(
      registry: registry,
      shortcutMap: buildResult.map,
      router: ShortcutRouter(map: buildResult.map),
      dispatcher: dispatcher ?? ActionDispatcher(registry: registry),
      keyboardDispatchDeduplicator: ShortcutKeyboardDispatchDeduplicator(),
      leaderRoutingState: leaderRoutingState,
      leaderTimeoutScheduler: leaderTimeoutScheduler,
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

    runtime.leaderRoutingState.installLifecycleCancellation(router: runtime.router)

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
          pendingCancellationContext: { routeContext(event) },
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
    pendingCancellationContext: (() -> ShortcutRouteContext?)? = nil,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared,
    recordActivity: @escaping CommandRoutingActivityRecorder = { _ in },
    appendActivity: @escaping CommandRoutingActivityAppender = { _, _, _, _ in nil },
    confirmAction: @escaping CommandRoutingConfirmationRequester = { _, _, _ in false },
    postDispatchObserver: ActionPostDispatchObserver? = nil
  ) -> Bool {
    if keyboardMenuFallbackSuppressor.consumeIfHandled(event) {
      return true
    }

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
      paneKeyboardFocused: routeContext.paneKeyboardFocused,
      terminalFocused: routeContext.terminalFocused,
      actionContext: actionContext
    )

    let decision = dispatchShortcutEvent(
      event: event,
      keyEvent: keyEvent,
      runtime: runtime,
      routeContext: routeContext,
      pendingCancellationContext: pendingCancellationContext,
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
    if case .handled(.leader) = decision {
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
    if keyboardMenuFallbackSuppressor.consumeIfHandled(event) {
      return true
    }

    let routeDecision = runtime.leaderRoutingState.previewRoute(
      router: runtime.router,
      event: keyEvent,
      context: routeContext
    )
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
    pendingCancellationContext: (() -> ShortcutRouteContext?)? = nil,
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
      pendingCancellationContext: pendingCancellationContext,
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
    pendingCancellationContext: (() -> ShortcutRouteContext?)? = nil,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared,
    recordActivity: @escaping CommandRoutingActivityRecorder = { _ in },
    appendActivity: @escaping CommandRoutingActivityAppender = { _, _, _, _ in nil },
    confirmAction: @escaping CommandRoutingConfirmationRequester = { _, _, _ in false },
    postDispatchObserver: ActionPostDispatchObserver? = nil
  ) -> ShortcutRouteDecision {
    let result = runtime.leaderRoutingState.route(
      router: runtime.router,
      event: keyEvent,
      context: routeContext
    )
    applyLeaderRouteEffects(
      result.effects,
      runtime: runtime,
      actionContext: routeContext.actionContext,
      pendingCancellationContext: pendingCancellationContext,
      runtimeTraceRecorder: runtimeTraceRecorder,
      recorder: recorder,
      recordActivity: recordActivity,
      appendActivity: appendActivity,
      confirmAction: confirmAction,
      postDispatchObserver: postDispatchObserver
    )

    let decision = result.decision
    if case .handled(.leader) = decision {
      keyboardMenuFallbackSuppressor.recordHandled(event)
      return decision
    }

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

  @MainActor
  static func cancelPendingLeader(
    runtime: CommandRoutingRuntime,
    because context: LeaderRoutingCancellationContext
  ) -> ShortcutRouteDecision {
    let result = runtime.leaderRoutingState.cancelPending(
      router: runtime.router,
      because: context
    )
    applyLeaderRouteEffects(
      result.effects,
      runtime: runtime,
      actionContext: ActionContextSnapshot()
    )
    return result.decision
  }

  private static func applyLeaderRouteEffects(
    _ effects: [ShortcutRouteEffect],
    runtime: CommandRoutingRuntime,
    actionContext: ActionContextSnapshot,
    pendingCancellationContext: (() -> ShortcutRouteContext?)? = nil,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared,
    recordActivity: @escaping CommandRoutingActivityRecorder = { _ in },
    appendActivity: @escaping CommandRoutingActivityAppender = { _, _, _, _ in nil },
    confirmAction: @escaping CommandRoutingConfirmationRequester = { _, _, _ in false },
    postDispatchObserver: ActionPostDispatchObserver? = nil
  ) {
    for effect in effects {
      switch effect {
      case .scheduleLeaderTimeout:
        scheduleLeaderTimeout(
          runtime: runtime,
          actionContext: actionContext,
          pendingCancellationContext: pendingCancellationContext,
          runtimeTraceRecorder: runtimeTraceRecorder,
          recorder: recorder,
          recordActivity: recordActivity,
          appendActivity: appendActivity,
          confirmAction: confirmAction,
          postDispatchObserver: postDispatchObserver
        )
      case .cancelLeaderTimeout:
        runtime.leaderRoutingState.cancelTimeout()
      }
    }
  }

  private static func scheduleLeaderTimeout(
    runtime: CommandRoutingRuntime,
    actionContext: ActionContextSnapshot,
    pendingCancellationContext: (() -> ShortcutRouteContext?)?,
    runtimeTraceRecorder: RuntimeTraceRecorder?,
    recorder: AppLifecycleRecording,
    recordActivity: @escaping CommandRoutingActivityRecorder,
    appendActivity: @escaping CommandRoutingActivityAppender,
    confirmAction: @escaping CommandRoutingConfirmationRequester,
    postDispatchObserver: ActionPostDispatchObserver?
  ) {
    let milliseconds =
      runtime.shortcutMap.configuredLeader?.timeoutMilliseconds
      ?? IbudoConfig.defaults.keymap.leaderTimeoutMilliseconds
    runtime.leaderRoutingState.scheduleTimeout(
      milliseconds: milliseconds,
      scheduler: runtime.leaderTimeoutScheduler
    ) {
      if let context = pendingCancellationContext?(),
        let result = runtime.leaderRoutingState.cancelPendingIfContextChanged(
          router: runtime.router,
          context: context
        )
      {
        applyLeaderRouteEffects(
          result.effects,
          runtime: runtime,
          actionContext: context.actionContext,
          pendingCancellationContext: pendingCancellationContext,
          runtimeTraceRecorder: runtimeTraceRecorder,
          recorder: recorder,
          recordActivity: recordActivity,
          appendActivity: appendActivity,
          confirmAction: confirmAction,
          postDispatchObserver: postDispatchObserver
        )
        return
      }
      dispatchLeaderTimeout(
        runtime: runtime,
        actionContext: actionContext,
        runtimeTraceRecorder: runtimeTraceRecorder,
        recorder: recorder,
        recordActivity: recordActivity,
        appendActivity: appendActivity,
        confirmAction: confirmAction,
        postDispatchObserver: postDispatchObserver
      )
    }
  }

  private static func dispatchLeaderTimeout(
    runtime: CommandRoutingRuntime,
    actionContext: ActionContextSnapshot,
    runtimeTraceRecorder: RuntimeTraceRecorder?,
    recorder: AppLifecycleRecording,
    recordActivity: @escaping CommandRoutingActivityRecorder,
    appendActivity: @escaping CommandRoutingActivityAppender,
    confirmAction: @escaping CommandRoutingConfirmationRequester,
    postDispatchObserver: ActionPostDispatchObserver?
  ) {
    let result = runtime.leaderRoutingState.timeout(
      router: runtime.router,
      actionContext: actionContext
    )
    applyLeaderRouteEffects(
      result.effects,
      runtime: runtime,
      actionContext: actionContext,
      runtimeTraceRecorder: runtimeTraceRecorder,
      recorder: recorder,
      recordActivity: recordActivity,
      appendActivity: appendActivity,
      confirmAction: confirmAction,
      postDispatchObserver: postDispatchObserver
    )

    guard case .dispatch(let request, let context) = result.decision else {
      return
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

@MainActor
final class CommandRoutingMonitorStore {
  static let shared = CommandRoutingMonitorStore()

  var monitor: CommandRoutingMonitoring?
}

@MainActor
struct RuntimeLaunchRegistryAssembly {
  let registry: ActionRegistry
  let focusTabActionContextProvider: FocusTabActionContextProvider
}

@MainActor
struct CommandRoutingLaunchActionAssembly {
  let registryAssembly: RuntimeLaunchRegistryAssembly
  let earlyHandlers: RuntimeLaunchEarlyActionHandlerAssembly
  let fileActions: RuntimeLaunchFileActionAssembly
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

func localFilePreviewPathIsDirectory(_ path: String) -> Bool {
  var isDirectory = ObjCBool(false)
  guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
    return false
  }
  return isDirectory.boolValue
}

@MainActor
struct CommandRoutingLaunchRuntimeAssembly {
  let runtime: CommandRoutingRuntime
  let dispatcher: ActionDispatcher
}

@MainActor
extension CommandRoutingLaunchBootstrap {
  static func makeRuntime(
    inputs: RuntimeLaunchInputs,
    foundation: RuntimeLaunchFoundationAssembly,
    actions: CommandRoutingLaunchActionAssembly,
    persistence: RuntimeLaunchPersistenceAssembly,
    runtimeSpan: RuntimeTraceSpan
  ) throws -> CommandRoutingLaunchRuntimeAssembly {
    let dispatcher = ActionDispatcher(
      registry: actions.registryAssembly.registry,
      availabilityRejectionObserver: { request, context, unavailable in
        guard Thread.isMainThread else {
          return
        }
        MainActor.assumeIsolated {
          ComposerActionHandlers.handleSendAvailabilityRejection(
            request: request,
            context: context,
            unavailable: unavailable,
            storeProvider: { persistence.workspaceTabStore },
            storeProviderForContext: actions.earlyHandlers.workspaceTabStore,
            runtimeTraceRecorder: foundation.traceRecorder,
            refreshActionProjection: {
              foundation.runtimeReference.runtime?.refreshActionContextProjection(
                refreshingCommandPaletteContext: true
              )
            }
          )
          if request.id == "git.open_changes" {
            foundation.runtimeReference.runtime?.recordChangesPaneCaptureUnavailable(
              actionContext: context,
              unavailable: unavailable
            )
          }
          if request.id.rawValue.hasPrefix("file_tree.") {
            actions.fileActions.traceTreeActionResult(
              .unavailable(unavailable),
              fileTreeActionTarget(from: request),
              context
            )
          }
          traceUnavailableOperation(
            runtimeTraceRecorder: foundation.traceRecorder,
            request: request,
            context: context,
            unavailable: unavailable,
            store: persistence.workspaceTabStore
          )
        }
      }
    )
    let commandRuntime = try foundation.traceRecorder.withSpan(
      name: "startup.command_routing",
      category: .startup,
      parent: runtimeSpan.context
    ) {
      let runtime = Self.runtime(
        configuration: inputs.core.configuration,
        registry: actions.registryAssembly.registry,
        dispatcher: dispatcher,
        actionObservationSuppressor: persistence.actionObservationSuppressor
      )
      recordShortcutDiagnostics(runtime, recorder: inputs.core.recorder)
      return runtime
    }
    return CommandRoutingLaunchRuntimeAssembly(runtime: commandRuntime, dispatcher: dispatcher)
  }
}

private func fileTreeActionTarget(from request: ActionRequest) -> FileTreeActionTarget {
  FileTreeActionTarget(
    actionID: request.id,
    path: fileTreeActionStringPayload("path", in: request.payload),
    rootPath: fileTreeActionStringPayload("root_path", in: request.payload)
  )
}

private func fileTreeActionStringPayload(
  _ key: String,
  in payload: [String: ActionPayload]
) -> String? {
  guard case .string(let value) = payload[key] else {
    return nil
  }
  return value
}
