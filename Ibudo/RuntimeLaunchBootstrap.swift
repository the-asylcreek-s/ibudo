import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage

typealias ActionDispatchActivityAppender = (
  _ result: ActionDispatchResult,
  _ request: ActionRequest,
  _ context: ActionContextSnapshot,
  _ traceContext: RuntimeTraceContext?
) -> Error?

typealias ActionPostDispatchObserver = @MainActor (ActionRequest, ActionDispatchResult) -> Void

private final class WorkspaceTabTraceRecorder:
  WorkspaceTabLifecycleRecording, PaneLayoutLifecycleRecording, PaneContentLifecycleRecording
{
  private let runtimeTraceRecorder: RuntimeTraceRecorder

  init(runtimeTraceRecorder: RuntimeTraceRecorder) {
    self.runtimeTraceRecorder = runtimeTraceRecorder
  }

  func recordCreate(tabID: WorkspaceTabID) {
    startSpan(for: tabID, lifecycle: "create")
  }

  func recordSelect(tabID: WorkspaceTabID) {
    startSpan(for: tabID, lifecycle: "select")
  }

  func recordRename(tabID: WorkspaceTabID) {
    startSpan(for: tabID, lifecycle: "rename")
  }

  func recordClose(tabID: WorkspaceTabID) {
    startSpan(for: tabID, lifecycle: "close")
  }

  func recordSplitRight(
    tabID: WorkspaceTabID,
    sourceSlotID: PaneSlotID?,
    createdSlotID: PaneSlotID,
    createdPaneContentID: PaneContentID,
    splitID: String?
  ) {
    startPaneLayoutSpan(
      name: "pane_layout.split_right",
      tabID: tabID,
      selectedSlotID: nil,
      slotCount: nil,
      additional: splitAttributes(
        sourceSlotID: sourceSlotID,
        createdSlotID: createdSlotID,
        createdPaneContentID: createdPaneContentID,
        splitID: splitID
      )
    )
  }

  func recordSplitDown(
    tabID: WorkspaceTabID,
    sourceSlotID: PaneSlotID?,
    createdSlotID: PaneSlotID,
    createdPaneContentID: PaneContentID,
    splitID: String?
  ) {
    startPaneLayoutSpan(
      name: "pane_layout.split_down",
      tabID: tabID,
      selectedSlotID: nil,
      slotCount: nil,
      additional: splitAttributes(
        sourceSlotID: sourceSlotID,
        createdSlotID: createdSlotID,
        createdPaneContentID: createdPaneContentID,
        splitID: splitID
      )
    )
  }

  func recordReconcile(
    tabID: WorkspaceTabID,
    selectedSlotID: PaneSlotID?,
    slotCount: Int
  ) {
    startPaneLayoutSpan(
      name: "pane_layout.reconcile",
      tabID: tabID,
      selectedSlotID: selectedSlotID,
      slotCount: slotCount
    )
  }

  func recordValidationFailed(
    tabID: WorkspaceTabID,
    selectedSlotID: PaneSlotID?,
    slotCount: Int,
    reason: String
  ) {
    startPaneLayoutSpan(
      name: "pane_layout.validation_failed",
      tabID: tabID,
      selectedSlotID: selectedSlotID,
      slotCount: slotCount,
      additional: ["pane_layout.validation_reason": .string(reason)],
      status: .failed
    )
  }

  func recordMount(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date) {
    startPaneLifecycleSpan(
      name: "pane.lifecycle.mount",
      paneID: paneID,
      context: context,
      startedAt: date
    )
  }

  func recordFocus(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date) {
    startPaneLifecycleSpan(
      name: "pane.lifecycle.focus",
      paneID: paneID,
      context: context,
      startedAt: date
    )
  }

  func recordClose(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date) {
    startPaneLifecycleSpan(
      name: "pane.lifecycle.close",
      paneID: paneID,
      context: context,
      startedAt: date
    )
  }

  func recordFailure(paneID: PaneContentID?, context: PaneContentLifecycleContext, at date: Date) {
    startPaneLifecycleSpan(
      name: "pane.lifecycle.surface_failed",
      paneID: paneID,
      context: context,
      startedAt: date,
      additional: failureAttributes(for: context.diagnosticCode),
      status: .failed
    )
  }

  private func startSpan(for tabID: WorkspaceTabID, lifecycle: String) {
    let span = runtimeTraceRecorder.startSpan(
      name: "workspace_tab.lifecycle.\(lifecycle)",
      category: .paneLifecycle,
      attributes: ["workspace_tab.id": .string(tabID.rawValue)]
    )
    span.finish(status: .succeeded)
  }

  private func splitAttributes(
    sourceSlotID: PaneSlotID?,
    createdSlotID: PaneSlotID,
    createdPaneContentID: PaneContentID,
    splitID: String?
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "pane_layout.created_slot_id": .string(createdSlotID.rawValue),
      "pane_layout.created_pane_content_id": .string(createdPaneContentID.rawValue),
    ]
    if let sourceSlotID {
      attributes["pane_layout.source_slot_id"] = .string(sourceSlotID.rawValue)
    }
    if let splitID {
      attributes["pane_layout.split_id"] = .string(splitID)
    }
    return attributes
  }

  private func startPaneLayoutSpan(
    name: String,
    tabID: WorkspaceTabID,
    selectedSlotID: PaneSlotID?,
    slotCount: Int?,
    additional: [String: RuntimeTraceAttributeValue] = [:],
    status: RuntimeTraceStatus = .succeeded
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "workspace_tab.id": .string(tabID.rawValue)
    ]
    if let selectedSlotID {
      attributes["pane_layout.selected_slot_id"] = .string(selectedSlotID.rawValue)
    }
    if let slotCount {
      attributes["pane_layout.slot_count"] = .number(Double(slotCount))
    }
    attributes.merge(additional, uniquingKeysWith: { _, new in new })

    let span = runtimeTraceRecorder.startSpan(
      name: name,
      category: .paneLifecycle,
      attributes: attributes
    )
    span.finish(status: status)
  }

  private func startPaneLifecycleSpan(
    name: String,
    paneID: PaneContentID?,
    context: PaneContentLifecycleContext,
    startedAt: Date,
    additional: [String: RuntimeTraceAttributeValue] = [:],
    status: RuntimeTraceStatus = .succeeded
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "workspace_tab.id": .string(context.workspaceTabID.rawValue)
    ]
    if let paneID {
      attributes["pane.id"] = .string(paneID.rawValue)
      attributes["pane_content.id"] = .string(paneID.rawValue)
    }
    if let paneKind = context.paneKind {
      attributes["pane.kind"] = .string(paneKind.rawValue)
    }
    if let previousFocusedPaneContentID = context.previousFocusedPaneContentID {
      attributes["pane.previous_focused_id"] = .string(previousFocusedPaneContentID.rawValue)
    }
    if let selectedSlotID = context.selectedSlotID {
      attributes["pane_layout.selected_slot_id"] = .string(selectedSlotID.rawValue)
    }
    if let diagnosticCode = context.diagnosticCode {
      attributes["diagnostic.code"] = .string(diagnosticCode)
    }
    attributes.merge(additional, uniquingKeysWith: { _, new in new })

    let span = runtimeTraceRecorder.startSpan(
      name: name,
      category: .paneLifecycle,
      attributes: attributes,
      startedAt: startedAt
    )
    span.finish(status: status)
  }

  private func failureAttributes(
    for diagnosticCode: String?
  ) -> [String: RuntimeTraceAttributeValue] {
    guard let diagnosticCode else {
      return [:]
    }
    return [
      "failure.message": .string(diagnosticCode),
      "failure.reason": .string(diagnosticCode),
    ]
  }
}

