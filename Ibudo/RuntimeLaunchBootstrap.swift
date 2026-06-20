import AppKit
import Bonsplit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime

typealias ActionPostDispatchObserver = @MainActor (ActionRequest, ActionDispatchResult) -> Void
typealias WorkspaceTabStoreMutationObserver =
  @MainActor (WorkspaceTabStoreMutationNotification) -> Void

struct WorkspaceTabStoreMutationNotification {
  let workspaceTabAction: ActionRequest
  let result: ActionDispatchResult
  let persistsSession: Bool

  init(
    workspaceTabAction: ActionRequest,
    result: ActionDispatchResult,
    persistsSession: Bool = true
  ) {
    self.workspaceTabAction = workspaceTabAction
    self.result = result
    self.persistsSession = persistsSession
  }
}

@MainActor
final class IbudoRuntime {
  let configuration: ConfigurationBootstrapResult?
  let database: AppDatabase
  let activityEventStore: ActivityEventStore
  let runtimeTraceRecorder: RuntimeTraceRecorder
  let commandRoutingRuntime: CommandRoutingRuntime
  let workspaceTabLifecycleRecorder: WorkspaceTabLifecycleRecording
  let workspaceTabStore: WorkspaceTabStore
  let terminalRuntimeRegistry: TerminalRuntimeRegistry
  let terminalRuntimeBootstrap: TerminalRuntimeBootstrap
  let terminalMetadataCoordinator: TerminalMetadataCoordinator
  let terminalExitRouter: TerminalExitRouter
  let bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry
  let actionDispatcher: ActionDispatcher
  let commandUsageStore: CommandUsageStore
  let commandPaletteController: CommandPaletteController
  let sessionPersistenceCoordinator: SessionPersistenceCoordinator?
  let postDispatchObserver: ActionPostDispatchObserver?

  init(
    configuration: ConfigurationBootstrapResult?,
    database: AppDatabase,
    activityEventStore: ActivityEventStore,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    commandRoutingRuntime: CommandRoutingRuntime,
    workspaceTabLifecycleRecorder: WorkspaceTabLifecycleRecording,
    workspaceTabStore: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry,
    terminalRuntimeBootstrap: TerminalRuntimeBootstrap,
    terminalMetadataCoordinator: TerminalMetadataCoordinator,
    terminalExitRouter: TerminalExitRouter,
    bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry,
    actionDispatcher: ActionDispatcher,
    commandUsageStore: CommandUsageStore,
    commandPaletteController: CommandPaletteController,
    sessionPersistenceCoordinator: SessionPersistenceCoordinator?,
    postDispatchObserver: ActionPostDispatchObserver?
  ) {
    self.configuration = configuration
    self.database = database
    self.activityEventStore = activityEventStore
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.commandRoutingRuntime = commandRoutingRuntime
    self.workspaceTabLifecycleRecorder = workspaceTabLifecycleRecorder
    self.workspaceTabStore = workspaceTabStore
    self.terminalRuntimeRegistry = terminalRuntimeRegistry
    self.terminalRuntimeBootstrap = terminalRuntimeBootstrap
    self.terminalMetadataCoordinator = terminalMetadataCoordinator
    self.terminalExitRouter = terminalExitRouter
    self.bonsplitWorkspaceTabSurfaceRegistry = bonsplitWorkspaceTabSurfaceRegistry
    self.actionDispatcher = actionDispatcher
    self.commandUsageStore = commandUsageStore
    self.commandPaletteController = commandPaletteController
    self.sessionPersistenceCoordinator = sessionPersistenceCoordinator
    self.postDispatchObserver = postDispatchObserver
  }

  func currentActionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    workspaceTabStore.actionContext(focusedWindowID: focusedWindowID)
  }

  func terminalProcessDidExit(
    _ paneContentID: PaneContentID,
    status: TerminalProcessExitStatus
  ) {
    terminalProcessDidExit(paneContentID, report: .statusOnly(status))
  }

  func terminalProcessDidExit(
    _ paneContentID: PaneContentID,
    report: TerminalProcessExitReport
  ) {
    terminalExitRouter.handleExit(paneContentID: paneContentID, report: report)
  }
}

