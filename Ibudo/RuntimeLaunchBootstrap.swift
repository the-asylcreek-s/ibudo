import AppKit
import Bonsplit
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoDiffRuntime
@_spi(WorkspaceLifecycle) @_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import SwiftUI

typealias ActionPostDispatchObserver = @MainActor (ActionRequest, ActionDispatchResult) -> Void
typealias WorkspaceTabStoreMutationObserver =
  @MainActor (WorkspaceTabStoreMutationNotification) -> Void
typealias LocalFilePreviewChooser = @MainActor @Sendable (URL?) -> LocalFilePreviewChooserResult
typealias LocalFilePreviewRuntimeLoader = FilePreviewRuntimeLoader
typealias LocalFileTreeRuntimeLoader = FileTreeRuntimeLoader
typealias LocalFileWatchStarter = FileWatchRefreshCoordinator.StartWatching
typealias SnippetRuntimeLoader = @Sendable () async throws -> [Snippet]
typealias LocalControlEndpointFactory =
  @MainActor (
    LocalControlRuntimeIdentity, WorkspaceStore, CommandRoutingRuntime, RuntimeTraceRecorder,
    ActionPostDispatchObserver?, @escaping @MainActor () -> TerminalContextProviderStoreSnapshot,
    LocalControlNvimProviderLifecycle, LocalControlTmuxIdentityLifecycle
  ) throws ->
  LocalControlEndpointLifecycle?

enum LocalFilePreviewChooserResult: Equatable {
  case selected(LocalFileLocation)
  case cancelled
  case unavailable(ActionUnavailable)
  case failed(ActionDispatchFailure)
}

@MainActor
extension WorkspaceStore {
  func selectedWorkspaceActionContext() -> WorkspaceActionContext? {
    guard let workspace = selectedWorkspace else {
      return nil
    }
    return WorkspaceActionContext(
      id: workspace.id,
      index: workspace.displayIndex,
      name: workspace.name
    )
  }
}

struct WorkspaceTabStoreMutationNotification {
  let workspaceTabAction: ActionRequest
  let result: ActionDispatchResult
  let persistsSession: Bool
  let removedTerminalPaneIDs: [PaneContentID]

  init(
    workspaceTabAction: ActionRequest,
    result: ActionDispatchResult,
    persistsSession: Bool = true,
    removedTerminalPaneIDs: [PaneContentID] = []
  ) {
    self.workspaceTabAction = workspaceTabAction
    self.result = result
    self.persistsSession = persistsSession
    self.removedTerminalPaneIDs = removedTerminalPaneIDs
  }
}

@MainActor
final class PaneKeyboardFocusState {
  private var owner: (tabID: WorkspaceTabID, paneID: PaneContentID)?

  func claim(paneID: PaneContentID, tabID: WorkspaceTabID) {
    owner = (tabID, paneID)
  }

  func clear() {
    owner = nil
  }

  func paneID(in tabID: WorkspaceTabID) -> PaneContentID? {
    guard owner?.tabID == tabID else {
      return nil
    }
    return owner?.paneID
  }
}

enum WorkspaceDeletionRuntimeResult: Equatable {
  case alreadyClosing
  case closeInProgress
  case deleted(WorkspaceID, selectedWorkspaceID: WorkspaceID)
  case protectedDefault(WorkspaceID)
  case notFound(WorkspaceID)
  case stalePlan(WorkspaceID)
  case requiresConfirmation(ActionConfirmationPrompt)
  case failed(TerminalRuntimeFailure)
}

@MainActor
struct WorkspaceRuntimeAccess {
  let workspaceStore: WorkspaceStore
  let bonsplitSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry
  let terminalContextProviders: @MainActor () -> TerminalContextProviderStoreSnapshot

  var selectedTabStore: WorkspaceTabStore {
    workspaceStore.selectedTabStore
  }

  func tabStore(containing tabID: WorkspaceTabID) -> WorkspaceTabStore? {
    workspaceStore.workspace(containingTabID: tabID)?.tabStore
  }

  func paneOwner(for paneContentID: PaneContentID) -> WorkspaceRuntimeOwner? {
    workspaceStore.workspace(containingPaneContentID: paneContentID)
  }

  func selectedActionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    let workspace = workspaceStore.selectedWorkspaceActionContext()
    return selectedTabStore.actionContext(
      focusedWindowID: focusedWindowID,
      workspace: workspace,
      terminalContextProviders: terminalContextProviders()
    )
  }

  func actionContext(
    tabID: WorkspaceTabID,
    focusedWindowID: String? = nil
  ) -> ActionContextSnapshot? {
    guard
      let workspace = workspaceStore.workspaceActionContext(containingTabID: tabID),
      let tabStore = tabStore(containing: tabID)
    else {
      return nil
    }
    return tabStore.actionContext(
      tabID: tabID,
      focusedWindowID: focusedWindowID,
      workspace: workspace,
      terminalContextProviders: terminalContextProviders()
    )
  }

  func selectedBonsplitSurface() -> BonsplitWorkspaceTabSurface? {
    bonsplitSurfaceRegistry.surface(for: selectedTabStore.selectedTabID)
  }
}

