import AppKit
import GhosttyTerminal
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import SwiftUI

@main
struct IbudoApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  private let windowAppearanceController: WindowAppearanceController
  @MainActor private let snippetEditIntentState: SnippetsPanelEditIntentState
  @MainActor private let sshPickerIntentState: SSHPickerIntentState
  @MainActor private let sshImportPreviewState: SSHImportPreviewState
  @MainActor private let sshImportCoordinator: SSHImportCoordinator?
  @MainActor private let runtime: IbudoRuntime?
  @MainActor private let lifecycleRecorder: DiagnosticLifecycleRecorder
  @State private var workspaceTabActionContextProjection: WorkspaceTabActionContextProjection?

  init() {
    let diagnosticsRuntime = AppDiagnosticsBootstrap.runtime()
    let runtimeTraceRecorder = diagnosticsRuntime.traceRecorder
    let lifecycleRecorder = DiagnosticLifecycleRecorder(traceRecorder: runtimeTraceRecorder)
    self.lifecycleRecorder = lifecycleRecorder
    let windowAppearanceController = WindowAppearanceController(
      recorder: lifecycleRecorder
    )
    self.windowAppearanceController = windowAppearanceController
    let snippetEditIntentState = SnippetsPanelEditIntentState()
    self.snippetEditIntentState = snippetEditIntentState
    let sshPickerIntentState = SSHPickerIntentState()
    self.sshPickerIntentState = sshPickerIntentState
    let sshImportPreviewState = SSHImportPreviewState()
    self.sshImportPreviewState = sshImportPreviewState
    let configurationBootstrap = AppDiagnosticsBootstrap.bootstrapConfigurationWithTrace(
      recorder: lifecycleRecorder,
      runtimeTraceRecorder: runtimeTraceRecorder
    )
    let configuration = configurationBootstrap.result
    let storageBootstrap = AppDiagnosticsBootstrap.bootstrapStorageWithTrace(
      recorder: lifecycleRecorder,
      runtimeTraceRecorder: runtimeTraceRecorder
    )
    let storage = storageBootstrap.result
    do {
      let activityStore = ActivityEventStore(database: storage.database)
      let sshProfileStore = SSHProfileStore(database: storage.database)
      let sshImportCoordinator = SSHImportCoordinator(
        state: sshImportPreviewState,
        chooseConfig: RuntimeLaunchBootstrap.defaultSSHImportConfigChooser,
        loadPreview: OpenSSHConfigImporter().preview(rootURL:),
        confirmProfiles: RuntimeLaunchBootstrap.makeSSHImportConfirmation(store: sshProfileStore),
        recordDiagnostic: { diagnostic in
          RuntimeLaunchBootstrap.recordSSHImportDiagnostic(
            diagnostic, runtimeTraceRecorder: runtimeTraceRecorder,
            activityEventStore: activityStore)
        }
      )
      ActivityLaunchRecorder.recordStartup(
        configuration: configuration,
        storage: storage,
        store: activityStore,
        configurationTraceContext: configurationBootstrap.traceContext,
        storageTraceContext: storageBootstrap.traceContext,
        runtimeTraceRecorder: runtimeTraceRecorder,
        recorder: lifecycleRecorder
      )
      AppDiagnosticsBootstrap.pruneRuntimeTraceStorage(
        for: configuration,
        using: diagnosticsRuntime.writer
      )
      var workspaceTabActionContextProjection: WorkspaceTabActionContextProjection?
      let observeWorkspaceTabDispatch = makeWorkspaceTabDispatchObserver(
        projectionProvider: { workspaceTabActionContextProjection },
        onProjectionRefresh: {
          windowAppearanceController.refreshAppManagedTitlebarAccessory(
            for: NSApp.keyWindow ?? NSApp.mainWindow
          )
        }
      )
      let observeWorkspaceTabMutation = makeWorkspaceTabStoreMutationObserver(
        projectionProvider: { workspaceTabActionContextProjection }
      )
      let terminalDefaultCWDResolver = TerminalDefaultCWDResolver()
      let defaultTerminalCWD = terminalDefaultCWDResolver.defaultLocalCWD()
      let restorePlan = try AppSessionRestoreBootstrap.plan(
        sessionStore: SessionStore(database: storage.database),
        configuration: configuration,
        defaultTerminalCWD: defaultTerminalCWD,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityStore,
        recorder: lifecycleRecorder
      )
      let windowMetadataCache = SessionWindowMetadataCache()
      let initializedRuntime = try RuntimeLaunchBootstrap.runtime(
        configuration: configuration,
        database: storage.database,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityStore,
        openSnippetEditor: { snippet in
          snippetEditIntentState.open(snippet)
        },
        openSnippetCreateEditor: {
          snippetEditIntentState.openCreate()
        },
        openSSHPicker: {
          sshPickerIntentState.open()
        },
        importOpenSSHConfig: { context in
          guard RuntimeLaunchBootstrap.isMainWindowSSHImportContext(context) else {
            return .unavailable(
              ActionUnavailable(
                reason: "SSH import is available from the main window.",
                diagnosticCode: "ssh_import_requires_main_window"))
          }
          return sshImportCoordinator.beginImport()
        },
        postDispatchObserver: observeWorkspaceTabDispatch,
        workspaceTabMutationObserver: observeWorkspaceTabMutation,
        restorePlan: restorePlan,
        windowMetadataProvider: {
          SessionPersistenceWindowSnapshotContext(
            metadata: windowMetadataCache.snapshot {
              SessionWindowMetadata(nsWindow: NSApp.mainWindow ?? NSApp.keyWindow)
            }
          )
        },
        recorder: lifecycleRecorder,
        defaultTerminalCWD: defaultTerminalCWD,
        terminalMetadataProjectionInvalidationObserver: {
          workspaceTabActionContextProjection?.refresh()
        },
        workspaceProjectionInvalidationObserver: {
          workspaceTabActionContextProjection?.refresh()
        },
        terminalMetadataVisiblePaneSync: { workspaceTabID, paneContent in
          workspaceTabActionContextProjection?.bonsplitSurface(for: workspaceTabID)?
            .updatePaneContent(paneContent)
        }
      )
      workspaceTabActionContextProjection = WorkspaceTabActionContextProjection(
        selectedTabStore: { initializedRuntime.selectedWorkspaceTabStore },
        tabStoreForTab: { initializedRuntime.tabStore(containing: $0) },
        paneLayoutLifecycleRecorder: initializedRuntime.workspaceTabLifecycleRecorder
          as? PaneLayoutLifecycleRecording,
        bonsplitSurfaceRegistry: initializedRuntime.bonsplitWorkspaceTabSurfaceRegistry,
        paneContentRenderer: initializedRuntime.terminalRuntimeBootstrap.paneContentRenderer(
          renderFilePreview: initializedRuntime.filePreviewPaneContentRenderer(),
          renderBrowser: initializedRuntime.browserPaneContentRenderer(),
          onObservedFocus: { paneContentID in
            guard let owner = initializedRuntime.paneOwner(for: paneContentID),
              let tabID = owner.workspaceTabID
            else {
              return
            }
            let request = ActionRequest(
              id: "pane.focus",
              payload: [
                "workspace_tab_id": .string(tabID.rawValue),
                "pane_id": .string(paneContentID.rawValue),
              ]
            )
            initializedRuntime.recordCurrentLocalControlFocusObservation()
            let result = initializedRuntime.focusObservedTerminalPane(
              paneContentID,
              focusedWindowID: "main-window"
            )
            observeRuntimePostDispatch(
              runtime: initializedRuntime,
              request: request,
              result: result
            )
            workspaceTabActionContextProjection?.refresh()
          }
        ),
        terminalRuntimeBootstrap: initializedRuntime.terminalRuntimeBootstrap,
        paneKeyboardOwner: initializedRuntime.paneKeyboardOwner(in:),
        confirmAction: { prompt, _ in
          RuntimeLaunchBootstrap.confirmAction(prompt)
        },
        onSessionLayoutChanged: {
          initializedRuntime.recordObservedSessionLayoutMutation(reason: "pane.layout.geometry")
        },
        onSessionFocusChanged: {
          initializedRuntime.recordObservedSessionFocusMutation(reason: "pane.focus")
        },
        onSessionFocusTransition: { previouslyFocusedPaneID in
          initializedRuntime.recordObservedSessionFocusMutation(
            reason: "pane.focus",
            previouslyFocusedPaneID: previouslyFocusedPaneID
          )
        },
        onPaneContentClosed: { paneID in
          initializedRuntime.removeTerminalContextProviders(for: paneID)
          initializedRuntime.releaseBrowserRuntime(for: paneID)
          Task { @MainActor in
            await initializedRuntime.reconcileFilePreviewRuntimes()
            await initializedRuntime.reconcileFileTreeRuntimes()
            initializedRuntime.reconcileBrowserRuntimes()
          }
        },
        selectedWorkspaceContext: {
          initializedRuntime.workspaceStore.selectedWorkspaceActionContext()
        },
        workspaceContextForTabID: { tabID in
          initializedRuntime.workspaceStore.workspaceActionContext(containingTabID: tabID)
        },
        terminalContextProviders: {
          initializedRuntime.terminalContextProviderSnapshot()
        },
        workspaceSwitcherModelProvider: {
          initializedRuntime.workspaceStore.workspaceSwitcherModel()
        },
        dispatchAction: { request, confirmation in
          let context = initializedRuntime.currentActionContext(focusedWindowID: "main-window")
          let result = initializedRuntime.commandRoutingRuntime
            .dispatchSuppressingActionMediatedObservations(request) {
              RuntimeLaunchBootstrap.dispatchWithTrace(
                request,
                context: context,
                runtime: initializedRuntime.commandRoutingRuntime,
                source: "pane_surface",
                confirmation: confirmation,
                tracing: appActionTraceContext(
                  runtime: initializedRuntime, recorder: lifecycleRecorder)
              )
            }
          observeRuntimePostDispatch(
            runtime: initializedRuntime,
            request: request,
            result: result
          )
          workspaceTabActionContextProjection?.refresh()
          return result
        }
      )
      runtime = initializedRuntime
      self.sshImportCoordinator = sshImportCoordinator
      appDelegate.onApplicationWillTerminate = {
        initializedRuntime.applicationWillTerminate()
      }
      appDelegate.onMainWindowMetadataChanged = { window in
        windowMetadataCache.recordObservedWindow(window)
        initializedRuntime.sessionPersistenceCoordinator?
          .scheduleDebouncedWrite(reason: "window.metadata")
      }
      _workspaceTabActionContextProjection = State(
        initialValue: workspaceTabActionContextProjection
      )
    } catch {
      lifecycleRecorder.record(
        .warning(
          "runtime.bootstrap.failed \(LaunchFailureDetail.format(error))"
        ))
      runtime = nil
      sshImportCoordinator = nil
      _workspaceTabActionContextProjection = State(initialValue: nil)
    }
  }

  var body: some Scene {
    WindowGroup {
      let currentActionContext = {
        runtime?.currentActionContext(focusedWindowID: "main-window")
          ?? workspaceTabActionContextProjection?.actionContext(
            focusedWindowID: "main-window"
          )
          ?? ActionContextSnapshot()
      }
      let workspaceTabStripModel: @MainActor @Sendable () -> WorkspaceTabStripModel = {
        workspaceTabActionContextProjection?.model
          ?? runtime?.selectedWorkspaceTabStore.workspaceTabStripModel()
          ?? .placeholder
      }
      let composerProjection: @MainActor @Sendable () -> WorkspaceTabComposerProjection? = {
        workspaceTabActionContextProjection?.selectedComposerProjection
          ?? runtime?.selectedWorkspaceTabStore.selectedTabComposerProjection
      }
      let workspaceSwitcherModel: @MainActor @Sendable () -> WorkspaceSwitcherModel = {
        workspaceTabActionContextProjection?.workspaceSwitcherModel
          ?? runtime?.workspaceStore.workspaceSwitcherModel()
          ?? .placeholder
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
                  context: currentActionContext(),
                  runtime: runtime.commandRoutingRuntime,
                  source: "workspace_switcher",
                  confirmation: confirmation,
                  tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder)
                )
            }
          observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
          return result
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
      let updateComposerDraft: @MainActor @Sendable (String) -> Void = { bodyText in
        guard let runtime else {
          return
        }
        _ = runtime.selectedWorkspaceTabStore.updateComposerDraftBody(
          bodyText,
          for: runtime.selectedWorkspaceTabStore.selectedTabID
        )
        workspaceTabActionContextProjection?.refresh()
      }
      let dispatchComposerAction: @MainActor @Sendable (ActionRequest) -> ActionDispatchResult = {
        request in
        guard let runtime else {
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
        observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
        workspaceTabActionContextProjection?.refresh()
        return result
      }
      let recordComposerFocusTrace:
        @MainActor @Sendable ([String: RuntimeTraceAttributeValue], RuntimeTraceStatus) -> Void = {
          attributes, status in
          guard let runtime else {
            return
          }
          let span = runtime.runtimeTraceRecorder.startSpan(
            name: "focus.transition.composer_responder",
            category: .diagnostics,
            attributes: attributes
          )
          span.finish(status: status)
        }
      let rightSidebarState: @MainActor @Sendable () -> RightSidebarPresentationState = {
        guard let sidebarState = runtime?.selectedWorkspaceTabStore.selectedTab?.sidebarState else {
          return RightSidebarPresentationState()
        }
        return RightSidebarPresentationState(
          activeMode: sidebarState.activeMode,
          isVisible: sidebarState.isVisible
        )
      }
      let dispatchSnippetAction:
        @MainActor @Sendable (
          ActionRequest,
          ActionContextSnapshot,
          ActionDispatchConfirmation
        ) -> ActionDispatchResult = { request, context, confirmation in
          guard let runtime else {
            return .unavailable(
              ActionUnavailable(
                reason: "Snippet runtime is not available.",
                diagnosticCode: "missing_snippet_runtime"
              )
            )
          }
          let result = RuntimeLaunchBootstrap.dispatchWithTrace(
            request,
            context: context,
            runtime: runtime.commandRoutingRuntime,
            source: "snippets_panel",
            confirmation: confirmation,
            tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder)
          )
          observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
          return result
        }
      let dispatchSSHAction:
        @MainActor @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult = {
          request, context in
          guard let runtime else {
            return .unavailable(
              ActionUnavailable(
                reason: "SSH runtime is not available.",
                diagnosticCode: "missing_ssh_runtime"
              )
            )
          }
          let result = RuntimeLaunchBootstrap.dispatchWithTrace(
            request,
            context: context,
            runtime: runtime.commandRoutingRuntime,
            source: "ssh_picker",
            tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder)
          )
          observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
          return result
        }
      let onWindowResolved: (NSWindow) -> Void = { window in
        runtime?.focusTransitionCoordinator.bindMainWindow(window)
        runtime?.terminalRuntimeRegistry.bindMainWindow(window)
        window.title = WindowAppearancePlan.default.title
        windowAppearanceController.apply(
          to: window,
          workspaceSwitcherModel: workspaceSwitcherModel,
          workspaceTabStripModel: workspaceTabStripModel,
          dispatchWorkspaceAction: dispatchWorkspaceAction,
          dispatchWorkspaceTabAction: dispatchWorkspaceTabAction
        )
        appDelegate.observeMainWindow(window)
        let commandPaletteController = runtime?.commandPaletteController
        AppShellRouteContextProvider.isCommandPaletteOpen = {
          commandPaletteController?.isOpen == true
        }
        AppShellRouteContextProvider.currentActionContext = currentActionContext
        AppShellRouteContextProvider.actionContextForWindow = { _ in currentActionContext() }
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
      }

      MainWindowView(
        commandPaletteController: runtime?.commandPaletteController,
        currentActionContext: currentActionContext,
        composerProjection: composerProjection,
        updateComposerDraft: updateComposerDraft,
        dispatchComposerAction: dispatchComposerAction,
        recordComposerFocusTrace: recordComposerFocusTrace,
        currentBonsplitSurface: { _ in
          workspaceTabActionContextProjection?.selectedBonsplitSurface()
        },
        workspaceTabStripModel: workspaceTabStripModel,
        rightSidebarState: rightSidebarState,
        fileTreePanelPresentation: {
          runtime?.fileTreePanelPresentation() ?? .unavailable
        },
        gitPanelState: {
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
        gitPanelTransientState: {
          guard let runtime else {
            return GitPanelTransientState()
          }
          return nativeWorkspaceTabGitPanelTransientState(
            tabID: runtime.workspaceTabStore.selectedTabID,
            runtime: runtime
          )
        },
        updateGitCommitDraft: { draft in
          guard let runtime else {
            return
          }
          _ = runtime.gitFocusedRepoRuntimeStore.updateCommitDraft(
            draft,
            context: currentActionContext()
          )
        },
        updateGitPanelInteraction: { interaction in
          guard let runtime else {
            return
          }
          let context = currentActionContext()
          switch interaction {
          case .selectTab(let tab):
            _ = runtime.gitFocusedRepoRuntimeStore.selectPanelTab(
              tab == .history ? .history : .changes,
              context: context
            )
          case .selectPath(let path):
            _ = runtime.gitFocusedRepoRuntimeStore.selectPanelPath(path, context: context)
          case .setExpandedNodeIDs(let nodeIDs):
            _ = runtime.gitFocusedRepoRuntimeStore.setExpandedPanelNodeIDs(
              nodeIDs,
              context: context
            )
          case .setScrollAnchor(let anchor):
            _ = runtime.gitFocusedRepoRuntimeStore.setPanelScrollAnchor(
              anchor,
              context: context
            )
          }
        },
        selectFileTreeEntry: { entryID in
          runtime?.selectFileTreeEntry(entryID)
        },
        updateFileTreeSearchQuery: { identity, query in
          runtime?.updateFileTreePanelSearchQuery(query, expectedIdentity: identity)
        },
        snippets: { runtime?.snippets ?? [] },
        snippetsLoadState: { runtime?.snippetsLoadState ?? .idle },
        dispatchWorkspaceTabAction: dispatchWorkspaceTabAction,
        dispatchSnippetAction: dispatchSnippetAction,
        dispatchSSHAction: dispatchSSHAction,
        focusTransitionCoordinator: runtime?.focusTransitionCoordinator,
        snippetEditIntentState: snippetEditIntentState,
        sshPickerIntentState: sshPickerIntentState,
        sshImportPreviewState: sshImportPreviewState,
        cancelSSHImport: { sshImportCoordinator?.cancel() },
        confirmSSHImport: { profiles in
          guard let sshImportCoordinator else { return .failure(.confirmationFailed) }
          return await sshImportCoordinator.confirm(profiles)
        },
        refreshSnippets: { runtime?.refreshSnippets() },
        refreshTitlebarTitleVisibility: windowAppearanceController.refreshTitlebarTitleVisibility,
        onWindowResolved: onWindowResolved
      )
    }
    .defaultSize(width: 1200, height: 800)
    .commands {
      CommandGroup(after: IbudoCommandMenuDescriptor.primaryViewCommandPlacement) {
        newTabMenuButton
        openBrowserMenuButton
        commandPaletteMenuButton
        Divider()
        viewMenuCommands
      }
      InspectorCommands()
    }
  }
}

