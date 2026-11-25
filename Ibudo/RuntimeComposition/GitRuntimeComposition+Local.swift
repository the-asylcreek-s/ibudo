import IbudoCore
import IbudoServices
import IbudoTerminalRuntime

@MainActor
struct GitRuntimeAssembly {
  let workspace: WorkspaceGitRuntimeAssembly
  let github: GitHubRuntimePersistenceAssembly
  let githubHTTPExecutor: any GitHubHTTPExecuting
  let githubBackendProvider: GitHubBackendProvider
  let githubOwnerMutation: GitHubOwnerMutationWorkflow?
  let gitCommandRunner: any GitCommandRunning
}

@MainActor
extension GitRuntimeComposition {
  static func makeAssembly(
    core: RuntimeLaunchInputs.Core,
    inputs: RuntimeLaunchInputs.Git,
    presentation: RuntimeLaunchInputs.Presentation,
    foundation: RuntimeLaunchFoundationAssembly,
    terminalRegistry: TerminalRuntimeRegistry
  ) -> GitRuntimeAssembly {
    let usesBoundExecution =
      inputs.focusedRepoResolver == nil
      && inputs.mutationService == nil && inputs.stashMutationService == nil
      && inputs.repositoryRefresh == nil && inputs.capturedDiffAcquisition == nil
      && inputs.stageFile == nil && inputs.unstageFile == nil
      && inputs.stageFiles == nil && inputs.unstageFiles == nil
      && inputs.stageAll == nil && inputs.unstageAll == nil && inputs.commit == nil
    let server = usesBoundExecution ? ServerGitService(client: core.localServer.client) : nil
    if let server {
      core.localServerStartup?.didRestart.append {
        [weak server, runtimeReference = foundation.runtimeReference] in
        server?.forgetServer()
        Task { await runtimeReference.runtime?.gitHubWorkflowCoordinator.ownerDidRestart() }
      }
    }
    let runner: any GitCommandRunning =
      server.map { ServerGitCommandRunner(server: $0) } ?? GitProcessCommandRunner()
    let workspace = makeWorkspaceAssembly(
      server: server, gitCommandRunner: runner, inputs: inputs,
      workspaceStore: foundation.workspaceStore,
      traceRecorder: foundation.traceRecorder, activityEventStore: foundation.activityEventStore,
      terminalRegistry: terminalRegistry,
      currentTerminalContext: { paneID, tabID in
        foundation.runtimeReference.runtime?.refreshedTerminalLikeContext(
          paneID: paneID, tabID: tabID)?.resolvedTerminalContext
      },
      copyText: presentation.pasteboardCopyResult,
      refreshGitHub: { repositoryID, effect in
        await foundation.runtimeReference.runtime?.gitHubWorkflowCoordinator
          .refreshAfterGitRemoteSync(localRepositoryID: repositoryID, effect: effect)
      })
    let githubGitRunner = GitHubRoutingGitRunner(local: workspace.commandRunner)
    let cleanupLocalAdapter = GitHubMergeCleanupLocalAdapter(
      mutationService: inputs.mutationService
        ?? GitRepositoryMutationService(
          commandRunner: githubGitRunner, operationQueue: workspace.operationQueue,
          diagnostics: GitDiagnostics(traceRecorder: foundation.traceRecorder)),
      validate: { binding in
        await validateCleanupBinding(
          binding,
          refreshService: GitRepositoryRefreshService(
            repositoryStore: workspace.repositoryStore, commandRunner: githubGitRunner))
      })
    let githubExecutor = GitHubRoutingHTTPExecutor(local: inputs.githubHTTPExecutor)
    let githubBackendProvider: GitHubBackendProvider = { repositoryID in
      await workspace.executions.githubBackend(for: repositoryID)
    }
    let github = GitHubRuntimePersistenceComposition.makeAssembly(
      inputs.githubPersistence, executor: githubExecutor, gitRunner: githubGitRunner,
      backendProvider: githubBackendProvider,
      cleanupLocalAdapter: cleanupLocalAdapter)
    return GitRuntimeAssembly(
      workspace: workspace, github: github, githubHTTPExecutor: githubExecutor,
      githubBackendProvider: githubBackendProvider,
      githubOwnerMutation: server.map { ownerGit in
        GitHubOwnerMutationWorkflow(
          client: { try await ServerGitHubService.local(git: ownerGit, repositoryID: $0) },
          coordinator: github.operationCoordinator,
          reconcile: { _ = await github.reconcileUnresolved($0) })
      },
      gitCommandRunner: githubGitRunner)
  }

  private static func validateCleanupBinding(
    _ binding: GitHubMergeCleanupStepBinding,
    refreshService: GitRepositoryRefreshService
  ) async -> Bool {
    let repositoryID: GitRepositoryID
    let target: GitHubLocalRefIdentity
    switch binding {
    case .switchBranch(let repository, let switchTarget, _):
      repositoryID = repository
      target = switchTarget
    case .deleteLocalHead(let repository, let head):
      repositoryID = repository
      target = head
    case .deleteRemoteHead:
      return false
    }
    let outcome = await refreshService.refresh(
      repoRoot: repositoryID.root, slices: [.branch])
    guard outcome.error == nil, let snapshot = outcome.snapshot else { return false }
    return snapshot.branches.contains {
      $0.kind == .local && $0.fullRefName == target.fullRef
        && $0.objectID == target.objectID
    }
  }

}