@MainActor
enum RuntimeLaunchBootstrap {
  static func runtime(
    filesServices: FilesRuntimeServices? = nil,
    configuration: ConfigurationBootstrapResult?,
    database: AppDatabase,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    activityEventStore: ActivityEventStore? = nil,
    copyToPasteboard: @escaping @Sendable (String) -> Void = { text in
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    },
    pasteboardCopyResult: @escaping @Sendable (String) -> Bool = { text in
      NSPasteboard.general.clearContents()
      return NSPasteboard.general.setString(text, forType: .string)
    },
    openSnippetEditor: @escaping @MainActor @Sendable (Snippet) -> Void = { _ in },
    openSnippetCreateEditor: @escaping @MainActor @Sendable () -> Void = {},
    importOpenSSHConfig:
      @escaping @MainActor @Sendable (ActionContextSnapshot) ->
      ActionDispatchResult = { _ in
        .unavailable(
          ActionUnavailable(
            reason: "SSH import runtime is not available.",
            diagnosticCode: "missing_ssh_import_runtime"))
      },
    sshProfileSearchRuntime: SSHProfileRuntimeStore? = nil,
    sshProfileActions: SSHProfileActionHandlers? = nil,
    sshService: ServerSSHService? = nil,
    sshProfileBackend: ServerSSHProfileActionBackend? = nil,
    sshCurrentProfileRead: (@Sendable (UUID) async throws -> SSHProfileReadResult?)? = nil,
    sshProfileActionPresentation:
      @escaping @Sendable (SSHProfileActionPresentationRequest) ->
      SSHProfileActionEffectResult = { _ in .unavailable },
    sshLaunchAttemptClock: @escaping @MainActor @Sendable () -> Date = { Date() },
    sshLaunchAttemptScheduler:
      @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { operation in
        DispatchQueue.global(qos: .utility).async(execute: operation)
      },
    sshRecordLaunchAttempt:
      (
        @Sendable (UUID, Date) throws ->
          SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement>
      )? = nil,
    sshLaunchAttemptDiagnosticRecorder:
      (@Sendable (SSHProfileLaunchAttemptDiagnostic) -> Void)? = nil,
    sshCoordinateProfileDeletion:
      (@Sendable (SSHProfileCredentialDeletionTarget) async -> SSHCredentialCoordinationResult)? =
      nil,
    sshCoordinateCredentialDeletion:
      (
        @Sendable (UUID, SSHProfileRevision, SSHCredentialPurpose) async ->
          SSHCredentialCoordinationResult
      )? = nil,
    sshCredentialReferences:
      (@Sendable (UUID) throws -> [SSHCredentialLinkedReference])? = nil,
    sshCredentialRetrieve: SSHSecretInsertionCoordinator.Retrieval? = nil,
    sshSecretInsertionDiagnostics:
      @escaping SSHSecretInsertionDiagnostics.Sink = { _ in },
    shellActions: ShellActionHandlers? = nil,
    postDispatchObserver: ActionPostDispatchObserver? = nil,
    workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver? = nil,
    restorePlan: SessionRestorePlan? = nil,
    windowMetadataProvider: @escaping @MainActor () -> SessionPersistenceWindowSnapshotContext = {
      SessionPersistenceWindowSnapshotContext()
    },
    sessionPersistenceScheduler: SessionPersistenceScheduling =
      SessionPersistenceDispatchScheduler(),
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared,
    usageScores: (@Sendable () throws -> [ActionID: Int])? = nil,
    workspaceTabIDGenerator: WorkspaceTabIDGenerator = .uuid(),
    defaultTerminalCWD: String = TerminalDefaultCWDResolver().defaultLocalCWD(),
    terminalRuntimeAdapterFactory: @escaping TerminalRuntimeAdapterFactory = { _, _, _ in
      LocalTerminalServer.makeTerminalRuntimeAdapter()
    },
    sshRemoteCapabilityRuntimeFactory:
      @escaping @MainActor () -> (any SSHRemoteCapabilityRuntimeManaging)? = {
        Bundle.main.bundleURL.pathExtension == "app"
          ? SSHRemoteCapabilityRuntimeCoordinator(
            bundleRootURL: (Bundle.main.resourceURL ?? Bundle.main.bundleURL)
              .appending(path: "remote-helpers", directoryHint: .isDirectory)
          )
          : nil
      },
    terminalMetadataScheduler: TerminalMetadataScheduling = TerminalMetadataDispatchScheduler(),
    terminalMetadataProjectionInvalidationObserver: (@MainActor () -> Void)? = nil,
    workspaceProjectionInvalidationObserver: (@MainActor () -> Void)? = nil,
    terminalMetadataVisiblePaneSync:
      (@MainActor (WorkspaceTabID, PaneContentRecord) -> Void)? = nil,
    restoreApplicationCoordinatorHook: (@MainActor (SessionPersistenceCoordinator) -> Void)? = nil,
    workspaceIDGenerator: WorkspaceIDGenerator = .uuid(),
    paneContentIDGenerator: PaneContentIDGenerator = .deterministic(prefix: "pane"),
    localFilePreviewChooser: @escaping LocalFilePreviewChooser = defaultLocalFilePreviewChooser,
    localFilePreviewLoader: LocalFilePreviewRuntimeLoader? = nil,
    localFileTreeLoader: LocalFileTreeRuntimeLoader? = nil,
    fileSearchRuntimeSearcher: FileSearchRuntimeCachedSearcher? = nil,
    gitFocusedRepoResolver: GitFocusedRepoRuntimeResolver? = nil,
    gitRepositoryCacheLookup: GitFocusedRepoRuntimeCacheLookup? = nil,
    gitRepositoryRefresh: GitFocusedRepoRuntimeRefresher? = nil,
    gitCoordinatedRepositoryRefresh: GitCoordinatedRepositoryRefresher? = nil,
    gitCapturedDiffAcquisition:
      ChangesPaneRuntimeDependencies.CapturedDiffAcquisition? = nil,
    gitWatchLayoutResolver:
      (@Sendable (GitRepositoryID, GitRequestID) async throws -> GitRepositoryWatchLayout)? = nil,
    gitWatchStarter:
      (@Sendable (GitRepositoryWatchLayout) async -> any GitRepositoryWatchSubscription)? = nil,
    gitStageFile: GitFocusedRepoRuntimeFileMutation? = nil,
    gitUnstageFile: GitFocusedRepoRuntimeFileMutation? = nil,
    gitStageFiles: GitFocusedRepoRuntimeFileBatchMutation? = nil,
    gitUnstageFiles: GitFocusedRepoRuntimeFileBatchMutation? = nil,
    gitStageAll: GitFocusedRepoRuntimeBulkMutation? = nil,
    gitUnstageAll: GitFocusedRepoRuntimeBulkMutation? = nil,
    gitCommit: GitFocusedRepoRuntimeCommitMutation? = nil,
    gitStashMutationService: GitStashMutationService? = nil,
    gitRepositoryMutationService: GitRepositoryMutationService? = nil,
    githubHTTPExecutor: any GitHubHTTPExecuting = GitHubLocalHTTPExecutor(),
    githubWorkflowExecutorFactory: GitHubWorkflowExecutorFactory? = nil,
    githubWorkflowLifecycleTestSeam:
      GitHubProductionWorkflowCoordinator.LifecycleTestSeam = .init(),
    localFileWatchStarter: LocalFileWatchStarter? = nil,
    snippetLoader: SnippetRuntimeLoader? = nil,
    localSnippetStore: SnippetStore? = nil,
    snippetsService: (any ServerSnippetsServing)? = nil,
    fileTreeRevealInFinder: @escaping @MainActor @Sendable (URL) -> Bool = { url in
      NSWorkspace.shared.activateFileViewerSelecting([url])
      return true
    },
    fileTreeOpenExternally: @escaping @MainActor @Sendable (URL) -> Bool = { url in
      NSWorkspace.shared.open(url)
    },
    browserWebViewFactory: any BrowserWebViewFactory = WKBrowserWebViewFactory(),
    browserProfileDataStoreProvider: BrowserProfileDataStoreProvider = .init(),
    browserAddressFocusRegistry: BrowserAddressFieldFocusRegistry =
      BrowserAddressFieldFocusRegistry(),
    browserExternalOpenURL: @escaping @MainActor (URL) -> Bool = { url in
      NSWorkspace.shared.open(url)
    },
    browserRuntimeFocusSuppressionOverride: (@MainActor () -> Bool)? = nil,
    browserFocusRetryScheduler: any BrowserFocusRetryScheduling =
      BrowserFocusDispatchRetryScheduler(),
    diffSessionFactory: (any DiffRendererRuntimeSessionCreating)? = nil,
    diffDocumentProvider: (any DiffDocumentProviding)? = nil,
    diffDocumentProviderFactory: DiffRuntimeCoordinator.DocumentProviderFactory? = nil,
    diffIntentConsumer: any DiffRendererIntentConsuming = DisabledDiffRendererIntentConsumer(),
    nvimRPCClient: any NvimRPCClient = NvimUnixRPCClient(),
    tmuxCommandRunner: any TmuxCommandRunning = TmuxProcessCommandRunner(),
    tmuxNow: @escaping @MainActor @Sendable () -> Date = { Date() },
    tmuxProviderRefreshWait: @escaping @Sendable (DispatchSemaphore, TimeInterval) -> Bool = {
      semaphore, timeout in
      semaphore.wait(timeout: .now() + timeout) == .success
    },
    localPortScanner: (any LocalPortScanning)? = nil,
    localControlEndpointFactory: LocalControlEndpointFactory? = nil
  ) throws -> IbudoRuntime {
    let connectionService = sshService
    let sshService =
      sshService
      ?? ServerSSHService(
        client: ServerServiceClient(
          transport: UnixServerServiceTransport(socketPath: LocalTerminalServer.socketPath)))
    let sshProfileBackend = sshProfileBackend ?? ServerSSHProfileActionBackend(service: sshService)
    let sshCredentialProfileStore = SSHProfileStore(database: database)
    let sshCredentialStore = SSHCredentialStore(database: database)
    let sshCredentialKeychainStore = SSHCredentialKeychainStore()
    let profileSearchRuntime =
      sshProfileSearchRuntime
      ?? SSHProfileRuntimeStore(loadProfiles: { try await sshService.profiles().value })
    let currentProfileRead: @Sendable (UUID) async throws -> SSHProfileReadResult? =
      sshCurrentProfileRead ?? { try await sshService.profile(id: $0) }
    let recordLaunchAttemptDiagnostic =
      sshLaunchAttemptDiagnosticRecorder ?? { diagnostic in
        guard let runtimeTraceRecorder else { return }
        let span = runtimeTraceRecorder.startSpan(
          name: "ssh.profile_launch_attempt",
          category: .action,
          attributes: [
            "operation": .string(diagnostic.operation),
            "result": .string(diagnostic.result),
            "failure.code": .string(diagnostic.failureCode.rawValue),
          ]
        )
        span.finish(status: .failed)
      }
    let refreshProfileAction: @Sendable () -> SSHProfileActionEffectResult = {
      if Thread.isMainThread {
        MainActor.assumeIsolated { profileSearchRuntime.refresh() }
      } else {
        Task { @MainActor in profileSearchRuntime.refresh() }
      }
      return .succeeded
    }
    let inputs = RuntimeLaunchInputs(
      core: RuntimeLaunchInputs.Core(
        configuration: configuration,
        database: database,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityEventStore,
        recorder: recorder,
        usageScores: usageScores,
        localPortScanner: localPortScanner
          ?? ServerPortScanner(
            client: ServerServiceClient(
              transport: UnixServerServiceTransport(socketPath: LocalTerminalServer.socketPath)),
            isLocal: true)
      ),
      presentation: RuntimeLaunchInputs.Presentation(
        copyToPasteboard: copyToPasteboard,
        pasteboardCopyResult: pasteboardCopyResult,
        openSnippetEditor: openSnippetEditor,
        openSnippetCreateEditor: openSnippetCreateEditor,
        importOpenSSHConfig: importOpenSSHConfig,
        shellActions: shellActions,
        postDispatchObserver: postDispatchObserver,
        workspaceTabMutationObserver: workspaceTabMutationObserver,
        workspaceProjectionInvalidationObserver: workspaceProjectionInvalidationObserver
      ),
      persistence: RuntimeLaunchInputs.Persistence(
        restorePlan: restorePlan,
        windowMetadataProvider: windowMetadataProvider,
        sessionPersistenceScheduler: sessionPersistenceScheduler,
        workspaceTabIDGenerator: workspaceTabIDGenerator,
        restoreApplicationCoordinatorHook: restoreApplicationCoordinatorHook,
        workspaceIDGenerator: workspaceIDGenerator,
        paneContentIDGenerator: paneContentIDGenerator
      ),
      terminal: RuntimeLaunchInputs.Terminal(
        defaultCWD: defaultTerminalCWD,
        adapterFactory: terminalRuntimeAdapterFactory,
        sshRemoteCapabilityRuntimeFactory: sshRemoteCapabilityRuntimeFactory,
        metadataScheduler: terminalMetadataScheduler,
        metadataProjectionInvalidationObserver:
          terminalMetadataProjectionInvalidationObserver,
        metadataVisiblePaneSync: terminalMetadataVisiblePaneSync
      ),
      files: RuntimeLaunchInputs.Files(
        services: filesServices ?? .server(FilesRuntimeComposition.serverFiles),
        localPreviewChooser: localFilePreviewChooser,
        localPreviewLoader: localFilePreviewLoader,
        localTreeLoader: localFileTreeLoader,
        searchRuntimeSearcher: fileSearchRuntimeSearcher,
        localWatchStarter: localFileWatchStarter,
        snippetLoader: snippetLoader,
        localSnippetStore: localSnippetStore,
        snippetsService: snippetsService,
        treeRevealInFinder: fileTreeRevealInFinder,
        treeOpenExternally: fileTreeOpenExternally
      ),
      git: RuntimeLaunchInputs.Git(
        configuration, database,
        githubHTTPExecutor: githubHTTPExecutor,
        githubWorkflowExecutorFactory: githubWorkflowExecutorFactory,
        githubWorkflowLifecycleTestSeam: githubWorkflowLifecycleTestSeam,
        focusedRepoResolver: gitFocusedRepoResolver,
        repositoryCacheLookup: gitRepositoryCacheLookup,
        repositoryRefresh: gitRepositoryRefresh,
        coordinatedRepositoryRefresh: gitCoordinatedRepositoryRefresh,
        capturedDiffAcquisition: gitCapturedDiffAcquisition,
        watchLayoutResolver: gitWatchLayoutResolver,
        watchStarter: gitWatchStarter,
        stageFile: gitStageFile,
        unstageFile: gitUnstageFile,
        stageFiles: gitStageFiles,
        unstageFiles: gitUnstageFiles,
        stageAll: gitStageAll, unstageAll: gitUnstageAll,
        commit: gitCommit,
        stashMutationService: gitStashMutationService,
        mutationService: gitRepositoryMutationService
      ),
      browser: RuntimeLaunchInputs.Browser(
        webViewFactory: browserWebViewFactory,
        profileDataStoreProvider: browserProfileDataStoreProvider,
        searchEngine: configuration?.config.browser.defaultSearchEngine ?? .default,
        addressFocusRegistry: browserAddressFocusRegistry,
        pasteboardCopyResult: pasteboardCopyResult,
        externalOpenURL: browserExternalOpenURL,
        runtimeFocusSuppressionOverride: browserRuntimeFocusSuppressionOverride,
        focusRetryScheduler: browserFocusRetryScheduler
      ),
      diff: RuntimeLaunchInputs.Diff(
        sessionFactory: diffSessionFactory,
        documentProviderFactory: diffDocumentProviderFactory
          ?? diffDocumentProvider.map {
            provider -> DiffRuntimeCoordinator.DocumentProviderFactory in
            { @MainActor @Sendable _ in provider }
          },
        intentConsumer: diffIntentConsumer
      ),
      tools: RuntimeLaunchInputs.Tools(
        nvimRPCClient: nvimRPCClient,
        tmuxCommandRunner: tmuxCommandRunner,
        tmuxNow: tmuxNow,
        tmuxProviderRefreshWait: tmuxProviderRefreshWait,
        localControlEndpointFactory: localControlEndpointFactory
          ?? { identity, workspaceStore, runtime, trace, observer, providers, nvim, tmux in
            try defaultLocalControlEndpointFactory(
              identity: identity, workspaceStore: workspaceStore, commandRoutingRuntime: runtime,
              runtimeTraceRecorder: trace, postDispatchObserver: observer,
              terminalContextProviders: providers, nvimLifecycle: nvim, tmuxLifecycle: tmux,
              sshProfilesSnapshot: { profileSearchRuntime.snapshot }
            )
          }
      ),
      ssh: RuntimeLaunchInputs.SSH(
        profileActions: sshProfileActions,
        connectionService: connectionService,
        resumePendingMutation: { try await sshProfileBackend.resumePendingMutation($0) },
        profileSnapshot: { profileSearchRuntime.validProfiles },
        resolveProfileIdentity: { profileID in
          guard case .valid(let profile) = try await currentProfileRead(profileID) else {
            return nil
          }
          return try? SSHPaneLaunchIdentity(profile: profile)
        },
        readProfile: currentProfileRead,
        readLocalCredentialProfile: sshCredentialProfileStore.profile(id:),
        readRecoveryIntent: { try await sshService.recoveryIntent(id: $0) },
        readInvalidDeletionToken: { profileID in
          switch try await sshService.invalidDeletionToken(id: profileID) {
          case .succeeded(let token):
            return .succeeded(
              SSHInvalidProfileDeletionIntent(profileID: profileID, token: token))
          case .missing: return .missing
          case .stale: return .stale
          case .unavailable: return .unavailable
          case .failed(let code): return .failed(code)
          }
        },
        createProfile: { try await sshProfileBackend.profileMutation(.create($0)) },
        updateProfile: { try await sshProfileBackend.profileMutation(.update($0, $1, $2)) },
        recoverProfile: { try await sshProfileBackend.profileMutation(.recover($0, $1, $2)) },
        duplicateProfile: { try await sshProfileBackend.profileMutation(.duplicate($0, $1)) },
        deleteProfile: { try await sshProfileBackend.deletion(.delete($0, $1)) },
        deleteInvalidProfile: { try await sshProfileBackend.deletion(.deleteInvalid($0, $1)) },
        setFavorite: { try await sshProfileBackend.profileMutation(.favorite($0, $1, $2)) },
        coordinateProfileDeletion: sshCoordinateProfileDeletion,
        coordinateCredentialDeletion: sshCoordinateCredentialDeletion,
        presentProfileAction: sshProfileActionPresentation,
        refreshProfileAction: refreshProfileAction,
        refreshProfiles: profileSearchRuntime.refresh,
        observeProfileChanges: { kinds, observer in
          profileSearchRuntime.addObserver(for: kinds, observer)
        },
        publishPaneProjection: profileSearchRuntime.publishPaneProjection,
        launchAttemptClock: sshLaunchAttemptClock,
        launchAttemptScheduler: sshLaunchAttemptScheduler,
        recordLaunchAttempt: sshRecordLaunchAttempt ?? { _, _ in
          .succeeded(SSHProfileMutationAcknowledgement())
        },
        recordLaunchAttemptDiagnostic: recordLaunchAttemptDiagnostic,
        credentialReferences: sshCredentialReferences ?? sshCredentialStore.references(profileID:),
        retrieveCredential: sshCredentialRetrieve ?? { credentialID in
          Result { try sshCredentialKeychainStore.retrieve(id: credentialID) }
            .mapError { ($0 as? SSHCredentialKeychainError) ?? .failed }
        },
        secretInsertionDiagnostics: sshSecretInsertionDiagnostics
      )
    )
    return try RuntimeLaunchComposition.runtime(inputs: inputs)
  }
}