struct ActionDispatchTraceContext {
  let runtimeTraceRecorder: RuntimeTraceRecorder?
  let recorder: AppLifecycleRecording
  let appendActivity: ActionDispatchActivityAppender

  init(
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared,
    appendActivity: @escaping ActionDispatchActivityAppender = { _, _, _, _ in nil }
  ) {
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.recorder = recorder
    self.appendActivity = appendActivity
  }
}

@MainActor
extension WorkspaceTabActionHandlers {
  static func storeBacked(_ store: WorkspaceTabStore) -> WorkspaceTabActionHandlers {
    WorkspaceTabActionHandlers(
      create: { _, _ in
        guard Thread.isMainThread else {
          return offMainThreadFailure(actionID: "workspace_tab.create")
        }

        return MainActor.assumeIsolated {
          _ = store.createTab()
          return succeeded("workspace_tab.create")
        }
      },
      select: { request, _ in
        guard Thread.isMainThread else {
          return offMainThreadFailure(actionID: "workspace_tab.select")
        }
        guard let id = payloadString("workspace_tab_id", in: request) else {
          return missingPayloadFailure(
            actionID: "workspace_tab.select",
            message: "Missing workspace tab ID.",
            diagnosticCode: "missing_workspace_tab_id"
          )
        }

        return MainActor.assumeIsolated {
          switch store.selectTab(WorkspaceTabID(id)) {
          case .selected:
            return succeeded("workspace_tab.select")
          case .notFound:
            return workspaceTabNotFound()
          }
        }
      },
      rename: { request, _ in
        guard Thread.isMainThread else {
          return offMainThreadFailure(actionID: "workspace_tab.rename")
        }
        guard let id = payloadString("workspace_tab_id", in: request) else {
          return missingPayloadFailure(
            actionID: "workspace_tab.rename",
            message: "Missing workspace tab ID.",
            diagnosticCode: "missing_workspace_tab_id"
          )
        }
        guard let title = payloadString("title", in: request) else {
          return missingPayloadFailure(
            actionID: "workspace_tab.rename",
            message: "Missing workspace tab title.",
            diagnosticCode: "missing_workspace_tab_title"
          )
        }

        return MainActor.assumeIsolated {
          switch store.renameTab(WorkspaceTabID(id), title: title) {
          case .renamed:
            return succeeded("workspace_tab.rename")
          case .invalidTitle:
            return .unavailable(
              ActionUnavailable(
                reason: "Workspace tab title cannot be empty.",
                diagnosticCode: "invalid_workspace_tab_title"
              ))
          case .notFound:
            return workspaceTabNotFound()
          }
        }
      },
      close: { request, _ in
        guard Thread.isMainThread else {
          return offMainThreadFailure(actionID: "workspace_tab.close")
        }
        guard let id = payloadString("workspace_tab_id", in: request) else {
          return missingPayloadFailure(
            actionID: "workspace_tab.close",
            message: "Missing workspace tab ID.",
            diagnosticCode: "missing_workspace_tab_id"
          )
        }

        return MainActor.assumeIsolated {
          switch store.closeTab(WorkspaceTabID(id)) {
          case .closed:
            return succeeded("workspace_tab.close")
          case .lastTabRejected:
            return .unavailable(
              ActionUnavailable(
                reason: "Cannot close the last workspace tab.",
                diagnosticCode: "last_workspace_tab"
              ))
          case .notFound:
            return workspaceTabNotFound()
          }
        }
      }
    )
  }

