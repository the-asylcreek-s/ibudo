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
  let copyToPasteboard: @Sendable (String) -> Void
  let needsCwdSensitiveContextPreflight: @MainActor @Sendable (ActionContextSnapshot) -> Bool
  let cwdSensitiveContext:
    @MainActor @Sendable (ActionContextSnapshot) async -> ActionContextSnapshot
  let cwdSensitiveWorkStarted: @MainActor @Sendable () -> Void
  let cwdSensitiveWorkFinished: @MainActor @Sendable () -> Void
}

@MainActor
extension CommandRoutingLaunchBootstrap {
  static func makeController(
    _ dependencies: RuntimeLaunchCommandPaletteDependencies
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
        usageScoreCache: dependencies.foundation.usageScoreCache,
        recorder: dependencies.inputs.core.recorder,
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
    let controller = builder.makeController()
    dependencies.foundation.controllerReference.controller = controller
    dependencies.foundation.usageScoreCache.onScoresChanged = { [weak controller] in
      controller?.refreshResultsIfOpen()
    }
    dependencies.foundation.controllerReference.sshProfileObservation =
      dependencies.inputs.ssh.observeProfileChanges([.databaseSnapshot]) { [weak controller] in
        controller?.refreshResultsIfOpen()
      }
    GitBranchPaletteObservation(
      controller: controller,
      runtimeReference: runtimeReference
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
      copyActionContext: { context in
        copyActionContext(context, inputs: inputs)
      }
    )
  }

  private nonisolated static func openCommandPalette(
    _ context: ActionContextSnapshot,
    inputs: RuntimeLaunchShellActionInputs
  ) -> ActionDispatchResult {
    if shouldPreflightCwdSensitiveContext(
      context,
      needsCwdSensitiveContextPreflight: inputs.needsCwdSensitiveContextPreflight
    ) {
      runOnMainActor(inputs.cwdSensitiveWorkStarted)
      Task { @MainActor in
        let context = await inputs.cwdSensitiveContext(context)
        let span = inputs.runtimeTraceRecorder.startSpan(
          name: "palette.open", category: .action, attributes: contextAttributes(for: context))
        inputs.controllerReference.controller?.open(context: context)
        span.finish(status: .succeeded)
        inputs.cwdSensitiveWorkFinished()
      }
    } else {
      let span = inputs.runtimeTraceRecorder.startSpan(
        name: "palette.open", category: .action, attributes: contextAttributes(for: context))
      runOnMainActor { inputs.controllerReference.controller?.open(context: context) }
      span.finish(status: .succeeded)
    }
    return .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
  }