@MainActor
extension RuntimeLaunchBootstrap {
  private static func defaultLocalControlEndpointFactory(
    identity: LocalControlRuntimeIdentity,
    workspaceStore: WorkspaceStore,
    commandRoutingRuntime: CommandRoutingRuntime,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    postDispatchObserver: ActionPostDispatchObserver?,
    terminalContextProviders: @escaping @MainActor () -> TerminalContextProviderStoreSnapshot,
    nvimLifecycle: LocalControlNvimProviderLifecycle,
    tmuxLifecycle: LocalControlTmuxIdentityLifecycle,
    sshProfilesSnapshot: @escaping @MainActor () -> SSHProfilesRuntimeSnapshot
  ) throws -> LocalControlEndpointLifecycle? {
    return try LocalControlEndpointRuntime.start(
      store: LocalControlDiscoveryStore(),
      identity: identity,
      workspaceStore: workspaceStore,
      dispatcher: commandRoutingRuntime.dispatcher,
      runtimeTraceRecorder: runtimeTraceRecorder,
      bundleID: Bundle.main.bundleIdentifier ?? "com.ibudo.app",
      pid: getpid(),
      capabilities: LocalControlActionAllowlist.endpointCapabilityStrings,
      actions: LocalControlActionAllowlist.allowedActionIDs.map(\.rawValue),
      terminalContextProviders: terminalContextProviders,
      nvimLifecycle: nvimLifecycle,
      tmuxLifecycle: tmuxLifecycle,
      contextPreflight: tmuxLifecycle.contextPreflight,
      sshProfilesSnapshot: sshProfilesSnapshot,
      runAction: { request, context, confirmation in
        let result = commandRoutingRuntime.dispatchSuppressingActionMediatedObservations(request) {
          dispatchWithTrace(
            request,
            context: context,
            runtime: commandRoutingRuntime,
            source: "local_control",
            confirmation: confirmation,
            tracing: ActionDispatchTraceContext(runtimeTraceRecorder: runtimeTraceRecorder)
          )
        }
        if !SSHSecretInsertionActionID.contains(request.id) {
          postDispatchObserver?(request, result)
        }
        return result
      },
      runActionAsync: localControlAsyncRunner(
        commandRoutingRuntime: commandRoutingRuntime,
        runtimeTraceRecorder: runtimeTraceRecorder,
        postDispatchObserver: postDispatchObserver)
    )
  }