@MainActor
enum RuntimeLaunchBootstrap {
  static func runtime(
    configuration: ConfigurationBootstrapResult?,
    database: AppDatabase,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    activityEventStore: ActivityEventStore? = nil,
    copyToPasteboard: @escaping @Sendable (String) -> Void = { text in
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    },
    shellActions: ShellActionHandlers? = nil,
    postDispatchObserver: ActionPostDispatchObserver? = nil,
    workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver? = nil,
    restorePlan: SessionRestorePlan? = nil,
    windowMetadataProvider: @escaping @MainActor () -> SessionPersistenceWindowSnapshotContext = {
      SessionPersistenceWindowSnapshotContext()
    },
    sessionPersistenceScheduler: SessionPersistenceScheduling = SessionPersistenceDispatchScheduler(),
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared,
    usageScores: (@Sendable () throws -> [ActionID: Int])? = nil,
    workspaceTabIDGenerator: WorkspaceTabIDGenerator = .uuid(),
    defaultTerminalCWD: String = TerminalDefaultCWDResolver().defaultLocalCWD(),
    terminalRuntimeAdapterFactory: @escaping TerminalRuntimeAdapterFactory = { _, _, _ in
      if AppDiagnosticsBootstrap.isRunningUnderXCTest(
        environment: ProcessInfo.processInfo.environment
      ) {
        return HeadlessTerminalRuntimeAdapter()
      }
      return GhosttyTerminalRuntimeAdapter()
    },
    terminalMetadataScheduler: TerminalMetadataScheduling = TerminalMetadataDispatchScheduler(),
    terminalMetadataProjectionInvalidationObserver: (@MainActor () -> Void)? = nil,
    terminalMetadataVisiblePaneSync:
      (@MainActor (WorkspaceTabID, PaneContentRecord) -> Void)? = nil
  ) throws -> IbudoRuntime {
    let runtimeTraceRecorder = runtimeTraceRecorder ?? defaultRuntimeTraceRecorder()
    let runtimeSpan = runtimeTraceRecorder.startSpan(name: "startup.runtime", category: .startup)

    do {
      let usageStore = CommandUsageStore(database: database)
      let activityEventStore = activityEventStore ?? ActivityEventStore(database: database)
      let usageScoreCache = usageScoreCache(
        usageStore: usageStore,
        runtimeTraceRecorder: runtimeTraceRecorder,
        usageScores: usageScores
      )
      let controllerBox = CommandPaletteControllerBox()
      let sessionPersistenceCoordinatorBox = SessionPersistenceCoordinatorBox()
      let shellActions =
        shellActions
        ?? defaultShellActions(
          controllerBox: controllerBox,
          runtimeTraceRecorder: runtimeTraceRecorder,
          copyToPasteboard: copyToPasteboard
        )

      let workspaceTabLifecycleRecorder = WorkspaceTabTraceRecorder(
        runtimeTraceRecorder: runtimeTraceRecorder
      )
      let workspaceTabStore = WorkspaceTabStore(
        idGenerator: workspaceTabIDGenerator,
        defaultTerminalCWD: defaultTerminalCWD,
        lifecycleRecorder: workspaceTabLifecycleRecorder,
        paneLifecycleRecorder: workspaceTabLifecycleRecorder
      )
      let terminalRuntimeRegistry = TerminalRuntimeBootstrap.registry(
        configuration: configuration,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityEventStore,
        adapterFactory: terminalRuntimeAdapterFactory
      )
      let terminalLaunchCWDResolver = TerminalLaunchCWDResolver(
        defaultTerminalCWD: defaultTerminalCWD,
        warningRecorder: { warning in
          recordTerminalCWDWarning(warning, runtimeTraceRecorder: runtimeTraceRecorder)
        }
      )
      let terminalRuntimeBootstrap = TerminalRuntimeBootstrap(
        registry: terminalRuntimeRegistry,
        defaultTerminalCWD: defaultTerminalCWD,
        cwdResolver: terminalLaunchCWDResolver,
        configuration: configuration,
        configResolver: TerminalConfigRuntimeBridge().resolve
      )
      var sessionPersistenceCoordinator: SessionPersistenceCoordinator?
      let terminalMetadataCoordinator = TerminalMetadataCoordinator(
        workspaceTabStore: workspaceTabStore,
        terminalRuntimeRegistry: terminalRuntimeRegistry,
        traceRecorder: { event in
          TerminalRuntimeBootstrap.recordTraceEvent(
            event,
            runtimeTraceRecorder: runtimeTraceRecorder,
            activityEventStore: activityEventStore
          )
        },
        activityEventStore: activityEventStore,
        scheduler: terminalMetadataScheduler,
        onSessionMetadataChanged: {
          sessionPersistenceCoordinator?.scheduleDebouncedWrite(reason: "terminal.metadata")
        },
        onProjectionInvalidated: {
          terminalMetadataProjectionInvalidationObserver?()
        },
        syncVisiblePaneContent: { workspaceTabID, paneContent in
          terminalMetadataVisiblePaneSync?(workspaceTabID, paneContent)
        }
      )
      terminalRuntimeRegistry.bindMetadataHandler {
        [weak terminalMetadataCoordinator] paneContentID, signal in
        terminalMetadataCoordinator?.handle(signal, for: paneContentID)
      }
      let bonsplitWorkspaceTabSurfaceRegistry = BonsplitWorkspaceTabSurfaceRegistry()
      let terminalConfigReloadCoordinator = TerminalConfigReloadCoordinator(
        store: workspaceTabStore,
        registry: terminalRuntimeRegistry,
        activityEventStore: activityEventStore
      )
      let terminalConfigActions = TerminalConfigActionHandlers.reloadBacked(
        terminalConfigReloadCoordinator,
        configuration: configuration
      )
      let registry = try ActionRegistry.builtIns(
        shellActions: shellActions,
        workspaceTabActions: .storeBacked(
          workspaceTabStore,
          terminalRuntimeBootstrap: terminalRuntimeBootstrap,
          terminalRuntimeRegistry: terminalRuntimeRegistry
        ),
        paneActions: .storeBacked(
          store: workspaceTabStore,
          terminalRuntimeRegistry: terminalRuntimeRegistry,
          runtimeTraceRecorder: runtimeTraceRecorder,
          activityEventStore: activityEventStore,
          lastPaneExitPolicy: configuration?.config.terminal.whenLastPaneExits ?? .default,
          surfaceForTab: bonsplitWorkspaceTabSurfaceRegistry.surface(for:)
        ),
        terminalConfigActions: terminalConfigActions,
        sessionRestoreDiagnosticActions: SessionRestoreDiagnosticActionHandlers(
          resetSessionRestore: { request, context, confirmation in
            guard Thread.isMainThread else {
              return RuntimeLaunchBootstrap.sessionRestoreResetFailure(
                actionID: request.id,
                message: "Session restore reset must run on the main thread.",
                diagnosticCode: "session_restore_reset_off_main_thread"
              )
            }
            return MainActor.assumeIsolated {
              guard let coordinator = sessionPersistenceCoordinatorBox.coordinator else {
                return RuntimeLaunchBootstrap.sessionRestoreResetFailure(
                  actionID: request.id,
                  message: "Session restore diagnostics are not available yet.",
                  diagnosticCode: "missing_session_restore_diagnostics"
                )
              }
              return SessionRestoreDiagnosticActionHandlers.coordinatorBacked(coordinator)
                .resetSessionRestore(request, context, confirmation)
            }
          }
        )
      )
      let initializedSessionPersistenceCoordinator = SessionPersistenceCoordinator(
        sessionStore: SessionStore(database: database),
        workspaceTabStore: workspaceTabStore,
        actionRegistry: registry,
        windowMetadataProvider: windowMetadataProvider,
        scheduler: sessionPersistenceScheduler,
        activityEventStore: activityEventStore,
        runtimeTraceRecorder: runtimeTraceRecorder
      )
      sessionPersistenceCoordinator = initializedSessionPersistenceCoordinator
      sessionPersistenceCoordinatorBox.coordinator = initializedSessionPersistenceCoordinator
      if restorePlan?.preservesExistingRowsOnFreshStartup == true {
        initializedSessionPersistenceCoordinator.beginStartupPreservingSavedSessionRows()
      }
      let effectivePostDispatchObserver = composeActionPostDispatchObservers(
        postDispatchObserver,
        { request, result in
          initializedSessionPersistenceCoordinator.recordDispatch(request: request, result: result)
        }
      )
      let effectiveWorkspaceTabMutationObserver = composeWorkspaceTabStoreMutationObservers(
        workspaceTabMutationObserver,
        { notification in
          initializedSessionPersistenceCoordinator.recordWorkspaceTabStoreMutation(notification)
        }
      )
      let terminalExitRouter = TerminalExitRouter(
        store: workspaceTabStore,
        registry: terminalRuntimeRegistry,
        bootstrap: terminalRuntimeBootstrap,
        bonsplitSurfaceRegistry: bonsplitWorkspaceTabSurfaceRegistry,
        lastPaneExitPolicy: configuration?.config.terminal.whenLastPaneExits ?? .default,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityEventStore,
        workspaceTabMutationObserver: effectiveWorkspaceTabMutationObserver
      )
      terminalRuntimeRegistry.bindProcessExitHandler {
        [weak terminalExitRouter] paneContentID, report in
        terminalExitRouter?.handleExit(paneContentID: paneContentID, report: report)
      }
      terminalRuntimeBootstrap.prepareExistingTerminals(in: workspaceTabStore, launchMode: .freshRuntime)
      let actionDispatcher = ActionDispatcher(
        registry: registry,
        availabilityRejectionObserver: { request, context, unavailable in
          guard Thread.isMainThread else {
            return
          }
          MainActor.assumeIsolated {
            traceUnavailableOperation(
              runtimeTraceRecorder: runtimeTraceRecorder,
              request: request,
              context: context,
              unavailable: unavailable,
              store: workspaceTabStore
            )
          }
        }
      )
      let commandRoutingRuntime = try runtimeTraceRecorder.withSpan(
        name: "startup.command_routing",
        category: .startup,
        parent: runtimeSpan.context
      ) {
        let runtime = CommandRoutingLaunchBootstrap.runtime(
          configuration: configuration,
          registry: registry,
          dispatcher: actionDispatcher,
          actionObservationSuppressor: { request, perform in
            initializedSessionPersistenceCoordinator.withActionMediatedObservationSuppression(
              for: request,
              perform: perform
            )
          }
        )
        CommandRoutingLaunchBootstrap.recordShortcutDiagnostics(runtime, recorder: recorder)
        return runtime
      }
      let controller = commandPaletteController(
        registry: registry,
        controllerBox: controllerBox,
        usageScoreCache: usageScoreCache,
        recorder: recorder,
        restoreFocus: terminalRuntimeRegistry.restoreCommandPaletteFocus,
        traceDependencies: CommandPaletteTraceDependencies(
          commandRoutingRuntime: commandRoutingRuntime,
          activityEventStore: activityEventStore,
          runtimeTraceRecorder: runtimeTraceRecorder,
          postDispatchObserver: effectivePostDispatchObserver
        )
      )
      controllerBox.controller = controller
      usageScoreCache.onScoresChanged = { [weak controller] in
        controller?.refreshResultsIfOpen()
      }

      runtimeSpan.finish(status: .succeeded)
      return IbudoRuntime(
        configuration: configuration,
        database: database,
        activityEventStore: activityEventStore,
        runtimeTraceRecorder: runtimeTraceRecorder,
        commandRoutingRuntime: commandRoutingRuntime,
        workspaceTabLifecycleRecorder: workspaceTabLifecycleRecorder,
        workspaceTabStore: workspaceTabStore,
        terminalRuntimeRegistry: terminalRuntimeRegistry,
        terminalRuntimeBootstrap: terminalRuntimeBootstrap,
        terminalMetadataCoordinator: terminalMetadataCoordinator,
        terminalExitRouter: terminalExitRouter,
        bonsplitWorkspaceTabSurfaceRegistry: bonsplitWorkspaceTabSurfaceRegistry,
        actionDispatcher: actionDispatcher,
        commandUsageStore: usageStore,
        commandPaletteController: controller,
        sessionPersistenceCoordinator: initializedSessionPersistenceCoordinator,
        postDispatchObserver: effectivePostDispatchObserver
      )
    } catch let cancellation as CancellationError {
      runtimeSpan.cancel()
      throw cancellation
    } catch {
      runtimeSpan.fail(error: error)
      throw error
    }
  }

