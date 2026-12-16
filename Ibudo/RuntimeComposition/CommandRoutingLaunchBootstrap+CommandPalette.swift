import AppKit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import Observation

@MainActor
struct RuntimeLaunchCommandPaletteDependencies {
  let inputs: RuntimeLaunchInputs
  let foundation: RuntimeLaunchFoundationAssembly
  let filesRuntime: FilesRuntimeAssembly
  let registry: RuntimeLaunchRegistryAssembly
  let commandRoutingRuntime: CommandRoutingRuntime
  let postDispatchObserver: ActionPostDispatchObserver?
  let focus: RuntimeLaunchFocusAssembly
}

struct RuntimeLaunchShellActionInputs {
  let controllerReference: CommandPaletteControllerReference
  let runtimeTraceRecorder: RuntimeTraceRecorder
  var workspaceServicesIdentity: @MainActor @Sendable () -> AnyHashable? = { nil }
  var openSettings: @MainActor @Sendable () -> Void = {}
  var addServer: (@MainActor @Sendable () -> Void)?
  var showUsageReport: (@MainActor @Sendable (ActionContextSnapshot) -> ActionDispatchResult)?
  var setServerEnabledAvailability: ActionAvailabilityEvaluator?
  var setServerEnabled: AsyncActionHandler?
  let copyToPasteboard: @Sendable (String) -> Void
  let needsCwdSensitiveContextPreflight: @MainActor @Sendable (ActionContextSnapshot) -> Bool
  let cwdSensitiveContext:
    @MainActor @Sendable (ActionContextSnapshot) async -> ActionContextSnapshot
}

@MainActor
extension CommandRoutingLaunchBootstrap {
  static func makeController(
    _ dependencies: RuntimeLaunchCommandPaletteDependencies,
    localControlReads: LocalControlReads? = nil
  ) -> CommandPaletteController {
    let runtimeReference = dependencies.foundation.runtimeReference
    let builder = ControllerBuilder(
      inputs: CommandPaletteControllerInputs(
        registry: dependencies.registry.registry,
        controllerReference: dependencies.foundation.controllerReference,
        runtimeReference: runtimeReference,
        snippetsProvider: {
          runtimeReference.runtime?.snippets ?? dependencies.foundation.initialSnippets
        },
        sshProfilesProvider: dependencies.inputs.ssh.profileSnapshot,
        fileSearchRuntimeStore: dependencies.filesRuntime.searchStore,
        fileSearchIndexer: dependencies.inputs.files.services.index,
        usageScoreCache: dependencies.foundation.usageScoreCache,
        recorder: dependencies.inputs.core.recorder,
        confirmAction: dependencies.inputs.presentation.confirmPaletteAction,
        sshSecretInsertionDiagnostics:
          dependencies.inputs.ssh.secretInsertionDiagnostics,
        focusTransitionCoordinator: dependencies.focus.coordinator,
        focusTraceRecorder: dependencies.focus.traceRecorder
      ),
      trace: CommandPaletteTraceDependencies(
        commandRoutingRuntime: dependencies.commandRoutingRuntime,
        activityEventStore: dependencies.foundation.activityEventStore,
        runtimeTraceRecorder: dependencies.foundation.traceRecorder,
        postDispatchObserver: dependencies.postDispatchObserver
      )
    )
    localControlReads?.search = builder.addressedSearch
    localControlReads?.forwardedSearch = {
      await builder.addressedForwardedSearch($0, graph: $1, addressed: $2, limit: $3, scope: $4)
    }
    let controller = builder.makeController()
    CommandPaletteNumberHints.configureShared(
      delayMilliseconds: (dependencies.inputs.core.configuration?.config ?? .defaults).keymap
        .paletteNumberHintDelayMilliseconds)
    controller.hasPendingSearchSource = builder.hasPendingFileIndex
    controller.expectsSlowSearchSource = builder.expectsSlowSearchSource
    dependencies.foundation.controllerReference.controller = controller
    dependencies.foundation.usageScoreCache.onScoresChanged = { [weak controller] in
      controller?.refreshResultsIfOpen()
    }
    dependencies.foundation.controllerReference.sshProfileObservation =
      dependencies.inputs.ssh.observeProfileChanges([.databaseSnapshot]) { [weak controller] in
        controller?.refreshResultsIfOpen(whenShowing: [.ssh, .action])
        runtimeReference.runtime?.refreshSSHProfilePaneProjection()
      }
    ControllerBuilder.observeWorkspaceSwitcher(
      controller: controller, runtimeReference: runtimeReference)
    ComposerPaletteObservation(controller: controller, runtimeReference: runtimeReference).start()
    GitBranchPaletteObservation(
      controller: controller,
      runtimeReference: runtimeReference,
      gitSource: { builder.gitScopeSource() }
    ).start()
    FileSearchPaletteObservation(
      controller: controller,
      fileSearchRuntimeStore: dependencies.filesRuntime.searchStore
    ).start()
    return controller
  }