extension IbudoApp {
  static func shouldRefreshViewMenuAvailability(after actionID: ActionID) -> Bool {
    actionID.rawValue.hasPrefix("pane.") || actionID.rawValue.hasPrefix("workspace.")
      || actionID.rawValue.hasPrefix("workspace_tab.")
  }

  struct NativeMenuShortcutDescriptor: Equatable {
    let key: Key
    let modifiers: EventModifiers

    enum Key: Equatable {
      case character(Character)
      case leftArrow
      case rightArrow
      case upArrow
      case downArrow
      case tab
      case returnKey
      case escape
      case delete
      case space

      var keyEquivalent: KeyEquivalent {
        switch self {
        case .character(let key):
          KeyEquivalent(key)
        case .leftArrow:
          .leftArrow
        case .rightArrow:
          .rightArrow
        case .upArrow:
          .upArrow
        case .downArrow:
          .downArrow
        case .tab:
          .tab
        case .returnKey:
          .return
        case .escape:
          .escape
        case .delete:
          .delete
        case .space:
          KeyEquivalent(" ")
        }
      }
    }
  }

  struct KeyboardMenuShortcutEvent {
    let event: NSEvent
    let keyEvent: ShortcutKeyEvent
  }

  static func keyboardMenuShortcutEvent(from event: NSEvent?) -> KeyboardMenuShortcutEvent? {
    guard let event, event.type == .keyDown else {
      return nil
    }

    guard let keyEvent = ShortcutEventAdapter.keyEvent(from: event) else {
      return nil
    }

    return KeyboardMenuShortcutEvent(event: event, keyEvent: keyEvent)
  }