  static func localControlAsyncRunner(
    commandRoutingRuntime: CommandRoutingRuntime,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    postDispatchObserver: ActionPostDispatchObserver?
  ) -> LocalControlAsyncActionRunner {
    return { request, context, confirmation in
      let result = try await dispatchWithTraceAsync(
        request,
        context: context,
        runtime: commandRoutingRuntime,
        source: "local_control",
        confirmation: confirmation,
        tracing: ActionDispatchTraceContext(runtimeTraceRecorder: runtimeTraceRecorder)
      )
      postDispatchObserver?(request, result)
      return result
    }
  }

  private static func defaultLocalFilePreviewChooser(
    initialDirectory: URL?
  ) -> LocalFilePreviewChooserResult {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.directoryURL = initialDirectory
    guard panel.runModal() == .OK else {
      return .cancelled
    }
    guard let url = panel.url else {
      return .cancelled
    }
    do {
      return .selected(try LocalFileLocation(path: url.path))
    } catch {
      return .failed(
        ActionDispatchFailure(
          message: "Selected file preview location is invalid.",
          diagnostic: ActionDispatchDiagnostic(
            actionID: "file_preview.choose_local_file",
            domain: .fileTree,
            severity: .error,
            recovery: .needsUserAction,
            message: "Selected file preview location is invalid.",
            diagnosticCode: "invalid_file_preview_location"
          )
        ))
    }
  }

