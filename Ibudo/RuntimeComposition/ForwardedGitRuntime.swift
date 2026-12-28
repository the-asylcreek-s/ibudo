import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoDiffRuntime
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime
import SwiftUI

@MainActor
final class ForwardedGitRuntime {
  static let requiredMethods: Set<String> = [
    "git.command.start", "git.command.status", "git.command.input", "git.command.page",
    "git.command.cancel", "git.command.ack",
    "git.lease.acquire", "git.lease.renew", "git.lease.release", "git.watch",
  ]

  private weak var graph: ForwardedWorkspaceGraph?
  private let workspaceStore: WorkspaceStore
  private let layoutChanges: LayoutChangeSignal
  private let pasteboard: NSPasteboard
  private let terminalRegistry: TerminalRuntimeRegistry
  private let surfaces: BonsplitWorkspaceTabSurfaceRegistry
  private let persistence: SessionPersistenceCoordinator
  private let trace: RuntimeTraceRecorder
  private let server: ServerGitService
  private(set) var github: ForwardedGitHubRuntime?
  private var reconcileTask: Task<Void, Never>?
  private var needsReconcile = false
  private var active = true
  private var paused = false
  /// Moves on with each pause, so work begun before one can tell.
  private(set) var generation = 0
  private var isCurrent: Bool { active && !paused && graph?.ownsDisplayedGit() == true }

  lazy var assembly = GitRuntimeComposition.makeWorkspaceAssembly(
    server: server, gitCommandRunner: ServerGitCommandRunner(server: server),
    workspaceStore: { [workspaceStore] in workspaceStore },
    traceRecorder: trace, terminalRegistry: terminalRegistry,
    currentTerminalContext: { [weak self] paneID, tabID in
      guard let graph = self?.graph else { return nil }
      if let ssh = graph.liveSSHContext(paneID: paneID, tabID: tabID) { return ssh }
      let terminal = graph.actionContext().lastTerminalLikePane
      return terminal?.id == paneID ? terminal?.resolvedTerminalContext : nil
    },
    managedSSHResource: { [weak self] paneID in
      guard let graph = self?.graph,
        let owner = graph.workspaceStore.workspace(containingPaneContentID: paneID),
        let resource = owner.tabStore.tabs.lazy.flatMap(\.paneContents)
          .first(where: { $0.id == paneID })?.sshTerminalContext?.serverResource,
        resource.owner == graph.handshake.cursor.identity
      else { return nil }
      return resource
    },
    isCurrent: { [weak self] in self?.isCurrent == true },
    allowsViewerFiles: false,
    copyText: pasteboard.textWriter(),
    refreshGitHub: { [weak self] repositoryID, effect in
      await self?.github?.refreshAfterGitRemoteSync(repositoryID, effect: effect)
    })

  var store: GitFocusedRepoRuntimeStore { assembly.runtimeStore }

  lazy var coordinator = GitRuntimeCoordinator(
    workspaceStore: workspaceStore, gitFocusedRepoRuntimeStore: store,
    refreshCoordinator: assembly.refreshCoordinator,
    runtimeTraceRecorder: trace, activityEventStore: nil,
    remoteSyncWorkflowCoordinator: assembly.remoteSyncWorkflowCoordinator,
    acquireRemoteSyncAuthority: assembly.remoteSyncAuthority,
    copyText: pasteboard.textWriter())

  private var diffCreated = false

  func commitDiffRestoreHints() async {
    if diffCreated { await diff.commitRestoreHints() }
  }

  /// Reading `diff` would create the coordinator just to cancel nothing.
  func cancelPendingDiffFocus() {
    if diffCreated { diff.cancelPendingFocus() }
  }

  func releaseDiffRuntime(for paneID: PaneContentID) {
    if diffCreated { diff.releaseRuntime(for: paneID) }
  }

  func reconcileDiffPanes() {
    if diffCreated, isCurrent { diff.scheduleReconcile() }
  }