  static func nativeMenuShortcutDescriptor(
    for actionID: ActionID,
    shortcutMap: EffectiveShortcutMap?
  ) -> NativeMenuShortcutDescriptor? {
    guard let shortcut = shortcutMap?.primaryShortcut(for: actionID)?.shortcut else {
      return nil
    }
    return nativeMenuShortcutDescriptor(for: shortcut)
  }

  static func nativeMenuShortcutDescriptor(
    for request: ActionRequest,
    shortcutMap: EffectiveShortcutMap?
  ) -> NativeMenuShortcutDescriptor? {
    guard let shortcut = shortcutMap?.primaryShortcut(for: request)?.shortcut else {
      return nil
    }
    return nativeMenuShortcutDescriptor(for: shortcut)
  }

  static func nativeMenuShortcutDescriptor(for shortcut: Shortcut)
    -> NativeMenuShortcutDescriptor?
  {
    guard let components = Shortcut.components(from: shortcut.normalized) else {
      return nil
    }

    var modifiers: EventModifiers = []
    for modifier in components.modifiers {
      switch modifier {
      case ShortcutModifierName.command:
        modifiers.insert(.command)
      case ShortcutModifierName.control:
        modifiers.insert(.control)
      case ShortcutModifierName.option:
        modifiers.insert(.option)
      case ShortcutModifierName.shift:
        modifiers.insert(.shift)
      default:
        return nil
      }
    }

    guard let key = nativeMenuShortcutKey(for: components.key) else {
      return nil
    }
    return NativeMenuShortcutDescriptor(key: key, modifiers: modifiers)
  }

