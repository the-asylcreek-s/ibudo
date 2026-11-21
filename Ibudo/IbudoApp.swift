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
import SwiftUI

@main
struct IbudoApp: App {
  @MainActor static private(set) var sshCredentialProductionComposition:
    SSHCredentialProductionCompositionInstallation?
  @MainActor static private(set) var sshSecretInsertionProductionRuntime: CommandRoutingRuntime?
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  private let windowAppearanceController: WindowAppearanceController
  @MainActor private let snippetEditIntentState: SnippetsPanelEditIntentState
  @MainActor private let sshProfilesPanelState: SSHProfilesPanelState
  @MainActor private let sshProfileActionPresentationState: SSHProfileActionPresentationState
  @MainActor private let sshImportPreviewState: SSHImportPreviewState
  @MainActor private let sshImportCoordinator: SSHImportCoordinator?
  @MainActor private let sshProfileSearchRuntime: SSHProfileRuntimeStore?
  @MainActor private let sshProfilesInvalidationState: SSHProfilesRuntimeInvalidationState
  @MainActor private let sshProfileRuntimeViewObservation: SSHProfileRuntimeViewObservation?
  @MainActor let sshCredentialRuntime: SSHCredentialRuntimeComposition?
  @MainActor let sshCredentialSaveAuthorizationBridge:
    SSHCredentialSaveAuthorizationBridge<SSHProfileEditorCredentialSaveRequest>?
  @MainActor let sshCredentialStartupRepairTask: Task<SSHCredentialCoordinationResult, Never>?
  @MainActor let runtime: IbudoRuntime?
  @MainActor let gitBranchInputModalCoordinator: GitBranchInputModalCoordinator?
  @MainActor let lifecycleRecorder: DiagnosticLifecycleRecorder
  @State var workspaceTabActionContextProjection: WorkspaceTabActionContextProjection?