  static func makeDefaultShellActions(
    _ inputs: RuntimeLaunchShellActionInputs
  ) -> ShellActionHandlers {
    ShellActionHandlers(
      openCommandPalette: { context in
        openCommandPalette(context, inputs: inputs)
      },
      openPaletteScope: { context, scope in
        openCommandPalette(context, scope: scope, inputs: inputs)
      },
      copyActionContext: { context in
        copyActionContext(context, inputs: inputs)
      },
      showUsageReport: inputs.showUsageReport.map { show in
        { @Sendable context in
          guard Thread.isMainThread else {
            return .unavailable(
              ActionUnavailable(
                reason: "Usage report must open from the main thread.",
                diagnosticCode: "usage_report_off_main_thread"))
          }
          return MainActor.assumeIsolated { show(context) }
        }
      },
      openSettings: { _ in
        runOnMainActor(inputs.openSettings)
        return .succeeded(ActionDispatchReceipt(actionID: "settings.open"))
      },
      addServer: inputs.addServer.map { addServer in
        { @Sendable _ in
          runOnMainActor(addServer)
          return .succeeded(ActionDispatchReceipt(actionID: "servers.add"))
        }
      },
      setServerEnabledAvailability: inputs.setServerEnabledAvailability,
      setServerEnabled: inputs.setServerEnabled
    )
  }

  private nonisolated static func openCommandPalette(
    _ context: ActionContextSnapshot,
    scope: PaletteScope? = nil,
    inputs: RuntimeLaunchShellActionInputs
  ) -> ActionDispatchResult {
    let preflight = shouldPreflightCwdSensitiveContext(
      context,
      needsCwdSensitiveContextPreflight: inputs.needsCwdSensitiveContextPreflight
    )
    let span = inputs.runtimeTraceRecorder.startSpan(
      name: "palette.open", category: .action, attributes: contextAttributes(for: context))
    runOnMainActor {
      guard let controller = inputs.controllerReference.controller else { return }
      let previousSession = controller.searchSessionID
      controller.open(context: context, scope: scope)
      let session = controller.searchSessionID
      guard preflight, session != previousSession else { return }
      // The palette opens at once; the resolved cwd swaps in if it arrives while this session is open.
      let owner = inputs.workspaceServicesIdentity()
      Task { @MainActor in
        let refreshed = await inputs.cwdSensitiveContext(context)
        guard inputs.workspaceServicesIdentity() == owner, controller.isOpen,
          controller.searchSessionID == session, refreshed != controller.openedContext
        else { return }
        controller.refreshResultsIfOpen(replacingContext: refreshed)
      }
    }
    span.finish(status: .succeeded)
    return .succeeded(ActionDispatchReceipt(actionID: scope?.actionID ?? "command_palette.open"))
  }

  private nonisolated static func copyActionContext(
    _ context: ActionContextSnapshot,
    inputs: RuntimeLaunchShellActionInputs
  ) -> ActionDispatchResult {
    if shouldPreflightCwdSensitiveContext(
      context,
      needsCwdSensitiveContextPreflight: inputs.needsCwdSensitiveContextPreflight
    ) {
      Task { @MainActor in
        let context = await inputs.cwdSensitiveContext(context)
        inputs.copyToPasteboard(ShellActionContextFormatter.format(context))
      }
    } else {
      let text = ShellActionContextFormatter.format(context)
      runOnMainActor { inputs.copyToPasteboard(text) }
    }
    return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
  }

  private nonisolated static func shouldPreflightCwdSensitiveContext(
    _ context: ActionContextSnapshot,
    needsCwdSensitiveContextPreflight:
      @escaping @MainActor @Sendable (ActionContextSnapshot) -> Bool
  ) -> Bool {
    if Thread.isMainThread {
      MainActor.assumeIsolated {
        needsCwdSensitiveContextPreflight(context)
      }
    } else {
      true
    }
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
    if let paneID = context.commandDeliveryTargetPane?.id {
      attributes["context.pane_id"] = .string(paneID.rawValue)
    }
    if let repoPath = context.repo?.root {
      attributes["context.repo_path"] = .string(boundedContextPath(repoPath))
    }
    if let panelMode = context.activePanelMode {
      attributes["context.panel_mode"] = .string(panelMode.rawValue)
    }
    return attributes
  }

