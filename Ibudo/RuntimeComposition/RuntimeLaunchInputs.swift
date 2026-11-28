import Dispatch
import Foundation
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoDiffRuntime
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime

typealias GitCoordinatedRepositoryRefresher =
  @Sendable (GitCoalescedRefreshRequest, GitRepositoryStore) async
  -> GitRepositoryRefreshOutcome?
typealias GitHubWorkflowExecutorFactory =
  @MainActor (IbudoRuntime, GitHubProductionWorkflowCoordinator) -> any GitHubWorkflowExecuting

struct RuntimeLaunchInputs {
  let core: Core
  let presentation: Presentation
  let persistence: Persistence
  let terminal: Terminal
  let files: Files
  let git: Git
  let browser: Browser
  let diff: Diff
  let tools: Tools
  let ssh: SSH

  struct Core {
    let localServer: LocalServerService
    let localServerStartup: LocalServerStartup?
    let localBinding: ManagedSSHServerBootstrap?
    let configuration: ConfigurationBootstrapResult?
    let database: AppDatabase
    let clientDatabase: AppDatabase
    let runtimeTraceRecorder: RuntimeTraceRecorder?
    let activityEventStore: (any ActivityEventSink)?
    let recorder: AppLifecycleRecording
    let usageScores: (@Sendable () throws -> [ActionID: Int])?
    let localPortScanner: any LocalPortScanning
  }

  struct Presentation {
    let copyToPasteboard: @Sendable (String) -> Void
    let pasteboardCopyResult: @Sendable (String) -> Bool
    let openSnippetEditor: @MainActor @Sendable (Snippet) -> Void
    let openSnippetCreateEditor: @MainActor @Sendable () -> Void
    let importOpenSSHConfig: @MainActor @Sendable (ActionContextSnapshot) -> ActionDispatchResult
    var sshImportCoordinator: SSHImportCoordinator? = nil
    let confirmPaletteAction: @MainActor (ActionConfirmationPrompt) -> Bool
    let shellActions: ShellActionHandlers?
    let postDispatchObserver: ActionPostDispatchObserver?
    let workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver?
    let workspaceProjectionInvalidationObserver: (@MainActor () -> Void)?
  }

  struct Persistence {
    let restorePlan: SessionRestorePlan?
    let serverSessionPersistence: ServerSessionPersistence?
    let windowMetadataProvider: @MainActor () -> SessionPersistenceWindowSnapshotContext
    let sessionPersistenceScheduler: SessionPersistenceScheduling
    let workspaceTabIDGenerator: WorkspaceTabIDGenerator
    let restoreApplicationCoordinatorHook: (@MainActor (SessionPersistenceCoordinator) -> Void)?
    let workspaceIDGenerator: WorkspaceIDGenerator
    let paneContentIDGenerator: PaneContentIDGenerator
  }

  struct Terminal {
    let defaultCWD: String
    let adapterFactory: TerminalRuntimeAdapterFactory?
    let sshRemoteCapabilityRuntimeFactory:
      @MainActor () -> (any SSHRemoteCapabilityRuntimeManaging)?
    let metadataScheduler: TerminalMetadataScheduling
    let metadataProjectionInvalidationObserver: (@MainActor () -> Void)?
    let metadataVisiblePaneSync: (@MainActor (WorkspaceTabID, PaneContentRecord) -> Void)?
  }

  struct Files {
    let services: FilesRuntimeServices
    let localPreviewChooser: LocalFilePreviewChooser
    let localPreviewLoader: LocalFilePreviewRuntimeLoader?
    let localTreeLoader: LocalFileTreeRuntimeLoader?
    let searchRuntimeSearcher: FileSearchRuntimeCachedSearcher?
    let localWatchStarter: LocalFileWatchStarter?
    let snippetLoader: SnippetRuntimeLoader?
    let localSnippetStore: SnippetStore?
    let snippetsService: (any ServerSnippetsServing)?
    let treeRevealInFinder: @MainActor @Sendable (URL) -> Bool
    let treeOpenExternally: @MainActor @Sendable (URL) -> Bool
  }

