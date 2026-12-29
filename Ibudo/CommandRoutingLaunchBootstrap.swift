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
import Observation

typealias CommandRoutingActivityRecorder = (ActivityEventDraft) -> Void
typealias CommandRoutingActivityAppender = (
  _ result: ActionDispatchResult,
  _ request: ActionRequest,
  _ context: ActionContextSnapshot,
  _ traceContext: RuntimeTraceContext?
) -> Error?
typealias CommandRoutingConfirmationRequester =
  @MainActor (ActionConfirmationPrompt, ActionRequest, ActionContextSnapshot) -> Bool
typealias SSHSecretInsertionAccessibilityAnnouncer = @MainActor (String) -> Void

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

/// Observation hook for the shortcut map: views read `value` through `CommandRoutingRuntime.shortcutMap`.
@Observable
final class ShortcutMapRevision: @unchecked Sendable {
  private(set) var value = 0

  @MainActor func bump() { value += 1 }
}

@MainActor
final class DiffCommentKeyboardOwnership {
  var owns: (NSEvent) -> Bool = { _ in false }
}

struct CommandRoutingRuntime {
  let diffCommentKeyboardOwnership: DiffCommentKeyboardOwnership
  let registry: ActionRegistry
  /// Shared by every copy of the runtime, so a keymap reload reaches all of them.
  let shortcutState: ShortcutRuntimeState
  /// Bumped on each keymap reload so SwiftUI menus that read `shortcutMap` refresh.
  let shortcutRevision = ShortcutMapRevision()
  let dispatcher: ActionDispatcher
  let captureWorkspaceActionTarget: @MainActor () -> RemoteServersRuntime.ActionTarget?
  let keyboardDispatchDeduplicator: ShortcutKeyboardDispatchDeduplicator
  let leaderRoutingState: CommandRoutingLeaderRoutingState
  let leaderTimeoutScheduler: CommandRoutingLeaderTimeoutScheduling
  private let sshSecretInsertionAnnouncer: SSHSecretInsertionAccessibilityAnnouncer

  var shortcutMap: EffectiveShortcutMap {
    _ = shortcutRevision.value
    return shortcutState.shortcutMap
  }
  var router: ShortcutRouter { shortcutState.router }
  var diagnostics: [ShortcutResolutionDiagnostic] { shortcutState.diagnostics }
  var conflictDiagnostics: [ShortcutConflictDiagnostic] { shortcutState.conflictDiagnostics }

  @MainActor
  init(
    registry: ActionRegistry,
    shortcutMap: EffectiveShortcutMap,
    router: ShortcutRouter,
    dispatcher: ActionDispatcher,
    captureWorkspaceActionTarget: @escaping @MainActor () -> RemoteServersRuntime.ActionTarget? =
      { nil },
    keyboardDispatchDeduplicator: ShortcutKeyboardDispatchDeduplicator,
    leaderRoutingState: CommandRoutingLeaderRoutingState = CommandRoutingLeaderRoutingState(),
    leaderTimeoutScheduler: CommandRoutingLeaderTimeoutScheduling = TaskLeaderTimeoutScheduler(),
    diagnostics: [ShortcutResolutionDiagnostic],
    conflictDiagnostics: [ShortcutConflictDiagnostic],
    sshSecretInsertionAnnouncer: @escaping SSHSecretInsertionAccessibilityAnnouncer = { _ in }
  ) {
    self.init(
      registry: registry,
      shortcutState: ShortcutRuntimeState(
        shortcutMap: shortcutMap, router: router, diagnostics: diagnostics,
        conflictDiagnostics: conflictDiagnostics),
      dispatcher: dispatcher,
      captureWorkspaceActionTarget: captureWorkspaceActionTarget,
      keyboardDispatchDeduplicator: keyboardDispatchDeduplicator,
      leaderRoutingState: leaderRoutingState,
      leaderTimeoutScheduler: leaderTimeoutScheduler,
      sshSecretInsertionAnnouncer: sshSecretInsertionAnnouncer
    )
  }