  private nonisolated static func boundedContextPath(_ path: String) -> String {
    let value = path.hasPrefix("/") ? URL(fileURLWithPath: path).standardizedFileURL.path : path
    guard value.count > 160 else {
      return value
    }
    return "..." + value.suffix(157)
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

  struct CommandPaletteTraceDependencies {
    let commandRoutingRuntime: CommandRoutingRuntime
    let activityEventStore: any ActivityEventSink
    let runtimeTraceRecorder: RuntimeTraceRecorder
    let postDispatchObserver: ActionPostDispatchObserver?
  }

  @MainActor
  struct CommandPaletteControllerInputs {
    let registry: ActionRegistry
    let controllerReference: CommandPaletteControllerReference
    let runtimeReference: RuntimeReference
    let snippetsProvider: @MainActor () -> [Snippet]
    let sshProfilesProvider: @MainActor () -> [SSHProfile]
    let fileSearchRuntimeStore: FileSearchRuntimeStore
    let fileSearchIndexer: FileSearchRuntimeIndexer
    let usageScoreCache: CommandUsageScoreCache
    let recorder: AppLifecycleRecording
    let confirmAction: @MainActor (ActionConfirmationPrompt) -> Bool
    let sshSecretInsertionDiagnostics: SSHSecretInsertionDiagnostics.Sink
    let focusTransitionCoordinator: FocusTransitionCoordinator
    let focusTraceRecorder: FocusTransitionTraceRecorder
  }

  /// The owner pane focused when the palette opened, so `pane.close` still closes it after focus moves.
  @MainActor
  final class OpenedForwardedPane {
    var target: (tab: WorkspaceTabID, pane: PaneContentID)?
  }

  @MainActor
  struct ControllerBuilder {
    let inputs: CommandPaletteControllerInputs
    let trace: CommandPaletteTraceDependencies
    let actionSource: ActionRootSearchSource
    let branchCache = CommandPaletteGitBranchCache()
    let searchSources = CommandPaletteSearchSources()
    let openedForwardedPane = OpenedForwardedPane()
    let sshIndexes = SSHFileSearchIndexStore()

    init(
      inputs: CommandPaletteControllerInputs,
      trace: CommandPaletteTraceDependencies
    ) {
      self.inputs = inputs
      self.trace = trace
      actionSource = ActionRootSearchSource(
        registry: inputs.registry,
        shortcut: Self.shortcutLookup(
          from: trace.commandRoutingRuntime.shortcutMap
        ),
        availability: { request, context in
          trace.commandRoutingRuntime.dispatcher.availability(
            request, context: context)
        }
      )
      // A followed SSH folder changed: the open palette ranks again, with no keystroke.
      let reference = inputs.controllerReference
      sshIndexes.onIndexChanged = { [weak reference] in
        reference?.controller?.refreshResultsIfOpenKeepingRows()
      }
    }

    func makeController() -> CommandPaletteController {
      let controller = CommandPaletteController(
        searchRows: { query in
          let runtime = inputs.runtimeReference.runtime
          if let owner = paletteOwner() { return readySections(owner: owner, query) }
          if case .forwarded(let graph) = runtime?.workspaceServices {
            return forwardedReadySections(query, graph: graph)
          }
          let snapshot =
            runtime?.activeActionContext(focusedWindowID: "main-window") ?? ActionContextSnapshot()
          let context = rootSearchContext(snapshot)
          return RootSearchEngine().search(
            query,
            rows: workspaceSwitcherRows() + remoteServerRows()
              + actionSource.rows(context: context),
            usage: inputs.usageScoreCache.scores, context: context, limit: 50
          ).sections
        },
        searchRowsAsync: { query, trigger, publish in
          if let owner = paletteOwner() {
            await search(
              owner: owner, query, scope: activeScope,
              run: PaletteSearchRun(
                sources: searchSources, branchCache: branchCache,
                sessionID: inputs.controllerReference.controller?.searchSessionID,
                trigger: trigger, rootContext: { rootSearchContext($0) }),
              publish: publish)
          } else if case .forwarded(let graph) = inputs.runtimeReference.runtime?.workspaceServices {
            await forwardedSearch(query, graph: graph, publish: publish)
          }
        },
        searchSourceIdentity: {
          if let runtime = inputs.runtimeReference.runtime, !runtime.workspaceServices.isLocal {
            // A queued Enter must not carry over to results from another directory.
            guard case .forwarded(let graph) = runtime.workspaceServices else {
              return runtime.paletteWorkspaceIdentity
            }
            let ssh = graph.files.sshPaletteFolder(in: graph.actionContext())
            return AnyHashable([
              runtime.paletteWorkspaceIdentity, AnyHashable(graph.files.tree.rootPath),
              AnyHashable(graph.actionContext().repo?.repositoryID),
              AnyHashable(ssh?.root), AnyHashable(ssh?.target.paneContentID),
              AnyHashable(ssh?.target.remoteCapabilitySessionID),
              AnyHashable(ssh?.target.remoteConnectionGeneration),
              AnyHashable(ssh?.origin?.paneID),
            ])
          }
          return paletteOwner()?.controllerSourceIdentity()
        },
        searchTrace: recordSearchPublication,
        dispatchWithConfirmation: { request, context, confirmation in
          dispatchWithConfirmation(
            request, context: context, confirmation: confirmation)
        },
        needsDispatchContextPreflight: { request, _ in
          requiresAsyncDispatch(request, target: dispatchTarget())
        },
        dispatchContextPreflight: { request, context in
          if dispatchTarget()?.isLocal == false { return context }
          if request.payload["tool_binding_id"] != nil {
            return inputs.runtimeReference.runtime?.ordinaryTerminalTools?.resolve(context) ?? context
          }
          if request.id == RemoteToolActions.selectTmux || request.id == RemoteToolActions.openNvim
          {
            guard let runtime = inputs.runtimeReference.runtime else {
              return ActionContextSnapshot()
            }
            let current = await runtime.contextForCwdSensitiveAction(from: context)
            return RemoteToolActions.refreshedContext(
              for: request, captured: context, current: current)
              ?? ActionContextSnapshot()
          }
          if request.id == SSHPaletteFileSource.previewAction
            || trace.commandRoutingRuntime.dispatcher.requiresAsyncDispatch(request)
          {
            return context
          }
          guard let runtime = inputs.runtimeReference.runtime else {
            return context
          }
          return await runtime.contextForCwdSensitiveAction(from: context)
        },
        dispatchAfterPreflightWithConfirmation: { request, context, confirmation in
          try await dispatchAfterPreflight(
            request, context: context, confirmation: confirmation)
        },
        restoreFocusBeforeAsyncDispatch: { request, _, handle in
          guard SSHSecretInsertionActionID.contains(request.id) else {
            return .notRequired
          }
          guard let handle,
            inputs.focusTransitionCoordinator
              .finishRestorableFocusClaimRequiringSuccessfulRestore(
                handle,
                reason: .commandPaletteActionCompleted,
                recordsDiagnostics: false)
          else {
            return .failed(
              SSHSecretInsertionFeedback.preDispatchUnavailableResult(
                actionID: request.id,
                diagnostics: inputs.sshSecretInsertionDiagnostics))
          }
          return .restored
        },
        confirmAction: { prompt, _, _ in
          inputs.confirmAction(prompt)
        },
        cancelDynamicConfirmation: { prompt, request, _ in
          guard let store = inputs.runtimeReference.runtime?.workspaceGitStore else { return }
          if request.id.rawValue == GitBranchActionID.deleteBranch.rawValue
            || request.id.rawValue == GitBranchActionID.deleteRemoteBranch.rawValue
          {
            store.cancelBranchDeleteConfirmation(prompt.id)
          } else {
            Task { await store.cancelStashConfirmation(prompt.id) }
          }
        },
        transfersFocusAfterSuccessfulDispatch: { request in
          request.id.rawValue == "settings.open"
            || request.id.rawValue == "servers.add"
            || request.id.rawValue == "ssh.upload_files"
            || request.id.rawValue == GitBranchActionID.openRenameCurrentBranchModal.rawValue
            || request.id.rawValue
              == GitBranchActionID.openCheckoutRemoteBranchModal.rawValue
        },
        focusCoordinator: inputs.focusTransitionCoordinator,
        currentFocusWindow: { NSApplication.shared.keyWindow ?? NSApplication.shared.mainWindow },
        focusTraceRecorder: inputs.focusTraceRecorder,
        presentSuccessfulResult: { result in
          guard case .succeeded(let receipt) = result,
            SSHSecretInsertionActionID.contains(receipt.actionID),
            let message = SSHSecretInsertionFeedback.message(for: result)
          else { return }
          trace.commandRoutingRuntime.announceSSHSecretInsertion(message)
        },
        recordUsage: { actionID in
          if !inputs.registry.contains(id: actionID) {
            guard let runtime = inputs.runtimeReference.runtime,
              inputs.controllerReference.controller?.capturedWorkspaceIdentity == AnyHashable(runtime.localGraphID)
            else { return }
          }
          inputs.usageScoreCache.record(actionID)
        }
      )
      controller.trackWorkspaceIdentity { inputs.runtimeReference.runtime?.paletteWorkspaceIdentity }
      controller.scopeFacts = { scopeFacts() }
      controller.scopeChanged = { scopeChanged($0) }
      controller.prepareDispatchRequest = captureForwardedPaneCloseTarget
      let openedForwardedPane = openedForwardedPane
      controller.didOpen = {
        guard case .forwarded(let graph) = dispatchTarget() else {
          openedForwardedPane.target = nil
          return
        }
        let context = graph.actionContext()
        if let tab = context.workspaceTab?.id, let pane = context.selectedOrCurrentPane?.id {
          openedForwardedPane.target = (tab, pane)
        } else {
          openedForwardedPane.target = nil
        }
      }
      return controller
    }

    private func captureForwardedPaneCloseTarget(_ request: ActionRequest) -> ActionRequest {
      guard inputs.registry.canonicalID(for: request.id) == "pane.close",
        case .forwarded = dispatchTarget(),
        let target = openedForwardedPane.target
      else { return request }

      // The palette's focus context is window-only. Keep the owner target from open in the request.
      var payload = request.payload
      payload["workspace_tab_id"] = payload["workspace_tab_id"] ?? .string(target.tab.rawValue)
      payload["pane_id"] = payload["pane_id"] ?? .string(target.pane.rawValue)
      return ActionRequest(id: request.id, payload: payload)
    }

    func actionContext(
      for request: ActionRequest,
      openedContext: ActionContextSnapshot,
      target: RemoteServersRuntime.ActionTarget?
    ) -> ActionContextSnapshot {
      guard case .forwarded(let graph) = target else { return openedContext }
      let id = inputs.registry.canonicalID(for: request.id)
      let windowID = openedContext.focusedWindowID
      guard !RemoteServersRuntime.appWideActionIDs.contains(id),
        graph.actionRegistry.contains(id: id)
      else { return ActionContextSnapshot(focusedWindowID: windowID) }

      // The controller has checked the graph, workspace, and tab captured on open.
      // Resolve the owner's pane context here, separately from viewer focus capture.
      return graph.actionContext(focusedWindowID: windowID)
    }

    private func dispatchWithConfirmation(
      _ request: ActionRequest,
      context: ActionContextSnapshot,
      confirmation: ActionDispatchConfirmation
    ) -> ActionDispatchResult {
      let target = dispatchTarget()
      let dispatchContext = actionContext(for: request, openedContext: context, target: target)
      let isSecretInsertion = SSHSecretInsertionActionID.contains(request.id)
      let selectionSpan =
        isSecretInsertion
        ? nil
        : trace.runtimeTraceRecorder.startSpan(
          name: "palette.dispatch_selected",
          category: .action,
          attributes: ["action.id": .string(request.id.rawValue)])
      let traceContext =
        isSecretInsertion
        ? ActionDispatchTraceContext()
        : ActionDispatchTraceContext(
          runtimeTraceRecorder: trace.runtimeTraceRecorder,
          recorder: inputs.recorder,
          attributes: ComposerActionReporting.attributes(
            request, context: dispatchContext, runtime: inputs.runtimeReference.runtime, target: target),
          appendActivity: recordDispatchActivity)
      let result = RemoteServersRuntime.$actionTarget.withValue(target) {
        RuntimeLaunchBootstrap.dispatchWithTrace(
          request,
          context: dispatchContext,
          runtime: trace.commandRoutingRuntime,
          source: "command_palette",
          confirmation: confirmation,
          tracing: traceContext
        )
      }
      if !isSecretInsertion {
        trace.postDispatchObserver?(request, result)
      }
      selectionSpan?.finish(
        status: result.traceStatus,
        attributes: ComposerActionReporting.contains(request.id)
          ? ComposerActionReporting.resultAttributes(result) : result.traceAttributes)
      return result
    }

    func dispatchTarget() -> RemoteServersRuntime.ActionTarget? {
      trace.commandRoutingRuntime.captureWorkspaceActionTarget()
    }

    private func requiresAsyncDispatch(
      _ request: ActionRequest, target: RemoteServersRuntime.ActionTarget?
    ) -> Bool {
      // Awaited, so the palette restores focus only after the preview holds the keyboard.
      if request.id == SSHPaletteFileSource.previewAction { return true }
      if case .forwarded(let graph) = target, graph.actionRegistry.contains(id: request.id) {
        return ActionDispatcher(registry: graph.actionRegistry).requiresAsyncDispatch(request)
      }
      return trace.commandRoutingRuntime.dispatcher.requiresAsyncDispatch(request)
    }

    private func dispatchAfterPreflight(
      _ request: ActionRequest,
      context: ActionContextSnapshot,
      confirmation: ActionDispatchConfirmation
    ) async throws -> ActionDispatchResult? {
      let target = dispatchTarget()
      guard requiresAsyncDispatch(request, target: target) else { return nil }
      if request.id == SSHPaletteFileSource.previewAction {
        if case .forwarded(let graph) = target {
          return await graph.files.openSSHSearchPreview(
            request, focusedWindowID: context.focusedWindowID)
        }
        guard target?.isLocal != false else { return SSHPaletteFileSource.previewUnavailable }
        return await openSSHSearchPreview(request, context: context)
      }

      let dispatchContext = actionContext(for: request, openedContext: context, target: target)
      let isSecretInsertion = SSHSecretInsertionActionID.contains(request.id)
      let selectionSpan =
        isSecretInsertion
        ? nil
        : trace.runtimeTraceRecorder.startSpan(
          name: "palette.dispatch_selected",
          category: .action,
          attributes: ["action.id": .string(request.id.rawValue)])
      let traceContext =
        isSecretInsertion
        ? ActionDispatchTraceContext()
        : ActionDispatchTraceContext(
          runtimeTraceRecorder: trace.runtimeTraceRecorder,
          recorder: inputs.recorder,
          attributes: ComposerActionReporting.attributes(
            request, context: dispatchContext, runtime: inputs.runtimeReference.runtime, target: target),
          appendActivity: recordDispatchActivity)
      let isAppWide = RemoteServersRuntime.appWideActionIDs.contains(
        inputs.registry.canonicalID(for: request.id))
      let owner = inputs.runtimeReference.runtime?.workspaceServicesIdentity
      return try await RemoteServersRuntime.$actionTarget.withValue(target) {
        do {
          let result = try await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
            request,
            context: dispatchContext,
            runtime: trace.commandRoutingRuntime,
            source: "command_palette",
            confirmation: confirmation,
            tracing: traceContext
          )
          guard isAppWide || inputs.runtimeReference.runtime?.workspaceServicesIdentity == owner else {
            throw CancellationError()
          }
          if !isSecretInsertion {
            trace.postDispatchObserver?(request, result)
          }
          selectionSpan?.finish(
            status: result.traceStatus,
            attributes: ComposerActionReporting.contains(request.id)
              ? ComposerActionReporting.resultAttributes(result) : result.traceAttributes)
          return result
        } catch is CancellationError {
          selectionSpan?.cancel()
          throw CancellationError()
        } catch {
          selectionSpan?.fail(error: error)
          throw error
        }
      }
    }

    private func recordDispatchActivity(
      _ result: ActionDispatchResult,
      _ request: ActionRequest,
      _ context: ActionContextSnapshot,
      _ traceContext: RuntimeTraceContext?
    ) -> Error? {
      guard !SSHSecretInsertionActionID.contains(request.id) else { return nil }
      return recordUserDispatchOutcome(
        result,
        request: request,
        context: context,
        traceContext: traceContext,
        sinks: UserDispatchOutcomeSinks(
          activityEventStore: trace.activityEventStore,
          runtimeTraceRecorder: trace.runtimeTraceRecorder,
          lifecycleRecorder: inputs.recorder
        )
      )
    }

    private static func shortcutLookup(
      from map: EffectiveShortcutMap
    ) -> @Sendable (ActionRequest) -> ShortcutDisplay? {
      { request in
        map.primaryBinding(for: request).map {
          ShortcutDisplay(binding: $0, leader: map.configuredLeader)
        }
      }
    }
  }
}