  /// Stops polling, watching and GitHub and keeps the models. A second call changes nothing.
  func pause() {
    guard !paused else { return }
    paused = true
    generation += 1
    needsReconcile = false
    // Left to finish rather than cancelled: a cancelled read would put an error over the panel.
    reconcileTask = nil
    github?.invalidate()
    github = nil
    branchModal.invalidateIfNeeded()
    coordinator.pause()
  }

  /// The server is gone. `pause()` alone lets queued writes finish, and these would reach it again.
  func disconnect() {
    pause()
    for model in store.models.values { model.holdDisconnected(showsError: false) }
    Task { await assembly.operationQueue.cancelAll() }
  }

  func resume() {
    guard paused else { return }
    paused = false
    startGitHub()
    scheduleReconcile()
    // Changes that arrived while hidden reached no diff pane.
    if diffCreated {
      diff.rereadCapturedDiffs()
      diff.scheduleReconcile()
    }
  }

  private func startGitHub() {
    guard let graph, ForwardedGitHubRuntime.supportsReads(graph.handshake) else { return }
    github = ForwardedGitHubRuntime(
      graph: graph, server: server, store: store, runner: assembly.commandRunner,
      queue: assembly.operationQueue, trace: trace,
      sshBackend: { [executions = assembly.executions] in
        await executions.githubBackend(for: $0)
      })
  }

  lazy var diff: DiffRuntimeCoordinator = {
    diffCreated = true
    let sessions = NativeDiffPaneSessionFactory(
      intentConsumer: IntentConsumer(runtime: self),
      dispatch: { [weak self] request in
        self?.dispatchFromDiffPane(request) ?? .unavailable(ForwardedWorkspaceGraph.gitUnavailable)
      },
      supportProvider: { [weak self] identity in
        guard let self, isCurrent else { return nil }
        return diff.nativeDiffSupport(identity: identity)
      },
      scopeProvider: { [weak self] paneID in
        guard let self, isCurrent else { return nil }
        return diff.nativeDiffScope(paneID: paneID)
      })
    let handles = DiffRendererRuntimeStore { paneID, provider in
      DiffRendererRuntimeHandle(paneID: paneID, sessionFactory: sessions, documentProvider: provider)
    }
    let coordinator = DiffRuntimeCoordinator(
      workspaceStore: workspaceStore, runtimeStore: handles, documentProviderFactory: nil,
      diffPaneRuntimeDependencies: assembly.diffPaneRuntimeDependencies,
      sessionPersistenceCoordinator: persistence,
      bonsplitWorkspaceTabSurfaceRegistry: surfaces,
      refreshWorkspaceProjection: { [weak graph] in graph?.refreshGitProjection() })
    coordinator.sharedFields = SharedPaneFieldSender { [weak graph] in graph?.sessionWriter.sessionCommands }
    coordinator.sharedComments = { [weak graph] tabID in graph?.sharedComposerComments(for: tabID) }
    coordinator.nativeConflictStore = store
    if graph?.files.supports(ForwardedFilesRuntime.previewMethods) == true {
      coordinator.openNativeFilePreview = { [weak self] paneID, captured, sourcePaneID, path in
        guard let self, let owner = workspaceStore.workspace(containingPaneContentID: paneID),
          let tabID = owner.workspaceTabID
        else { return "The Diff pane is no longer available." }
        return openPreview(
          captured.repositoryID, sourcePaneID: sourcePaneID, path: path,
          workspaceID: owner.workspaceID, tabID: tabID)
      }
    }
    return coordinator
  }()