  struct Git {
    let githubPersistence: GitHubPersistenceAdapter
    let githubHTTPExecutor: any GitHubHTTPExecuting
    let githubWorkflowExecutorFactory: GitHubWorkflowExecutorFactory?
    let githubWorkflowLifecycleTestSeam: GitHubProductionWorkflowCoordinator.LifecycleTestSeam
    let focusedRepoResolver: GitFocusedRepoRuntimeResolver?
    let repositoryCacheLookup: GitFocusedRepoRuntimeCacheLookup?
    let repositoryRefresh: GitFocusedRepoRuntimeRefresher?
    let coordinatedRepositoryRefresh: GitCoordinatedRepositoryRefresher?
    let capturedDiffAcquisition: ChangesPaneRuntimeDependencies.CapturedDiffAcquisition?
    let watchLayoutResolver:
      (@Sendable (GitRepositoryID, GitRequestID) async throws -> GitRepositoryWatchLayout)?
    let watchStarter:
      (@Sendable (GitRepositoryWatchLayout) async -> any GitRepositoryWatchSubscription)?
    let stageFile: GitFocusedRepoRuntimeFileMutation?
    let unstageFile: GitFocusedRepoRuntimeFileMutation?
    let stageFiles: GitFocusedRepoRuntimeFileBatchMutation?
    let unstageFiles: GitFocusedRepoRuntimeFileBatchMutation?
    let stageAll: GitFocusedRepoRuntimeBulkMutation?
    let unstageAll: GitFocusedRepoRuntimeBulkMutation?
    let commit: GitFocusedRepoRuntimeCommitMutation?
    let stashMutationService: GitStashMutationService?
    let mutationService: GitRepositoryMutationService?

    init(
      _ configuration: ConfigurationBootstrapResult?, _ database: AppDatabase,
      installationID: String?,
      githubHTTPExecutor: any GitHubHTTPExecuting = GitHubLocalHTTPExecutor(),
      githubWorkflowExecutorFactory: GitHubWorkflowExecutorFactory? = nil,
      githubWorkflowLifecycleTestSeam:
        GitHubProductionWorkflowCoordinator.LifecycleTestSeam = .init(),
      focusedRepoResolver: GitFocusedRepoRuntimeResolver?,
      repositoryCacheLookup: GitFocusedRepoRuntimeCacheLookup?,
      repositoryRefresh: GitFocusedRepoRuntimeRefresher?,
      coordinatedRepositoryRefresh: GitCoordinatedRepositoryRefresher? = nil,
      capturedDiffAcquisition: ChangesPaneRuntimeDependencies.CapturedDiffAcquisition? = nil,
      watchLayoutResolver:
        (@Sendable (GitRepositoryID, GitRequestID) async throws -> GitRepositoryWatchLayout)? = nil,
      watchStarter:
        (@Sendable (GitRepositoryWatchLayout) async -> any GitRepositoryWatchSubscription)? = nil,
      stageFile: GitFocusedRepoRuntimeFileMutation?,
      unstageFile: GitFocusedRepoRuntimeFileMutation?,
      stageFiles: GitFocusedRepoRuntimeFileBatchMutation?,
      unstageFiles: GitFocusedRepoRuntimeFileBatchMutation?,
      stageAll: GitFocusedRepoRuntimeBulkMutation?,
      unstageAll: GitFocusedRepoRuntimeBulkMutation?,
      commit: GitFocusedRepoRuntimeCommitMutation?,
      stashMutationService: GitStashMutationService? = nil,
      mutationService: GitRepositoryMutationService? = nil
    ) {
      self.githubPersistence = GitHubRuntimePersistenceComposition.make(
        configuration, database, installationID: installationID)
      self.githubHTTPExecutor = githubHTTPExecutor
      self.githubWorkflowExecutorFactory = githubWorkflowExecutorFactory
      self.githubWorkflowLifecycleTestSeam = githubWorkflowLifecycleTestSeam
      self.focusedRepoResolver = focusedRepoResolver
      self.repositoryCacheLookup = repositoryCacheLookup
      self.repositoryRefresh = repositoryRefresh
      self.coordinatedRepositoryRefresh = coordinatedRepositoryRefresh
      self.capturedDiffAcquisition = capturedDiffAcquisition
      self.watchLayoutResolver = watchLayoutResolver
      self.watchStarter = watchStarter
      self.stageFile = stageFile
      self.unstageFile = unstageFile
      self.stageFiles = stageFiles
      self.unstageFiles = unstageFiles
      self.stageAll = stageAll
      self.unstageAll = unstageAll
      self.commit = commit
      self.stashMutationService = stashMutationService
      self.mutationService = mutationService
    }
  }

  struct Browser {
    let webViewFactory: any BrowserWebViewFactory
    let profileDataStoreProvider: BrowserProfileDataStoreProvider
    let searchEngine: BrowserSearchEngine
    let addressFocusRegistry: BrowserAddressFieldFocusRegistry
    let pasteboardCopyResult: @Sendable (String) -> Bool
    let externalOpenURL: @MainActor (URL) -> Bool
    let runtimeFocusSuppressionOverride: (@MainActor () -> Bool)?
    let focusRetryScheduler: any BrowserFocusRetryScheduling
  }

  struct Diff {
    let sessionFactory: (any DiffRendererRuntimeSessionCreating)?
    let documentProviderFactory: DiffRuntimeCoordinator.DocumentProviderFactory?
    let intentConsumer: any DiffRendererIntentConsuming
  }