@MainActor
private final class GitBranchPaletteObservation {
  private struct Value: Equatable {
    let isOpen: Bool
    let capturedTabID: WorkspaceTabID?
    let capturedRepoRoot: String?
    let capturedContextGeneration: Int?
    let followedTabID: WorkspaceTabID?
    let modelID: ObjectIdentifier?
    let revision: Int?
    let scopeData: GitFocusedRepoScopeData?

    /// Everything but the branch revision: a change here can alter rows other than the branch ones.
    func nonBranchInputsDiffer(from other: Value) -> Bool {
      capturedTabID != other.capturedTabID
        || capturedRepoRoot != other.capturedRepoRoot
        || capturedContextGeneration != other.capturedContextGeneration
        || followedTabID != other.followedTabID
        || modelID != other.modelID
        || scopeData != other.scopeData
    }
  }

  private weak var controller: CommandPaletteController?
  /// The git store the palette reads and the context to read it with: the viewer's own, or the owner's when forwarded.
  private let gitSource: @MainActor () -> (store: GitFocusedRepoRuntimeStore, context: ActionContextSnapshot)?
  private let runtimeReference: RuntimeReference

  init(
    controller: CommandPaletteController,
    runtimeReference: RuntimeReference,
    gitSource: @escaping @MainActor () -> (store: GitFocusedRepoRuntimeStore, context: ActionContextSnapshot)?
  ) {
    self.controller = controller
    self.runtimeReference = runtimeReference
    self.gitSource = gitSource
  }