  /// Runs a forwarded Diff pane toolbar action on the displayed workspace's graph. An action that
  /// asks for confirmation shows its prompt, then runs again confirmed.
  private func dispatchFromDiffPane(_ request: ActionRequest) -> ActionDispatchResult {
    guard let graph, isCurrent else { return .unavailable(ForwardedWorkspaceGraph.gitUnavailable) }
    let context = graph.actionContext()
    let generation = generation
    guard ActionDispatcher(registry: graph.actionRegistry).requiresAsyncDispatch(request) else {
      return graph.dispatch(request, context: context)
    }
    Task { @MainActor [weak self, weak graph] in
      await GestureFailurePresenter.reporting("The change could not be completed.") {
        guard let graph else { return }
        var result = try await graph.dispatchAsync(request, context: context)
        guard self?.isCurrent == true else { return }
        if case .requiresConfirmation(let prompt) = result {
          guard RuntimeLaunchBootstrap.confirmAction(prompt), self?.generation == generation
          else { return }
          result = try await graph.dispatchAsync(
            request, context: context, confirmation: .confirmed(prompt.id))
        }
        GestureFailurePresenter.reportReason(result)
      }
    }
    return .succeeded(ActionDispatchReceipt(actionID: request.id))
  }

  private lazy var branchModal = GitBranchInputModalCoordinator(
    dispatch: { [weak self] request, context in
      guard let self, isCurrent, let graph else {
        return .unavailable(ForwardedWorkspaceGraph.gitUnavailable)
      }
      let result = try? await graph.dispatchAsync(request, context: context)
      return isCurrent ? result ?? .unavailable(ForwardedWorkspaceGraph.gitUnavailable)
        : .unavailable(ForwardedWorkspaceGraph.gitUnavailable)
    },
    restoreFocus: { _ in },
    isValid: { [weak self] request in
      guard let self, isCurrent, let tab = request.context.workspaceTab?.id,
        let model = store.model(for: tab), request.context.repo?.root == request.repositoryID.root
      else { return false }
      return store.actionContext(request.context, matches: model)
    })

  init(graph: ForwardedWorkspaceGraph, trace: RuntimeTraceRecorder) {
    self.graph = graph
    pasteboard = graph.pasteboard
    workspaceStore = graph.workspaceStore
    layoutChanges = graph.layoutChanges
    terminalRegistry = graph.terminalRuntimeRegistry
    surfaces = graph.surfaceRegistry
    persistence = graph.sessionPersistenceCoordinator
    self.trace = trace
    server = ServerGitService(client: graph.serviceClient)
    store.imagePreviews = graph.imagePreviews
    store.panelMemory = graph.gitPanelMemory
    if graph.handshake.info.methods.contains("ssh.git.capabilities") {
      let ssh = graph.managedSSHService
      terminalRegistry.bindManagedSSHGitTransport { [weak graph] resource, sessionID, receipt in
        ServerSSHGitTransport(
          service: ssh, connection: ServerSSHGitConnection(resource: resource, sessionID: sessionID),
          receipt: receipt,
          watchNoise: { @MainActor [weak graph] in graph?.filesSettings.noise ?? [] })
      }
    }
    startGitHub()
    coordinator.reconcileWhenRepositoryGone { [weak self] in
      if self?.isCurrent == true { self?.scheduleReconcile() }
    }
    coordinator.whenConfigChanges { [weak self] in self?.github?.gitConfigChanged(in: $0) }
    store.didUpdateResolvedContext = { [weak self, weak graph] context in
      self?.github?.capture(context)
      graph?.githubDidChange()
    }
    if graph.files.supports(ForwardedFilesRuntime.previewMethods) {
      store.openSidebarFilePreview = { [weak self] captured, path in
        guard let self else { return "The repository context is unavailable." }
        return openPreview(
          captured.repositoryID, sourcePaneID: captured.sourcePaneContentID, path: path, workspaceID: captured.workspaceID,
          tabID: captured.workspaceTabID)
      }
    }
    store.sidebarCommentOwner = { [weak self] context in
      guard let self, isCurrent, let graph = self.graph,
        let owner = workspaceStore.workspace(containingPaneContentID: context.sourcePaneContentID),
        owner.workspaceID == context.workspaceID, owner.workspaceTabID == context.workspaceTabID,
        let shared = graph.sharedComposerComments(for: context.workspaceTabID)
      else { return nil }
      return DiffPaneCommentOwner(store: owner.tabStore, tabID: context.workspaceTabID, shared: shared)
    }
    store.branchPresentationHandler = { [weak self] presentation in
      guard let self, isCurrent else { return }
      scheduleGitBranchInputModalPresentation(
        presentation, commandPaletteController: self.graph?.commandPaletteController,
        coordinator: branchModal,
        cancelPresentation: { [weak self] in
          guard let tab = presentation.capturedContext.workspaceTab?.id else { return }
          self?.store.model(for: tab)?.cancelBranchPresentation()
        })
    }
  }