  private nonisolated static func payloadString(
    _ key: String,
    in request: ActionRequest
  ) -> String? {
    guard case .string(let value)? = request.payload[key] else {
      return nil
    }
    return value
  }

  private nonisolated static func succeeded(_ actionID: ActionID) -> ActionDispatchResult {
    .succeeded(ActionDispatchReceipt(actionID: actionID))
  }

  private nonisolated static func workspaceTabNotFound() -> ActionDispatchResult {
    .unavailable(
      ActionUnavailable(
        reason: "Workspace tab was not found.",
        diagnosticCode: "workspace_tab_not_found"
      ))
  }

  private nonisolated static func offMainThreadFailure(actionID: ActionID) -> ActionDispatchResult {
    missingPayloadFailure(
      actionID: actionID,
      message: "Workspace tab actions must run on the main thread.",
      diagnosticCode: "workspace_tab_runtime_off_main_thread"
    )
  }

  private nonisolated static func missingPayloadFailure(
    actionID: ActionID,
    message: String,
    diagnosticCode: String
  ) -> ActionDispatchResult {
    .failed(
      ActionDispatchFailure(
        message: message,
        diagnostic: ActionDispatchDiagnostic(
          actionID: actionID,
          domain: .system,
          severity: .error,
          recovery: .needsUserAction,
          message: message,
          diagnosticCode: diagnosticCode
        )
      ))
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
  let actionDispatcher: ActionDispatcher
  let commandUsageStore: CommandUsageStore
  let commandPaletteController: CommandPaletteController

  init(
    configuration: ConfigurationBootstrapResult?,
    database: AppDatabase,
    activityEventStore: ActivityEventStore,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    commandRoutingRuntime: CommandRoutingRuntime,
    workspaceTabLifecycleRecorder: WorkspaceTabLifecycleRecording,
    workspaceTabStore: WorkspaceTabStore,
    actionDispatcher: ActionDispatcher,
    commandUsageStore: CommandUsageStore,
    commandPaletteController: CommandPaletteController
  ) {
    self.configuration = configuration
    self.database = database
    self.activityEventStore = activityEventStore
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.commandRoutingRuntime = commandRoutingRuntime
    self.workspaceTabLifecycleRecorder = workspaceTabLifecycleRecorder
    self.workspaceTabStore = workspaceTabStore
    self.actionDispatcher = actionDispatcher
    self.commandUsageStore = commandUsageStore
    self.commandPaletteController = commandPaletteController
  }

  func currentActionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    workspaceTabStore.actionContext(focusedWindowID: focusedWindowID)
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
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared,
    usageScores: (@Sendable () throws -> [ActionID: Int])? = nil,
    workspaceTabIDGenerator: WorkspaceTabIDGenerator = .uuid()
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
        lifecycleRecorder: workspaceTabLifecycleRecorder,
        paneLifecycleRecorder: workspaceTabLifecycleRecorder
      )
      let registry = try ActionRegistry.builtIns(
        shellActions: shellActions,
        workspaceTabActions: .storeBacked(workspaceTabStore)
      )
      let actionDispatcher = ActionDispatcher(registry: registry)
      let commandRoutingRuntime = try runtimeTraceRecorder.withSpan(
        name: "startup.command_routing",
        category: .startup,
        parent: runtimeSpan.context
      ) {
        let runtime = CommandRoutingLaunchBootstrap.runtime(
          configuration: configuration,
          registry: registry,
          dispatcher: actionDispatcher
        )
        CommandRoutingLaunchBootstrap.recordShortcutDiagnostics(runtime, recorder: recorder)
        return runtime
      }
      let controller = commandPaletteController(
        registry: registry,
        controllerBox: controllerBox,
        usageScoreCache: usageScoreCache,
        recorder: recorder,
        traceDependencies: CommandPaletteTraceDependencies(
          commandRoutingRuntime: commandRoutingRuntime,
          activityEventStore: activityEventStore,
          runtimeTraceRecorder: runtimeTraceRecorder,
          postDispatchObserver: postDispatchObserver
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
        actionDispatcher: actionDispatcher,
        commandUsageStore: usageStore,
        commandPaletteController: controller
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
    RuntimeTraceRecorder(
      writer: RuntimeTraceFileWriter(traceURL: DiagnosticsPathResolver().runtimeTraceURL))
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
    traceDependencies: CommandPaletteTraceDependencies
  ) -> CommandPaletteController {
    let source = ActionRootSearchSource(
      registry: registry,
      shortcutLabels: shortcutLabels(from: traceDependencies.commandRoutingRuntime.shortcutMap)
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
      dispatch: { request, context in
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
            ActivityLaunchRecorder.record(
              result,
              request: request,
              context: context,
              store: traceDependencies.activityEventStore,
              traceContext: traceContext,
              runtimeTraceRecorder: traceDependencies.runtimeTraceRecorder,
              recorder: recorder
            )
          }
        )

        let result = dispatchWithTrace(
          request,
          context: context,
          runtime: traceDependencies.commandRoutingRuntime,
          source: "command_palette",
          tracing: traceContext
        )
        traceDependencies.postDispatchObserver?(request, result)
        selectionSpan.finish(
          status: traceStatus(for: result),
          attributes: traceAttributes(for: result)
        )
        return result
      },
      recordUsage: { actionID in
        usageScoreCache.record(actionID)
      }
    )
  }

  @discardableResult
  static func dispatchWithTrace(
    _ request: ActionRequest,
    context: ActionContextSnapshot,
    runtime: CommandRoutingRuntime,
    source: String,
    tracing: ActionDispatchTraceContext = ActionDispatchTraceContext()
  ) -> ActionDispatchResult {
    let span = tracing.runtimeTraceRecorder?.startSpan(
      name: "action.dispatch",
      category: .action,
      attributes: dispatchSpanAttributes(request: request, source: source, context: context)
    )
    let result = runtime.dispatcher.dispatch(request, context: context)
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