  private static func defaultRuntimeTraceRecorder() -> RuntimeTraceRecorder {
    return RuntimeTraceRecorder(
      writer: RuntimeTraceFileWriter(
        traceURL: AppDiagnosticsBootstrap.runtimeTraceURL()
      ))
  }

  nonisolated private static func sessionRestoreResetFailure(
    actionID: ActionID,
    message: String,
    diagnosticCode: String
  ) -> ActionDispatchResult {
    .failed(
      ActionDispatchFailure(
        message: message,
        diagnostic: ActionDispatchDiagnostic(
          actionID: actionID,
          domain: .storage,
          severity: .error,
          recovery: .retryable,
          message: message,
          diagnosticCode: diagnosticCode
        )
      ))
  }

  private static func recordTerminalCWDWarning(
    _ warning: TerminalCWDResolutionWarning,
    runtimeTraceRecorder: RuntimeTraceRecorder
  ) {
    let span = runtimeTraceRecorder.startSpan(
      name: "terminal.cwd.invalid_fallback",
      category: .paneLifecycle,
      attributes: [
        "workspace_tab_id": .string(warning.workspaceTabID.rawValue),
        "pane_content_id": .string(warning.paneContentID.rawValue),
        "diagnostic.code": .string(warning.diagnosticCode),
      ]
    )
    span.finish(status: .succeeded)
  }