  @ViewBuilder
  static func applyNativeMenuShortcut<V: View>(
    _ view: V,
    descriptor: NativeMenuShortcutDescriptor?
  ) -> some View {
    if let descriptor {
      view.keyboardShortcut(descriptor.key.keyEquivalent, modifiers: descriptor.modifiers)
    } else {
      view
    }
  }

  @ViewBuilder
  fileprivate var commandPaletteMenuButton: some View {
    let title = Self.menuTitle(
      "Command Palette",
      for: "command_palette.open",
      shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
    )
    let descriptor = Self.nativeMenuShortcutDescriptor(
      for: "command_palette.open",
      shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
    )

    let button = Button(title) {
      dispatchCommandPaletteMenuAction()
    }

    Self.applyNativeMenuShortcut(button, descriptor: descriptor)
  }

  @ViewBuilder
  fileprivate var newTabMenuButton: some View {
    let title = Self.newTabMenuTitle(
      shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
    )
    let descriptor = Self.nativeMenuShortcutDescriptor(
      for: "workspace_tab.create",
      shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
    )
    let button = Button(title) {
      dispatchViewMenuAction("workspace_tab.create")
    }

    Self.applyNativeMenuShortcut(button, descriptor: descriptor)
  }

  @ViewBuilder
  fileprivate var openBrowserMenuButton: some View {
    let title = Self.menuTitle(
      "New Browser Pane",
      for: "browser.open_url",
      shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
    )
    let descriptor = Self.nativeMenuShortcutDescriptor(
      for: "browser.open_url",
      shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
    )
    let button = Button(title) {
      dispatchNewBrowserPaneMenuAction()
    }

    Self.applyNativeMenuShortcut(button, descriptor: descriptor)
      .disabled(runtime == nil)
  }

