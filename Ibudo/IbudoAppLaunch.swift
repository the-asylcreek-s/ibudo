import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import SwiftUI

/// Workspace composition starts after the owner has returned its authoritative rows.
@MainActor
@Observable
final class IbudoAppLaunch {
  static private(set) var sshCredentialProductionComposition:
    SSHCredentialProductionCompositionInstallation?
  static private(set) var sshSecretInsertionProductionRuntime: CommandRoutingRuntime?

  @ObservationIgnored weak var workspaceWindow: NSWindow?

  let windowAppearanceController: WindowAppearanceController
  let snippetEditIntentState = SnippetsPanelEditIntentState()
  let sshProfilesPanelState = SSHProfilesPanelState()
  let sshProfileActionPresentationState = SSHProfileActionPresentationState()
  let sshImportPreviewState = SSHImportPreviewState()
  let sshProfilesInvalidationState = SSHProfilesRuntimeInvalidationState()
  let lifecycleRecorder: DiagnosticLifecycleRecorder

  private(set) var sshImportCoordinator: SSHImportCoordinator?
  private(set) var sshProfileSearchRuntime: SSHProfileRuntimeStore?
  private(set) var sshCredentialRuntime: SSHCredentialRuntimeComposition?
  private(set) var sshCredentialSaveAuthorizationBridge:
    SSHCredentialSaveAuthorizationBridge<SSHProfileEditorCredentialSaveRequest>?
  private(set) var runtime: IbudoRuntime?
  private(set) var gitBranchInputModalCoordinator: GitBranchInputModalCoordinator?
  private(set) var workspaceTabActionContextProjection: WorkspaceTabActionContextProjection?

  let isRunningUnderXCTest: Bool
  let localServerStartup: LocalServerStartup?
  private let localServer: LocalServerService
  private let launchStartedAt: Date
  private let diagnosticsRuntime: AppDiagnosticsBootstrap.AppDiagnosticsRuntime
  private let configurationBootstrap: AppDiagnosticsBootstrap.TracedConfigurationBootstrap
  private let localOwner: ManagedSSHServerBootstrap
  private var didResetAtStartup = false

  init(localServer suppliedServer: LocalServerService? = nil) {
    launchStartedAt = Date()
    diagnosticsRuntime = AppDiagnosticsBootstrap.runtime()
    let runtimeTraceRecorder = diagnosticsRuntime.traceRecorder
    ServerServiceTraceComposition.bind(to: runtimeTraceRecorder)
    let lifecycleRecorder = DiagnosticLifecycleRecorder(traceRecorder: runtimeTraceRecorder)
    self.lifecycleRecorder = lifecycleRecorder
    isRunningUnderXCTest = LocalTerminalServer.isRunningUnderXCTest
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
    configurationBootstrap = AppDiagnosticsBootstrap.bootstrapConfigurationWithTrace(
      recorder: lifecycleRecorder,
      runtimeTraceRecorder: runtimeTraceRecorder
    )
    // The startup screen shows before the settings owner exists; it must already use the user's
    // UI font and glass. Mono fonts wait for the owner, which also reads Ghostty's defaults, so the
    // first terminal policy published to the server is not built without them.
    if !isRunningUnderXCTest, let appearance = configurationBootstrap.result?.config.appearance {
      AppAppearanceState.shared.apply(
        opacity: appearance.backgroundOpacity, glass: appearance.backgroundGlass.rawValue)
      BottomBarPreferences.shared.apply(
        floating: appearance.bottomBar == .floating,
        pinnedSidebar: appearance.bottomBarPinnedSidebar,
        fadedOpacity: appearance.bottomBarFadedOpacity)
      PaneTabsPreference.shared.apply(glass: appearance.paneTabs == .glass)
      FontState.shared.apply(
        FontResolver.resolve(
          FontPreferences(
            uiFamily: appearance.uiFont, uiStyle: appearance.uiFontStyle,
            uiSize: appearance.uiFontSize),
          ghostty: nil))
    }
    let localServer = suppliedServer ?? LocalTerminalServer.makeLocalService()
    self.localServer = localServer
    let localOwner = ManagedSSHServerBootstrap(localServer: localServer)
    self.localOwner = localOwner
    localServerStartup =
      isRunningUnderXCTest
      ? nil
      : LocalServerStartup(
        ensureRunning: localServer.ensureRunning,
        restartServer: localServer.restart,
        checkOutdatedServer: localOwner.checkCapabilities)
  }