  init() {
    let launchStartedAt = Date()
    let diagnosticsRuntime = AppDiagnosticsBootstrap.runtime()
    let runtimeTraceRecorder = diagnosticsRuntime.traceRecorder
    ServerServiceTraceComposition.bind(to: runtimeTraceRecorder)
    let lifecycleRecorder = DiagnosticLifecycleRecorder(traceRecorder: runtimeTraceRecorder)
    self.lifecycleRecorder = lifecycleRecorder
    let isRunningUnderXCTest = AppDiagnosticsBootstrap.isRunningUnderXCTest(
      environment: ProcessInfo.processInfo.environment)
    let integrationFailures = LocalToolIntegrationApplicationInstaller.install(
      bundleIdentifier: Bundle.main.bundleIdentifier,
      resourceURL: Bundle.main.resourceURL,
      homeDirectoryURL: FileManager.default.homeDirectoryForCurrentUser,
      isRunningUnderTests: isRunningUnderXCTest
    )
    for failure in integrationFailures {
      let channel = failure.channel == .debug ? "debug" : "release"
      lifecycleRecorder.record(
        .warning(
          "tool_integrations.install.failed channel=\(channel) "
            + "integration=\(failure.integration.rawValue) "
            + "diagnostic_code=\(failure.diagnosticCode)"
        ))
    }
    let windowAppearanceController = WindowAppearanceController(
      recorder: lifecycleRecorder
    )
    self.windowAppearanceController = windowAppearanceController
    let snippetEditIntentState = SnippetsPanelEditIntentState()
    self.snippetEditIntentState = snippetEditIntentState
    let sshProfilesPanelState = SSHProfilesPanelState()
    self.sshProfilesPanelState = sshProfilesPanelState
    let sshProfilesInvalidationState = SSHProfilesRuntimeInvalidationState()
    self.sshProfilesInvalidationState = sshProfilesInvalidationState
    let sshProfileActionPresentationState = SSHProfileActionPresentationState()
    self.sshProfileActionPresentationState = sshProfileActionPresentationState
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
    ManagedSSHServerBootstrap.configure(storage: storage, recorder: lifecycleRecorder)
    do {
      let activityStore = ActivityEventStore(database: storage.database)
      let sshService = ServerSSHService(
        client: ServerServiceClient(
          transport: UnixServerServiceTransport(socketPath: LocalTerminalServer.socketPath)))
      let snippetsService = ServerSnippetsService(
        client: ServerServiceClient(
          transport: UnixServerServiceTransport(socketPath: LocalTerminalServer.socketPath)))
      let sshProfileBackend = ServerSSHProfileActionBackend(service: sshService)
      let sshCredentialStore = SSHCredentialStore(database: storage.database)
      let sshCredentialKeychainStore = SSHCredentialKeychainStore()
      #if DEBUG
        try SSHSecretInsertionUIEvidenceHarness.prepareStorage(database: storage.database)
        let runtimeConfiguration = SSHSecretInsertionUIEvidenceHarness.configuration(configuration)
        let sshSecretInsertionEvidenceTerminalAdapter =
          SSHSecretInsertionUIEvidenceHarness.terminalAdapter()
      #else
        let runtimeConfiguration = configuration
      #endif
      let liveSSHCredentialRetrieve: SSHSecretInsertionCoordinator.Retrieval = { credentialID in
        Result { try sshCredentialKeychainStore.retrieve(id: credentialID) }
          .mapError { ($0 as? SSHCredentialKeychainError) ?? .failed }
      }
      #if DEBUG
        let sshCredentialRetrieve = SSHSecretInsertionUIEvidenceHarness.retrieval(
          live: liveSSHCredentialRetrieve)
      #else
        let sshCredentialRetrieve = liveSSHCredentialRetrieve
      #endif
      let sshProfileSearchRuntime = SSHProfileRuntimeStore(
        loadProfiles: { try await sshService.profiles().value })
      LocalServerStartup.shared.didBecomeReady = sshProfileSearchRuntime.refresh
      let sshProfileRuntimeViewObservation = SSHProfileRuntimeViewObservation(
        store: sshProfileSearchRuntime,
        invalidationState: sshProfilesInvalidationState
      )
      let sshCredentialRuntime = SSHCredentialRuntimeComposition.live(
        database: storage.database,
        keychainStore: sshCredentialKeychainStore,
        refreshProfiles: {
          Task { @MainActor in sshProfileSearchRuntime.refresh() }
        },
        diagnostics: AppDiagnosticsBootstrap.sshCredentialDiagnosticsSink(
          runtimeTraceRecorder: runtimeTraceRecorder))
      let sshCredentialSaveAuthorizationBridge =
        SSHCredentialSaveAuthorizationBridge<SSHProfileEditorCredentialSaveRequest>(
          snapshot: \.authorizationSnapshot)
      let sshCredentialStartupRepairTask = Task {
        await sshCredentialRuntime.repairPendingDeletions()
      }
      let sshImportCoordinator = SSHImportCoordinator(
        state: sshImportPreviewState,
        chooseConfig: RuntimeLaunchBootstrap.defaultSSHImportConfigChooser,
        service: sshService,
        recordDiagnostic: { diagnostic in
          RuntimeLaunchBootstrap.recordSSHImportDiagnostic(
            diagnostic, runtimeTraceRecorder: runtimeTraceRecorder,
            activityEventStore: activityStore)
        },
        refreshProfiles: sshProfileSearchRuntime.refresh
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
      try LocalTerminalServer.cleanUpResetSessions(in: SessionStore(database: storage.database))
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
        configuration: runtimeConfiguration,
        database: storage.database,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityStore,
        openSnippetEditor: { snippet in
          snippetEditIntentState.open(snippet)
        },
        openSnippetCreateEditor: {
          snippetEditIntentState.openCreate()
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
        sshImportCoordinator: sshImportCoordinator,
        sshProfileSearchRuntime: sshProfileSearchRuntime,
        sshService: sshService,
        sshProfileBackend: sshProfileBackend,
        sshProfileActionPresentation: { request in
          Task { @MainActor in
            _ = sshProfileActionPresentationState.present(request)
          }
          return .succeeded
        },
        sshCoordinateProfileDeletion: ServerSSHProfileDeletionComposition(
          backend: sshProfileBackend,
          credentials: sshCredentialStore,
          credentialRuntime: sshCredentialRuntime,
          refreshProfiles: { sshProfileSearchRuntime.refresh() }
        ).delete,
        sshCoordinateCredentialDeletion: { profileID, revision, purpose in
          await sshCredentialRuntime.deletePurpose(
            profileID: profileID,
            expectedRevision: revision,
            purpose: purpose)
        },
        sshCredentialReferences: sshCredentialStore.references(profileID:),
        sshCredentialRetrieve: sshCredentialRetrieve,
        sshSecretInsertionDiagnostics:
          AppDiagnosticsBootstrap
          .sshSecretInsertionDiagnosticsSink(writer: diagnosticsRuntime.writer),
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
        terminalRuntimeAdapterFactory: { _, _, _ in
          #if DEBUG
            if let sshSecretInsertionEvidenceTerminalAdapter {
              return sshSecretInsertionEvidenceTerminalAdapter
            }
          #endif
          return LocalTerminalServer.makeTerminalRuntimeAdapter()
        },
        terminalMetadataProjectionInvalidationObserver: {
          workspaceTabActionContextProjection?.refresh()
        },
        workspaceProjectionInvalidationObserver: {
          workspaceTabActionContextProjection?.refresh()
        },
        terminalMetadataVisiblePaneSync: { workspaceTabID, paneContent in
          workspaceTabActionContextProjection?.bonsplitSurface(for: workspaceTabID)?
            .updatePaneContent(paneContent)
        },
        // Closed server terminals outlive the saved layout, so their IDs cannot be reused.
        paneContentIDGenerator: .uuid(),
        snippetsService: snippetsService,
        localControlDiscoveryStore: isRunningUnderXCTest ? nil : LocalControlDiscoveryStore()
      )
      initializedRuntime.installActivityDiagnostics(
        storage: storage, writer: diagnosticsRuntime.writer, restorePlan: restorePlan)
      workspaceTabActionContextProjection = WorkspaceTabActionContextProjection(
        selectedTabStore: { initializedRuntime.selectedWorkspaceTabStore },
        tabStoreForTab: { initializedRuntime.tabStore(containing: $0) },
        paneLayoutLifecycleRecorder: initializedRuntime.workspaceTabLifecycleRecorder
          as? PaneLayoutLifecycleRecording,
        bonsplitSurfaceRegistry: initializedRuntime.bonsplitWorkspaceTabSurfaceRegistry,
        sshProfileDisplayName: {
          initializedRuntime.diffRuntimeCoordinator.sshProfileDisplayName($0)
        },
        paneContentRenderer: initializedRuntime.terminalRuntimeBootstrap.paneContentRenderer(
          renderFilePreview: initializedRuntime.filePreviewPaneContentRenderer {
            workspaceTabActionContextProjection?.composerProjection(for: $0)
          },
          renderBrowser: initializedRuntime.browserPaneContentRenderer(),
          renderChanges: initializedRuntime.diffPaneContentRenderer(),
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
          initializedRuntime.releaseDiffRuntime(for: paneID)
          Task { @MainActor in
            await initializedRuntime.reconcileFilePreviewRuntimes()
            await initializedRuntime.reconcileFileTreeRuntimes()
            initializedRuntime.reconcileBrowserRuntimes()
            initializedRuntime.scheduleDiffRuntimeReconcile()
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
        dispatchAction: makePaneSurfaceActionDispatcher(
          runtime: initializedRuntime,
          tracing: appActionTraceContext(runtime: initializedRuntime, recorder: lifecycleRecorder),
          refresh: { workspaceTabActionContextProjection?.refresh() })
      )
      workspaceTabActionContextProjection?.composerCommentSourceIsAvailable = { comment, tabID in
        initializedRuntime.composerCommentSourceIsAvailable(comment, tabID: tabID)
      }
      workspaceTabActionContextProjection?.refresh()
      initializedRuntime.installImagePaste { workspaceTabActionContextProjection?.refresh() }
      runtime = initializedRuntime
      let gitBranchInputModalCoordinator = installGitBranchInputModal(
        runtime: initializedRuntime,
        recorder: lifecycleRecorder
      )
      self.gitBranchInputModalCoordinator = gitBranchInputModalCoordinator
      self.sshImportCoordinator = sshImportCoordinator
      self.sshProfileSearchRuntime = sshProfileSearchRuntime
      self.sshProfileRuntimeViewObservation = sshProfileRuntimeViewObservation
      self.sshCredentialRuntime = sshCredentialRuntime
      self.sshCredentialSaveAuthorizationBridge = sshCredentialSaveAuthorizationBridge
      self.sshCredentialStartupRepairTask = sshCredentialStartupRepairTask
      Self.sshCredentialProductionComposition = SSHCredentialProductionCompositionInstallation(
        runtime: sshCredentialRuntime,
        saveAuthorizationBridge: sshCredentialSaveAuthorizationBridge,
        startupRepairTask: sshCredentialStartupRepairTask)
      Self.sshSecretInsertionProductionRuntime = initializedRuntime.commandRoutingRuntime
      var fileSearchCleanupTask: Task<Void, Never>?
      if !isRunningUnderXCTest {
        let cleanup = FileSearchSnapshotCleanup(
          database: storage.database, startedBefore: launchStartedAt)
        let databaseURL = storage.databaseURL
        let databaseGeneration = storage.databaseGeneration
        appDelegate.onApplicationDidFinishLaunching = {
          fileSearchCleanupTask = Task.detached(priority: .background) {
            await cleanup.run(databaseURL: databaseURL, databaseGeneration: databaseGeneration)
          }
        }
      }
      appDelegate.onApplicationShouldTerminate = {
        let termination = initializedRuntime.applicationWillTerminate(onShutdownCommitted: {
          fileSearchCleanupTask?.cancel()
        })
        return Task { @MainActor in
          let shouldTerminate = await termination.value
          if shouldTerminate {
            sshProfileRuntimeViewObservation.cancel()
            gitBranchInputModalCoordinator.shutdown()
            await initializedRuntime.uploadPickerCoordinator?.shutdown()
            await diagnosticsRuntime.writer?.flush()
          }
          return shouldTerminate
        }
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
      gitBranchInputModalCoordinator = nil
      sshImportCoordinator = nil
      sshProfileSearchRuntime = nil
      sshProfileRuntimeViewObservation = nil
      sshCredentialRuntime = nil
      sshCredentialSaveAuthorizationBridge = nil
      sshCredentialStartupRepairTask = nil
      Self.sshCredentialProductionComposition = nil
      Self.sshSecretInsertionProductionRuntime = nil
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

          if let result = dispatchCloseActionIfAsync(
            request, context: currentActionContext(), confirmation: confirmation, runtime: runtime,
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
        updateMainWorkspaceTabComposerDraft(
          bodyText, runtime: runtime, refresh: { workspaceTabActionContextProjection?.refresh() })
      }
      let removeAllComposerSourceComments = { (tabID: WorkspaceTabID) in
        removeAllMainWorkspaceTabComposerSourceComments(
          tabID, runtime: runtime, refresh: { workspaceTabActionContextProjection?.refresh() })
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
      let rightSidebarState: @MainActor @Sendable () -> RightSidebarPresentationState = {
        guard let sidebarState = runtime?.selectedWorkspaceTabStore.selectedTab?.sidebarState else {
          return RightSidebarPresentationState()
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
          let result = RuntimeLaunchBootstrap.dispatchWithTrace(
            request,
            context: context,
            runtime: runtime.commandRoutingRuntime,
            source: "ssh_ui",
            confirmation: confirmation,
            tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder)
          )
          observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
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
        let result = try await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
          request,
          context: context,
          runtime: runtime.commandRoutingRuntime,
          source: "ssh_ui",
          confirmation: confirmation,
          tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder)
        )
        observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
        return result
      }
      let onWindowResolved: (NSWindow) -> Void = { window in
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
            runtime.openExternalFiles(urls, fallbackWindow: window)
          }
        }
      }
      LocalServerStartupView {
        MainWindowView(
          commandPaletteController: runtime?.commandPaletteController,
          currentActionContext: currentActionContext,
          sidebarActionContext: {
            runtime?.currentActionContextSnapshot(focusedWindowID: "main-window")
              ?? ActionContextSnapshot()
          },
          imagePastePresentation: runtime?.imagePasteOwner?.presentation,
          leaderKeyIsPending: {
            runtime?.commandRoutingRuntime.leaderRoutingState.isPending(in: $0) ?? false
          },
          composerProjection: composerProjection,
          updateComposerDraft: updateComposerDraft,
          removeComposerSourceComment: { tabID, commentID in
            removeWorkspaceTabComposerSourceComment(
              tabID: tabID, commentID: commentID, runtime: runtime,
              refresh: { workspaceTabActionContextProjection?.refresh() })
          },
          openComposerSourceComment: { tabID, commentID in
            openWorkspaceTabComposerSourceComment(
              tabID: tabID, commentID: commentID, runtime: runtime,
              projection: workspaceTabActionContextProjection)
          },
          removeAllComposerSourceComments: removeAllComposerSourceComments,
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
          gitSidebarDiffProvider: runtime?.gitFocusedRepoRuntimeStore.sidebarDiffProvider
            ?? .unavailable,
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
            case .selectRepository(let repositoryID, let capturedContext):
              Task { await runtime.selectGitRepository(repositoryID, context: capturedContext) }
            case .selectTab(let tab):
              runtime.selectGitPanelTab(tab, context: context)
            case .selectPath(let path):
              _ = runtime.gitFocusedRepoRuntimeStore.selectPanelPath(path, context: context)
            case .setExpandedNodeIDs(let nodeIDs):
              _ = runtime.gitFocusedRepoRuntimeStore.setExpandedPanelNodeIDs(
                nodeIDs,
                context: context
              )
            case .toggleExpandedNodeID(let nodeID, let defaultNodeIDs):
              _ = runtime.gitFocusedRepoRuntimeStore.toggleExpandedPanelNodeID(
                nodeID,
                defaultNodeIDs: defaultNodeIDs,
                context: context
              )
            case .setScrollAnchor(let anchor):
              _ = runtime.gitFocusedRepoRuntimeStore.setPanelScrollAnchor(
                anchor,
                context: context
              )
            case .selectPullRequestFilter(let filter):
              guard
                let targetID = runtime.gitFocusedRepoRuntimeStore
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
                        runtime.gitFocusedRepoRuntimeStore
                          .currentActionGitHubProjection(context: context)?
                          .repository?.selectedList.showsCurrentBranch ?? false)),
                  ]))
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
          sshProfilesSnapshot: { sshProfileSearchRuntime?.snapshot ?? .initialLoading },
          sshProfilesProjection: { sshProfileSearchRuntime?.panelProjection },
          sshProfilesInvalidationState: sshProfilesInvalidationState,
          sshProfilesPanelState: sshProfilesPanelState,
          dispatchWorkspaceTabAction: dispatchWorkspaceTabAction,
          dispatchGitBranchAction: dispatchGitBranchAction,
          dispatchGitRemoteSyncAction: dispatchGitRemoteSyncAction,
          dispatchAsyncSnippetAction: dispatchAsyncSnippetAction,
          dispatchSnippetAction: dispatchSnippetAction,
          dispatchSSHAction: dispatchSSHAction,
          dispatchAsyncSSHAction: dispatchAsyncSSHAction,
          authorizeSSHCredentialSave: { request, currentDraft in
            guard let sshCredentialSaveAuthorizationBridge else { return .rejected }
            return sshCredentialSaveAuthorizationBridge.begin(
              request: request,
              currentDraft: currentDraft)
          },
          confirmSSHCredentialSave: { snapshot, confirmationID in
            sshCredentialSaveAuthorizationBridge?.confirm(
              snapshot: snapshot,
              confirmationID: confirmationID)
          },
          coordinateSSHCredentialSave: { request in
            guard let sshCredentialRuntime else {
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
            try sshCredentialRuntime?.configuredCredentials(profileID: profileID) ?? [:]
          },
          focusTransitionCoordinator: runtime?.focusTransitionCoordinator,
          snippetEditIntentState: snippetEditIntentState,
          sshProfileActionPresentationState: sshProfileActionPresentationState,
          sshImportPreviewState: sshImportPreviewState,
          cancelSSHImport: { sshImportCoordinator?.cancel() },
          confirmSSHImport: { profiles in
            guard let sshImportCoordinator else { return .failure(.confirmationFailed) }
            return await sshImportCoordinator.confirm(profiles)
          },
          refreshSnippets: { runtime?.refreshSnippets() },
          refreshSSHProfiles: { sshProfileSearchRuntime?.refresh() },
          portsPanelController: runtime?.portsPanelController ?? PortsPanelController(),
          makeDiagnosticsControllerForWindow: {
            runtime?.imagePasteActivityPanel(windowID: $0) ?? ActivityDiagnosticsPanelController()
          },
          refreshTitlebarTitleVisibility: windowAppearanceController.refreshTitlebarTitleVisibility,
          onWindowResolved: onWindowResolved
        )
        .environment(\.gitAuthorAvatarProvider, runtime?.gitAuthorAvatarProvider ?? .unavailable)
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