  func start() {
    trackChanges()
  }

  private func trackChanges() {
    let source = gitSource()
    let trackedModel = currentModel(source)
    let trackedValue = value(model: trackedModel, source: source)
    withObservationTracking {
      guard let controller else { return }
      _ = controller.isOpen
      _ = controller.openedContext
      _ = source?.store.followedWorkspaceTabID
      _ = trackedModel?.branchPaletteRevision
      _ = trackedModel?.scopeData
    } onChange: {
      Task { @MainActor [self] in
        let source = gitSource()
        let currentValue = value(model: currentModel(source), source: source)
        if trackedValue.isOpen != currentValue.isOpen {
          Task { await runtimeReference.runtime?.gitPaletteVisibilityChanged(isOpen: currentValue.isOpen) }
        }
        if trackedValue.isOpen, currentValue.isOpen, showsGitRows {
          if trackedValue.nonBranchInputsDiffer(from: currentValue) {
            controller?.refreshResultsIfOpen()
          } else if trackedValue.revision != currentValue.revision {
            controller?.refreshResultsIfOpenKeepingRows()
          }
        }
        trackChanges()
      }
    }
  }

  /// Kinds of row built from the focused repo's Git data. A scope with none of them, like Files,
  /// would only repeat its other searches (a remote file search is a request to the host).
  private static let gitFedKinds: Set<RootSearchResultKind> = [
    .action, .scope, .gitBranch, .pullRequest, .gitStash, .gitCommit, .gitRemote,
  ]