  private static func usageScoreCache(
    usageStore: CommandUsageStore,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    usageScores: (@Sendable () throws -> [ActionID: Int])?
  ) -> CommandUsageScoreCache {
    let loadUsageScores =
      usageScores ?? {
        try usageStore.frecencyScores()
      }
    return CommandUsageScoreCache(
      loadScores: loadUsageScores,
      recordUse: { actionID in
        try runtimeTraceRecorder.withSpan(
          name: "storage.command_usage.record_use",
          category: .storage,
          attributes: [
            "action.id": .string(actionID.rawValue)
          ]
        ) {
          try usageStore.recordUse(actionID: actionID)
        }
      }
    )
  }

  private static func defaultShellActions(
    controllerBox: CommandPaletteControllerBox,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    copyToPasteboard: @escaping @Sendable (String) -> Void
  ) -> ShellActionHandlers {
    ShellActionHandlers(
      openCommandPalette: { context in
        let span = runtimeTraceRecorder.startSpan(
          name: "palette.open",
          category: .action,
          attributes: contextAttributes(for: context)
        )
        runOnMainActor { controllerBox.controller?.open(context: context) }
        span.finish(status: .succeeded)
        return .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
      },
      copyActionContext: { context in
        let text = ShellActionContextFormatter.format(context)
        runOnMainActor { copyToPasteboard(text) }
        return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      }
    )
  }