  func selectRepository(_ repository: GitRepositoryID, context: ActionContextSnapshot) async {
    guard isCurrent, let tab = context.workspaceTab?.id, let model = store.model(for: tab),
      store.actionContext(context, matches: model)
    else { return }
    await model.selectRepository(repository)
    await reconcile()
  }

  func selectPanelTab(_ tab: GitPanelTab, context: ActionContextSnapshot) {
    if store.selectPanelTab(tab == .history ? .history : .diff, context: context) == .succeeded {
      scheduleReconcile()
    }
  }

  func scheduleReconcile() {
    needsReconcile = true
    guard reconcileTask == nil else { return }
    let generation = generation
    reconcileTask = Task { [weak self] in
      guard let self else { return }
      // A pause hands the next reconcile to a new task.
      while active && needsReconcile && generation == self.generation {
        needsReconcile = false
        await reconcile()
      }
      if generation == self.generation { reconcileTask = nil }
    }
  }

  func gitPaletteVisibilityChanged(isOpen: Bool) async {
    guard isCurrent, await coordinator.paletteVisibilityChanged(isOpen: isOpen) else { return }
    await reconcile()
  }

  func commandFinished(in paneID: PaneContentID) {
    if isCurrent, coordinator.commandFinished(in: paneID) { scheduleReconcile() }
  }

  private func reconcile() async {
    guard let graph, isCurrent, !Task.isCancelled else { return }
    await coordinator.reconcileFocusedRepoRuntime(context: graph.actionContext())
    guard isCurrent, !Task.isCancelled else { return }
    if diffCreated { diff.readMissedCapturedDiffs() }
    coordinator.scheduleRepositoryRecheck(context: graph.actionContext()) { [weak self] in
      await self?.reconcile()
    }
  }

  func invalidate() {
    active = false
    reconcileTask?.cancel()
    github?.invalidate()
    store.didUpdateResolvedContext = nil
    coordinator.beginTermination()
    diff.beginTermination()
    branchModal.invalidateIfNeeded()
    Task {
      await assembly.operationQueue.close()
      await coordinator.stopRefreshRuntime()
      await diff.releaseAll()
      await coordinator.finishTermination()
      store.executionRuntime = nil
    }
  }

  func commentRecoverySource(
    _ comment: ComposerSourceComment, live: ResolvedTerminalContextSnapshot
  ) -> GitRepositoryExecutionRuntime.RemoteSource? {
    guard isCurrent else { return nil }
    return GitRepositoryExecutionRuntime.RemoteSource.commentRecovery(
      comment, live: live, registry: terminalRegistry, trace: trace)
  }

  func renderDiff(_ request: PaneContentRenderRequest) -> AnyView {
    diff.paneContentRenderer { [weak graph] paneID in
      guard let graph else { return false }
      if case .succeeded = graph.claimFocus(paneID, in: request.workspaceTabID) { return true }
      return false
    }(request)
  }