  private var showsGitRows: Bool {
    guard let kinds = controller?.activeScope?.kinds else { return true }
    return !kinds.isDisjoint(with: Self.gitFedKinds)
  }

  private func currentModel(
    _ source: (store: GitFocusedRepoRuntimeStore, context: ActionContextSnapshot)?
  ) -> GitFocusedRepoRuntimeModel? {
    guard let source else { return nil }
    return source.store.currentActionModel(context: source.context)
  }

  private func value(
    model: GitFocusedRepoRuntimeModel?,
    source: (store: GitFocusedRepoRuntimeStore, context: ActionContextSnapshot)?
  ) -> Value {
    let context = controller?.openedContext
    return Value(
      isOpen: controller?.isOpen == true,
      capturedTabID: context?.workspaceTab?.id,
      capturedRepoRoot: context?.repo?.root,
      capturedContextGeneration: context?.repo?.contextGeneration,
      followedTabID: source?.store.followedWorkspaceTabID,
      modelID: model.map(ObjectIdentifier.init),
      revision: model?.branchPaletteRevision,
      scopeData: model?.scopeData
    )
  }
}

@MainActor
final class FileSearchPaletteObservation {
  private struct Value: Equatable {
    let isOpen: Bool
    let capturedTabID: WorkspaceTabID?
    let modelID: ObjectIdentifier?
    let root: FileSearchRootIdentity?
    let revision: Int?
    let isLimited: Bool
    let isAwaitingIndex: Bool

