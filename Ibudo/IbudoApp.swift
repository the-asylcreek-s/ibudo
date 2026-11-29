import AppKit
import GhosttyTerminal
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import OSLog
import SwiftUI

@main
enum IbudoMain {
  @MainActor
  static func main() {
    // The delegate adaptor can initialize before the body of IbudoApp.init().
    if !LocalTerminalServer.isRunningUnderXCTest, let bundleID = Bundle.main.bundleIdentifier {
      let currentPID = ProcessInfo.processInfo.processIdentifier
      let otherApp = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        .first { $0.processIdentifier != currentPID && !$0.isTerminated }
      if let otherApp {
        _ = otherApp.activate()
        Logger(subsystem: bundleID, category: "lifecycle").notice("Duplicate app launch exited")
        exit(EXIT_SUCCESS)
      }
    }
    IbudoApp.main()
  }
}

struct IbudoApp: App {
  @MainActor static var sshCredentialProductionComposition:
    SSHCredentialProductionCompositionInstallation?
  {
    IbudoAppLaunch.sshCredentialProductionComposition
  }
  @MainActor static var sshSecretInsertionProductionRuntime: CommandRoutingRuntime? {
    IbudoAppLaunch.sshSecretInsertionProductionRuntime
  }

  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  @State private var launch: IbudoAppLaunch

  private var windowAppearanceController: WindowAppearanceController {
    launch.windowAppearanceController
  }
  private var snippetEditIntentState: SnippetsPanelEditIntentState { launch.snippetEditIntentState }
  private var sshProfilesPanelState: SSHProfilesPanelState { launch.sshProfilesPanelState }
  private var sshProfileActionPresentationState: SSHProfileActionPresentationState {
    launch.sshProfileActionPresentationState
  }
  private var sshImportPreviewState: SSHImportPreviewState { launch.sshImportPreviewState }
  private var sshImportCoordinator: SSHImportCoordinator? { launch.sshImportCoordinator }
  private var sshProfileSearchRuntime: SSHProfileRuntimeStore? { launch.sshProfileSearchRuntime }
  private var sshProfilesInvalidationState: SSHProfilesRuntimeInvalidationState {
    launch.sshProfilesInvalidationState
  }
  var sshCredentialRuntime: SSHCredentialRuntimeComposition? { launch.sshCredentialRuntime }
  var sshCredentialSaveAuthorizationBridge:
    SSHCredentialSaveAuthorizationBridge<SSHProfileEditorCredentialSaveRequest>?
  {
    launch.sshCredentialSaveAuthorizationBridge
  }
  var runtime: IbudoRuntime? { launch.runtime }
  var gitBranchInputModalCoordinator: GitBranchInputModalCoordinator? {
    launch.gitBranchInputModalCoordinator
  }
  var lifecycleRecorder: DiagnosticLifecycleRecorder { launch.lifecycleRecorder }
  var workspaceTabActionContextProjection: WorkspaceTabActionContextProjection? {
    launch.workspaceTabActionContextProjection
  }

  init() {
    let launch = IbudoAppLaunch()
    _launch = State(initialValue: launch)
    if launch.isRunningUnderXCTest {
      launch.loadFixture(appDelegate: appDelegate)
    }
  }

