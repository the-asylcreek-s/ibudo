import AppKit
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices

@MainActor
final class ForwardedGitHubRuntime {
  private weak var graph: ForwardedWorkspaceGraph?
  private let workflow: GitHubWorkflowCoordinator
  private let production: GitHubProductionWorkflowCoordinator
  private let methods: Set<String>
  private var isCurrent: Bool { graph?.ownsDisplayedGit() == true && graph?.servicesAvailable == true }
  private var refreshTask: Task<Void, Never>?
  private var selectedTargetID: String?
  /// Backend for the panel's own reads; nil while the owner is stale, offline, or not displayed.
  let readBackend: GitHubBackendProvider
  /// Scoped to this forwarded server so repository caches never mix with local or other servers.
  let avatarService = GitAuthorAvatarService()

  static func supportsReads(_ handshake: ServerHandshake) -> Bool {
    ServerGitHubService.listMethods.isSubset(of: handshake.info.methods)
  }

  init(
    graph: ForwardedWorkspaceGraph, server: ServerGitService, store: GitFocusedRepoRuntimeStore,
    runner: any GitCommandRunning, queue: GitOperationQueue, trace: RuntimeTraceRecorder,
    sshBackend: @escaping @MainActor (GitRepositoryID) async -> GitHubRemoteBackend?
  ) {
    self.graph = graph
    let methods = Set(graph.handshake.info.methods)
    self.methods = methods
    let client = graph.serviceClient
    let handshake = graph.handshake
    let assembly = GitHubRuntimePersistenceComposition.makeAssembly(graph.githubPersistence)
    let owner = GitHubOwnerMutationWorkflow(
      client: { repositoryID in
        try await ServerGitHubService.forwarded(
          client: client, handshake: handshake, binding: server.binding(for: repositoryID))
      },
      coordinator: assembly.operationCoordinator,
      reconcile: { _ in })
    // The owner resolves local repositories. SSH repositories use the viewer's own SSH sources,
    // because the owner cannot see this viewer's SSH sessions.
    let ownerBackend: @MainActor (GitRepositoryID) async -> GitHubRemoteBackend? = {
      [weak graph] repositoryID in
      guard graph?.ownsDisplayedGit() == true, graph?.servicesAvailable == true else { return nil }
      return await Self.routedBackend(
        repositoryID: repositoryID,
        owner: {
          guard let binding = try? await server.binding(for: repositoryID),
            let service = try? ServerGitHubService.forwarded(
              client: client, handshake: handshake, binding: binding)
          else { return nil }
          return GitHubRemoteBackend(server: server, binding: binding, forwardedGitHub: service)
        },
        ssh: { await sshBackend(repositoryID) })
    }
    let backend: GitHubBackendProvider = { repositoryID in
      await ownerBackend(repositoryID) ?? GitHubRemoteBackend(unavailable: repositoryID)
    }
    // Forwarded avatar reads use the owner's typed `github.pr.avatar` and `github.pr.commitAvatars`
    // RPCs because raw `github.*` commands are fenced to the local owner GUI.
    readBackend = ownerBackend
    let service = GitHubService()
    let reference = GitHubWorkflowExecutorReference()
    let workflow = GitHubWorkflowCoordinator(
      repositoryStore: assembly.repositoryStore, focusedRepoStore: store,
      operationCoordinator: assembly.operationCoordinator, restoration: assembly.restoration,
      activityEventStore: nil, traceRecorder: trace, backendProvider: backend,
      resolveRepository: { try await service.resolveRepository(at: $0) },
      resolvePublishedHead: { try await GitHubPublishedHeadResolver().resolve(localRepositoryID: $0, upstream: $1) },
      // Owner repositories read the head through the owner; SSH repositories through their scope.
      observeCreateHead: {
        try await service.createHeadObservation(
          repository: $0.remote.repositoryID, fullRef: $0.headFullRef, remote: $0.remote.remoteName)
      },
      resolveMergeAuthority: {
        try await service.mergeAuthority(repository: $0, number: $1, expectedBaseRefName: $2)
      },
      readPullRequest: { try await service.pullRequest($0) },
      ownerMutation: owner, forwardedMethods: methods, executorReference: reference,
      browserHandoff: { [weak graph] in
        GitHubBrowserHandoff(
          destination: graph?.browserSettings.pullRequestOpenDestination ?? .systemBrowser,
          externalOpen: { graph?.openGitHubURL($0.url) == true ? .accepted : .declined },
          embeddedOpen: { url, workspaceTabID in
            graph?.dispatch(
              ActionRequest(
                id: "browser.open_url",
                payload: [
                  "url": .string(url.absoluteString),
                  "workspace_tab_id": .string(workspaceTabID.rawValue),
                ]))
              == .succeeded(ActionDispatchReceipt(actionID: "browser.open_url"))
          })
      },
      copyToPasteboard: graph.pasteboard.textWriter())
    self.workflow = workflow
    let production = GitHubProductionWorkflowCoordinator(
      executor: GitHubRoutingHTTPExecutor(), gitRunner: GitHubRoutingGitRunner(local: runner),
      operationQueue: queue, operationCoordinator: assembly.operationCoordinator,
      runCleanup: assembly.runCleanup, focusedRepoStore: store, ownerMutation: owner,
      backendProvider: backend, workflowProvider: { [weak workflow] in workflow },
      dispatchModal: { [weak graph] request, context, confirmation in
        try await graph?.dispatchAsync(request, context: context, confirmation: confirmation)
          ?? .unavailable(ForwardedWorkspaceGraph.gitUnavailable)
      },
      ownsContext: { [weak graph] context in
        guard let graph, graph.ownsDisplayedGit(), graph.servicesAvailable else { return false }
        let current = graph.actionContext()
        return context.workspace?.id == current.workspace?.id
          && context.workspaceTab?.id == current.workspaceTab?.id
      })
    self.production = production
    reference.bindProduction(production)
    workflow.projectionDidChange = { [weak graph] in graph?.githubDidChange() }
  }