  static func defaultSSHImportConfigChooser() -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(".ssh", isDirectory: true)
    panel.nameFieldStringValue = "config"
    guard panel.runModal() == .OK else { return nil }
    return panel.url
  }

  nonisolated static func isMainWindowSSHImportContext(_ context: ActionContextSnapshot) -> Bool {
    guard let focusedWindowID = context.focusedWindowID else { return false }
    return focusedWindowID == "main-window" || Int(focusedWindowID) != nil
  }

  nonisolated static func makeSSHImportConfirmation(store: SSHProfileStore)
    -> SSHImportProfileConfirmation
  {
    { profiles in
      guard !profiles.isEmpty else { return .succeeded(importedCount: 0) }
      let work = Task.detached(priority: nil) {
        try Task.checkCancellation()
        return try store.insertImportedCandidates(profiles)
      }
      do {
        let imported = try await withTaskCancellationHandler {
          try await work.value
        } onCancel: {
          work.cancel()
        }
        return .succeeded(importedCount: imported.count)
      } catch is CancellationError {
        return .cancelled
      } catch {
        return .failure(.confirmationFailed)
      }
    }
  }

  static func recordSSHImportDiagnostic(
    _ diagnostic: SSHImportDiagnostic,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    activityEventStore: ActivityEventStore
  ) {
    let projection = sshImportDiagnosticProjection(diagnostic)
    let span = runtimeTraceRecorder.startSpan(
      name: "ssh.import", category: .action, attributes: projection.traceAttributes)
    span.finish(
      status: diagnostic.result == "failed"
        ? .failed
        : diagnostic.result == "cancelled" ? .cancelled : .succeeded)
    _ = try? activityEventStore.append(
      ActivityEventDraft(
        category: .ssh, eventType: "ssh.import",
        severity: diagnostic.result == "failed" ? .error : .info,
        status: diagnostic.result == "failed"
          ? .failed
          : diagnostic.result == "cancelled" ? .blocked : .succeeded,
        summary: "OpenSSH config import \(diagnostic.result).",
        actionID: "ssh.import_openssh_config",
        diagnosticCode: diagnostic.boundedErrorCode?.rawValue,
        context: ActivityEventContext(
          scopeType: .action, scopeID: "ssh.import_openssh_config"),
        metadata: projection.activityMetadata))
  }

  private static func sshImportDiagnosticProjection(_ diagnostic: SSHImportDiagnostic) -> (
    traceAttributes: [String: RuntimeTraceAttributeValue],
    activityMetadata: [String: ActivityMetadataValue]
  ) {
    let strings: [String: String?] = [
      "operation": diagnostic.operation, "result": diagnostic.result,
      "duration_bucket": diagnostic.durationBucket,
      "bounded_error_code": diagnostic.boundedErrorCode?.rawValue,
    ]
    let counts = [
      "accepted_count": diagnostic.acceptedCount, "warned_count": diagnostic.warnedCount,
      "rejected_count": diagnostic.rejectedCount, "selected_count": diagnostic.selectedCount,
      "source_file_count": diagnostic.sourceFileCount,
    ]
    var trace: [String: RuntimeTraceAttributeValue] = [:]
    var activity: [String: ActivityMetadataValue] = [:]
    for (key, value) in strings {
      trace[key] = value.map(RuntimeTraceAttributeValue.string) ?? .null
      activity[key] = value.map(ActivityMetadataValue.string) ?? .null
    }
    for (key, value) in counts {
      trace[key] = .number(Double(value))
      activity[key] = .number(Double(value))
    }
    return (trace, activity)
  }

  @MainActor
  static func refreshCommandPaletteResultsIfOpen(
    controller: CommandPaletteController?,
    replacementContext: @MainActor (String?) -> ActionContextSnapshot
  ) {
    guard let controller, controller.isOpen else {
      return
    }
    controller.refreshResultsIfOpen(
      replacingContext: replacementContext(controller.openedContext?.focusedWindowID)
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
    tracing: ActionDispatchTraceContext = ActionDispatchTraceContext(),
    perform: (() -> ActionDispatchResult)? = nil
  ) -> ActionDispatchResult {
    let isSecretInsertion = SSHSecretInsertionActionID.contains(request.id)
    let recordsGenericDispatchTrace = !isSecretInsertion && request.id != "composer.send"
    let span =
      recordsGenericDispatchTrace
      ? tracing.runtimeTraceRecorder?.startSpan(
        name: "action.dispatch",
        category: .action,
        attributes: dispatchSpanAttributes(request: request, source: source, context: context)
          .merging(tracing.attributes, uniquingKeysWith: { _, new in new }))
      : nil
    let result =
      perform?()
      ?? runtime.dispatcher.dispatch(request, context: context, confirmation: confirmation)
    let appendFailure =
      recordsGenericDispatchTrace
      ? tracing.appendActivity(result, request, context, span?.context)
      : nil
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
      attributes: completionTraceAttributes(for: result, request: request, context: context)
    )

    return result
  }

  @MainActor
  static func dispatchWithTraceAsync(
    _ request: ActionRequest,
    context: ActionContextSnapshot,
    runtime: CommandRoutingRuntime,
    source: String,
    confirmation: ActionDispatchConfirmation = .none,
    tracing: ActionDispatchTraceContext = ActionDispatchTraceContext()
  ) async throws -> ActionDispatchResult {
    let isSecretInsertion = SSHSecretInsertionActionID.contains(request.id)
    let recordsGenericDispatchTrace = !isSecretInsertion && request.id != "composer.send"
    let span =
      recordsGenericDispatchTrace
      ? tracing.runtimeTraceRecorder?.startSpan(
        name: "action.dispatch",
        category: .action,
        attributes: dispatchSpanAttributes(request: request, source: source, context: context)
          .merging(tracing.attributes, uniquingKeysWith: { _, new in new }))
      : nil

    do {
      let result = try await runtime.dispatcher.dispatchAsync(
        request,
        context: context,
        confirmation: confirmation,
        execute: { operation in
          runtime.dispatchSuppressingActionMediatedObservations(request) {
            operation()
          }
        }
      )
      let appendFailure =
        recordsGenericDispatchTrace
        ? tracing.appendActivity(result, request, context, span?.context)
        : nil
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
        attributes: completionTraceAttributes(for: result, request: request, context: context)
      )
      return result
    } catch is CancellationError {
      span?.cancel()
      throw CancellationError()
    } catch {
      span?.fail(error: error)
      throw error
    }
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

    if let paneID = context.commandDeliveryTargetPane?.id {
      attributes["context.pane_id"] = .string(paneID.rawValue)
    }

    if request.id == "ssh.upload_files" {
      if case .string(let paneID) = request.payload["pane_id"] {
        attributes["target.pane_id"] = .string(paneID)
      }
      if case .string(let profileID) = request.payload["profile_id"] {
        attributes["target.ssh_profile_id"] = .string(profileID)
      }
    }

    let includesRepoPath =
      !ComposerActionReporting.contains(request.id)
      && request.id != "tool.nvim.add_comment"
      && GitHistoryStashTracePrivacy.includesRepositoryPath(for: request.id)
    if let repoPath = context.repo?.root, includesRepoPath,
      context.repo?.repositoryID.endpoint == .local,
      !ActivityLaunchRecorder.isRemoteGit(context, actionID: request.id)
    {
      attributes["context.repo_path"] = .string(boundedContextPath(repoPath))
    }

    if let panelMode = context.activePanelMode {
      attributes["context.panel_mode"] = .string(panelMode.rawValue)
    }

    return attributes
  }

  private static func browserDispatchTraceAttributes(
    request: ActionRequest,
    context: ActionContextSnapshot,
    result: ActionDispatchResult
  ) -> [String: RuntimeTraceAttributeValue] {
    let paneActionIDs: Set<ActionID> = [
      "browser.back", "browser.forward", "browser.reload", "browser.copy_url",
      "browser.focus_webview", "browser.focus_address_bar", "browser.open_externally",
    ]
    guard
      paneActionIDs.contains(request.id) || request.id == "browser.open_url",
      browserTargetWasResolved(request: request, result: result)
    else {
      return [:]
    }

    let target: (WorkspaceTabID, PaneContentID)
    if request.payload["workspace_tab_id"] != nil || request.payload["pane_id"] != nil {
      guard
        case .string(let rawTabID) = request.payload["workspace_tab_id"],
        case .string(let rawPaneID) = request.payload["pane_id"],
        !rawTabID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        !rawPaneID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else {
        return [:]
      }
      target = (
        WorkspaceTabID(rawTabID.trimmingCharacters(in: .whitespacesAndNewlines)),
        PaneContentID(rawPaneID.trimmingCharacters(in: .whitespacesAndNewlines))
      )
    } else {
      guard
        paneActionIDs.contains(request.id),
        let workspaceTabID = context.workspaceTab?.id,
        let pane = context.keyboardOwnerPane,
        pane.kind == .browser
      else {
        return [:]
      }
      target = (workspaceTabID, pane.id)
    }
    return [
      "context.workspace_tab_id": .string(target.0.rawValue),
      "context.pane_id": .string(target.1.rawValue),
      "context.pane_kind": .string(PaneKind.browser.rawValue),
    ]
  }

  private static func browserTargetWasResolved(
    request: ActionRequest,
    result: ActionDispatchResult
  ) -> Bool {
    let diagnosticCode: String?
    switch result {
    case .failed(let failure): diagnosticCode = failure.diagnostic.diagnosticCode
    case .unavailable(let unavailable): diagnosticCode = unavailable.diagnosticCode
    case .succeeded, .requiresConfirmation: diagnosticCode = nil
    }
    guard let diagnosticCode else { return true }
    if diagnosticCode.hasPrefix("browser_target_")
      || diagnosticCode == "invalid_browser_open_url_payload"
      || diagnosticCode == "invalid_browser_pane_action_payload"
    {
      return false
    }
    return request.id != "browser.open_url" || !diagnosticCode.hasPrefix("browser_url_")
  }

  private nonisolated static func boundedContextPath(_ path: String) -> String {
    let value = path.hasPrefix("/") ? URL(fileURLWithPath: path).standardizedFileURL.path : path
    guard value.count > 160 else {
      return value
    }
    return "..." + value.suffix(157)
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

  private static func completionTraceAttributes(
    for result: ActionDispatchResult,
    request: ActionRequest,
    context: ActionContextSnapshot
  ) -> [String: RuntimeTraceAttributeValue] {
    (ComposerActionReporting.contains(request.id)
      ? ComposerActionReporting.resultAttributes(result) : traceAttributes(for: result)).merging(
        browserDispatchTraceAttributes(request: request, context: context, result: result),
        uniquingKeysWith: { _, browserTarget in browserTarget })
  }
}