    func snapshotInputsDiffer(from other: Value) -> Bool {
      capturedTabID != other.capturedTabID
        || modelID != other.modelID
        || root != other.root
        || revision != other.revision
        || isLimited != other.isLimited
        || isAwaitingIndex != other.isAwaitingIndex
    }
  }

  private weak var controller: CommandPaletteController?
  private weak var fileSearchRuntimeStore: FileSearchRuntimeStore?

  init(
    controller: CommandPaletteController,
    fileSearchRuntimeStore: FileSearchRuntimeStore
  ) {
    self.controller = controller
    self.fileSearchRuntimeStore = fileSearchRuntimeStore
  }

  func start() {
    trackChanges()
  }

  private func trackChanges() {
    let trackedModel = currentModel()
    let trackedValue = value(model: trackedModel)
    withObservationTracking {
      guard let controller else { return }
      _ = controller.isOpen
      _ = controller.openedContext
      let model = currentModel()
      _ = model?.rootIdentity
      _ = model?.mirrorRevision
      _ = model?.status
    } onChange: {
      Task { @MainActor [self] in
        let currentValue = value(model: currentModel())
        if trackedValue.isOpen,
          currentValue.isOpen,
          trackedValue.snapshotInputsDiffer(from: currentValue)
        {
          controller?.refreshResultsIfOpenKeepingRows()
        }
        trackChanges()
      }
    }
  }

