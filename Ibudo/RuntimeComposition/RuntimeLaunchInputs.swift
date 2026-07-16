import Dispatch
import Foundation
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime

struct RuntimeLaunchInputs {
  let core: Core
  let presentation: Presentation
  let persistence: Persistence
  let terminal: Terminal
  let files: Files
  let git: Git
  let browser: Browser
  let tools: Tools
  let ssh: SSH

  struct Core {
    let configuration: ConfigurationBootstrapResult?
    let database: AppDatabase
    let runtimeTraceRecorder: RuntimeTraceRecorder?
    let activityEventStore: ActivityEventStore?
    let recorder: AppLifecycleRecording
    let usageScores: (@Sendable () throws -> [ActionID: Int])?
    let localPortScanner: any LocalPortScanning
  }

  struct Presentation {
    let copyToPasteboard: @Sendable (String) -> Void
    let pasteboardCopyResult: @Sendable (String) -> Bool
    let openSnippetEditor: @MainActor @Sendable (Snippet) -> Void
    let openSnippetCreateEditor: @MainActor @Sendable () -> Void
    let openSSHPicker: @MainActor @Sendable () -> Void
    let importOpenSSHConfig: @MainActor @Sendable (ActionContextSnapshot) -> ActionDispatchResult
    let shellActions: ShellActionHandlers?
    let postDispatchObserver: ActionPostDispatchObserver?
    let workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver?
    let workspaceProjectionInvalidationObserver: (@MainActor () -> Void)?
  }

  struct Persistence {
    let restorePlan: SessionRestorePlan?
    let windowMetadataProvider: @MainActor () -> SessionPersistenceWindowSnapshotContext
    let sessionPersistenceScheduler: SessionPersistenceScheduling
    let workspaceTabIDGenerator: WorkspaceTabIDGenerator
    let restoreApplicationCoordinatorHook: (@MainActor (SessionPersistenceCoordinator) -> Void)?
    let workspaceIDGenerator: WorkspaceIDGenerator
  }

  struct Terminal {
    let defaultCWD: String
    let adapterFactory: TerminalRuntimeAdapterFactory
    let metadataScheduler: TerminalMetadataScheduling
    let metadataProjectionInvalidationObserver: (@MainActor () -> Void)?
    let metadataVisiblePaneSync: (@MainActor (WorkspaceTabID, PaneContentRecord) -> Void)?
  }

  struct Files {
    let localPreviewChooser: LocalFilePreviewChooser
    let localPreviewLoader: LocalFilePreviewRuntimeLoader?
    let localTreeLoader: LocalFileTreeRuntimeLoader?
    let searchRuntimeSearcher: FileSearchRuntimeCachedSearcher?
    let localWatchStarter: LocalFileWatchStarter?
    let snippetLoader: SnippetRuntimeLoader?
    let treeRevealInFinder: @MainActor @Sendable (URL) -> Bool
    let treeOpenExternally: @MainActor @Sendable (URL) -> Bool
  }

  struct Git {
    let focusedRepoResolver: GitFocusedRepoRuntimeResolver?
    let repositoryCacheLookup: GitFocusedRepoRuntimeCacheLookup?
    let repositoryRefresh: GitFocusedRepoRuntimeRefresher?
    let stageFile: GitFocusedRepoRuntimeFileMutation?
    let unstageFile: GitFocusedRepoRuntimeFileMutation?
    let stageAll: GitFocusedRepoRuntimeBulkMutation?
    let unstageAll: GitFocusedRepoRuntimeBulkMutation?
    let commit: GitFocusedRepoRuntimeCommitMutation?
  }

  struct Browser {
    let webViewFactory: any BrowserWebViewFactory
    let runtimeFocusSuppressionOverride: (@MainActor () -> Bool)?
    let focusRetryScheduler: any BrowserFocusRetryScheduling
  }

  struct Tools {
    let nvimRPCClient: any NvimRPCClient
    let tmuxCommandRunner: any TmuxCommandRunning
    let tmuxNow: @MainActor @Sendable () -> Date
    let tmuxNavigationWait: @Sendable (DispatchSemaphore, TimeInterval) -> Bool
    let localControlEndpointFactory: LocalControlEndpointFactory
  }

  struct SSH {
    let profileSnapshot: @MainActor () -> [SSHProfile]
    let resolveProfileIdentity: @Sendable (UUID) throws -> SSHPaneLaunchIdentity?
    let refreshProfiles: @MainActor () -> Void
    let observeProfileChanges: @MainActor (@escaping @MainActor () -> Void) -> Void
  }
}