  @MainActor
  init(
    registry: ActionRegistry,
    shortcutState: ShortcutRuntimeState,
    dispatcher: ActionDispatcher,
    captureWorkspaceActionTarget: @escaping @MainActor () -> RemoteServersRuntime.ActionTarget?,
    keyboardDispatchDeduplicator: ShortcutKeyboardDispatchDeduplicator,
    leaderRoutingState: CommandRoutingLeaderRoutingState,
    leaderTimeoutScheduler: CommandRoutingLeaderTimeoutScheduling,
    sshSecretInsertionAnnouncer: @escaping SSHSecretInsertionAccessibilityAnnouncer
  ) {
    self.diffCommentKeyboardOwnership = DiffCommentKeyboardOwnership()
    self.registry = registry
    self.shortcutState = shortcutState
    self.dispatcher = dispatcher
    self.captureWorkspaceActionTarget = captureWorkspaceActionTarget
    self.keyboardDispatchDeduplicator = keyboardDispatchDeduplicator
    self.leaderRoutingState = leaderRoutingState
    self.leaderTimeoutScheduler = leaderTimeoutScheduler
    self.sshSecretInsertionAnnouncer = sshSecretInsertionAnnouncer
  }

  func rebuildShortcuts(keymap: IbudoKeymap, leader: ConfiguredLeaderShortcut?) -> Bool {
    shortcutState.rebuild(keymap: keymap, leader: leader, registry: registry)
  }

  func descriptor(for id: ActionID) -> ActionDescriptor? {
    registry.descriptor(for: id)
  }