  private func currentModel() -> FileSearchRuntimeModel? {
    guard let fileSearchRuntimeStore,
      let tabID = controller?.openedContext?.workspaceTab?.id
    else {
      return nil
    }
    return fileSearchRuntimeStore.model(for: tabID)
  }

  private func value(model: FileSearchRuntimeModel?) -> Value {
    Value(
      isOpen: controller?.isOpen == true,
      capturedTabID: controller?.openedContext?.workspaceTab?.id,
      modelID: model.map(ObjectIdentifier.init),
      root: model?.rootIdentity,
      revision: model?.mirrorRevision,
      isLimited: model?.status.isLimited == true,
      isAwaitingIndex: model?.status.isAwaitingIndex == true
    )
  }
}

extension FileSearchIndexStatus {
  var isAwaitingIndex: Bool {
    switch self {
    case .idle, .queued, .indexing: true
    default: false
    }
  }

  var isLimited: Bool {
    if case .limited = self { return true }
    return false
  }
}

extension ActionDispatchResult {
  var traceStatus: RuntimeTraceStatus {
    switch self {
    case .succeeded:
      return .succeeded
    case .failed, .unavailable, .requiresConfirmation:
      return .failed
    }
  }

  var traceAttributes: [String: RuntimeTraceAttributeValue] {
    switch self {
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
final class CommandUsageScoreCache: @unchecked Sendable {
  private let loadScores: @Sendable () throws -> [ActionID: Int]
  private let recordUse: @Sendable (ActionID) throws -> Void
  private var isLoading = false
  private var hasLoaded = false
  private var scoreGeneration = 0
  private var pendingLoadTask: Task<Void, Never>?
  private var lastWriteTask: Task<Void, Never>?
  private var pendingWriteTasks: [UUID: Task<Void, Never>] = [:]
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
    pendingLoadTask = Task.detached(priority: .utility) {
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

  func waitForPendingLoad() async {
    await pendingLoadTask?.value
  }

  func record(_ actionID: ActionID) {
    scoreGeneration += 1
    let generation = scoreGeneration
    let previousWrite = lastWriteTask
    let recordUse = recordUse
    let loadScores = loadScores
    let taskID = UUID()
    let task = Task(priority: .utility) { @MainActor [weak self] in
      await previousWrite?.value
      let updated = await Task.detached(priority: .utility) {
        try? recordUse(actionID)
        return try? loadScores()
      }.value
      if let self, self.scoreGeneration == generation, let updated {
        self.scores = updated
        self.hasLoaded = true
        self.onScoresChanged?()
      }
      self?.pendingWriteTasks.removeValue(forKey: taskID)
      if self?.scoreGeneration == generation { self?.lastWriteTask = nil }
    }
    lastWriteTask = task
    pendingWriteTasks[taskID] = task
  }

  func waitForPendingWrites() async {
    while !pendingWriteTasks.isEmpty {
      let tasks = Array(pendingWriteTasks.values)
      for task in tasks {
        await task.value
      }
    }
  }
}