  private static func commandPaletteController(
    registry: ActionRegistry,
    controllerBox: CommandPaletteControllerBox,
    usageScoreCache: CommandUsageScoreCache,
    recorder: AppLifecycleRecording,
    restoreFocus: @escaping @MainActor (ActionContextSnapshot) -> Void,
    traceDependencies: CommandPaletteTraceDependencies
  ) -> CommandPaletteController {
    let availability: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability =
      { request, context in
        traceDependencies.commandRoutingRuntime.dispatcher.availability(request, context: context)
      }

    let source = ActionRootSearchSource(
      registry: registry,
      shortcutLabels: shortcutLabels(from: traceDependencies.commandRoutingRuntime.shortcutMap),
      availability: availability
    )
    let engine = RootSearchEngine()
    return CommandPaletteController(
      searchRows: { query in
        let span = traceDependencies.runtimeTraceRecorder.startSpan(
          name: "palette.search",
          category: .action,
          attributes: [
            "query.length": .number(Double(query.rawValue.count))
          ]
        )
        let capturedContext = controllerBox.controller?.openedContext ?? ActionContextSnapshot()
        let context = RootSearchContext(
          capturedActionContext: capturedContext,
          activeContexts: ActionContextDeriver.activeContexts(for: capturedContext),
          paletteOpen: controllerBox.controller?.isOpen == true
        )
        usageScoreCache.warmIfNeeded()
        let scores = usageScoreCache.scores
        let rows = source.rows(context: context)
        let sections = engine.search(query, rows: rows, usage: scores, context: context, limit: 50)
          .sections
        let rowCount = sections.reduce(0) { count, section in
          count + section.rows.count
        }
        span.finish(
          status: .succeeded,
          attributes: [
            "palette.section_count": .number(Double(sections.count)),
            "palette.row_count": .number(Double(rowCount)),
          ]
        )
        return sections
      },
      dispatchWithConfirmation: { request, context, confirmation in
        let selectionSpan = traceDependencies.runtimeTraceRecorder.startSpan(
          name: "palette.dispatch_selected",
          category: .action,
          attributes: [
            "action.id": .string(request.id.rawValue)
          ]
        )
        let traceContext = ActionDispatchTraceContext(
          runtimeTraceRecorder: traceDependencies.runtimeTraceRecorder,
          recorder: recorder,
          appendActivity: { result, request, context, traceContext in
            recordUserDispatchOutcome(
              result,
              request: request,
              context: context,
              traceContext: traceContext,
              sinks: UserDispatchOutcomeSinks(
                activityEventStore: traceDependencies.activityEventStore,
                runtimeTraceRecorder: traceDependencies.runtimeTraceRecorder,
                lifecycleRecorder: recorder
              )
            )
          }
        )

        let result = traceDependencies.commandRoutingRuntime
          .dispatchSuppressingActionMediatedObservations(request) {
            dispatchWithTrace(
              request,
              context: context,
              runtime: traceDependencies.commandRoutingRuntime,
              source: "command_palette",
              confirmation: confirmation,
              tracing: traceContext
            )
          }
        traceDependencies.postDispatchObserver?(request, result)
        selectionSpan.finish(
          status: traceStatus(for: result),
          attributes: traceAttributes(for: result)
        )
        return result
      },
      confirmAction: { prompt, _, _ in
        confirmAction(prompt)
      },
      restoreFocus: restoreFocus,
      recordUsage: { actionID in
        usageScoreCache.record(actionID)
      }
    )
  }