  /// Opens through this graph's session stream; focus follows `claimFocus`.
  var openingDiffPanes: DiffPaneOpener {
    if let override = graph?.diffPaneOpenerOverride { return override }
    let lookup = TerminalLinkOpener.store(workspaceStore)
    return DiffPaneOpener(
      sender: { [weak graph] in DiffPaneOpener.sender(for: graph?.sessionWriter.sessionCommands) },
      isPresent: { paneID, tabID in lookup.record(paneID, tabID) != nil },
      focusGuard: { [weak graph] tabID in graph?.terminalLinkFocusGuard(in: tabID) ?? { false } },
      focus: { [weak graph] paneID, tabID in _ = graph?.claimFocus(paneID, in: tabID) },
      registerUserReadIntent: { [weak self] paneID, intent in
        self?.diff.registerCapturedUserReadIntent(intent, for: paneID)
      },
      activateFile: { [weak self] paneID, path in self?.diff.activateDiffFile(path, for: paneID) },
      layoutChanges: layoutChanges)
  }

  func openDiffPane(_ context: ActionContextSnapshot, target: GitOpenDiffTarget)
    -> GitActionResult
  {
    guard let graph, isCurrent else { return .unavailable(ForwardedWorkspaceGraph.gitUnavailable) }
    _ = graph.selectedSurface()
    return coordinator.openDiffPaneFromFocusedContext(
      actionContext: context, selectedFile: target.path, opener: openingDiffPanes)
  }

  func openDiffPaneAsync(_ context: ActionContextSnapshot, target: GitOpenDiffTarget) async
    -> GitActionResult
  {
    guard let graph, isCurrent else { return .unavailable(ForwardedWorkspaceGraph.gitUnavailable) }
    _ = graph.selectedSurface()
    return await coordinator.openDiffPaneFromFocusedContextAsync(
      actionContext: context, selectedFile: target.path, opener: openingDiffPanes)
  }

  private func openPreview(
    _ repository: GitRepositoryID, sourcePaneID: PaneContentID, path: String,
    workspaceID: WorkspaceID, tabID: WorkspaceTabID
  ) -> String? {
    guard let graph, isCurrent, graph.sessionWriter.acceptsStructuralActions else {
      return "File preview is unavailable."
    }
    let context = graph.actionContext()
    guard context.workspace?.id == workspaceID, context.workspaceTab?.id == tabID else {
      return "The workspace context changed. Retry from the current file list."
    }
    if case .ssh(let launch) = repository.endpoint {
      guard let location = try? RemoteFileLocation(
        sourcePaneContentID: sourcePaneID, launchIdentity: launch,
        rootPath: repository.root, path: path)
      else { return "The remote file path is invalid." }
      switch graph.files.openSSHFilePreview(location, context: context) {
      case .succeeded: return nil
      case .unavailable(let error): return error.reason
      case .failed(let error): return error.message
      }
    }
    let result = graph.dispatch(
      ActionRequest(id: "file_preview.open", payload: [
        "path": .string(path), "root_path": .string(repository.root),
      ]), context: context)
    switch result {
    case .succeeded: return nil
    case .unavailable(let error): return error.reason
    case .failed(let error): return error.message
    case .requiresConfirmation: return "File preview is unavailable."
    }
  }

  func openNativeDiff(_ context: ActionContextSnapshot, targetID: String, stash: Bool)
    async -> GitActionResult
  {
    guard let graph, isCurrent else { return .unavailable(ForwardedWorkspaceGraph.gitUnavailable) }
    _ = graph.selectedSurface()
    if stash {
      return await coordinator.openNativeStashDiff(
        actionContext: context, targetID: targetID, opener: openingDiffPanes)
    }
    return await coordinator.openNativeCommitDiff(
      actionContext: context, targetID: targetID, opener: openingDiffPanes)
  }

  private struct IntentConsumer: DiffRendererIntentConsuming {
    weak var runtime: ForwardedGitRuntime?

    func consume(_ intent: DiffRendererIntent, identity: DiffRendererIdentity) async {
      await MainActor.run {
        guard let runtime, runtime.isCurrent else { return }
        _ = runtime.diff.consumeRendererIntent(intent, identity: identity)
      }
    }
  }
}
