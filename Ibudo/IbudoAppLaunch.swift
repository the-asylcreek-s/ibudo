import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import os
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
  private(set) var localServerStartup: LocalServerStartup?
  private let localServer: LocalServerService
  private let diagnosticsRuntime: AppDiagnosticsBootstrap.AppDiagnosticsRuntime
  private let configurationBootstrap: AppDiagnosticsBootstrap.TracedConfigurationBootstrap
  private let localOwner: ManagedSSHServerBootstrap
  private var didResetAtStartup = false
  /// Runs off-MainActor during AppKit startup so socket probe, handshake, storage, and session
  /// read complete before SwiftUI mounts the first window frame.
  private var startupPreflightTask: Task<StartupPreflight, Error>?
  /// Published by `startupPreflightTask` once a warm preflight succeeds so
  /// `applicationWillFinishLaunching` can complete startup synchronously before WindowGroup
  /// creates the first window.
  @ObservationIgnored private let readyWarmPreflight =
    OSAllocatedUnfairLock<StartupPreflight?>(initialState: nil)
  private var consumedPreflightData: PreflightWorkspaceData?
  private var consumedPreloadedTheme: DefaultThemeResolver.PreloadedTheme?
  private var workspacePrepared = false

  private struct PreflightWorkspaceData: Sendable {
    let service: ServerSessionService
    let status: ServerStorageStatus
    let clientDatabase: AppDatabase
    let loaded: ServerServiceResult<ServerSessionService.ReadResult>
    let persistedPolicyData: Data?
  }

  private struct StartupPreflight: Sendable {
    let probedServerID: String?
    let outdated: Bool
    let workspace: PreflightWorkspaceData?
    let preloadedTheme: DefaultThemeResolver.PreloadedTheme?
  }

  init(localServer suppliedServer: LocalServerService? = nil) {
    diagnosticsRuntime = AppDiagnosticsBootstrap.runtime()
    let runtimeTraceRecorder = diagnosticsRuntime.traceRecorder
    ServerServiceTraceComposition.bind(to: runtimeTraceRecorder)
    let lifecycleRecorder = DiagnosticLifecycleRecorder(traceRecorder: runtimeTraceRecorder)
    self.lifecycleRecorder = lifecycleRecorder
    isRunningUnderXCTest = LocalTerminalServer.isRunningUnderXCTest
    if !isRunningUnderXCTest {
      // Only the user's own nvim/tmux config reads the installed copy; the app's terminals load
      // the bundled plugins, so launch does not wait for it.
      let bundleIdentifier = Bundle.main.bundleIdentifier
      let resourceURL = Bundle.main.resourceURL
      let homeDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
      let install = Task.detached(priority: .utility) {
        LocalToolIntegrationApplicationInstaller.install(
          bundleIdentifier: bundleIdentifier, resourceURL: resourceURL,
          homeDirectoryURL: homeDirectoryURL, isRunningUnderTests: false)
      }
      Task {
        for failure in await install.value {
          let channel = failure.channel == .debug ? "debug" : "release"
          lifecycleRecorder.record(
            .warning(
              "tool_integrations.install.failed channel=\(channel) "
                + "integration=\(failure.integration.rawValue) "
                + "diagnostic_code=\(failure.diagnosticCode)"
            ))
        }
      }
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
      PaneTabsPreference.shared.apply(
        glass: appearance.paneTabs == .glass, unfocusedDimming: appearance.unfocusedSplitDimming)
      SidebarPreference.shared.apply(width: appearance.sidebarWidth)
      FontState.shared.apply(
        FontResolver.resolve(
          FontPreferences(
            uiFamily: appearance.uiFont, uiStyle: appearance.uiFontStyle,
            uiSize: appearance.uiFontSize),
          ghostty: nil))
      GitAuthorPhotosPreference.shared.apply(
        showsAuthorPhotos: configurationBootstrap.result?.config.git.showAuthorPhotos ?? true)
    }
    let localServer = suppliedServer ?? LocalTerminalServer.makeLocalService()
    self.localServer = localServer
    let localOwner = ManagedSSHServerBootstrap(localServer: localServer)
    self.localOwner = localOwner
    localServerStartup = nil
    if !isRunningUnderXCTest {
      localServerStartup = LocalServerStartup(
        probeRunning: { [weak self] in
          guard let self else { return false }
          return try await self.consumePreflightProbe()
        },
        ensureRunning: { [weak self] in
          guard let self else { return false }
          return try await self.consumePreflightEnsure()
        },
        restartServer: localServer.restart,
        checkOutdatedServer: localOwner.checkCapabilities)
    }
  }

  func start(appDelegate: AppDelegate) {
    guard !isRunningUnderXCTest else { return }
    appDelegate.onApplicationWillFinishLaunching = { [weak self, weak appDelegate] in
      guard let self, let appDelegate else { return }
      self.tryFinishWarmStartupSynchronously(appDelegate: appDelegate)
    }
    if startupPreflightTask == nil {
      let localServer = self.localServer
      let hostDBURL = self.hostDatabaseURL
      let storageRoot = self.storageRoot
      let recorder = self.lifecycleRecorder
      let initialConfiguration = configurationBootstrap.result
      let pickedThemeID = initialConfiguration?.config.appearance.pickedThemeID
      let themeCatalog = initialConfiguration.map { AppThemeCoordinator.productionCatalog($0) }
      let systemAppearance = SystemAppearanceObserver.readSystemAppearance()
      let readyWarmPreflight = self.readyWarmPreflight
      let startingFresh =
        !didResetAtStartup
        && initialConfiguration?.config.session.restoreOnStartup == .empty
      let markReset: @MainActor @Sendable () -> Void = { [weak self] in
        self?.didResetAtStartup = true
      }
      startupPreflightTask = Task.detached(priority: .userInitiated) {
        let loadWorkspaceAndTheme: (Bool) async -> (
          PreflightWorkspaceData?, DefaultThemeResolver.PreloadedTheme?
        ) = { readPersistedPolicy in
          async let workspace = try? Self.loadPreflightWorkspace(
            localServer: localServer, hostDBURL: hostDBURL, storageRoot: storageRoot,
            recorder: recorder, startingFresh: startingFresh,
            readPersistedPolicy: readPersistedPolicy, onReset: markReset)
          async let preloadedTheme: DefaultThemeResolver.PreloadedTheme? = {
            guard let themeCatalog else { return nil }
            return await DefaultThemeResolver.preload(
              picked: pickedThemeID, catalog: themeCatalog, system: systemAppearance)
          }()
          return await (workspace, preloadedTheme)
        }
        if let serverID = try await localServer.probeRunningServerID() {
          let (resolvedWorkspace, resolvedTheme) = await loadWorkspaceAndTheme(true)
          let result = StartupPreflight(
            probedServerID: serverID, outdated: false, workspace: resolvedWorkspace,
            preloadedTheme: resolvedTheme)
          if resolvedWorkspace != nil {
            readyWarmPreflight.withLock { $0 = result }
          }
          return result
        }
        let outdated = try await localServer.ensureRunning()
        let (workspace, preloadedTheme): (
          PreflightWorkspaceData?, DefaultThemeResolver.PreloadedTheme?
        ) = outdated ? (nil, nil) : await loadWorkspaceAndTheme(false)
        return StartupPreflight(
          probedServerID: nil, outdated: outdated, workspace: workspace,
          preloadedTheme: preloadedTheme)
      }
    }
    localServerStartup?.begin(prepareWorkspace: { [weak self] in
      try await self?.loadWorkspace(appDelegate: appDelegate)
    })
  }

  /// If the background warm preflight already completed before AppKit creates the first window,
  /// finish theme application and workspace composition synchronously so Frame 1 is the workspace.
  private func tryFinishWarmStartupSynchronously(appDelegate: AppDelegate) {
    guard !workspacePrepared, localServerStartup?.phase == .starting else { return }
    guard
      let preflight = readyWarmPreflight.withLock({ state -> StartupPreflight? in
        let value = state
        state = nil
        return value
      }),
      let serverID = preflight.probedServerID,
      let data = preflight.workspace
    else { return }

    startupPreflightTask = nil
    consumedPreflightData = nil
    consumedPreloadedTheme = nil
    localServer.recordReachedServerID(serverID)

    var themeDiagnostic: String?
    if let configuration = configurationBootstrap.result, let preloaded = preflight.preloadedTheme {
      themeDiagnostic = AppThemeCoordinator.shared.applyPreloaded(
        preloaded, for: configuration).diagnostic
    }

    do {
      let pendingPolicy = try assembleWorkspace(
        data: data, themeDiagnostic: themeDiagnostic, appDelegate: appDelegate)
      workspacePrepared = true
      if let pendingPolicy {
        localServerStartup?.completeWarmStart(after: pendingPolicy)
      } else {
        localServerStartup?.completeWarmStartSynchronously()
      }
    } catch {
      recordLaunchFailure(error)
      localServerStartup?.failWarmStartSynchronously(error)
    }
  }

  private nonisolated static func loadPreflightWorkspace(
    localServer: LocalServerService,
    hostDBURL: URL,
    storageRoot: URL,
    recorder: DiagnosticLifecycleRecorder,
    startingFresh: Bool,
    readPersistedPolicy: Bool = false,
    onReset: (@MainActor @Sendable () -> Void)? = nil
  ) async throws -> PreflightWorkspaceData {
    let service = try await ManagedSSHServerBootstrap.verifiedSessionService(
      client: localServer.client)
    guard FileManager.default.fileExists(atPath: hostDBURL.path) else {
      throw ManagedSSHServerBootstrap.SessionMethodsMissing()
    }
    let persistedPolicyURL = URL(fileURLWithPath: localServer.socketPath)
      .deletingLastPathComponent()
      .appendingPathComponent("terminal-policy.json")
    let persistedPolicyData = readPersistedPolicy
      ? TerminalConfigRuntimeBridge.readPersistedPolicy(at: persistedPolicyURL)
      : nil
    async let status = ServerStorageStatus.read(client: service.client, owner: service.identity)
    async let clientDatabase = StorageLaunchBootstrap.openClient(
      beside: hostDBURL, recorder: recorder)
    async let session = LocalTerminalServer.readSession(
      afterCleaningUp: service, on: localServer, startingFresh: startingFresh,
      onReset: { @MainActor in
        onReset?()
        SessionViewStateStore(root: storageRoot, serverID: service.serverID).clearAfterReset()
      })
    let (resolvedStatus, resolvedDB, (loaded, _)) = try await (status, clientDatabase, session)
    return PreflightWorkspaceData(
      service: service, status: resolvedStatus, clientDatabase: resolvedDB,
      loaded: loaded, persistedPolicyData: persistedPolicyData)
  }

  private func consumePreflightProbe() async throws -> Bool {
    guard let task = startupPreflightTask else {
      return try await localServer.probeRunning()
    }
    do {
      let preflight = try await task.value
      // A synchronous warm start on applicationWillFinishLaunching cancels the async startup
      // task without cancelling the detached preflight; do not repopulate consumed state.
      try Task.checkCancellation()
      readyWarmPreflight.withLock { $0 = nil }
      if let serverID = preflight.probedServerID {
        startupPreflightTask = nil
        localServer.recordReachedServerID(serverID)
        consumedPreflightData = preflight.workspace
        consumedPreloadedTheme = preflight.preloadedTheme
        return true
      }
      return false
    } catch {
      readyWarmPreflight.withLock { $0 = nil }
      startupPreflightTask = nil
      consumedPreflightData = nil
      consumedPreloadedTheme = nil
      throw error
    }
  }

  private func consumePreflightEnsure() async throws -> Bool {
    guard let task = startupPreflightTask else {
      return try await localServer.ensureRunning()
    }
    readyWarmPreflight.withLock { $0 = nil }
    startupPreflightTask = nil
    do {
      let preflight = try await task.value
      try Task.checkCancellation()
      consumedPreflightData = preflight.workspace
      consumedPreloadedTheme = preflight.preloadedTheme
      return preflight.outdated
    } catch {
      consumedPreflightData = nil
      consumedPreloadedTheme = nil
      throw error
    }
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
    guard !workspacePrepared else { return }
    let preflight = consumedPreflightData
    consumedPreflightData = nil
    let preloadedTheme = consumedPreloadedTheme
    consumedPreloadedTheme = nil
    let localServer = self.localServer
    let initialConfiguration = configurationBootstrap.result
    let data: PreflightWorkspaceData
    do {
      if let preflight {
        data = preflight
      } else {
        let startingFresh =
          !didResetAtStartup
          && initialConfiguration?.config.session.restoreOnStartup == .empty
        data = try await Self.loadPreflightWorkspace(
          localServer: localServer, hostDBURL: hostDatabaseURL, storageRoot: storageRoot,
          recorder: lifecycleRecorder, startingFresh: startingFresh,
          onReset: { @MainActor [weak self] in
            // A startup retry should resume cleanup even if the reset receipt already arrived.
            self?.didResetAtStartup = true
          })
      }
    } catch {
      recordLaunchFailure(error)
      throw error
    }

    var themeDiagnostic: String?
    if let configuration = initialConfiguration {
      if let preloadedTheme {
        themeDiagnostic = AppThemeCoordinator.shared.applyPreloaded(
          preloadedTheme, for: configuration).diagnostic
      } else {
        themeDiagnostic = await AppThemeCoordinator.shared.resolveAndApply(configuration)?.diagnostic
      }
    }

    do {
      let pendingPolicy = try assembleWorkspace(
        data: data, themeDiagnostic: themeDiagnostic, appDelegate: appDelegate)
      workspacePrepared = true
      // Ensure the final policy (including controlSocketPath) lands before terminal surfaces spawn.
      await pendingPolicy?.value
    } catch {
      recordLaunchFailure(error)
      throw error
    }
  }

  /// Composes the workspace synchronously from pre-loaded data and returns a pending policy
  /// publication task only when `terminal.policy.set` must run before terminals spawn.
  private func assembleWorkspace(
    data: PreflightWorkspaceData,
    themeDiagnostic: String?,
    appDelegate: AppDelegate
  ) throws -> Task<Void, Never>? {
    let localServer = self.localServer
    let initialConfiguration = configurationBootstrap.result
    let service = data.service
    localOwner.adoptOwnerClient(service.client)
    let status = data.status
    let clientDatabase = data.clientDatabase
    let loaded = data.loaded
    let viewState = SessionViewStateStore(root: storageRoot, serverID: service.serverID)
    let credentialService = ServerSSHCredentialService(
      client: service.client, owner: service.identity)
    let trace = diagnosticsRuntime.traceRecorder
    let activityStore = ServerActivityWriter(
      service: ServerActivityService(client: service.client, owner: service.identity),
      onFailure: { method in
        trace.startSpan(
          name: "storage.activity_event.write_failed", category: .storage,
          attributes: ["method": .string(method)]
        ).finish(status: .failed)
      })
    StorageLaunchBootstrap.recordOwnerSummary(
      status: status, clientDatabase: clientDatabase, recorder: lifecycleRecorder)

    var lastPublished: Data?
    let committedRows = loaded.value.snapshot.storageRows
    let sessionPersistence = ServerSessionPersistence(
      service: service, revision: loaded.value.sessionRevision,
      owner: .local, viewState: viewState,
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
    PerfTiming.logLaunch(step: "composed")
    AppThemeCoordinator.shared.followSystemAppearance()
    runtime?.startPaneAlertNotifier()
    runtime?.settingsConfiguration?.setThemeDiagnostic(themeDiagnostic)
    if themeDiagnostic != nil { lifecycleRecorder.record(.warning("theme.pick_unavailable")) }
    let controlSocketPath = runtime?.localControlSocketPath
    var latestConfiguration = initialConfiguration
    var pendingPublication: Task<Void, Never>?
    // One serialized chain, so a later publication never lands before an earlier one.
    let publish: (ConfigurationBootstrapResult?) -> Void = { [lifecycleRecorder] configuration in
      latestConfiguration = configuration
      let previous = pendingPublication
      pendingPublication = Task {
        await previous?.value
        do {
          lastPublished = try await TerminalConfigRuntimeBridge().publishOwnerPolicy(
            configuration: configuration,
            controlSocketPath: controlSocketPath,
            unlessEqualTo: lastPublished,
            to: service)
        } catch {
          lifecycleRecorder.record(.warning("server.terminal_policy.publish_failed"))
        }
      }
    }
    let bridge = TerminalConfigRuntimeBridge()
    if let persisted = data.persistedPolicyData,
      let initialPolicy = try? bridge.ownerPolicy(
        configuration: latestConfiguration, controlSocketPath: controlSocketPath),
      let encoded = try? TerminalConfigRuntimeBridge.encode(initialPolicy),
      encoded == persisted
    {
      lastPublished = encoded
    } else {
      publish(latestConfiguration)
    }
    localServerStartup?.didRestart.append {
      publish(latestConfiguration)
    }
    if let owner = runtime?.settingsConfiguration {
      let alsoOnReload = owner.didReload
      owner.didReload = { configuration in
        alsoOnReload?(configuration)
        publish(configuration)
      }
    }
    if let owner = runtime?.settingsConfiguration { startConfigurationWatch(owner) }
    return pendingPublication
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
    let liveSSHCredentialRetrieve: SSHSecretInsertionCoordinator.Retrieval = { credentialID in
      Result { try sshCredentialKeychainStore.retrieve(id: credentialID) }
        .mapError { ($0 as? SSHCredentialKeychainError) ?? .failed }
    }
    let sshCredentialRetrieve = liveSSHCredentialRetrieve
    let sshProfileSearchRuntime = SSHProfileRuntimeStore(service: sshService)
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
    GitRuntimeComposition.notices = .shared
    let initializedRuntime = try RuntimeLaunchBootstrap.runtime(
      localServer: localServer,
      localServerStartup: localServerStartup,
      localBinding: localOwner,
      configuration: configuration,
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
            SessionWindowMetadata(nsWindow: NSApp.mainWindow ?? NSApp.keyWindowExceptPopup)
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
    workspaceTabActionContextProjection?.openInPopup = { [weak initializedRuntime] in
      initializedRuntime?.panePopup.open($0)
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
            && initializedRuntime.floatingPane.paneID == nil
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
    appDelegate.onApplicationShouldTerminate = {
      let termination = initializedRuntime.applicationWillTerminate(onShutdownCommitted: {
        remoteServers.beginWorkspaceShutdown()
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