  private nonisolated static func copyActionContext(
    _ context: ActionContextSnapshot,
    inputs: RuntimeLaunchShellActionInputs
  ) -> ActionDispatchResult {
    if shouldPreflightCwdSensitiveContext(
      context,
      needsCwdSensitiveContextPreflight: inputs.needsCwdSensitiveContextPreflight
    ) {
      runOnMainActor(inputs.cwdSensitiveWorkStarted)
      Task { @MainActor in
        let context = await inputs.cwdSensitiveContext(context)
        inputs.copyToPasteboard(ShellActionContextFormatter.format(context))
        inputs.cwdSensitiveWorkFinished()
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

  private struct CommandPaletteTraceDependencies {
    let commandRoutingRuntime: CommandRoutingRuntime
    let activityEventStore: ActivityEventStore
    let runtimeTraceRecorder: RuntimeTraceRecorder
    let postDispatchObserver: ActionPostDispatchObserver?
  }

  @MainActor
  private struct CommandPaletteControllerInputs {
    let registry: ActionRegistry
    let controllerReference: CommandPaletteControllerReference
    let runtimeReference: RuntimeReference
    let snippetsProvider: @MainActor () -> [Snippet]
    let sshProfilesProvider: @MainActor () -> [SSHProfile]
    let fileSearchRuntimeStore: FileSearchRuntimeStore
    let usageScoreCache: CommandUsageScoreCache
    let recorder: AppLifecycleRecording
    let sshSecretInsertionDiagnostics: SSHSecretInsertionDiagnostics.Sink
    let focusTransitionCoordinator: FocusTransitionCoordinator
    let focusTraceRecorder: FocusTransitionTraceRecorder
  }

  @MainActor
  private struct ControllerBuilder {
    let inputs: CommandPaletteControllerInputs
    let trace: CommandPaletteTraceDependencies
    let actionSource: ActionRootSearchSource
    let tmuxSource: TmuxRootSearchSource
    let searchEngine: RootSearchEngine

    init(
      inputs: CommandPaletteControllerInputs,
      trace: CommandPaletteTraceDependencies
    ) {
      self.inputs = inputs
      self.trace = trace
      actionSource = ActionRootSearchSource(
        registry: inputs.registry,
        shortcutLabel: Self.shortcutLabelLookup(
          from: trace.commandRoutingRuntime.shortcutMap
        ),
        availability: { request, context in
          trace.commandRoutingRuntime.dispatcher.availability(
            request, context: context)
        }
      )
      tmuxSource = TmuxRootSearchSource()
      searchEngine = RootSearchEngine()
    }

    func makeController() -> CommandPaletteController {
      CommandPaletteController(
        searchRows: searchRows,
        searchRowsAsync: searchRowsAsync,
        dispatchWithConfirmation: dispatchWithConfirmation,
        needsDispatchContextPreflight: { request, context in
          trace.commandRoutingRuntime.dispatcher.requiresAsyncDispatch(request)
            || (inputs.runtimeReference.runtime?
              .needsTmuxPaletteDispatchContextPreflight(for: request, context: context) ?? false)
        },
        dispatchContextPreflight: { request, context in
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
          if trace.commandRoutingRuntime.dispatcher.requiresAsyncDispatch(request) {
            return context
          }
          guard let runtime = inputs.runtimeReference.runtime else {
            return context
          }
          return await runtime.contextForCwdSensitiveAction(from: context)
        },
        dispatchAfterPreflightWithConfirmation: dispatchAfterPreflight,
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
          RuntimeLaunchBootstrap.confirmAction(prompt)
        },
        cancelDynamicConfirmation: { prompt, request, _ in
          guard let runtime = inputs.runtimeReference.runtime else { return }
          if request.id.rawValue == GitBranchActionID.deleteBranch.rawValue {
            runtime.gitFocusedRepoRuntimeStore.cancelBranchDeleteConfirmation(prompt.id)
          } else {
            Task {
              await runtime.gitFocusedRepoRuntimeStore.cancelStashConfirmation(prompt.id)
            }
          }
        },
        transfersFocusAfterSuccessfulDispatch: { request in
          request.id.rawValue == GitBranchActionID.openRenameCurrentBranchModal.rawValue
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
        recordUsage: inputs.usageScoreCache.record
      )
    }

    private func searchRows(_ query: RootSearchQuery) -> [RootSearchSection] {
      let span = trace.runtimeTraceRecorder.startSpan(
        name: query.rawValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          ? "palette.search.initial"
          : "palette.search.preliminary",
        category: .action,
        attributes: ["query.length": .number(Double(query.rawValue.count))]
      )
      let capturedContext = refreshedRemoteToolSearchContext(
        inputs.controllerReference.controller?.openedContext ?? ActionContextSnapshot())
      let context = rootSearchContext(capturedContext)
      inputs.usageScoreCache.warmIfNeeded()
      let rows = nonFileRows(capturedContext: capturedContext, searchContext: context)
      let sections = searchEngine.search(
        query,
        rows: rows,
        usage: inputs.usageScoreCache.scores,
        context: context,
        limit: 50
      ).sections
      finishSearchSpan(span, sections: sections)
      return sections
    }

    private func searchRowsAsync(
      _ query: RootSearchQuery,
      trigger: CommandPaletteSearchTrigger
    ) async -> [RootSearchSection] {
      let span = trace.runtimeTraceRecorder.startSpan(
        name: "palette.search",
        category: .action,
        attributes: [
          "query.length": .number(Double(query.rawValue.count)),
          "search.trigger": .string(trigger.rawValue),
        ]
      )
      let clock = ContinuousClock()
      let snapshotStart = clock.now
      let capturedContext = refreshedRemoteToolSearchContext(
        inputs.controllerReference.controller?.openedContext ?? ActionContextSnapshot())
      let context = rootSearchContext(capturedContext)
      inputs.usageScoreCache.warmIfNeeded()
      let nonFileRows = nonFileRows(capturedContext: capturedContext, searchContext: context)
      let fileSnapshot = capturedContext.workspaceTab.flatMap {
        inputs.fileSearchRuntimeStore.currentRootSearchSnapshot(for: $0.id)
      }
      let snapshotMilliseconds = milliseconds(from: snapshotStart, to: clock.now)

      do {
        let evaluation = try await CommandPaletteRootSearchEvaluator().evaluate(
          CommandPaletteRootSearchSnapshot(
            query: query,
            context: context,
            nonFileRows: nonFileRows,
            usage: inputs.usageScoreCache.scores,
            fileRoot: fileSnapshot?.root,
            fileRecords: fileSnapshot?.records ?? []
          ))
        finishSearchSpan(
          span,
          sections: evaluation.sections,
          result: "evaluated",
          snapshotMilliseconds: snapshotMilliseconds,
          evaluation: evaluation
        )
        return evaluation.sections
      } catch is CancellationError {
        finishSearchSpan(
          span,
          sections: [],
          result: "cancelled",
          snapshotMilliseconds: snapshotMilliseconds,
          evaluation: nil
        )
        return []
      } catch {
        finishSearchSpan(
          span,
          sections: [],
          result: "failed",
          snapshotMilliseconds: snapshotMilliseconds,
          evaluation: nil
        )
        return []
      }
    }

    private func refreshedRemoteToolSearchContext(_ captured: ActionContextSnapshot)
      -> ActionContextSnapshot
    {
      guard let paneID = RemoteToolPaletteContext.owningPaneID(in: captured) else {
        return captured
      }
      let current = inputs.runtimeReference.runtime?.terminalContextProviderSnapshot()
        .remoteToolProvider(for: paneID)
      return RemoteToolPaletteContext.refreshing(captured, current: current)
    }

    private func nonFileRows(
      capturedContext: ActionContextSnapshot,
      searchContext: RootSearchContext
    ) -> [RootSearchRow] {
      actionSource.rows(context: searchContext)
        + tmuxSource.rows(context: searchContext)
        + RemoteToolRootSearchSource().rows(context: searchContext)
        + SnippetRootSearchSource(snippets: snippets()).rows(context: searchContext)
        + SSHProfileRootSearchSource(profiles: inputs.sshProfilesProvider()).rows(
          context: searchContext)
        + branchRows(capturedContext: capturedContext, searchContext: searchContext)
        + githubRows(capturedContext: capturedContext, searchContext: searchContext)
    }

    private func rootSearchContext(_ capturedContext: ActionContextSnapshot) -> RootSearchContext {
      RootSearchContext(
        capturedActionContext: capturedContext,
        activeContexts: CommandPaletteSurfaceContextDeriver.activeContexts(
          capturedOwner: inputs.controllerReference.controller?.openedCapturedOwner,
          context: capturedContext
        ),
        paletteOpen: inputs.controllerReference.controller?.isOpen == true
      )
    }

    private func snippets() -> [Snippet] {
      inputs.snippetsProvider()
    }

    private func branchRows(
      capturedContext: ActionContextSnapshot,
      searchContext: RootSearchContext
    ) -> [RootSearchRow] {
      guard let runtime = inputs.runtimeReference.runtime,
        let model = runtime.gitFocusedRepoRuntimeStore.currentActionModel(
          context: capturedContext
        ),
        let resolved = model.state.resolvedContext,
        let repositoryModel = model.repositoryModel,
        repositoryModel.repoRoot == resolved.repoRoot,
        repositoryModel.branchRefresh.hasSuccessfulValue
      else {
        return []
      }
      let snapshot = repositoryModel.currentSnapshot
      return GitBranchRootSearchSource(
        repositoryID: resolved.repositoryID,
        branches: snapshot.branches,
        status: snapshot.branch,
        availability: { request, context in
          trace.commandRoutingRuntime.dispatcher.availability(
            request,
            context: context
          )
        }
      ).rows(context: searchContext)
    }

    private func githubRows(
      capturedContext: ActionContextSnapshot,
      searchContext: RootSearchContext
    ) -> [RootSearchRow] {
      guard searchContext.activeContexts.contains(.gitPanel),
        let projection = inputs.runtimeReference.runtime?.gitFocusedRepoRuntimeStore
          .currentActionGitHubProjection(context: capturedContext)
      else { return [] }
      return GitHubActionRootSearchSource(
        repositoryTargetID: projection.repositoryTargetID,
        currentPullRequestTargetID: projection.currentPullRequestTargetID,
        availability: { request, context in
          trace.commandRoutingRuntime.dispatcher.availability(request, context: context)
        }
      ).rows(context: searchContext)
    }

    private func finishSearchSpan(
      _ span: RuntimeTraceSpan,
      sections: [RootSearchSection]
    ) {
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
    }

    private func finishSearchSpan(
      _ span: RuntimeTraceSpan,
      sections: [RootSearchSection],
      result: String,
      snapshotMilliseconds: Double,
      evaluation: CommandPaletteRootSearchEvaluation?
    ) {
      let rowCount = sections.reduce(0) { $0 + $1.rows.count }
      span.finish(
        status: result == "failed" ? .failed : .succeeded,
        attributes: [
          "search.result": .string(result),
          "search.snapshot_ms": .number(snapshotMilliseconds),
          "search.file_ms": .number(evaluation?.fileMilliseconds ?? 0),
          "search.rank_ms": .number(evaluation?.rankMilliseconds ?? 0),
          "search.file_record_count": .number(Double(evaluation?.fileRecordCount ?? 0)),
          "search.result_count": .number(Double(rowCount)),
        ]
      )
    }

    private func milliseconds(
      from start: ContinuousClock.Instant,
      to end: ContinuousClock.Instant
    ) -> Double {
      let components = start.duration(to: end).components
      return Double(components.seconds) * 1_000
        + Double(components.attoseconds) / 1_000_000_000_000_000
    }

    private func dispatchWithConfirmation(
      _ request: ActionRequest,
      context: ActionContextSnapshot,
      confirmation: ActionDispatchConfirmation
    ) -> ActionDispatchResult {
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
          appendActivity: recordDispatchActivity)
      let result = trace.commandRoutingRuntime
        .dispatchSuppressingActionMediatedObservations(request) {
          RuntimeLaunchBootstrap.dispatchWithTrace(
            request,
            context: context,
            runtime: trace.commandRoutingRuntime,
            source: "command_palette",
            confirmation: confirmation,
            tracing: traceContext
          )
        }
      if !isSecretInsertion {
        trace.postDispatchObserver?(request, result)
      }
      selectionSpan?.finish(status: result.traceStatus, attributes: result.traceAttributes)
      return result
    }

    private func dispatchAfterPreflight(
      _ request: ActionRequest,
      context: ActionContextSnapshot,
      confirmation: ActionDispatchConfirmation
    ) async throws -> ActionDispatchResult? {
      guard trace.commandRoutingRuntime.dispatcher.requiresAsyncDispatch(request) else {
        return nil
      }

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
          appendActivity: recordDispatchActivity)
      do {
        let result = try await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
          request,
          context: context,
          runtime: trace.commandRoutingRuntime,
          source: "command_palette",
          confirmation: confirmation,
          tracing: traceContext
        )
        if !isSecretInsertion {
          trace.postDispatchObserver?(request, result)
        }
        selectionSpan?.finish(status: result.traceStatus, attributes: result.traceAttributes)
        return result
      } catch is CancellationError {
        selectionSpan?.cancel()
        throw CancellationError()
      } catch {
        selectionSpan?.fail(error: error)
        throw error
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

    private static func shortcutLabelLookup(
      from map: EffectiveShortcutMap
    ) -> @Sendable (ActionRequest) -> String? {
      { request in
        ShortcutDisplayLabel.actionLabel(for: request, from: map) { $0.normalized }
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

    func branchInputsDiffer(from other: Value) -> Bool {
      capturedTabID != other.capturedTabID
        || capturedRepoRoot != other.capturedRepoRoot
        || capturedContextGeneration != other.capturedContextGeneration
        || followedTabID != other.followedTabID
        || modelID != other.modelID
        || revision != other.revision
    }
  }

  private weak var controller: CommandPaletteController?
  private let runtimeReference: RuntimeReference

  init(
    controller: CommandPaletteController,
    runtimeReference: RuntimeReference
  ) {
    self.controller = controller
    self.runtimeReference = runtimeReference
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
      guard let runtime = runtimeReference.runtime else { return }
      _ = runtime.gitFocusedRepoRuntimeStore.followedWorkspaceTabID
      _ = trackedModel?.branchPaletteRevision
    } onChange: {
      Task { @MainActor [self] in
        let currentValue = value(model: currentModel())
        if trackedValue.isOpen,
          currentValue.isOpen,
          trackedValue.branchInputsDiffer(from: currentValue)
        {
          controller?.refreshResultsIfOpen()
        }
        trackChanges()
      }
    }
  }

  private func currentModel() -> GitFocusedRepoRuntimeModel? {
    guard let controller,
      let context = controller.openedContext,
      let runtime = runtimeReference.runtime
    else {
      return nil
    }
    return runtime.gitFocusedRepoRuntimeStore.currentActionModel(context: context)
  }

  private func value(model: GitFocusedRepoRuntimeModel?) -> Value {
    let context = controller?.openedContext
    return Value(
      isOpen: controller?.isOpen == true,
      capturedTabID: context?.workspaceTab?.id,
      capturedRepoRoot: context?.repo?.root,
      capturedContextGeneration: context?.repo?.contextGeneration,
      followedTabID: runtimeReference.runtime?
        .gitFocusedRepoRuntimeStore.followedWorkspaceTabID,
      modelID: model.map(ObjectIdentifier.init),
      revision: model?.branchPaletteRevision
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
    let records: [FileSearchRecord]

    func snapshotInputsDiffer(from other: Value) -> Bool {
      capturedTabID != other.capturedTabID
        || modelID != other.modelID
        || root != other.root
        || records != other.records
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
      _ = trackedModel?.rootIdentity
      _ = trackedModel?.rootSearchCandidateRecordCache
    } onChange: {
      Task { @MainActor [self] in
        let currentValue = value(model: currentModel())
        if trackedValue.isOpen,
          currentValue.isOpen,
          trackedValue.snapshotInputsDiffer(from: currentValue)
        {
          controller?.refreshResultsIfOpen()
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
      records: model?.rootSearchCandidateRecordCache ?? []
    )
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
    scores[actionID, default: 0] += 1
    hasLoaded = true
    onScoresChanged?()
    let recordUse = recordUse
    let taskID = UUID()
    let task = Task(priority: .utility) { @MainActor [weak self] in
      await Task.detached(priority: .utility) {
        try? recordUse(actionID)
      }.value
      self?.pendingWriteTasks.removeValue(forKey: taskID)
    }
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
