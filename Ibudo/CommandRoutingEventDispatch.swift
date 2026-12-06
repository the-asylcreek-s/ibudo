import AppKit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import Observation

@MainActor
protocol CommandRoutingLeaderTimeoutHandle: AnyObject, Sendable {
  func cancel()
}

@MainActor
protocol CommandRoutingLeaderTimeoutScheduling: AnyObject, Sendable {
  func schedule(afterMilliseconds milliseconds: Int, fire: @escaping @MainActor () -> Void)
    -> CommandRoutingLeaderTimeoutHandle
}

@MainActor
@Observable
final class CommandRoutingLeaderRoutingState: @unchecked Sendable {
  private var session = LeaderRoutingSession()
  private var pendingRouteContext: ShortcutRouteContext?
  private var timeoutHandle: CommandRoutingLeaderTimeoutHandle?
  private var timeoutGeneration = 0
  private var lifecycleObservers: [NSObjectProtocol] = []
  private var mouseDownMonitor: Any?

  /// True once the timeout has passed; the sequence then waits for a key instead of expiring.
  private(set) var hintsVisible = false
  private(set) var rejection: (keys: [String], windowID: String?)?
  private var rejectionGeneration = 0

  func isPending(in windowID: String?) -> Bool { pendingState(in: windowID) != nil }

  func pendingState(in windowID: String?) -> LeaderPendingState? {
    guard let windowID, pendingRouteContext?.actionContext.focusedWindowID == windowID else {
      return nil
    }
    return session.pendingState
  }

  func rejectedKeys(in windowID: String?) -> [String]? {
    guard let rejection, rejection.windowID == windowID else { return nil }
    return rejection.keys
  }

  func showHints() {
    guard session.pendingState != nil else { return }
    hintsVisible = true
  }