  static func confirmAction(_ prompt: ActionConfirmationPrompt) -> Bool {
    let alert = NSAlert()
    alert.messageText = prompt.title
    alert.informativeText = prompt.message
    alert.alertStyle = prompt.destructive ? .warning : .informational
    alert.addButton(withTitle: "Confirm")
    alert.addButton(withTitle: "Cancel")
    return alert.runModal() == .alertFirstButtonReturn
  }

  @discardableResult
  static func dispatchWithTrace(
    _ request: ActionRequest,
    context: ActionContextSnapshot,
    runtime: CommandRoutingRuntime,
    source: String,
    confirmation: ActionDispatchConfirmation = .none,
    tracing: ActionDispatchTraceContext = ActionDispatchTraceContext()
  ) -> ActionDispatchResult {
    let span = tracing.runtimeTraceRecorder?.startSpan(
      name: "action.dispatch",
      category: .action,
      attributes: dispatchSpanAttributes(request: request, source: source, context: context)
    )
    let result = runtime.dispatcher.dispatch(request, context: context, confirmation: confirmation)
    let appendFailure = tracing.appendActivity(result, request, context, span?.context)
    if let appendFailure {
      span?.addEvent(
        name: "activity_event.append.failed",
        attributes: [
          "action.id": .string(request.id.rawValue),
          "diagnostic.code": .string("activity_event.append.failed"),
          "failure.message": .string(LaunchFailureDetail.format(appendFailure)),
        ]
      )
    }
    span?.finish(
      status: RuntimeLaunchBootstrap.traceStatus(for: result),
      attributes: traceAttributes(for: result)
    )

    return result
  }

  static func dispatchSpanAttributes(
    request: ActionRequest,
    source: String,
    context: ActionContextSnapshot
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "action.id": .string(request.id.rawValue),
      "action.source": .string(source),
    ]

    if let windowID = context.focusedWindowID {
      attributes["context.window_id"] = .string(windowID)
    }

    if let workspaceTabID = context.workspaceTab?.id {
      attributes["context.workspace_tab_id"] = .string(workspaceTabID.rawValue)
    }

    if let paneID = context.focusedPane?.id {
      attributes["context.pane_id"] = .string(paneID.rawValue)
    }

    if let repoPath = context.repo?.root {
      attributes["context.repo_path"] = .string(repoPath)
    }

    if let panelMode = context.activePanelMode {
      attributes["context.panel_mode"] = .string(panelMode.rawValue)
    }