  func actionTitles() -> [ActionID: String] {
    Dictionary(
      registry.allDescriptors().map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
  }

  @MainActor
  func announceSSHSecretInsertion(_ message: String) {
    sshSecretInsertionAnnouncer(message)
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
    captureWorkspaceActionTarget: @escaping @MainActor () -> RemoteServersRuntime.ActionTarget? =
      { nil },
    leaderRoutingState: CommandRoutingLeaderRoutingState = CommandRoutingLeaderRoutingState(),
    leaderTimeoutScheduler: CommandRoutingLeaderTimeoutScheduling = TaskLeaderTimeoutScheduler(),
    sshSecretInsertionAnnouncer: @escaping SSHSecretInsertionAccessibilityAnnouncer = { _ in }
  ) -> CommandRoutingRuntime {
    return CommandRoutingRuntime(
      registry: registry,
      shortcutState: ShortcutRuntimeState(
        keymap: configuration?.keymap ?? .defaults,
        leader: Self.configuredLeader(in: configuration), registry: registry),
      dispatcher: dispatcher ?? ActionDispatcher(registry: registry),
      captureWorkspaceActionTarget: captureWorkspaceActionTarget,
      keyboardDispatchDeduplicator: ShortcutKeyboardDispatchDeduplicator(),
      leaderRoutingState: leaderRoutingState,
      leaderTimeoutScheduler: leaderTimeoutScheduler,
      sshSecretInsertionAnnouncer: sshSecretInsertionAnnouncer
    )
  }

  static func configuredLeader(in configuration: ConfigurationBootstrapResult?)
    -> ConfiguredLeaderShortcut
  {
    ConfiguredLeaderShortcut(
      shortcut: configuration?.config.keymap.leader ?? IbudoConfig.defaults.keymap.leader,
      timeoutMilliseconds: configuration?.config.keymap.leaderTimeoutMilliseconds
        ?? IbudoConfig.defaults.keymap.leaderTimeoutMilliseconds
    )
  }

  /// Applies a reloaded keymap or leader. A pending leader sequence belongs to the old map.
  static func reloadKeymap(
    _ runtime: CommandRoutingRuntime,
    configuration: ConfigurationBootstrapResult,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared
  ) {
    guard
      runtime.rebuildShortcuts(
        keymap: configuration.keymap,
        leader: configuredLeader(in: configuration))
    else { return }
    runtime.shortcutRevision.bump()
    _ = cancelPendingLeader(runtime: runtime, because: .activeContextsChanged)
    recordShortcutDiagnostics(runtime, recorder: recorder)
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
    if consumeKeyboardMenuFallbackIfHandled(event) {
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
      popupFocused: routeContext.popupFocused,
      floatingPaneFocused: routeContext.floatingPaneFocused,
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
    if case .handled = decision {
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
    if consumeKeyboardMenuFallbackIfHandled(event) {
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
      return dispatchUnadaptedPaletteEvent(event)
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
    if SettingsWindowController.owns(event.window ?? NSApplication.shared.keyWindow) {
      return .appKitPassthrough
    }
    // The monitor only sees the main window's plain keys, so a sequence started in a popover or an
    // alert could never go on.
    if event.window is NSPanel,
      keyEvent.shortcut == runtime.shortcutState.shortcutMap.configuredLeader?.shortcut
    {
      return .appKitPassthrough
    }
    if paletteAlreadyConsumed(event) { return .handled(.commandPalette) }
    if !routeContext.commandPaletteOpen,
      keyEvent.shortcut == Shortcut("cmd-return"), runtime.diffCommentKeyboardOwnership.owns(event)
    {
      return .appKitPassthrough
    }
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
    // Modal default/cancel controls still need AppKit delivery after routing blocks workspace actions.
    if decision == .handled(.modal) { return .appKitPassthrough }
    if decision == .handled(.floatingPaneClose) {
      (event.window as? FloatingPanePanel)?.requestClose()
    }
    if routeContext.commandPaletteOpen, decision == .nativeInputPassthrough {
      recordKeyboardMenuFallbackHandled(event, paletteOwned: true)
      CommandPaletteKeyboardInput.deliver(event)
      return .handled(.commandPalette)
    }
    if case .handled = decision {
      recordKeyboardMenuFallbackHandled(event, paletteOwned: routeContext.commandPaletteOpen)
      return decision
    }

    guard case .dispatch(let request, let context) = decision else {
      return decision
    }

    if request.id.rawValue.hasPrefix("browser."),
      !runtime.dispatcher.canDispatch(request, context: context)
    {
      return .appKitPassthrough
    }

    guard runtime.keyboardDispatchDeduplicator.claim(event: event, keyEvent: keyEvent) else {
      return decision
    }

    // The action sends to the server on screen, and this window's pane can be another server's.
    if request.id == "input.send_key", let window = event.window as? PaneWindow {
      if case .string(let key)? = request.payload["key"], let key = InputKeyStroke(key) {
        window.sendKey(key)
      }
      recordKeyboardMenuFallbackHandled(event)
      return decision
    }

    dispatchRoutedAction(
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

    recordKeyboardMenuFallbackHandled(event)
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
      case .rejectLeaderKey:
        break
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
      // The sequence stays pending; pausing only reveals what can come next.
      runtime.leaderRoutingState.showHints()
    }
  }

  private static func dispatchRoutedAction(
    _ request: ActionRequest,
    context: ActionContextSnapshot,
    runtime: CommandRoutingRuntime,
    source: String,
    tracing: ActionDispatchTraceContext,
    confirmAction: @escaping CommandRoutingConfirmationRequester,
    postDispatchObserver: ActionPostDispatchObserver?
  ) {
    guard runtime.dispatcher.requiresAsyncDispatch(request) else {
      _ = dispatchUserActionWithConfirmation(
        request,
        context: context,
        runtime: runtime,
        source: source,
        tracing: tracing,
        confirmAction: confirmAction,
        postDispatchObserver: postDispatchObserver)
      return
    }

    let target = RemoteServersRuntime.actionTarget ?? runtime.captureWorkspaceActionTarget()
    let shownWorkspace = runtime.captureWorkspaceActionTarget()
    // Prompts and refusals for a workspace that is no longer showing are dropped.
    let isStillShown: @MainActor () -> Bool = {
      shownWorkspace?.isSameOwner(as: runtime.captureWorkspaceActionTarget()) ?? true
    }
    Task { @MainActor in
      await RemoteServersRuntime.$actionTarget.withValue(target) {
        let isSecretInsertion = SSHSecretInsertionActionID.contains(request.id)
        let result: ActionDispatchResult
        do {
          let initialResult = try await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
            request,
            context: context,
            runtime: runtime,
            source: source,
            tracing: tracing)
          if case .requiresConfirmation(let prompt) = initialResult, isStillShown(),
            confirmAction(prompt, request, context)
          {
            result = try await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
              request,
              context: context,
              runtime: runtime,
              source: source,
              confirmation: .confirmed(prompt.id),
              tracing: tracing)
          } else {
            result = initialResult
          }
        } catch is CancellationError {
          return
        } catch {
          result =
            isSecretInsertion
            ? .unavailable(
              ActionUnavailable(
                reason: "SSH secret insertion could not be completed.",
                diagnosticCode: "ssh_secret_insertion_unavailable"))
            : .failed(
              ActionDispatchFailure(
                message: "The action could not be completed.",
                diagnostic: ActionDispatchDiagnostic(
                  actionID: request.id,
                  domain: .system,
                  severity: .error,
                  recovery: .retryable,
                  message: "The action could not be completed.",
                  diagnosticCode: "async_action_dispatch_failed")))
        }
        // A refused secret shortcut is announced and shown: the banner can be silenced by Focus.
        if isStillShown() {
          GestureFailurePresenter.reportDispatch(
            result, action: runtime.dispatcher.registry.canonicalID(for: request.id),
            source: source, reportsRemoteRefusal: target?.isLocal == false)
          reportRemoteWorkspaceRefusal(result, target: target) { reason in
            Task {
              await ImagePasteNotificationService.shared.notifyRemoteActionUnavailable(
                message: reason, isStillShown: isStillShown)
            }
          }
        }
        if isSecretInsertion {
          guard let message = SSHSecretInsertionFeedback.message(for: result) else { return }
          runtime.announceSSHSecretInsertion(message)
        } else {
          postDispatchObserver?(request, result)
        }
      }
    }
  }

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
    let runtimeReference = foundation.runtimeReference
    let registry = actions.registryAssembly.registry
    let appDispatcher = ActionDispatcher(registry: registry)
    let dispatcher = ActionDispatcher(
      registry: actions.registryAssembly.registry,
      availabilityRejectionObserver: { request, context, unavailable in
        guard !SSHSecretInsertionActionID.contains(request.id) else { return }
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
          if request.id == "git.open_diff_pane" {
            foundation.runtimeReference.runtime?.recordDiffPaneCaptureUnavailable(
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
      },
      route: { request, context in
        // Production command routing accesses the window graph on the main actor.
        guard Thread.isMainThread else {
          switch RemoteServersRuntime.actionTarget {
          case .local: return nil
          case .none:
            guard runtimeReference.remoteDisplayed.withLock({ $0 }) else { return nil }
          case .forwarded, .unavailable: break
          }
          let unavailable = ActionUnavailable(
            reason: "Workspace actions must run on the main thread.",
            diagnosticCode: "workspace_runtime_off_main_thread")
          return ActionDispatcher.Route(
            dispatch: { _ in .unavailable(unavailable) },
            dispatchAsync: { _ in .unavailable(unavailable) },
            availability: { .unavailable(unavailable) })
        }
        return MainActor.assumeIsolated {
          let canonical = ActionRequest(
            id: registry.canonicalID(for: request.id), payload: request.payload)
          guard let runtime = runtimeReference.runtime else { return nil }
          let servers = runtime.remoteServers
          if canonical.id == "command_palette.open" || PaletteScopes.isScopeAction(canonical.id),
            !servers.routedActionTarget.isLocal
          {
            // The palette's local focus coordinator must never capture a forwarded pane ID.
            let appContext = ActionContextSnapshot(focusedWindowID: context.focusedWindowID)
            return ActionDispatcher.Route(
              dispatch: {
                appDispatcher.dispatch(canonical, context: appContext, confirmation: $0)
              },
              dispatchAsync: {
                try await appDispatcher.dispatchAsync(
                  canonical, context: appContext, confirmation: $0)
              },
              availability: { appDispatcher.availability(canonical, context: appContext) })
          }
          return servers.actionRoute(canonical, context: context)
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
        captureWorkspaceActionTarget: {
          runtimeReference.runtime?.remoteServers.workspaceActionTarget ?? .local
        },
        sshSecretInsertionAnnouncer: SSHSecretInsertionFeedback.announce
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