  fileprivate var viewMenuCommands: some View {
    viewMenuCommands(
      availabilityRevision: workspaceTabActionContextProjection?.viewMenuAvailabilityRevision ?? 0
    )
  }

  @ViewBuilder
  fileprivate func viewMenuCommands(availabilityRevision: Int) -> some View {
    ForEach(
      Array(AppShellViewMenuDescriptor.sections.enumerated()),
      id: \.element.title
    ) { index, section in
      if index > 0 {
        Divider()
      }
      ForEach(section.items) { item in
        viewMenuCommandButton(item, availabilityRevision: availabilityRevision)
      }
    }
  }

  @ViewBuilder
  fileprivate func viewMenuCommandButton(
    _ item: AppShellViewMenuDescriptor.Item,
    availabilityRevision: Int
  ) -> some View {
    let descriptor = Self.nativeMenuShortcutDescriptor(
      for: item.request,
      shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
    )
    let button = Button(
      viewMenuTitle(for: item),
      action: {
        dispatchViewMenuAction(item)
      })
    let buttonWithShortcut = Self.applyNativeMenuShortcut(button, descriptor: descriptor)

    buttonWithShortcut.disabled(
      !isViewMenuActionAvailable(
        item,
        availabilityRevision: availabilityRevision
      )
    )
  }