    return attributes
  }

  private nonisolated static func contextAttributes(
    for context: ActionContextSnapshot
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [:]

    if let windowID = context.focusedWindowID {
      attributes["context.window_id"] = .string(windowID)
    }

    if let workspaceTabID = context.workspaceTab?.id {
      attributes["context.workspace_tab_id"] = .string(workspaceTabID.rawValue)
    }

    if let paneID = context.focusedPane?.id {
      attributes["context.pane_id"] = .string(paneID.rawValue)
    }

    if let repoPath = context.repo?.root {
      attributes["context.repo_path"] = .string(repoPath)
    }

    if let panelMode = context.activePanelMode {
      attributes["context.panel_mode"] = .string(panelMode.rawValue)
    }

    return attributes
  }

  private struct CommandPaletteTraceDependencies {
    let commandRoutingRuntime: CommandRoutingRuntime
    let activityEventStore: ActivityEventStore
    let runtimeTraceRecorder: RuntimeTraceRecorder
    let postDispatchObserver: ActionPostDispatchObserver?
  }

  private static func shortcutLabels(from map: EffectiveShortcutMap) -> [ActionID: String] {
    Dictionary(
      map.allBindings().map { binding in
        (binding.actionID, binding.shortcut.normalized)
      },
      uniquingKeysWith: { existing, _ in existing }
    )
  }

  private nonisolated static func runOnMainActor(
    _ operation: @escaping @MainActor @Sendable () -> Void
  ) {
    if Thread.isMainThread {
      MainActor.assumeIsolated(operation)
    } else {
      Task { @MainActor in
        operation()
      }
    }
  }

  private static func traceStatus(for result: ActionDispatchResult) -> RuntimeTraceStatus {
    switch result {
    case .succeeded:
      return .succeeded
    case .failed, .unavailable, .requiresConfirmation:
      return .failed
    }
  }

  private static func traceAttributes(for result: ActionDispatchResult) -> [String:
    RuntimeTraceAttributeValue]
  {
    switch result {
    case .succeeded:
      return ["action.result": .string("succeeded")]
    case .failed(let failure):
      return [
        "action.result": .string("failed"),
        "diagnostic.code": .string(failure.diagnostic.diagnosticCode),
      ]
    case .unavailable(let unavailable):
      return [
        "action.result": .string("unavailable"),
        "diagnostic.code": .string(unavailable.diagnosticCode),
      ]
    case .requiresConfirmation:
      return [
        "action.result": .string("requires_confirmation"),
        "diagnostic.code": .string("requires_confirmation"),
      ]
    }
  }
}

extension TerminalRuntimeRegistry {
  fileprivate func restoreCommandPaletteFocus(_ context: ActionContextSnapshot) {
    guard
      let focusedPane = context.focusedPane,
      focusedPane.kind.isTerminalLike
    else {
      return
    }

    focus(focusedPane.id)
  }
}

@MainActor
private final class CommandUsageScoreCache: @unchecked Sendable {
  private let loadScores: @Sendable () throws -> [ActionID: Int]
  private let recordUse: @Sendable (ActionID) throws -> Void
  private var isLoading = false
  private var hasLoaded = false
  private var scoreGeneration = 0
  var onScoresChanged: (@MainActor () -> Void)?
  private(set) var scores: [ActionID: Int] = [:]

  init(
    loadScores: @escaping @Sendable () throws -> [ActionID: Int],
    recordUse: @escaping @Sendable (ActionID) throws -> Void
  ) {
    self.loadScores = loadScores
    self.recordUse = recordUse
  }

  func warmIfNeeded() {
    guard !isLoading && !hasLoaded else {
      return
    }

    isLoading = true
    let loadGeneration = scoreGeneration
    let loadScores = loadScores
    Task.detached(priority: .utility) {
      let loadedScores = (try? loadScores()) ?? [:]
      await MainActor.run {
        self.isLoading = false
        guard self.scoreGeneration == loadGeneration else {
          return
        }
        self.scores = loadedScores
        self.hasLoaded = true
        self.onScoresChanged?()
      }
    }
  }

  func record(_ actionID: ActionID) {
    scoreGeneration += 1
    scores[actionID, default: 0] += 1
    hasLoaded = true
    onScoresChanged?()
    let recordUse = recordUse
    Task.detached(priority: .utility) {
      try? recordUse(actionID)
    }
  }
}

@MainActor
private final class CommandPaletteControllerBox {
  weak var controller: CommandPaletteController?
}

@MainActor
private final class SessionPersistenceCoordinatorBox: @unchecked Sendable {
  weak var coordinator: SessionPersistenceCoordinator?
}