  /// Only SSH repositories bypass the owner; local ones always go through its RPCs.
  static func routedBackend(
    repositoryID: GitRepositoryID,
    owner: () async -> GitHubRemoteBackend?, ssh: () async -> GitHubRemoteBackend?
  ) async -> GitHubRemoteBackend? {
    if case .ssh = repositoryID.endpoint { return await ssh() }
    return await owner()
  }

  static func allows(_ id: ActionID, methods: Set<String>) -> Bool {
    switch id {
    case "github.open_create_pull_request_modal", "github.create_pull_request":
      methods.contains("github.pr.createMetadata")
        && ServerGitHubService.mutationMethods.isSubset(of: methods)
    case "github.open_merge_pull_request_modal", "github.merge_pull_request":
      methods.contains("github.pr.mergeAuthority")
        && ServerGitHubService.mutationMethods.isSubset(of: methods)
    case "github.close_pull_request":
      ServerGitHubService.mutationMethods.isSubset(of: methods)
    case "github.checkout_pull_request", "github.cancel_checkout":
      ForwardedGitRuntime.requiredMethods.isSubset(of: methods)
    default: true
    }
  }

  var sidebarActions: Set<ActionID> {
    let ids: [ActionID] = [
      "github.open_create_pull_request_modal", "github.open_merge_pull_request_modal",
      "github.close_pull_request", "github.checkout_pull_request",
    ]
    return Set(ids.filter { Self.allows($0, methods: methods) })
  }

  func supports(_ id: ActionID) -> Bool { Self.allows(id, methods: methods) }

  func openCheckLink(_ url: URL, workspaceTabID: WorkspaceTabID) {
    _ = workflow.openCheckLink(url, workspaceTabID: workspaceTabID)
  }

  func coordinator(for id: ActionID) -> GitHubWorkflowCoordinator? {
    isCurrent && Self.allows(id, methods: methods) ? workflow : nil
  }

  func capture(_ context: GitFocusedRepoContext) {
    guard isCurrent else { return }
    let target = workflow.captureLocalContext(context)
    guard selectedTargetID != target else { return }
    selectedTargetID = target
    production.modalCoordinator.invalidateIfNeeded()
    refreshTask?.cancel()
    refreshTask = Task { [weak self, workflow] in
      guard let self, await workflow.waitUntilTargetReady(target),
        !Task.isCancelled, isCurrent
      else { return }
      _ = await workflow.refreshCapturedCurrentPullRequest(targetID: target)
    }
  }

  func invalidate() {
    refreshTask?.cancel()
    workflow.discardForwardedPresentation()
    production.discardForwardedPresentation()
  }

  func gitConfigChanged(in checkout: GitRepositoryID) {
    guard isCurrent else { return }
    workflow.gitConfigChanged(in: checkout)
  }

  func refreshAfterGitRemoteSync(
    _ repository: GitRepositoryID, effect: GitRemoteSyncGitHubRefreshEffect
  ) async {
    guard isCurrent else { return }
    await workflow.refreshAfterGitRemoteSync(localRepositoryID: repository, effect: effect)
  }
}