  private var storageRoot: URL {
    URL(fileURLWithPath: localServer.socketPath).deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  private var hostDatabaseURL: URL {
    storageRoot.appendingPathComponent(DatabasePathResolver.hostDatabaseFileName)
  }

  func loadFixture(appDelegate: AppDelegate) {
    do {
      let clientDatabase = try StorageLaunchBootstrap.openClient(
        beside: hostDatabaseURL, recorder: lifecycleRecorder)
      let activity = ServerActivityWriter(
        service: ServerActivityService(client: localServer.client), onFailure: { _ in })
      try compose(
        rows: SessionRowSnapshot(
          windows: [], workspaceTabs: [], paneTabs: [], layoutSnapshots: [], updatedAt: .now),
        serverSessionPersistence: nil, activityStore: activity, appDelegate: appDelegate,
        clientDatabase: clientDatabase)
    } catch {
      recordLaunchFailure(error)
    }
  }

  func loadWorkspace(appDelegate: AppDelegate) async throws {
    let service = try await localOwner.sessionService()
    let status = try await ServerStorageStatus.read(client: service.client, owner: service.identity)
    // An older running owner can report ready while still using the legacy name.
    guard FileManager.default.fileExists(atPath: hostDatabaseURL.path) else {
      throw ManagedSSHServerBootstrap.SessionMethodsMissing()
    }
    let credentialService = ServerSSHCredentialService(
      client: service.client, owner: service.identity)
    #if DEBUG
      try await SSHSecretInsertionUIEvidenceHarness.prepareStorage(service: credentialService)
    #endif
    // Open client.sqlite off @MainActor while theme resolution and owner policy publish run.
    let hostDBURL = hostDatabaseURL
    let databaseGeneration = status.databaseGeneration
    let recorder = lifecycleRecorder
    let clientDatabaseTask = Task.detached(priority: .userInitiated) {
      try StorageLaunchBootstrap.openClient(
        beside: hostDBURL, hostGeneration: databaseGeneration, recorder: recorder)
    }
    let trace = diagnosticsRuntime.traceRecorder
    let activityStore = ServerActivityWriter(
      service: ServerActivityService(client: service.client, owner: service.identity),
      onFailure: { method in
        trace.startSpan(
          name: "storage.activity_event.write_failed", category: .storage,
          attributes: ["method": .string(method)]
        ).finish(status: .failed)
      })
    do {
      // The theme must be in place before the policy publish (its colour-query appearance)
      // and before the first terminal is composed.
      var themeDiagnostic: String?
      if let configuration = configurationBootstrap.result {
        themeDiagnostic = await AppThemeCoordinator.shared.resolveAndApply(configuration)
      }
      do {
        try await TerminalConfigRuntimeBridge().publishOwnerPolicy(
          configuration: configurationBootstrap.result, to: service)
      } catch {
        lifecycleRecorder.record(.warning("server.terminal_policy.publish_failed"))
      }
      let clientDatabase = try await clientDatabaseTask.value
      StorageLaunchBootstrap.recordOwnerSummary(
        status: status, clientDatabase: clientDatabase, recorder: lifecycleRecorder)
      let viewState = SessionViewStateStore(root: storageRoot, serverID: service.serverID)
      let localServer = self.localServer
      let startingFresh =
        !didResetAtStartup
        && configurationBootstrap.result?.config.session.restoreOnStartup == .empty
      let (loaded, _) = try await LocalTerminalServer.readSession(
        afterCleaningUp: service, on: localServer, startingFresh: startingFresh,
        onReset: {
          // A startup retry should resume cleanup even if the reset receipt already arrived.
          didResetAtStartup = true
          viewState.clearAfterReset()
        })
      let committedRows = loaded.value.snapshot.storageRows
      let sessionPersistence = ServerSessionPersistence(
        service: service, revision: loaded.value.sessionRevision,
        owner: .local(clientDatabase: clientDatabase), viewState: viewState,
        committedRows: committedRows,
        readAfterReset: {
          try await LocalTerminalServer.readSession(afterCleaningUp: service, on: localServer)
            .layout
        })
      sessionPersistence.onLocalFailure = {
        Task { await ImagePasteNotificationService.shared.notifySessionLayoutUnsaved() }
      }
      try compose(
        rows: viewState.load(committedRows),
        serverSessionPersistence: sessionPersistence,
        activityStore: activityStore, appDelegate: appDelegate, clientDatabase: clientDatabase,
        ownerService: service, status: status, loadedLayout: loaded,
        credentialService: credentialService)
      AppThemeCoordinator.shared.followSystemAppearance()
      runtime?.startPaneAlertNotifier()
      runtime?.settingsConfiguration?.setThemeDiagnostic(themeDiagnostic)
      if themeDiagnostic != nil { lifecycleRecorder.record(.warning("theme.pick_unavailable")) }
      let controlSocketPath = runtime?.localControlSocketPath
      if let controlSocketPath {
        do {
          try await TerminalConfigRuntimeBridge().publishOwnerPolicy(
            configuration: configurationBootstrap.result, controlSocketPath: controlSocketPath,
            to: service)
        } catch {
          lifecycleRecorder.record(.warning("server.terminal_policy.publish_failed"))
        }
      }
      if let owner = runtime?.settingsConfiguration {
        // Exit behavior is a restart setting. Publish the same effective value the local router uses.
        let exitPolicy = owner.startup.config.terminal.whenLastPaneExits
        var pendingPublication: Task<Void, Never>?
        // One serialized chain, so a later publication never lands before an earlier one.
        let publish: (ConfigurationBootstrapResult) -> Void = { [lifecycleRecorder] configuration in
          let previous = pendingPublication
          pendingPublication = Task {
            await previous?.value
            do {
              try await TerminalConfigRuntimeBridge().publishOwnerPolicy(
                configuration: configuration, whenLastPaneExits: exitPolicy,
                controlSocketPath: controlSocketPath, to: service)
            } catch {
              lifecycleRecorder.record(.warning("server.terminal_policy.publish_failed"))
            }
          }
        }
        let alsoOnReload = owner.didReload
        owner.didReload = { configuration in
          alsoOnReload?(configuration)
          publish(configuration)
        }
        // A theme change reloads terminals without a configuration reload, so republish here too.
        let alsoOnThemeReload = AppThemeCoordinator.shared.reloadTerminals
        AppThemeCoordinator.shared.reloadTerminals = { [weak owner] in
          alsoOnThemeReload()
          if let owner { publish(owner.current) }
        }
      }
    } catch {
      recordLaunchFailure(error)
      throw error
    }
  }

  private func recordLaunchFailure(_ error: Error) {
    lifecycleRecorder.record(
      .warning("runtime.bootstrap.failed \(LaunchFailureDetail.format(error))"))
  }

  private func compose(
    rows: SessionRowSnapshot, serverSessionPersistence: ServerSessionPersistence?,
    activityStore: any ActivityEventSink, appDelegate: AppDelegate, clientDatabase: AppDatabase,
    ownerService: ServerSessionService? = nil, status: ServerStorageStatus? = nil,
    loadedLayout: ServerServiceResult<ServerSessionService.ReadResult>? = nil,
    credentialService: ServerSSHCredentialService? = nil
  ) throws {
    let localServer = self.localServer
    let configuration = configurationBootstrap.result
    let diagnosticsRuntime = self.diagnosticsRuntime
    let runtimeTraceRecorder = diagnosticsRuntime.traceRecorder
    let lifecycleRecorder = self.lifecycleRecorder
    let windowAppearanceController = self.windowAppearanceController
    let snippetEditIntentState = self.snippetEditIntentState
    let sshProfileActionPresentationState = self.sshProfileActionPresentationState
    let ownerClient = ownerService?.client ?? localServer.client
    let sshService = ServerSSHService(client: ownerClient)
    let snippetsService = ServerSnippetsService(client: ownerClient)
    let sshProfileBackend = ServerSSHProfileActionBackend(service: sshService)
    let sshCredentialService =
      credentialService
      ?? ServerSSHCredentialService(client: localServer.client, owner: nil)
    let sshCredentialKeychainStore = SSHCredentialKeychainStore()
    #if DEBUG
      let runtimeConfiguration = SSHSecretInsertionUIEvidenceHarness.configuration(configuration)
      let terminalRuntimeAdapterFactory: TerminalRuntimeAdapterFactory?
      if let adapter = SSHSecretInsertionUIEvidenceHarness.terminalAdapter() {
        let factory: TerminalRuntimeAdapterFactory = { _, _, _ in adapter }
        terminalRuntimeAdapterFactory = factory
      } else {
        terminalRuntimeAdapterFactory = nil
      }
    #else
      let runtimeConfiguration = configuration
      let terminalRuntimeAdapterFactory: TerminalRuntimeAdapterFactory? = nil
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
    let sshProfileRuntimeViewObservation = SSHProfileRuntimeViewObservation(
      store: sshProfileSearchRuntime,
      invalidationState: sshProfilesInvalidationState
    )
    let sshCredentialRuntime = SSHCredentialRuntimeComposition.live(
      service: sshCredentialService,
      keychainStore: sshCredentialKeychainStore,
      activityEventStore: activityStore,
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
      store: activityStore,
      configurationTraceContext: configurationBootstrap.traceContext,
      runtimeTraceRecorder: runtimeTraceRecorder,
      recorder: lifecycleRecorder
    )
    if let importWarning = TerminalConfigRuntimeBridge().importWarningActivity(
      configuration: configuration)
    {
      _ = ActivityLaunchRecorder.append(
        importWarning, store: activityStore, runtimeTraceRecorder: runtimeTraceRecorder,
        recorder: lifecycleRecorder)
    }
    AppDiagnosticsBootstrap.pruneRuntimeTraceStorage(
      for: configuration,
      using: diagnosticsRuntime.writer
    )
    var workspaceTabActionContextProjection: WorkspaceTabActionContextProjection?
    let observeWorkspaceTabDispatch = makeWorkspaceTabDispatchObserver(
      projectionProvider: { workspaceTabActionContextProjection })
    let observeWorkspaceTabMutation = makeWorkspaceTabStoreMutationObserver(
      projectionProvider: { workspaceTabActionContextProjection }
    )
    let terminalDefaultCWDResolver = TerminalDefaultCWDResolver()
    let defaultTerminalCWD = terminalDefaultCWDResolver.defaultLocalCWD()
    let restorePlan = try AppSessionRestoreBootstrap.plan(
      rows: rows,
      defaultTerminalCWD: defaultTerminalCWD,
      runtimeTraceRecorder: runtimeTraceRecorder,
      activityEventStore: activityStore,
      recorder: lifecycleRecorder
    )
    let windowMetadataCache = SessionWindowMetadataCache()
    let localControlStore = isRunningUnderXCTest ? nil : LocalControlDiscoveryStore()
    GitRuntimeComposition.remoteSyncNotifier = ImagePasteNotificationService.shared
    let initializedRuntime = try RuntimeLaunchBootstrap.runtime(
      localServer: localServer,
      localServerStartup: localServerStartup,
      localBinding: localOwner,
      configuration: runtimeConfiguration,
      database: clientDatabase,
      clientDatabase: clientDatabase,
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
        credentials: sshCredentialService,
        credentialRuntime: sshCredentialRuntime,
        refreshProfiles: { sshProfileSearchRuntime.refresh() }
      ).delete,
      sshCoordinateCredentialDeletion: { profileID, revision, purpose in
        await sshCredentialRuntime.deletePurpose(
          profileID: profileID,
          expectedRevision: revision,
          purpose: purpose)
      },
      readLocalSSHCredentialProfile: sshCredentialService.profile(id:),
      sshCredentialRetrieve: sshCredentialRetrieve,
      sshSecretInsertionDiagnostics:
        AppDiagnosticsBootstrap
        .sshSecretInsertionDiagnosticsSink(writer: diagnosticsRuntime.writer),
      postDispatchObserver: observeWorkspaceTabDispatch,
      workspaceTabMutationObserver: observeWorkspaceTabMutation,
      restorePlan: restorePlan,
      serverSessionPersistence: serverSessionPersistence,
      windowMetadataProvider: {
        SessionPersistenceWindowSnapshotContext(
          metadata: windowMetadataCache.snapshot {
            SessionWindowMetadata(nsWindow: NSApp.mainWindow ?? NSApp.keyWindow)
          }
        )
      },
      recorder: lifecycleRecorder,
      defaultTerminalCWD: defaultTerminalCWD,
      terminalRuntimeAdapterFactory: terminalRuntimeAdapterFactory,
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
      localControlDiscoveryStore: localControlStore,
      localControlEndpointFactory: localControlStore.map { store in
        RuntimeLaunchBootstrap.defaultLocalControlEndpointFactory(
          discoveryStore: store, profileSearchRuntime: sshProfileSearchRuntime,
          remoteServers: { [weak self] in self?.runtime?.remoteServers })
      }
    )
    initializedRuntime.installActivityDiagnostics(
      writer: diagnosticsRuntime.writer, restorePlan: restorePlan,
      ownerService: ownerService, clientDatabase: clientDatabase)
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
        renderDiff: initializedRuntime.diffPaneContentRenderer(),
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
      paneKeyboardOwner: initializedRuntime.paneKeyboardOwner(in:),
      confirmAction: { prompt, _ in
        RuntimeLaunchBootstrap.confirmAction(prompt)
      },
      onSessionLayoutChanged: {
        initializedRuntime.recordObservedSessionLayoutMutation()
      },
      onSessionFocusChanged: {
        initializedRuntime.recordObservedSessionFocusMutation()
      },
      onSessionFocusTransition: { previouslyFocusedPaneID in
        initializedRuntime.recordObservedSessionFocusMutation(
          previouslyFocusedPaneID: previouslyFocusedPaneID)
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
    workspaceTabActionContextProjection?.paneOwnerServerID = ownerService?.serverID
    workspaceTabActionContextProjection?.arrangement = PaneArrangement.owner {
      [weak initializedRuntime] in
      initializedRuntime
    }
    initializedRuntime.remoteServers.localServerID = ownerService?.serverID
    workspaceTabActionContextProjection?.refresh()
    initializedRuntime.installImagePaste(
      refreshSelection: { workspaceTabActionContextProjection?.refresh() },
      setPaneLoading: { target, isLoading in
        guard let tabID = target.workspaceTabID else { return }
        workspaceTabActionContextProjection?.loadedBonsplitSurface(for: tabID)?
          .setPaneContentLoading(target.paneContentID, isLoading: isLoading)
      })
    workspaceTabActionContextProjection?.onSurfaceCreated = { surface, tabID in
      for target in initializedRuntime.imagePasteOwner?.pasteTargets ?? []
      where target.workspaceTabID == tabID {
        surface.setPaneContentLoading(target.paneContentID, isLoading: true)
      }
    }
    runtime = initializedRuntime
    if let ownerService {
      initializedRuntime.terminalMetadataCoordinator.observeNotifications(
        service: ServerActivityService(client: ownerService.client, owner: ownerService.identity),
        ownerID: ownerService.serverID, workspaceStore: initializedRuntime.workspaceStore,
        isDisplayed: { [weak initializedRuntime] in
          guard let initializedRuntime else { return false }
          return initializedRuntime.remoteServers.activeServerID == nil
        })
    }
    let gitBranchInputModalCoordinator = installGitBranchInputModal(
      runtime: initializedRuntime,
      recorder: lifecycleRecorder
    )
    self.gitBranchInputModalCoordinator = gitBranchInputModalCoordinator
    self.sshImportCoordinator = sshImportCoordinator
    self.sshProfileSearchRuntime = sshProfileSearchRuntime
    let remoteServers = initializedRuntime.remoteServers
    if let loadedLayout, let projection = workspaceTabActionContextProjection {
      initializedRuntime.observeLocalSessionLayout(
        loadedLayout, projection: projection, defaultTerminalCWD: defaultTerminalCWD
      ) { [weak self, weak initializedRuntime] in
        guard let initializedRuntime else { return false }
        return self?.runtime === initializedRuntime
      }
    }
    remoteServers.configurationProvider = { [weak initializedRuntime] in
      initializedRuntime?.settingsConfiguration?.current ?? configuration
    }
    remoteServers.filePreviewDownloads = { [weak initializedRuntime] in
      initializedRuntime?.filePreviewDownloads
    }
    remoteServers.configureWorkspaceLoading(
      viewStateRoot: storageRoot,
      configuration: configuration, trace: runtimeTraceRecorder, clientDatabase: clientDatabase,
      installLocalActivityMonitor: { onActivity in
        let monitor = NSEvent.addLocalMonitorForEvents(
          matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { event in
          // Quitting is not local work; the pending restore should survive it.
          let isQuitShortcut =
            event.type == .keyDown
            && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
            && event.charactersIgnoringModifiers == "q"
          if !isQuitShortcut { MainActor.assumeIsolated { onActivity() } }
          return event
        }
        return {
          if let monitor { NSEvent.removeMonitor(monitor) }
        }
      })
    localServerStartup?.didBecomeReady = {
      sshProfileSearchRuntime.refresh()
      remoteServers.startObserving()
    }
    self.sshCredentialRuntime = sshCredentialRuntime
    self.sshCredentialSaveAuthorizationBridge = sshCredentialSaveAuthorizationBridge
    Self.sshCredentialProductionComposition = SSHCredentialProductionCompositionInstallation(
      runtime: sshCredentialRuntime,
      saveAuthorizationBridge: sshCredentialSaveAuthorizationBridge,
      startupRepairTask: sshCredentialStartupRepairTask)
    Self.sshSecretInsertionProductionRuntime = initializedRuntime.commandRoutingRuntime
    let usageRecorder = initializedRuntime.installUsageTracking(
      clientDatabase: clientDatabase, storageRoot: storageRoot, underXCTest: isRunningUnderXCTest)
    var fileSearchCleanupTask: Task<Void, Never>?
    if !isRunningUnderXCTest, let databaseGeneration = status?.databaseGeneration {
      let cleanup = FileSearchSnapshotCleanup(
        database: clientDatabase, startedBefore: launchStartedAt)
      let databaseURL = ClientDatabase.url(beside: hostDatabaseURL)
      fileSearchCleanupTask = Task.detached(priority: .background) {
        await cleanup.run(databaseURL: databaseURL, databaseGeneration: databaseGeneration)
      }
    }
    appDelegate.onApplicationShouldTerminate = {
      let termination = initializedRuntime.applicationWillTerminate(onShutdownCommitted: {
        remoteServers.beginWorkspaceShutdown()
        fileSearchCleanupTask?.cancel()
        serverSessionPersistence?.stopObservingLayout()
      })
      return Task { @MainActor in
        let shouldTerminate = await termination.value
        if shouldTerminate {
          sshProfileRuntimeViewObservation.cancel()
          gitBranchInputModalCoordinator.shutdown()
          await remoteServers.finishWorkspaceSaving()
          await initializedRuntime.uploadPickerCoordinator?.shutdown()
          await initializedRuntime.activityEventStore.drain(within: .seconds(3))
          await Task.detached { usageRecorder?.flush() }.value
          await diagnosticsRuntime.writer?.flush()
        }
        return shouldTerminate
      }
    }
    appDelegate.onMainWindowMetadataChanged = { window in
      windowMetadataCache.recordObservedWindow(window)
      // The window belongs to this Mac whichever workspace it shows, and launch restores it
      // from the local graph's view state.
      initializedRuntime.sessionPersistenceCoordinator?.markViewStateDirty()
    }
    self.workspaceTabActionContextProjection = workspaceTabActionContextProjection
  }
}