  struct Tools {
    let nvimRPCClient: any NvimRPCClient
    let tmuxCommandRunner: any TmuxCommandRunning
    let tmuxNow: @MainActor @Sendable () -> Date
    let tmuxProviderRefreshWait: @Sendable (DispatchSemaphore, TimeInterval) -> Bool
    let localControlEndpointFactory: LocalControlEndpointFactory
  }

  struct SSH {
    let profileActions: SSHProfileActionHandlers?
    let connectionService: ServerSSHService?
    let resumePendingMutation:
      @Sendable (SSHProfileMutationRequest) async throws -> ServerSSHProfileMutationResult?
    let profileSnapshot: @MainActor () -> [SSHProfile]
    let resolveProfileIdentity: @Sendable (UUID) async throws -> SSHPaneLaunchIdentity?
    let readProfile: @Sendable (UUID) async throws -> SSHProfileReadResult?
    let readLocalCredentialProfile: @Sendable (UUID) async throws -> SSHProfileReadResult?
    let readRecoveryIntent: @Sendable (UUID) async throws -> SSHProfileRecoveryReadOutcome
    let readInvalidDeletionToken:
      @Sendable (UUID) async throws -> SSHProfileMutationOutcome<SSHInvalidProfileDeletionIntent>
    let createProfile:
      @Sendable (SSHProfileEditableDraft) async throws -> SSHProfileMutationOutcome<SSHProfile>
    let updateProfile:
      @Sendable (UUID, SSHProfileRevision, SSHProfileEditableDraft) async throws ->
        SSHProfileMutationOutcome<SSHProfile>
    let recoverProfile:
      @Sendable (UUID, SSHProfileRecoveryToken, SSHProfileEditableDraft) async throws ->
        SSHProfileMutationOutcome<SSHProfile>
    let duplicateProfile:
      @Sendable (UUID, SSHProfileRevision) async throws -> SSHProfileMutationOutcome<SSHProfile>
    let deleteProfile:
      @Sendable (UUID, SSHProfileRevision) async throws ->
        SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement>
    let deleteInvalidProfile:
      @Sendable (UUID, SSHInvalidProfileDeletionToken) async throws ->
        SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement>
    let setFavorite:
      @Sendable (UUID, SSHProfileRevision, Bool) async throws -> SSHProfileMutationOutcome<
        SSHProfile
      >
    let coordinateProfileDeletion:
      (@Sendable (SSHProfileCredentialDeletionTarget) async -> SSHCredentialCoordinationResult)?
    let coordinateCredentialDeletion:
      (
        @Sendable (UUID, SSHProfileRevision, SSHCredentialPurpose) async ->
          SSHCredentialCoordinationResult
      )?
    let presentProfileAction:
      @Sendable (SSHProfileActionPresentationRequest) -> SSHProfileActionEffectResult
    let refreshProfileAction: @Sendable () -> SSHProfileActionEffectResult
    let refreshProfiles: @MainActor () -> Void
    let observeProfileChanges:
      @MainActor (
        Set<SSHProfileRuntimePublicationKind>,
        @escaping @MainActor () -> Void
      ) -> SSHProfileRuntimeObservation
    let publishPaneProjection: @MainActor ([SSHProfilePaneProjectionInput]) -> Void
    let launchAttemptClock: @MainActor @Sendable () -> Date
    let launchAttemptScheduler: @Sendable (@escaping @Sendable () -> Void) -> Void
    let recordLaunchAttempt:
      @Sendable (UUID, Date) throws ->
        SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement>
    let recordLaunchAttemptDiagnostic: @Sendable (SSHProfileLaunchAttemptDiagnostic) -> Void
    let retrieveCredential: SSHSecretInsertionCoordinator.Retrieval
    let secretInsertionDiagnostics: SSHSecretInsertionDiagnostics.Sink
  }
}

@MainActor
extension RuntimeLaunchInputs.SSH {
  func publishPaneProjection(in workspaceStore: WorkspaceStore) {
    publishPaneProjection(workspaceStore.sshProfilePaneProjection)
  }
}

@MainActor
extension WorkspaceStore {
  var sshProfilePaneProjection: [SSHProfilePaneProjectionInput] {
    workspaces.flatMap { workspace in
      workspace.tabStore.tabs.flatMap { tab in
        tab.paneContents.compactMap { pane in
          guard let context = pane.sshTerminalContext else { return nil }
          switch context.launchIdentity {
          case .profile(let profileID, _, _):
            return SSHProfilePaneProjectionInput.profile(
              profileID: profileID,
              processState: context.processState)
          }
        }
      }
    }
  }
}