  fileprivate func dispatchCommandPaletteMenuAction() {
    if CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(NSApp.currentEvent) {
      return
    }
    if dispatchKeyboardMenuShortcutIfPresent() {
      return
    }

    guard let runtime else {
      return
    }
    let context = AppShellRouteContextProvider.currentActionContext()
    let request = ActionRequest(id: "command_palette.open")
    _ = runtime.commandRoutingRuntime.dispatchSuppressingActionMediatedObservations(request) {
      RuntimeLaunchBootstrap.dispatchWithTrace(
        request,
        context: context,
        runtime: runtime.commandRoutingRuntime,
        source: "menu",
        tracing: ActionDispatchTraceContext(
          runtimeTraceRecorder: runtime.runtimeTraceRecorder,
          recorder: lifecycleRecorder,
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
          }
        )
      )
    }
  }

  fileprivate func dispatchKeyboardMenuShortcutIfPresent() -> Bool {
    guard let runtime else {
      return false
    }
    guard let shortcutEvent = Self.keyboardMenuShortcutEvent(from: NSApp.currentEvent) else {
      return false
    }

    let decision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: shortcutEvent.event,
      keyEvent: shortcutEvent.keyEvent,
      runtime: runtime.commandRoutingRuntime,
      routeContext: AppShellRouteContextProvider.routeContext(for: shortcutEvent.event),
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

    return Self.keyboardMenuShortcutSuppressesMenuAction(for: decision)
  }

  static func keyboardMenuShortcutSuppressesMenuAction(
    for decision: ShortcutRouteDecision
  ) -> Bool {
    if case .dispatch = decision {
      return true
    }
    if case .handled(.leader) = decision {
      return true
    }
    return false
  }

  fileprivate func viewMenuTitle(for item: AppShellViewMenuDescriptor.Item) -> String {
    let shortcutMap = runtime?.commandRoutingRuntime.shortcutMap
    return Self.menuTitle(item.title, for: item.request, shortcutMap: shortcutMap)
  }

  fileprivate func dispatchViewMenuAction(_ actionID: ActionID) {
    if CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(NSApp.currentEvent) {
      return
    }
    if dispatchKeyboardMenuShortcutIfPresent() {
      return
    }
    guard let runtime else {
      return
    }
    let context = AppShellRouteContextProvider.currentActionContext()
    let request: ActionRequest
    if actionID == "pane.rename" {
      guard let renameRequest = paneRenameRequest(context: context) else {
        return
      }
      request = renameRequest
    } else {
      request = Self.viewMenuActionRequest(for: actionID, context: context)
    }
    _ = CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(
      request,
      context: context,
      runtime: runtime.commandRoutingRuntime,
      source: "menu",
      tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder),
      confirmAction: { prompt, _, _ in
        RuntimeLaunchBootstrap.confirmAction(prompt)
      },
      postDispatchObserver: runtime.postDispatchObserver
    )
  }

  fileprivate func dispatchNewBrowserPaneMenuAction() {
    if CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(NSApp.currentEvent) {
      return
    }
    if dispatchKeyboardMenuShortcutIfPresent() {
      return
    }
    guard let runtime else {
      return
    }
    let context = AppShellRouteContextProvider.currentActionContext()
    let request = ActionRequest(id: "browser.open_url")
    _ = CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(
      request,
      context: context,
      runtime: runtime.commandRoutingRuntime,
      source: "menu",
      tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder),
      confirmAction: { prompt, _, _ in
        RuntimeLaunchBootstrap.confirmAction(prompt)
      },
      postDispatchObserver: runtime.postDispatchObserver
    )
  }

  fileprivate func dispatchViewMenuAction(_ item: AppShellViewMenuDescriptor.Item) {
    if CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(NSApp.currentEvent) {
      return
    }
    if dispatchKeyboardMenuShortcutIfPresent() {
      return
    }
    guard let runtime else {
      return
    }
    let context = AppShellRouteContextProvider.currentActionContext()
    let request: ActionRequest
    if item.actionID == "pane.rename" {
      guard let renameRequest = paneRenameRequest(context: context) else {
        return
      }
      request = renameRequest
    } else {
      request = Self.viewMenuActionRequest(for: item, context: context)
    }
    _ = CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(
      request,
      context: context,
      runtime: runtime.commandRoutingRuntime,
      source: "menu",
      tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder),
      confirmAction: { prompt, _, _ in
        RuntimeLaunchBootstrap.confirmAction(prompt)
      },
      postDispatchObserver: runtime.postDispatchObserver
    )
  }

  private static func nativeMenuShortcutKey(for key: String) -> NativeMenuShortcutDescriptor.Key? {
    switch ShortcutKeyName.canonicalKey(for: key) {
    case ShortcutKeyName.leftArrow:
      return .leftArrow
    case ShortcutKeyName.rightArrow:
      return .rightArrow
    case ShortcutKeyName.upArrow:
      return .upArrow
    case ShortcutKeyName.downArrow:
      return .downArrow
    case ShortcutKeyName.tab:
      return .tab
    case ShortcutKeyName.returnKey:
      return .returnKey
    case ShortcutKeyName.escape:
      return .escape
    case ShortcutKeyName.backspace, ShortcutKeyName.delete:
      return .delete
    case ShortcutKeyName.space:
      return .space
    case let character where character.count == 1:
      guard let first = character.first else {
        return nil
      }
      return NativeMenuShortcutDescriptor.Key.character(first)
    default:
      return nil
    }
  }

  fileprivate func isViewMenuActionAvailable(
    _ item: AppShellViewMenuDescriptor.Item,
    availabilityRevision: Int
  ) -> Bool {
    _ = availabilityRevision
    guard let runtime else {
      return false
    }
    let context = AppShellRouteContextProvider.currentActionContext()
    let request = Self.viewMenuActionRequest(for: item, context: context)
    return runtime.actionDispatcher.canDispatch(request, context: context)
  }

  static func viewMenuActionRequest(
    for item: AppShellViewMenuDescriptor.Item,
    context: ActionContextSnapshot
  ) -> ActionRequest {
    guard item.payload.isEmpty else {
      return item.request
    }
    return viewMenuActionRequest(for: item.actionID, context: context)
  }

  static func viewMenuActionRequest(
    for actionID: ActionID,
    context: ActionContextSnapshot
  ) -> ActionRequest {
    guard actionID.rawValue.hasPrefix("pane.") else {
      return ActionRequest(id: actionID)
    }

    var payload: [String: ActionPayload] = [:]
    if let tabID = context.workspaceTab?.id {
      payload["workspace_tab_id"] = .string(tabID.rawValue)
    }
    if let paneID = context.selectedOrCurrentPane?.id {
      payload["pane_id"] = .string(paneID.rawValue)
    }
    if actionID == "pane.rename" {
      payload["title"] = .string(context.selectedOrCurrentPane?.title ?? "")
    }
    return ActionRequest(id: actionID, payload: payload)
  }

  fileprivate func paneRenameRequest(context: ActionContextSnapshot) -> ActionRequest? {
    guard let pane = context.selectedOrCurrentPane else {
      return nil
    }
    let alert = NSAlert()
    alert.messageText = "Rename Pane"
    alert.informativeText = "Enter a pane title."
    alert.addButton(withTitle: "Rename")
    alert.addButton(withTitle: "Cancel")
    let field = NSTextField(string: pane.title)
    field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
    alert.accessoryView = field
    guard alert.runModal() == .alertFirstButtonReturn else {
      return nil
    }
    let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else {
      return nil
    }
    var payload: [String: ActionPayload] = [
      "pane_id": .string(pane.id.rawValue),
      "title": .string(title),
    ]
    if let tabID = context.workspaceTab?.id {
      payload["workspace_tab_id"] = .string(tabID.rawValue)
    }
    return ActionRequest(id: "pane.rename", payload: payload)
  }

  static func menuShortcutSuffix(
    for actionID: ActionID,
    shortcutMap: EffectiveShortcutMap?
  ) -> String? {
    guard let shortcutMap else {
      return nil
    }
    guard let binding = shortcutMap.primaryBinding(for: actionID) else {
      return nil
    }
    return ShortcutDisplayLabel.label(for: binding, regularShortcutLabel: Self.displayLabel)
  }

  static func menuShortcutSuffix(
    for request: ActionRequest,
    shortcutMap: EffectiveShortcutMap?
  ) -> String? {
    guard let shortcutMap else {
      return nil
    }
    guard let binding = shortcutMap.primaryBinding(for: request) else {
      return nil
    }
    return ShortcutDisplayLabel.label(for: binding, regularShortcutLabel: Self.displayLabel)
  }

  static func menuTitle(
    _ title: String,
    for actionID: ActionID,
    shortcutMap: EffectiveShortcutMap?
  ) -> String {
    guard nativeMenuShortcutDescriptor(for: actionID, shortcutMap: shortcutMap) == nil else {
      return title
    }
    guard let suffix = menuShortcutSuffix(for: actionID, shortcutMap: shortcutMap) else {
      return title
    }
    return "\(title)\t\(suffix)"
  }

  static func menuTitle(
    _ title: String,
    for request: ActionRequest,
    shortcutMap: EffectiveShortcutMap?
  ) -> String {
    guard nativeMenuShortcutDescriptor(for: request, shortcutMap: shortcutMap) == nil else {
      return title
    }
    guard let suffix = menuShortcutSuffix(for: request, shortcutMap: shortcutMap) else {
      return title
    }
    return "\(title)\t\(suffix)"
  }

  static func newTabMenuTitle(shortcutMap: EffectiveShortcutMap?) -> String {
    menuTitle("New Tab", for: "workspace_tab.create", shortcutMap: shortcutMap)
  }

  static func displayLabel(for shortcut: Shortcut) -> String {
    guard let components = Shortcut.components(from: shortcut.normalized) else {
      return shortcut.normalized
    }

    let rankedModifiers = components.modifiers.enumerated().map { index, modifier in
      (
        index: index,
        modifier: modifier,
        rank: Self.modifierDisplayRank(modifier)
      )
    }.sorted {
      if $0.rank != $1.rank {
        return $0.rank < $1.rank
      }
      return $0.index < $1.index
    }

    let modifiers = rankedModifiers.map(\.modifier).map { modifier in
      switch modifier {
      case ShortcutModifierName.command:
        "⌘"
      case ShortcutModifierName.control:
        "⌃"
      case ShortcutModifierName.option:
        "⌥"
      case ShortcutModifierName.shift:
        "⇧"
      default:
        modifier
      }
    }.joined()

    let key: String
    switch components.key {
    case ShortcutKeyName.leftArrow:
      key = "←"
    case ShortcutKeyName.rightArrow:
      key = "→"
    case ShortcutKeyName.upArrow:
      key = "↑"
    case ShortcutKeyName.downArrow:
      key = "↓"
    case ShortcutKeyName.returnKey:
      key = "↩"
    case ShortcutKeyName.tab:
      key = "⇥"
    default:
      key = components.key.uppercased()
    }

    return modifiers + key
  }

  private static func modifierDisplayRank(_ modifier: String) -> Int {
    switch modifier {
    case ShortcutModifierName.control:
      0
    case ShortcutModifierName.option:
      1
    case ShortcutModifierName.shift:
      2
    case ShortcutModifierName.command:
      3
    default:
      4
    }
  }
}