  private func flashRejection(keys: [String], windowID: String?) {
    rejectionGeneration += 1
    let generation = rejectionGeneration
    rejection = (keys, windowID)
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(450))
      guard let self, self.rejectionGeneration == generation else { return }
      self.rejection = nil
    }
  }

  func route(router: ShortcutRouter, event: ShortcutKeyEvent, context: ShortcutRouteContext)
    -> ShortcutRouteResult
  {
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

    let enteredBefore = session.pendingState?.enteredStrokes
    let result = router.route(event, context: context, session: &session)
    if result.effects.contains(.rejectLeaderKey), let enteredBefore {
      flashRejection(
        keys: enteredBefore + [event.shortcut.normalized],
        windowID: context.actionContext.focusedWindowID)
    }
    updatePendingContext(after: result, context: context)
    return result
  }

  func previewRoute(router: ShortcutRouter, event: ShortcutKeyEvent, context: ShortcutRouteContext)
    -> ShortcutRouteDecision
  {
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

  func cancelPending(router: ShortcutRouter, because context: LeaderRoutingCancellationContext)
    -> ShortcutRouteResult
  {
    let result = router.cancelPendingLeader(because: context, session: &session)
    updatePendingContext(after: result, context: pendingRouteContext)
    return result
  }

  func cancelPendingIfContextChanged(
    router: ShortcutRouter, context: ShortcutRouteContext
  ) -> ShortcutRouteResult? {
    guard let cancellationContext = cancellationContextBeforeTimeout(context) else {
      return nil
    }
    return cancelPending(router: router, because: cancellationContext)
  }

  func scheduleTimeout(
    milliseconds: Int, scheduler: CommandRoutingLeaderTimeoutScheduling,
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
    // Pending sequences no longer expire, so a click elsewhere has to end them.
    mouseDownMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    ) { [weak self] event in
      MainActor.assumeIsolated {
        guard let self, self.session.pendingState != nil else { return }
        _ = self.cancelPending(router: router, because: .focusChanged)
        self.cancelTimeout()
      }
      return event
    }
  }

  private func updatePendingContext(
    after result: ShortcutRouteResult, context: ShortcutRouteContext?
  ) {
    pendingRouteContext = result.pendingState == nil ? nil : context
    if result.pendingState == nil { hintsVisible = false } else { rejection = nil }
  }

  private func staleContextBeforePendingFollowUp(_ context: ShortcutRouteContext)
    -> LeaderRoutingCancellationContext?
  {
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

  private func cancellationContextBeforeTimeout(_ context: ShortcutRouteContext)
    -> LeaderRoutingCancellationContext?
  {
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
  private var paletteHandled = Set<KeyboardMenuFallbackIdentity>()
  private var orderedHandled = [KeyboardMenuFallbackIdentity]()

  init(limit: Int = 32) {
    self.limit = limit
  }

  func recordHandled(_ event: NSEvent, paletteOwned: Bool) {
    guard let identity = KeyboardMenuFallbackIdentity(event: event) else { return }
    if paletteOwned { paletteHandled.insert(identity) }
    if !handled.insert(identity).inserted {
      return
    }

    orderedHandled.append(identity)
    if orderedHandled.count > limit {
      let removeCount = orderedHandled.count - limit
      let obsolete = orderedHandled.prefix(removeCount)
      for identity in obsolete {
        handled.remove(identity)
        paletteHandled.remove(identity)
      }
      orderedHandled.removeFirst(removeCount)
    }
  }

  func consumeIfHandled(_ event: NSEvent) -> Bool {
    guard let identity = KeyboardMenuFallbackIdentity(event: event) else { return false }
    return handled.contains(identity)
  }

  func paletteConsumed(_ event: NSEvent) -> Bool {
    guard let identity = KeyboardMenuFallbackIdentity(event: event) else { return false }
    return paletteHandled.contains(identity)
  }

  func reset() {
    paletteHandled.removeAll()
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

@MainActor
extension CommandRoutingLaunchBootstrap {
  static func install(
    runtime: CommandRoutingRuntime?,
    mainWindow: NSWindow? = nil,
    monitorStore: CommandRoutingMonitorStore = .shared,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    routeContext: @escaping CommandRoutingRouteContextProvider =
      AppShellRouteContextProvider.routeContext,
    windowNumberProvider: @escaping CommandRoutingWindowNumberProvider = {
      MainActor.assumeIsolated {
        let application = NSApplication.shared
        return (application.mainWindow ?? application.keyWindow)?.windowNumber
      }
    },
    makeMonitor: CommandRoutingMonitorFactory = { route, eventFilter in
      AppShortcutMonitor(
        route: route, eventFilter: eventFilter,
        handleUnadapted: dispatchUnadaptedPaletteEvent)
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
      { event in paletteAlreadyConsumed(event) || eventFilter(event) }
    )

    monitor.install()
    monitorStore.monitor = monitor
  }

  private static func mainWindowEventFilter(
    initialWindowNumber: Int?, windowNumberProvider: @escaping CommandRoutingWindowNumberProvider
  ) -> (NSEvent) -> Bool {
    { event in
      guard let expectedWindowNumber = windowNumberProvider() ?? initialWindowNumber else {
        return true
      }

      return expectedWindowNumber != 0 && event.windowNumber == expectedWindowNumber
    }
  }

  @MainActor
  static func recordKeyboardMenuFallbackHandled(_ event: NSEvent, paletteOwned: Bool = false) {
    keyboardMenuFallbackSuppressor.recordHandled(event, paletteOwned: paletteOwned)
  }

  static func dispatchUnadaptedPaletteEvent(_ event: NSEvent) -> Bool {
    if paletteAlreadyConsumed(event) { return true }
    guard event.type == .keyDown, CommandPaletteKeyboardInput.owns(event.window) else {
      return false
    }
    recordKeyboardMenuFallbackHandled(event, paletteOwned: true)
    return CommandPaletteKeyboardInput.handleUnadapted(event)
  }

  static func paletteAlreadyConsumed(_ event: NSEvent) -> Bool {
    keyboardMenuFallbackSuppressor.paletteConsumed(event)
  }

  @MainActor
  static func consumeKeyboardMenuFallbackIfHandled(_ event: NSEvent?) -> Bool {
    guard let event else { return false }
    return keyboardMenuFallbackSuppressor.consumeIfHandled(event)
  }

  @discardableResult
  static func dispatchUserActionWithConfirmation(
    _ request: ActionRequest,
    context: ActionContextSnapshot,
    runtime: CommandRoutingRuntime,
    source: String,
    tracing: ActionDispatchTraceContext = ActionDispatchTraceContext(),
    confirmAction: CommandRoutingConfirmationRequester = { _, _, _ in false },
    postDispatchObserver: ActionPostDispatchObserver? = nil,
    reportsRemoteRefusal: Bool = true,
    showRemoteRefusal: (@MainActor (String) -> Void)? = nil
  ) -> ActionDispatchResult {
    let shownWorkspace = runtime.captureWorkspaceActionTarget()
    let target = RemoteServersRuntime.actionTarget ?? shownWorkspace
    let isStillShown: @MainActor () -> Bool = {
      shownWorkspace?.isSameOwner(as: runtime.captureWorkspaceActionTarget()) ?? true
    }
    let showRefusal: @MainActor (String) -> Void = { reason in
      guard reportsRemoteRefusal, isStillShown() else { return }
      if let showRemoteRefusal {
        showRemoteRefusal(reason)
      } else {
        presentRemoteWorkspaceRefusal(reason, isStillShown: isStillShown)
      }
    }
    return RemoteServersRuntime.$actionTarget.withValue(target) {
      let result = runtime.dispatchSuppressingActionMediatedObservations(request) {
        RuntimeLaunchBootstrap.dispatchWithTrace(
          request,
          context: context,
          runtime: runtime,
          source: source,
          tracing: tracing,
          reportsRemoteRefusal: reportsRemoteRefusal && target?.isLocal == false
        )
      }
      if !SSHSecretInsertionActionID.contains(request.id) {
        postDispatchObserver?(request, result)
      }

      guard case .requiresConfirmation(let prompt) = result else {
        reportRemoteWorkspaceRefusal(result, target: target, show: showRefusal)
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
          tracing: tracing,
          reportsRemoteRefusal: reportsRemoteRefusal && target?.isLocal == false
        )
      }
      if !SSHSecretInsertionActionID.contains(request.id) {
        postDispatchObserver?(request, confirmedResult)
      }
      reportRemoteWorkspaceRefusal(confirmedResult, target: target, show: showRefusal)
      return confirmedResult
    }
  }

  static func reportRemoteWorkspaceRefusal(
    _ result: ActionDispatchResult, target: RemoteServersRuntime.ActionTarget?,
    show: @MainActor (String) -> Void
  ) {
    guard target?.isLocal == false, case .unavailable(let refusal) = result,
      refusal.isRemoteWorkspaceRefusal
    else { return }
    show(refusal.reason)
  }

  private static func presentRemoteWorkspaceRefusal(
    _ reason: String, isStillShown: @escaping @MainActor () -> Bool
  ) {
    Task {
      await ImagePasteNotificationService.shared.notifyRemoteActionUnavailable(
        message: reason, isStillShown: isStillShown)
    }
  }

  @MainActor
  static func resetForTesting() {
    CommandRoutingMonitorStore.shared.monitor = nil
    keyboardMenuFallbackSuppressor.reset()
  }

  private static let keyboardMenuFallbackSuppressor = KeyboardMenuFallbackSuppressor()
}

@MainActor
final class CommandRoutingMonitorStore {
  static let shared = CommandRoutingMonitorStore()

  var monitor: CommandRoutingMonitoring?
}