  var body: some Scene {
    WindowGroup {
      let gitPresentationIsCurrent = runtime?.workspaceGitPresentationIsCurrent
      let currentActionContext = {
        runtime?.activeActionContext(focusedWindowID: "main-window")
          ?? workspaceTabActionContextProjection?.actionContext(
            focusedWindowID: "main-window"
          )
          ?? ActionContextSnapshot()
      }
      let workspaceTabStripModel: @MainActor @Sendable () -> WorkspaceTabStripModel = {
        if let runtime, !runtime.workspaceServices.isLocal {
          return runtime.remoteServers.activeGraph?.tabStripModel ?? .placeholder
        }
        return workspaceTabActionContextProjection?.model
          ?? runtime?.selectedWorkspaceTabStore.workspaceTabStripModel()
          ?? .placeholder
      }
      let composerOwner = runtime?.workspaceServicesIdentity
      let composerSelection = runtime?.remoteServers.workspaceSelectionRevision
      let composerGraph = runtime?.remoteServers.activeGraph
      let composerProjection: @MainActor @Sendable () -> WorkspaceTabComposerProjection? = {
        if let composerGraph {
          guard composerGraph.actionRefusal("composer.toggle") == nil else { return nil }
          return composerGraph.composerProjection(for: composerGraph.tabStripModel.selectedTabID)
        }
        guard runtime?.workspaceServices.isLocal != false else { return nil }
        guard let projection = workspaceTabActionContextProjection?.selectedComposerProjection
          ?? runtime?.selectedWorkspaceTabStore.selectedTabComposerProjection
        else { return nil }
        return runtime?.composerCommentObserver?.updatingCommentReadiness(projection) ?? projection
      }
      let composerTabID = composerProjection()?.workspaceTabID
      let composerIsCurrent: @MainActor @Sendable (WorkspaceTabID) -> Bool = { tabID in
        runtime?.workspaceServicesIdentity == composerOwner
          && runtime?.remoteServers.workspaceSelectionRevision == composerSelection
          && currentActionContext().workspaceTab?.id == tabID
      }
      let workspaceSwitcherModel: @MainActor @Sendable () -> WorkspaceSwitcherModel = {
        let local =
          workspaceTabActionContextProjection?.workspaceSwitcherModel
          ?? runtime?.workspaceStore.workspaceSwitcherModel()
          ?? .placeholder
        return runtime?.remoteServers.switcherModel(local: local) ?? local
      }
      let dispatchWorkspaceAction:
        @MainActor @Sendable (
          ActionRequest,
          ActionDispatchConfirmation
        ) -> ActionDispatchResult = { request, confirmation in
          guard let runtime else {
            return .unavailable(
              ActionUnavailable(
                reason: "Workspace runtime is not available.",
                diagnosticCode: "missing_workspace_runtime"
              )
            )
          }

          if request.id == "servers.add" {
            return runtime.actionDispatcher.dispatch(
              request, context: currentActionContext(), confirmation: confirmation)
          }
          return RemoteServersRuntime.$actionTarget.withValue(.local) {
            if let result = dispatchCloseActionIfAsync(
              request, context: runtime.currentActionContext(focusedWindowID: "main-window"),
              confirmation: confirmation, runtime: runtime,
              source: "workspace_switcher",
              tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder),
              refresh: { workspaceTabActionContextProjection?.refresh() }
            ) {
              return result
            }
            let result = runtime.commandRoutingRuntime
              .dispatchSuppressingActionMediatedObservations(request) {
                workspaceTabActionContextProjection?.dispatchWorkspaceAction(
                  request,
                  confirmation: confirmation,
                  focusedWindowID: "main-window"
                ) { request, context, confirmation in
                  RuntimeLaunchBootstrap.dispatchWithTrace(
                    request,
                    context: context,
                    runtime: runtime.commandRoutingRuntime,
                    source: "workspace_switcher",
                    confirmation: confirmation,
                    tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder)
                  )
                }
                  ?? RuntimeLaunchBootstrap.dispatchWithTrace(
                    request,
                    context: runtime.currentActionContext(focusedWindowID: "main-window"),
                    runtime: runtime.commandRoutingRuntime,
                    source: "workspace_switcher",
                    confirmation: confirmation,
                    tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder)
                  )
              }
            if case .succeeded = result,
              request.id == "workspace.select" || request.id == "workspace.create"
            {
              runtime.remoteServers.activateLocal()
            }
            observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
            return result
          }
        }
      let dispatchWorkspaceTabAction: @MainActor @Sendable (ActionRequest) -> ActionDispatchResult =
        {
          request in
          guard let runtime else {
            return .unavailable(
              ActionUnavailable(
                reason: "Workspace tab runtime is not available.",
                diagnosticCode: "missing_workspace_tab_runtime"
              )
            )
          }
          let context = currentActionContext()
          if request.id.rawValue.hasPrefix("git.") || request.id.rawValue.hasPrefix("github.")
            || request.id == "workspace_tab.toggle_git_sidebar"
          {
            guard gitPresentationIsCurrent?() != false else {
              return .unavailable(ForwardedWorkspaceGraph.gitUnavailable)
            }
          }
          if !runtime.workspaceServices.isLocal {
            if let result = dispatchGitPanelActionIfAsync(
              request, context: context, runtime: runtime,
              tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder)
            ) { return result }
            if request.id == "workspace_tab.close",
              let result = dispatchCloseActionIfAsync(
                request, context: context, runtime: runtime, source: "workspace_tab_strip",
                tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder),
                refresh: {})
            {
              return result
            }
            // Panels and automatic focus/activity actions also use this callback.
            let reportsRemoteRefusal = request.id.rawValue.hasPrefix("workspace_tab.")
              && request.id != "workspace_tab.show_activity_sidebar"
            return CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(
              request, context: context, runtime: runtime.commandRoutingRuntime,
              source: "workspace_tab_strip",
              tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder),
              confirmAction: { prompt, _, _ in RuntimeLaunchBootstrap.confirmAction(prompt) },
              reportsRemoteRefusal: reportsRemoteRefusal)
          }
          if let result = dispatchCloseActionIfAsync(
            request, context: context, runtime: runtime, source: "workspace_tab",
            tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder),
            refresh: { workspaceTabActionContextProjection?.refresh() }
          ) {
            return result
          }
          if let result = dispatchGitPanelActionIfAsync(
            request,
            context: context,
            runtime: runtime,
            tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder),
            refresh: { workspaceTabActionContextProjection?.refresh() }
          ) {
            return result
          }
          let result = runtime.commandRoutingRuntime
            .dispatchSuppressingActionMediatedObservations(request) {
              RuntimeLaunchBootstrap.dispatchWithTrace(
                request,
                context: context,
                runtime: runtime.commandRoutingRuntime,
                source: "workspace_tab_strip",
                tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder)
              )
            }
          observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
          return result
        }
      let dispatchGitBranchAction: GitBranchPickerDispatch = {
        request, context, focusOrigin, completion in
        guard gitPresentationIsCurrent?() != false else {
          completion(.unavailable(ForwardedWorkspaceGraph.gitUnavailable))
          return
        }
        guard let runtime else {
          completion(
            .unavailable(
              ActionUnavailable(
                reason: "Workspace tab runtime is not available.",
                diagnosticCode: "missing_workspace_tab_runtime"
              )
            )
          )
          return
        }
        registerGitBranchPanelFocusOrigin(
          focusOrigin,
          context: context,
          request: request
        )
        dispatchCapturedGitPanelAction(
          request,
          context: context,
          runtime: runtime,
          tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder),
          refresh: { workspaceTabActionContextProjection?.refresh() },
          completion: completion
        )
      }
      let dispatchGitRemoteSyncAction: GitPanelRemoteSyncDispatch = {
        request, context, completion in
        guard gitPresentationIsCurrent?() != false else {
          completion(.unavailable(ForwardedWorkspaceGraph.gitUnavailable))
          return
        }
        guard let runtime else {
          completion(
            .unavailable(
              ActionUnavailable(
                reason: "Workspace tab runtime is not available.",
                diagnosticCode: "missing_workspace_tab_runtime"
              )
            )
          )
          return
        }
        dispatchCapturedGitPanelAction(
          request,
          context: context,
          runtime: runtime,
          tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder),
          refresh: { workspaceTabActionContextProjection?.refresh() },
          completion: completion
        )
      }
      let updateComposerDraft: @MainActor @Sendable (String) -> Void = { bodyText in
        guard let tabID = composerTabID, composerIsCurrent(tabID) else { return }
        if let composerGraph {
          updateNativeWorkspaceTabComposerDraft(
            bodyText, tabID: tabID, store: composerGraph.workspaceStore.selectedTabStore,
            refresh: composerGraph.refreshProjection)
        } else {
          updateMainWorkspaceTabComposerDraft(
            bodyText, runtime: runtime, refresh: { workspaceTabActionContextProjection?.refresh() })
        }
      }
      let removeAllComposerSourceComments = { (tabID: WorkspaceTabID) in
        guard composerIsCurrent(tabID) else { return }
        if let composerGraph {
          let ids = composerGraph.composerProjection(for: tabID)?.composerDraft.sourceComments.map(\.id) ?? []
          composerGraph.composerCommentObserver?.remove(ids, tabID: tabID)
        } else {
          removeAllMainWorkspaceTabComposerSourceComments(
            tabID, runtime: runtime, refresh: { workspaceTabActionContextProjection?.refresh() })
        }
      }
      let dispatchComposerAction: @MainActor @Sendable (ActionRequest) -> ActionDispatchResult = {
        request in
        guard let runtime, let tabID = composerTabID, composerIsCurrent(tabID) else {
          return .unavailable(
            ActionUnavailable(
              reason: "Composer runtime is not available.",
              diagnosticCode: "missing_composer_runtime"
            )
          )
        }
        let result = runtime.commandRoutingRuntime
          .dispatchSuppressingActionMediatedObservations(request) {
            RuntimeLaunchBootstrap.dispatchWithTrace(
              request,
              context: currentActionContext(),
              runtime: runtime.commandRoutingRuntime,
              source: "composer_drawer",
              tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder)
            )
          }
        if !SSHSecretInsertionActionID.contains(request.id) {
          observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
        }
        workspaceTabActionContextProjection?.refresh()
        return result
      }
      let recordComposerFocusTrace:
        @MainActor @Sendable ([String: RuntimeTraceAttributeValue], RuntimeTraceStatus) -> Void = {
          attributes, status in
          recordWorkspaceTabComposerFocusTrace(
            runtime: runtime, attributes: attributes, status: status)
        }
      let usesLocalPanels = runtime?.workspaceServices.isLocal != false
      let forwardedPanels = runtime?.forwardedPanels
      let panelOwner = runtime?.workspaceServicesIdentity
      let panelGeneration = forwardedPanels?.generation
      let filesOrigin = runtime?.paletteWorkspaceIdentity
      let isCurrentFilesOwner: @MainActor @Sendable () -> Bool = {
        runtime?.paletteWorkspaceIdentity == filesOrigin
      }
      let panelTarget = runtime?.remoteServers.routedActionTarget
      let panelWorkspace = runtime?.remoteServers.activeGraph.map { graph in
        _ = graph.switcherModel
        return graph.workspaceStore.selectedWorkspaceID
      }
      let isCurrentPanelOwner: @MainActor @Sendable () -> Bool = {
        runtime?.workspaceServicesIdentity == panelOwner
          && runtime?.forwardedPanels?.generation == panelGeneration
          && runtime?.remoteServers.activeGraph?.workspaceStore.selectedWorkspaceID == panelWorkspace
      }
      let rightSidebarState: @MainActor @Sendable () -> RightSidebarPresentationState = {
        let tab = usesLocalPanels
          ? runtime?.selectedWorkspaceTabStore.selectedTab
          : runtime?.remoteServers.activeGraph?.workspaceStore.selectedTabStore.selectedTab
        guard let sidebarState = tab?.sidebarState else {
          return usesLocalPanels ? RightSidebarPresentationState()
            : RightSidebarPresentationState(activeMode: .git, isVisible: true)
        }
        return RightSidebarPresentationState(
          activeMode: sidebarState.activeMode,
          isVisible: sidebarState.isVisible
        )
      }
      let dispatchAsyncSnippetAction = makeAsyncSnippetPanelDispatcher(
        runtime: runtime, recorder: lifecycleRecorder)
      let dispatchSnippetAction = makeSnippetPanelDispatcher(
        runtime: runtime, recorder: lifecycleRecorder)
      let dispatchSSHAction:
        @MainActor @Sendable (
          ActionRequest,
          ActionContextSnapshot,
          ActionDispatchConfirmation
        ) -> ActionDispatchResult = { request, context, confirmation in
          guard let runtime else {
            return .unavailable(
              ActionUnavailable(
                reason: "SSH runtime is not available.",
                diagnosticCode: "missing_ssh_runtime"
              )
            )
          }
          guard isCurrentPanelOwner() else {
            return .unavailable(ForwardedWorkspacePanels.unavailable)
          }
          let result = RemoteServersRuntime.$actionTarget.withValue(panelTarget) {
            RuntimeLaunchBootstrap.dispatchWithTrace(
              request,
              context: context,
              runtime: runtime.commandRoutingRuntime,
              source: "ssh_ui",
              confirmation: confirmation,
              tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder))
          }
          if usesLocalPanels {
            observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
          }
          return result
        }
      let dispatchAsyncSSHAction: SSHProfilesPanelAsyncActionDispatch = {
        request, context, confirmation in
        guard let runtime else {
          return .unavailable(
            ActionUnavailable(
              reason: "SSH runtime is not available.",
              diagnosticCode: "missing_ssh_runtime"
            )
          )
        }
        guard isCurrentPanelOwner() else { throw CancellationError() }
        let result = try await RemoteServersRuntime.$actionTarget.withValue(panelTarget) {
          try await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
            request,
            context: context,
            runtime: runtime.commandRoutingRuntime,
            source: "ssh_ui",
            confirmation: confirmation,
            tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder))
        }
        guard isCurrentPanelOwner() else { throw CancellationError() }
        if usesLocalPanels {
          observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
        }
        return result
      }
      let onWindowResolved: (NSWindow) -> Void = { window in
        launch.workspaceWindow = window
        runtime?.focusTransitionCoordinator.bindMainWindow(window)
        runtime?.terminalRuntimeRegistry.bindMainWindow(window)
        runtime?.bindBrowserMainWindow(window)
        #if DEBUG
          if let runtime {
            SSHSecretInsertionUIEvidenceHarness.activate(runtime: runtime, window: window)
          }
        #endif
        window.title = WindowAppearancePlan.default.title
        windowAppearanceController.apply(
          to: window,
          workspaceSwitcherModel: workspaceSwitcherModel,
          workspaceTabStripModel: workspaceTabStripModel,
          workspaceGraphID: { runtime?.activeGraphID },
          dispatchRemoteWorkspaceAction: { action, confirmation in
            guard let runtime else { return .unavailable(ForwardedWorkspaceGraph.offlineAction) }
            if runtime.workspaceServices.isLocal {
              switch action {
              case .select, .create:
                if runtime.commandPaletteController.isOpen {
                  runtime.commandPaletteController.close()
                }
              default: break
              }
            }
            let result = runtime.remoteServers.dispatchSwitcherAction(action, confirmation: confirmation)
            if case .delete = action, result == .unavailable(ForwardedWorkspaceGraph.offlineAction) {
              Task {
                await ImagePasteNotificationService.shared.notifyCloseFailure(
                  message: ForwardedWorkspaceGraph.offlineAction.reason)
              }
            }
            return result
          },
          onWorkspaceTabDragCancelled: { workspaceID, event in
            guard let runtime else { return }
            WorkspaceTabReorderReporter(
              traceRecorder: runtime.runtimeTraceRecorder, activityStore: runtime.activityEventStore
            ).recordCancellation(event, workspaceID: workspaceID)
          },
          dispatchWorkspaceAction: dispatchWorkspaceAction,
          dispatchWorkspaceTabAction: dispatchWorkspaceTabAction
        )
        appDelegate.observeMainWindow(window)
        runtime?.registerImagePasteWindow(window)
        let commandPaletteController = runtime?.commandPaletteController
        AppShellRouteContextProvider.isCommandPaletteOpen = {
          commandPaletteController?.isOpen == true
        }
        AppShellRouteContextProvider.currentActionContext = currentActionContext
        AppShellRouteContextProvider.actionContextForWindow = { candidate in
          candidate === window ? currentActionContext() : nil
        }
        AppTerminalView.hostKeyEquivalentPolicy = TerminalHostKeyEquivalentPolicy { event in
          guard let runtime else {
            return CommandRoutingLaunchBootstrap.shouldDeferTerminalKeyEquivalentToHost(
              event: event)
          }
          return CommandRoutingLaunchBootstrap.shouldDeferTerminalKeyEquivalentToHost(
            event: event,
            runtime: runtime.commandRoutingRuntime,
            routeContext: AppShellRouteContextProvider.routeContext(for: event)
          )
        }
        NativeShortcutBridge.install { event in
          guard let runtime else {
            return false
          }
          let routeContext = AppShellRouteContextProvider.routeContext(for: event)
          return CommandRoutingLaunchBootstrap.dispatchNativeKeyEquivalent(
            event: event,
            runtime: runtime.commandRoutingRuntime,
            routeContext: routeContext,
            pendingCancellationContext: { AppShellRouteContextProvider.routeContext(for: event) },
            runtimeTraceRecorder: runtime.runtimeTraceRecorder,
            recorder: lifecycleRecorder,
            recordActivity: { _ in },
            appendActivity: { result, request, context, traceContext in
              ActivityLaunchRecorder.record(
                result,
                request: request,
                context: context,
                store: runtime.activityEventStore,
                traceContext: traceContext,
                runtimeTraceRecorder: runtime.runtimeTraceRecorder,
                recorder: lifecycleRecorder
              )
            },
            confirmAction: { prompt, _, _ in
              RuntimeLaunchBootstrap.confirmAction(prompt)
            },
            postDispatchObserver: runtime.postDispatchObserver
          )
        }
        CommandRoutingLaunchBootstrap.install(
          runtime: runtime?.commandRoutingRuntime,
          mainWindow: window,
          runtimeTraceRecorder: runtime?.runtimeTraceRecorder,
          recorder: lifecycleRecorder,
          recordActivity: { _ in },
          appendActivity: { result, request, context, traceContext in
            guard let runtime else {
              return nil
            }
            return ActivityLaunchRecorder.record(
              result,
              request: request,
              context: context,
              store: runtime.activityEventStore,
              traceContext: traceContext,
              runtimeTraceRecorder: runtime.runtimeTraceRecorder,
              recorder: lifecycleRecorder
            )
          },
          confirmAction: { prompt, _, _ in
            RuntimeLaunchBootstrap.confirmAction(prompt)
          },
          postDispatchObserver: runtime?.postDispatchObserver
        )
        if let runtime {
          appDelegate.onOpenFiles = { [weak window] urls in
            guard runtime.workspaceServices.isLocal else { return }
            runtime.openExternalFiles(urls, fallbackWindow: window)
          }
        }
      }
      LocalServerStartupView(
        startup: launch.localServerStartup,
        prepareWorkspace: {
          try await launch.loadWorkspace(appDelegate: appDelegate)
        }
      ) {
        MainWindowView(
          commandPaletteController: runtime?.commandPaletteController,
          currentActionContext: currentActionContext,
          sidebarActionContext: {
            if runtime?.workspaceServices.isLocal == false { return currentActionContext() }
            return runtime?.currentActionContextSnapshot(focusedWindowID: "main-window")
              ?? ActionContextSnapshot()
          },
          imagePastePresentation: runtime?.workspaceServices.isLocal != false
            ? runtime?.imagePasteOwner?.presentation : nil,
          workspaceGraphID: runtime?.activeGraphID,
          workspaceActionsAvailable: usesLocalPanels,
          workspacePanelOwner: panelOwner.map {
            AnyHashable([$0, AnyHashable(panelGeneration), AnyHashable(panelWorkspace)])
          },
          unavailableWorkspacePanels: usesLocalPanels
            ? [] : Set(PanelModeID.allCases.filter { mode in
              guard let graph = runtime?.remoteServers.activeGraph else { return true }
              return graph.actionRefusal(
                ActionID("workspace_tab.toggle_\(mode.rawValue)_sidebar")) != nil
            }),
          unavailableWorkspacePanelActions: (forwardedPanels?.unavailableActions ?? []).union(
            !usesLocalPanels
              && runtime?.remoteServers.activeGraph?.actionRefusal("ssh.connect_profile") != nil
              ? ["ssh.connect_profile"] : []),
          workspaceActivityController: forwardedPanels?.activity,
          sessionLayoutUnsaved: {
            if let graph = runtime?.remoteServers.activeGraph {
              return graph.sessionPersistenceCoordinator.layoutUnsaved
            }
            return runtime?.workspaceServices.isLocal == true
              && runtime?.sessionPersistenceCoordinator?.layoutUnsaved == true
          },
          leaderKeyIsPending: {
            runtime?.commandRoutingRuntime.leaderRoutingState.isPending(in: $0) ?? false
          },
          composerProjection: composerProjection,
          updateComposerDraft: updateComposerDraft,
          removeComposerSourceComment: { tabID, commentID in
            guard composerIsCurrent(tabID) else { return }
            if let composerGraph {
              composerGraph.composerCommentObserver?.remove([commentID], tabID: tabID)
              return
            }
            removeWorkspaceTabComposerSourceComment(
              tabID: tabID, commentID: commentID, runtime: runtime,
              refresh: { workspaceTabActionContextProjection?.refresh() })
          },
          openComposerSourceComment: { tabID, commentID in
            guard composerIsCurrent(tabID) else { return }
            if let composerGraph {
              _ = composerGraph.openComposerSourceComment(commentID, tabID: tabID)
              return
            }
            openWorkspaceTabComposerSourceComment(
              tabID: tabID, commentID: commentID, runtime: runtime,
              projection: workspaceTabActionContextProjection)
          },
          removeAllComposerSourceComments: removeAllComposerSourceComments,
          dispatchComposerAction: dispatchComposerAction,
          recordComposerFocusTrace: recordComposerFocusTrace,
          currentBonsplitSurface: { _ in
            if let runtime, !runtime.workspaceServices.isLocal {
              return runtime.remoteServers.activeGraph?.selectedSurface()
            }
            return workspaceTabActionContextProjection?.selectedBonsplitSurface()
          },
          workspaceTabStripModel: workspaceTabStripModel,
          rightSidebarState: rightSidebarState,
          fileTreePanelPresentation: {
            runtime?.fileTreePanelPresentation() ?? .unavailable
          },
          gitPanelState: {
            if let runtime, !runtime.workspaceServices.isLocal {
              guard case .forwarded(let graph) = runtime.workspaceServices, let git = graph.git else {
                return .unavailable(GitFocusedRepoUnavailableState(reason: .workspaceServerUnavailable))
              }
              return git.store.model(for: graph.workspaceStore.selectedTabStore.selectedTabID)
                .map { GitFocusedRepoPanelState(state: $0.state) }
                ?? .unavailable(GitFocusedRepoUnavailableState(reason: .noTerminalContext))
            }
            guard
              let runtime,
              let state = runtime.gitFocusedRepoRuntimeStore.model(
                for: runtime.workspaceTabStore.selectedTabID
              )?.state
            else {
              return .unavailable(GitFocusedRepoUnavailableState(reason: .noTerminalContext))
            }
            return GitFocusedRepoPanelState(state: state)
          },
          gitSidebarDiffProvider: runtime?.workspaceGitStore?.sidebarDiffProvider ?? .unavailable,
          gitPanelTransientState: {
            guard let runtime else { return GitPanelTransientState() }
            if !runtime.workspaceServices.isLocal {
              guard case .forwarded(let graph) = runtime.workspaceServices, let git = graph.git else {
                return GitPanelTransientState()
              }
              return nativeWorkspaceTabGitPanelTransientState(
                tabID: graph.workspaceStore.selectedTabStore.selectedTabID, store: git.store,
                coordinator: git.coordinator, installationID: graph.serverID,
                forwardedPullRequestActions: git.github?.sidebarActions)
            }
            return nativeWorkspaceTabGitPanelTransientState(
              tabID: runtime.workspaceTabStore.selectedTabID,
              runtime: runtime
            )
          },
          updateGitCommitDraft: { draft in
            guard let runtime, gitPresentationIsCurrent?() != false else { return }
            _ = runtime.workspaceGitStore?.updateCommitDraft(
              draft,
              context: currentActionContext()
            )
          },
          updateGitPanelInteraction: { interaction in
            guard let runtime, gitPresentationIsCurrent?() != false,
              let store = runtime.workspaceGitStore else { return }
            let context = currentActionContext()
            switch interaction {
            case .selectRepository(let repositoryID, let capturedContext):
              Task {
                guard gitPresentationIsCurrent?() != false else { return }
                if case .forwarded(let graph) = runtime.workspaceServices {
                  await graph.git?.selectRepository(repositoryID, context: capturedContext)
                } else {
                  await runtime.selectGitRepository(repositoryID, context: capturedContext)
                }
              }
            case .selectTab(let tab):
              if case .forwarded(let graph) = runtime.workspaceServices {
                graph.git?.selectPanelTab(tab, context: context)
              } else {
                runtime.selectGitPanelTab(tab, context: context)
              }
            case .selectPath(let path):
              _ = store.selectPanelPath(path, context: context)
            case .setExpandedNodeIDs(let nodeIDs):
              _ = store.setExpandedPanelNodeIDs(
                nodeIDs,
                context: context
              )
            case .toggleExpandedNodeID(let nodeID, let defaultNodeIDs):
              _ = store.toggleExpandedPanelNodeID(
                nodeID,
                defaultNodeIDs: defaultNodeIDs,
                context: context
              )
            case .setScrollAnchor(let anchor):
              _ = store.setPanelScrollAnchor(
                anchor,
                context: context
              )
            case .selectPullRequestFilter(let filter):
              guard
                let targetID = store
                  .currentActionGitHubProjection(context: context)?.repositoryTargetID
              else { break }
              _ = dispatchWorkspaceTabAction(
                ActionRequest(
                  id: "github.select_pull_request_list",
                  payload: [
                    "target_id": .string(targetID),
                    "filter": .string(filter.rawValue),
                    "current_branch": .string(
                      String(
                        store
                          .currentActionGitHubProjection(context: context)?
                          .repository?.selectedList.showsCurrentBranch ?? false)),
                  ]))
            }
          },
          selectFileTreeEntry: { entryID in
            guard isCurrentFilesOwner() else { return }
            runtime?.selectFileTreeEntry(entryID)
          },
          updateFileTreeSearchQuery: { identity, query in
            guard isCurrentFilesOwner() else { return }
            runtime?.updateFileTreePanelSearchQuery(query, expectedIdentity: identity)
          },
          snippets: { runtime?.snippets ?? [] },
          snippetsLoadState: { runtime?.snippetsLoadState ?? .idle },
          sshProfilesSnapshot: {
            (usesLocalPanels ? sshProfileSearchRuntime : forwardedPanels?.profiles)?.snapshot
              ?? .initialLoading
          },
          sshProfilesProjection: {
            (usesLocalPanels ? sshProfileSearchRuntime : forwardedPanels?.profiles)?.panelProjection
          },
          sshProfilesInvalidationState: usesLocalPanels ? sshProfilesInvalidationState
            : forwardedPanels?.profileInvalidation ?? SSHProfilesRuntimeInvalidationState(),
          sshProfilesPanelState: usesLocalPanels ? sshProfilesPanelState
            : forwardedPanels?.profileState ?? SSHProfilesPanelState(),
          dispatchWorkspaceTabAction: { request in
            // Files search rows open previews with "file_preview.open"; they need the same check.
            if ForwardedFilesRuntime.treeActionIDs.contains(request.id)
              || request.id == "file_preview.open", !isCurrentFilesOwner()
            {
              return .unavailable(ForwardedFilesRuntime.unavailable)
            }
            return dispatchWorkspaceTabAction(request)
          },
          dispatchGitBranchAction: dispatchGitBranchAction,
          dispatchGitRemoteSyncAction: dispatchGitRemoteSyncAction,
          dispatchAsyncSnippetAction: dispatchAsyncSnippetAction,
          dispatchSnippetAction: dispatchSnippetAction,
          dispatchSSHAction: dispatchSSHAction,
          dispatchAsyncSSHAction: dispatchAsyncSSHAction,
          authorizeSSHCredentialSave: { request, currentDraft in
            guard usesLocalPanels, isCurrentPanelOwner(), let sshCredentialSaveAuthorizationBridge else {
              return .rejected
            }
            return sshCredentialSaveAuthorizationBridge.begin(
              request: request,
              currentDraft: currentDraft)
          },
          confirmSSHCredentialSave: { snapshot, confirmationID in
            guard usesLocalPanels, isCurrentPanelOwner() else { return nil }
            return sshCredentialSaveAuthorizationBridge?.confirm(
              snapshot: snapshot,
              confirmationID: confirmationID)
          },
          coordinateSSHCredentialSave: { request in
            guard usesLocalPanels, isCurrentPanelOwner(), let sshCredentialRuntime else {
              return SSHProfileEditorCredentialSaveResult(
                coordinationResult: failedSSHCredentialResult(),
                authoritativeProfile: nil)
            }
            do {
              let result = await sshCredentialRuntime.saveWithAuthoritativeProfile(
                try request.coordinationRequest())
              return SSHProfileEditorCredentialSaveResult(
                coordinationResult: result.coordinationResult,
                authoritativeProfile: result.authoritativeProfile)
            } catch {
              return SSHProfileEditorCredentialSaveResult(
                coordinationResult: failedSSHCredentialResult(),
                authoritativeProfile: nil)
            }
          },
          cancelSSHCredentialSaveAuthorization: {
            sshCredentialSaveAuthorizationBridge?.invalidate()
          },
          loadConfiguredSSHCredentials: { profileID in
            guard usesLocalPanels, isCurrentPanelOwner() else { return [:] }
            return try await sshCredentialRuntime?.configuredCredentials(profileID: profileID) ?? [:]
          },
          focusTransitionCoordinator: runtime?.workspaceServices.isLocal != false
            ? runtime?.focusTransitionCoordinator : nil,
          snippetEditIntentState: usesLocalPanels ? snippetEditIntentState : forwardedPanels?.snippetEditor,
          sshProfileActionPresentationState: usesLocalPanels ? sshProfileActionPresentationState : nil,
          sshImportPreviewState: usesLocalPanels ? sshImportPreviewState : SSHImportPreviewState(),
          cancelSSHImport: { sshImportCoordinator?.cancel() },
          confirmSSHImport: { profiles in
            guard usesLocalPanels, isCurrentPanelOwner(), let sshImportCoordinator else {
              return .failure(.confirmationFailed)
            }
            return await sshImportCoordinator.confirm(profiles)
          },
          refreshSnippets: {
            guard isCurrentPanelOwner() else { return }
            if usesLocalPanels { runtime?.refreshSnippets() }
          },
          refreshSSHProfiles: {
            guard isCurrentPanelOwner() else { return }
            if usesLocalPanels { sshProfileSearchRuntime?.refresh() }
            else { forwardedPanels?.refreshProfiles() }
          },
          portsPanelController: (usesLocalPanels ? runtime?.portsPanelController : forwardedPanels?.ports)
            ?? PortsPanelController(allowsListenerURLs: usesLocalPanels),
          makeDiagnosticsControllerForWindow: {
            runtime?.imagePasteActivityPanel(windowID: $0) ?? ActivityDiagnosticsPanelController()
          },
          refreshTitlebarTitleVisibility: windowAppearanceController.refreshTitlebarTitleVisibility,
          onWindowResolved: onWindowResolved
        )
        .claimToolOpens(
          runtime: runtime,
          display: runtime.flatMap { runtime in
            guard runtime.workspaceServices.isLocal || runtime.remoteServers.activeGraph?.servicesAvailable == true
            else { return nil }
            return ToolOpenRuntime.Display(graphID: runtime.activeGraphID, tabID: workspaceTabStripModel().selectedTabID)
          },
          window: { launch.workspaceWindow },
          isCurrent: { [graphID = runtime?.activeGraphID, tabID = workspaceTabStripModel().selectedTabID] in
            guard let runtime, runtime.activeGraphID == graphID,
              runtime.workspaceServices.isLocal || runtime.remoteServers.activeGraph?.servicesAvailable == true
            else { return false }
            return workspaceTabStripModel().selectedTabID == tabID
          })
        .onChange(of: workspaceSwitcherModel()) {
          windowAppearanceController.refreshAppManagedTitlebarAccessory(for: launch.workspaceWindow)
        }
        .onChange(of: workspaceTabStripModel()) {
          windowAppearanceController.refreshAppManagedTitlebarAccessory(for: launch.workspaceWindow)
        }
        .onChange(of: runtime?.activeGraphID) {
          guard let runtime else { return }
          runtime.focusActiveWorkspace(in: launch.workspaceWindow)
          windowAppearanceController.refreshAppManagedTitlebarAccessory(for: launch.workspaceWindow)
        }
        .onChange(of: runtime?.workspaceServicesIdentity) {
          if !usesLocalPanels {
            sshProfilesPanelState.invalidatePresentation()
            sshImportPreviewState.dismiss()
            snippetEditIntentState.clear()
          }
          guard let palette = runtime?.commandPaletteController, palette.isOpen else { return }
          palette.close()
        }
        .onChange(of: forwardedPanels?.snippets.snippets) {
          runtime?.commandPaletteController.refreshResultsIfOpen()
        }
        .onChange(of: forwardedPanels?.profiles.snapshot) {
          runtime?.commandPaletteController.refreshResultsIfOpen()
        }
        .onChange(of: runtime?.commandPaletteController.isOpen) { _, isOpen in
          guard isOpen == false, let runtime, runtime.remoteServers.activeGraph != nil else {
            return
          }
          runtime.focusActiveWorkspace(in: launch.workspaceWindow)
        }
        .environment(\.gitAuthorAvatarProvider, runtime?.workspaceServices.isLocal != false
          ? runtime?.gitAuthorAvatarProvider ?? .unavailable : .unavailable)
      }
    }
    .defaultSize(width: 1200, height: 800)
    .commands {
      CommandGroup(replacing: .appSettings) { settingsMenuButton }
      CommandGroup(after: IbudoCommandMenuDescriptor.primaryViewCommandPlacement) {
        newTabMenuButton
        openBrowserMenuButton
        commandPaletteMenuButton
        uploadFilesMenuButton
        Divider()
        viewMenuCommands
      }
      InspectorCommands()
    }
  }
}
