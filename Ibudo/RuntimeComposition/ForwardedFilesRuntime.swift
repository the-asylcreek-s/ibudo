import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import Observation
import SwiftUI

@MainActor @Observable
final class ForwardedFilesRuntime {
  static let treeMethods: Set<String> = ["files.list", "files.page"]
  static let searchMethods: Set<String> = ["files.index.open", "files.index.changes", "files.page"]
  static let watchMethods: Set<String> = ["files.watch"]
  /// What an SSH folder's palette search reads, through the owner's helper connection.
  nonisolated static let sshSearchMethods: Set<String> = [
    "ssh.files.index.open", "ssh.files.index.page", "ssh.files.index.refresh", "ssh.files.index.changes",
  ]
  /// What an SSH folder's Files tree follows through the owner's helper connection.
  nonisolated static let sshTreeWatchMethods: Set<String> = ["ssh.files.watch"]
  static let treeActionIDs: Set<ActionID> = [
    "file_tree.open_preview", "file_tree.refresh", "file_tree.copy_path",
    "file_tree.copy_relative_path",
    "file_tree.toggle_dotfiles", "file_tree.toggle_noise",
  ]
  static let sidebarAction: ActionID = "workspace_tab.toggle_files_sidebar"
  static let previewMethods: Set<String> = ["files.stat", "files.read"]
  static let previewActionIDs: Set<ActionID> = [
    "file_preview.open", "file_preview.refresh", "file_preview.copy_path",
    "file_preview.copy_selection", "file_preview.open_remote_sibling", "file_preview.download",
  ]
  static let unavailable = ActionUnavailable(
    reason: "Files are unavailable on the owning server.",
    diagnosticCode: "workspace_files_unavailable")

  private weak var graph: ForwardedWorkspaceGraph?
  /// The viewer's own downloads, so files land on this Mac under this Mac's settings.
  @ObservationIgnored var downloads: (@MainActor () -> FilePreviewDownloadService?)?
  let tree: ForwardedFilesTree
  @ObservationIgnored private let sshIndexes = SSHFileSearchIndexStore()
  let previews: FilePreviewRuntimeStore
  let commentBridge: FilePreviewSourceCommentRuntimeBridge
  private(set) var presentationGeneration = UUID()
  @ObservationIgnored var onSSHSearchContextChanged: (() -> Void)?
  @ObservationIgnored private var previewTask: Task<Void, Never>?
  private struct PreviewWatch {
    let scope: LocalFileWatchScope
    let task: Task<Void, Never>
    var subscription: (any LocalFileWatchSubscription)?
  }
  @ObservationIgnored private var previewWatches: [PaneContentID: PreviewWatch] = [:]
  private var previewTabID: WorkspaceTabID?
  private var previewPanes: [PaneContentRecord] = []
  private var visibleTabPreviews: Set<PaneContentID> = []
  private var visibleSSHPreviews: Set<PaneContentID> = []
  private var sshPreviewTargets: [PaneContentID: TerminalContextTarget] = [:]
  /// Loaded previews of the tab just returned to that still wait for their refresh. A reconcile
  /// that cancels the running task leaves them for the next one.
  private var pendingReturnRefreshes: [PaneContentID] = []

  init(graph: ForwardedWorkspaceGraph) {
    self.graph = graph
    let files = ServerFilesService(client: graph.serviceClient)
    tree = ForwardedFilesTree(graph: graph, service: files)
    let service = ServerFilePreviewService(service: files)
    previews = FilePreviewRuntimeStore(
      loader: { await service.load($0) }, traceRecorder: nil)
    previews.filesSettings = { [weak graph] in graph?.filesSettings ?? IbudoConfig.Files() }
    FilesRuntimeComposition.bindPreviewSharedFields(
      previews, workspaceStore: { [weak graph] in graph?.workspaceStore },
      sender: SharedPaneFieldSender { [weak graph] in graph?.sessionWriter.sessionCommands })
    commentBridge = FilePreviewSourceCommentRuntimeBridge(
      workspaceStore: graph.workspaceStore, runtimeStore: previews, refreshWorkspaceProjection: {})
    commentBridge.sharedComments = { [weak graph] tabID in
      graph?.sharedComposerComments(for: tabID)
    }
    commentBridge.acceptsSource = { [weak self] tabID in
      guard let self, supports(Self.previewMethods), let graph = self.graph else { return false }
      return graph.workspaceStore.selectedTabStore.selectedTabID == tabID
    }
    previews.remoteRuntime = RemoteFilePreviewRuntime(
      capture: { [weak self] location, target in
        guard let self, let graph = self.graph, graph.servicesAvailable else { throw SSHRemoteFilesError.staleContext }
        let registry = graph.terminalRuntimeRegistry
        let source = try registry.captureRemoteResourceSource(target: target, root: location.rootPath)
        let generation = presentationGeneration
        return RemoteFilePreviewRuntime.Binding(
          reader: { [weak self] request, rpc in
            let current: @MainActor @Sendable (PaneContentID) -> UInt64? = { [weak self] paneID in
              guard let self, let graph = self.graph, self.presentationGeneration == generation,
                graph.isDisplayed, graph.servicesAvailable,
                graph.workspaceStore.selectedWorkspaceID == request.identity.workspaceID,
                let tab = graph.workspaceStore.selectedTabStore.selectedTab, tab.id == request.identity.tabID,
                tab.isPaneVisible(paneID),
                tab.paneContents.first(where: { $0.id == paneID })?.filePreviewContext?.location == .remote(location)
              else { return nil }
              if rpc.method == .list || rpc.method == .resolve {
                return tab.focusState.selectedPaneContentID == paneID ? graph.focusRevision : nil
              }
              return self.previews.model(for: paneID)?.accepts(request) == true ? 0 : nil
            }
            guard let revision = current(request.identity.paneID)
            else { throw SSHRemoteFilesError.staleContext }
            return try await registry.readCapturedRemotePreview(target: target, request: rpc,
              authorization: SSHCapturedPreviewReadAuthorization(
                previewPaneContentID: request.identity.paneID, sourceLaunchIdentity: location.launchIdentity,
                sourceIdentity: source, focusRevision: revision,
                requiresStableTerminalFocus: rpc.method == .list || rpc.method == .resolve,
                currentFocusRevision: current))
          },
          isCurrent: { [weak self] in
            self?.presentationGeneration == generation && registry.isCurrentRemotePreviewSource(source)
          })
      },
      restoredShellTarget: { [weak self] location in self?.sshPreviewTarget(location) })
    tree.store.sshSearch.folder = { [weak self, weak graph] in
      guard let self, let graph else { return nil }
      let context = graph.actionContext()
      return context.activePanelMode == .files ? sshPaletteFolder(in: context) : nil
    }
    tree.store.sshSearch.requestIndex = { [weak self, weak graph] folder, sessionID in
      guard let self, let graph else { return nil }
      return requestSSHIndex(folder, paletteSessionID: sessionID, context: graph.actionContext())
    }
    // A followed SSH folder changed: the open palette ranks again (the same refresh as a context
    // change), and so does the panel's search.
    sshIndexes.onIndexChanged = { [weak self] in
      self?.onSSHSearchContextChanged?()
      self?.tree.store.sshSearch.indexDidChange()
    }
    sshIndexes.onFollowingEnded = { [weak self] in
      self?.tree.store.sshSearch.followingDidEnd($0)
    }
  }

  func supports(_ methods: Set<String>) -> Bool {
    _ = presentationGeneration
    guard let graph, graph.isDisplayed, graph.servicesAvailable else { return false }
    return methods.isSubset(of: graph.handshake.info.methods)
  }

  func actionRefusal(_ id: ActionID) -> ActionUnavailable? {
    if Self.previewActionIDs.contains(id), !supports(Self.previewMethods) {
      return Self.unavailable
    }
    switch id {
    case "file_tree.copy_path", "file_tree.copy_relative_path":
      return supports(Self.treeMethods) || supports(Self.searchMethods) ? nil : Self.unavailable
    default:
      return (id == Self.sidebarAction || Self.treeActionIDs.contains(id))
        && !supports(Self.treeMethods) ? Self.unavailable : nil
    }
  }

  func reconcile() {
    // A hidden or dropped graph keeps what it holds; layout batches still arrive for it.
    guard let graph, graph.isDisplayed, graph.servicesAvailable else { return }
    tree.reconcile()
    guard supports(Self.previewMethods),
      let tab = graph.workspaceStore.selectedTabStore.selectedTab
    else {
      clearPreviews()
      return
    }
    let tabChanged = previewTabID != tab.id
    previewTabID = tab.id
    reconcilePreviewWatch(tab: tab, graph: graph)
    let tabPanes = tab.paneContents.filter { $0.kind == .filePreview }
    let workspaces = graph.workspaceStore.workspaces.map {
      FilePreviewRuntimeWorkspaceSnapshot(workspaceID: $0.id, tabs: $0.tabStore.tabs)
    }
    let panes = workspaces.flatMap(\.tabs).flatMap(\.paneContents).filter { $0.kind == .filePreview }
    let visible = tabPanes.filter {
      $0.filePreviewContext?.location.remote != nil && tab.isPaneVisible($0.id)
    }
    let visibleIDs = Set(visible.map(\.id))
    let visibleTabPaneIDs = Set(tabPanes.map(\.id).filter(tab.isPaneVisible))
    let targets = Dictionary(uniqueKeysWithValues: visible.compactMap { pane in
      pane.filePreviewContext?.location.remote.flatMap(sshPreviewTarget).map { (pane.id, $0) }
    })
    // Hiding a preview needs no reconcile; showing it again does, a hidden one when it is revealed.
    let shown = tabChanged ? visibleTabPaneIDs : visibleTabPaneIDs.subtracting(visibleTabPreviews)
    visibleTabPreviews = visibleTabPaneIDs
    guard
      tabChanged || !shown.isEmpty || panes != previewPanes || visibleIDs != visibleSSHPreviews
        || targets != sshPreviewTargets
    else { return }
    let recovered = targets.keys.filter { targets[$0] != sshPreviewTargets[$0] }
    visibleSSHPreviews = visibleIDs
    sshPreviewTargets = targets
    previewPanes = panes
    let tabPaneIDs = Set(tabPanes.map(\.id))
    // Loaded models of the tab being returned to, or shown again within it, are stale; models first
    // created now load in reconcile.
    let carried = tabChanged ? [] : pendingReturnRefreshes
    let revealed = tabPanes.map(\.id).filter { shown.contains($0) && !carried.contains($0) }
    pendingReturnRefreshes = (carried + revealed).filter { id in
      guard let model = previews.model(for: id), model.hasLoadedContent else { return false }
      return model.context.location.remote == nil || visibleIDs.contains(id)
    }
    previewTask?.cancel()
    previewTask = Task { [weak self, previews] in
      guard !Task.isCancelled else { return }
      await previews.reconcile(
        workspaces: workspaces, reloadInterrupted: true, loadsOnlyPanes: tabPaneIDs,
        isPaneVisible: { visibleTabPaneIDs.contains($0) })
      for id in self?.pendingReturnRefreshes ?? [] {
        guard !Task.isCancelled else { return }
        // A refresh with nothing to read through would replace the content with an error.
        if let location = previews.model(for: id)?.context.location.remote, targets[id] == nil,
          previews.remoteRuntime?.isCurrent(location) != true
        {
          continue
        }
        _ = await previews.refresh(paneID: id)
        guard !Task.isCancelled else { return }
        self?.pendingReturnRefreshes.removeAll { $0 == id }
      }
      for id in recovered {
        guard !Task.isCancelled else { return }
        if case .failed(.remoteUnavailable, _) = previews.model(for: id)?.state {
          _ = await previews.refresh(paneID: id)
        }
      }
      guard !Task.isCancelled else { return }
      self?.tree.reconcile()
    }
  }

  /// Every visible preview is followed, whichever pane has the focus.
  private func reconcilePreviewWatch(tab: WorkspaceTabRecord, graph: ForwardedWorkspaceGraph) {
    var wanted: [PaneContentID: LocalFileWatchScope] = [:]
    for pane in tab.paneContents where pane.kind == .filePreview && tab.isPaneVisible(pane.id) {
      guard let context = pane.filePreviewContext,
        supports(context.location.remote == nil ? Self.watchMethods : Self.sshTreeWatchMethods),
        let scope = try? LocalFileWatchScope.previewPane(
          workspaceID: graph.workspaceStore.selectedWorkspaceID, workspaceTabID: tab.id,
          paneID: pane.id, context: context,
          recoveryRootPath: context.location.previewWatchRootPath)
      else { continue }
      wanted[pane.id] = scope
    }
    for (paneID, watch) in previewWatches where wanted[paneID] != watch.scope {
      stopPreviewWatch(paneID)
    }
    for (paneID, scope) in wanted where previewWatches[paneID] == nil {
      startPreviewWatch(scope, paneID: paneID, graph: graph)
    }
  }

  private func startPreviewWatch(
    _ scope: LocalFileWatchScope, paneID: PaneContentID, graph: ForwardedWorkspaceGraph
  ) {
    guard case .previewPane(let preview) = scope else { return }
    let source: any LocalFileWatchSource =
      preview.context.location.remote == nil
      ? ServerFilesWatchSource(service: ServerFilesService(client: graph.serviceClient))
      : SSHFilesWatchSource(
        poll: { _, _ in throw SSHRemoteFilesError.unavailable },
        previewPoll: { [weak self] scope, after in
          guard let self else { throw SSHRemoteFilesError.unavailable }
          return try await self.pollSSHPreview(scope, after: after)
        })
    let service = LocalFileWatchService(source: source)
    let task = Task { [weak self, previews] in
      let subscription = await service.startWatching(scope)
      defer { subscription.stop() }
      guard !Task.isCancelled, self?.previewWatches[paneID]?.scope == scope else { return }
      self?.previewWatches[paneID]?.subscription = subscription
      for await item in subscription.items {
        guard !Task.isCancelled, self?.previewWatches[paneID]?.scope == scope else { return }
        guard case .event = item else { continue }
        _ = await previews.refresh(paneID: preview.paneID)
      }
    }
    previewWatches[paneID] = PreviewWatch(scope: scope, task: task)
  }

  private func stopPreviewWatch(_ paneID: PaneContentID) {
    guard let watch = previewWatches.removeValue(forKey: paneID) else { return }
    watch.task.cancel()
    watch.subscription?.stop()
  }

  private func stopPreviewWatch() {
    for paneID in Array(previewWatches.keys) { stopPreviewWatch(paneID) }
  }

  func invalidate() {
    presentationGeneration = UUID()
    sshIndexes.removeAll()
    tree.invalidate()
    clearPreviews()
  }

  /// Stops everything that reads from the owner and keeps what was read.
  func pause() {
    presentationGeneration = UUID()
    sshIndexes.removeAll()
    tree.invalidate()
    stopReadingPreviews()
    // A binding from this presentation is stale on return, and a stale one blanks its preview.
    previews.remoteRuntime?.retainLocations([])
  }

  func resume() {
    // Pane views drawn while hidden show "unavailable" until this changes.
    presentationGeneration = UUID()
    reconcile()
  }

  private func clearPreviews() {
    stopReadingPreviews()
    previews.removeAll()
  }

  private func stopReadingPreviews() {
    stopPreviewWatch()
    previewPanes = []
    visibleTabPreviews = []
    visibleSSHPreviews = []
    sshPreviewTargets = [:]
    pendingReturnRefreshes = []
    previewTask?.cancel()
    previewTask = nil
    previewTabID = nil
  }

  func renderPreview(_ request: PaneContentRenderRequest) -> AnyView {
    guard let graph else { return AnyView(EmptyView()) }
    return AnyView(ForwardedFilePreviewPane(graph: graph, request: request))
  }

  func openPreview(
    _ location: LocalFileLocation, line: Int? = nil, context: ActionContextSnapshot
  ) -> FilePreviewActionResult {
    guard let ownedLocation = rooted(location, context: context) else {
      return .unavailable(Self.unavailable)
    }
    return openPreview(.local(ownedLocation), line: line, context: context)
  }

  func openPreviewAsync(
    _ location: LocalFileLocation, line: Int?, context: ActionContextSnapshot
  ) async -> FilePreviewActionResult {
    guard let ownedLocation = rooted(location, context: context),
      let opener = previewOpener(in: context)
    else { return .unavailable(Self.unavailable) }
    return await opener.open(.local(ownedLocation), line: line, context: context)
  }

  /// A file without a folder takes the focused terminal's.
  private func rooted(_ location: LocalFileLocation, context: ActionContextSnapshot) -> LocalFileLocation? {
    let root =
      location.rootPath
      ?? graph.flatMap { graph in
        ForwardedFilesTree.localTerminalRoot(graph: graph, context: context)?.rootPath
      }
    return root.flatMap { try? LocalFileLocation(path: location.path, rootPath: $0) }
  }

  /// The remote folder the focused pane searches: an SSH terminal's own, or the root of the
  /// focused SSH diff or preview through its source pane. The viewer decides from its own focus;
  /// the search itself is one read through the owner.
  func sshPaletteFolder(in context: ActionContextSnapshot) -> SSHPaletteFolder? {
    if let target = sshPaletteTarget(in: context), let root = target.path {
      return SSHPaletteFolder(target: target, root: root, origin: nil)
    }
    guard supports(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods),
      supports(Self.previewMethods), let graph, let record = selectedPaneRecord(in: context)
    else { return nil }
    return SSHPaletteFileSource.folder(of: record) { location in
      guard let target = sshPreviewTarget(location),
        (try? graph.terminalRuntimeRegistry.captureRemoteResourceSource(
          target: target, root: location.rootPath)) != nil
      else { return nil }
      return target
    }
  }

  /// The selected pane's record, only while it belongs to the displayed workspace and tab.
  func selectedPaneRecord(in context: ActionContextSnapshot) -> PaneContentRecord? {
    guard let graph, let tab = graph.workspaceStore.selectedTabStore.selectedTab,
      context.workspace?.id == graph.workspaceStore.selectedWorkspaceID,
      context.workspaceTab?.id == tab.id, let paneID = context.selectedPane?.id
    else { return nil }
    return tab.paneContents.first { $0.id == paneID }
  }

  private func sshPaletteTarget(in context: ActionContextSnapshot) -> TerminalContextTarget? {
    guard supports(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods),
      supports(Self.previewMethods), let graph,
      let workspaceID = context.workspace?.id, let tabID = context.workspaceTab?.id,
      let pane = context.selectedPane, pane.kind == .sshTerminal,
      graph.terminalRuntimeRegistry.managedSSHResource(for: pane.id)?.owner
        == graph.handshake.cursor.identity,
      let capability = graph.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: pane.id),
      capability.state == .ready, let sessionID = capability.sessionID
    else { return nil }
    let cwd = graph.terminalRuntimeRegistry.sshTrustedRemoteCWD(for: pane.id)
    let resolved = ResolvedTerminalContextSnapshot(
      workspaceID: workspaceID, workspaceTabID: tabID, paneContentID: pane.id,
      paneKind: .sshTerminal, resolvedAt: Date(),
      remoteConnectionGeneration: capability.generation,
      remoteCapabilitySessionID: sessionID, ssh: .init(remoteCWD: cwd))
    guard let target = SSHPaletteFileSource.target(
      from: resolved, nvim: graph.tools.sshNvimFileRegistration(in: context),
      tmux: graph.tools.sshTmuxRegistration(in: context)),
      (try? graph.terminalRuntimeRegistry.captureRemotePreviewSource(target: target)) != nil
    else { return nil }
    return target
  }

  func searchSSHFiles(
    _ query: RootSearchQuery, context: ActionContextSnapshot, folder: SSHPaletteFolder?,
    paletteSessionID: Int?
  ) async -> RootSearchSection? {
    await SSHPaletteFileSource.search(
      query, folder: folder,
      nvimPayload: graph?.tools.nvimFilePayload(in: context, paneKind: .sshTerminal),
      warmsBeforeTyping: paletteSessionID != nil
    ) { folder in
      requestSSHIndex(folder, paletteSessionID: paletteSessionID, context: context)
    }
  }

  /// The viewer's index request, for palette and panel alike: the owner reads the folder, only
  /// while `context`'s workspace and tab still focus it here.
  private func requestSSHIndex(
    _ folder: SSHPaletteFolder, paletteSessionID: Int?, context: ActionContextSnapshot
  ) -> SSHPaletteFileSource.IndexRequest? {
    guard let graph, supports(Self.sshSearchMethods) else { return nil }
    let presentation = presentationGeneration
    return sshIndexes.request(
      folder, paletteSessionID: paletteSessionID, registry: graph.terminalRuntimeRegistry,
      noise: graph.filesSettings.noise
    ) { [weak self, weak graph] in
      guard let self, let graph, self.presentationGeneration == presentation else { return nil }
      let current = graph.actionContext(focusedWindowID: context.focusedWindowID)
      guard current.workspace?.id == context.workspace?.id,
        current.workspaceTab?.id == context.workspaceTab?.id,
        self.sshPaletteFolder(in: current) == folder
      else { return nil }
      return graph.focusRevision
    }
  }

  func readSSHTree(
    target: TerminalContextTarget, request: SSHRemoteFilesRequest
  ) async throws -> SSHRemoteFilesResponse {
    guard let graph, let tab = graph.workspaceStore.selectedTabStore.selectedTab else {
      throw SSHRemoteFilesError.staleContext
    }
    let context = graph.actionContext()
    guard let root = ForwardedFilesTree.rootTarget(graph: graph, context: context),
      root.remoteContext == target, SSHRemoteFilesRequest.pathsEqual(root.rootPath, request.root)
    else { throw SSHRemoteFilesError.staleContext }
    let registry = graph.terminalRuntimeRegistry
    let generation = presentationGeneration
    // The repository root of the selected SSH diff pane: its own root, read only while selected.
    if let diff = tab.paneContents.first(where: { $0.id == context.selectedPane?.id }),
      diff.kind == .diff, case .remoteDiff(let location) = FocusedPaneFolder.resolve(diff)
    {
      guard request.method == .list || request.method == .resolve else {
        throw SSHRemoteFilesError.staleContext
      }
      let currentRevision: @MainActor @Sendable (PaneContentID) -> UInt64? = {
        [weak self, weak graph] _ in
        guard let self, let graph, self.presentationGeneration == generation,
          let current = graph.actionContext().selectedPane, current.id == diff.id,
          let currentRoot = ForwardedFilesTree.rootTarget(graph: graph, context: graph.actionContext()),
          currentRoot.hasSameRetargetIdentity(as: root)
        else { return nil }
        return graph.focusRevision
      }
      return try await registry.readCapturedRemotePreview(
        target: target, request: request,
        authorization: SSHCapturedPreviewReadAuthorization(
          previewPaneContentID: diff.id, sourceLaunchIdentity: location.launchIdentity,
          sourceIdentity: try registry.captureRemoteResourceSource(
            target: target, root: location.rootPath),
          focusRevision: graph.focusRevision, requiresStableTerminalFocus: false,
          currentFocusRevision: currentRevision))
    }
    if let preview = tab.paneContents.first(where: { $0.id == context.selectedPane?.id }),
      let location = preview.filePreviewContext?.location.remote, let runtime = previews.remoteRuntime,
      target == sshTreePreviewTarget(location, paneID: preview.id)
    {
      guard case .matched = runtime.prepareRecovery(location) else {
        throw SSHRemoteFilesError.staleContext
      }
      return try await runtime.readForTree(
        target: target, request: request,
        previewRequest: FilePreviewRuntimeLoadRequest(
          requestID: UUID().uuidString,
          identity: FilePreviewRequestIdentity(
            workspaceID: root.workspaceID, tabID: tab.id, paneID: preview.id,
            location: .remote(location), generation: .initial)))
    }

    let currentRevision: @MainActor @Sendable () -> UInt64? = { [weak self, weak graph] in
      guard let self, let graph, self.presentationGeneration == generation else { return nil }
      let context = graph.actionContext()
      guard let current = ForwardedFilesTree.rootTarget(graph: graph, context: context),
        current.hasSameRetargetIdentity(as: root)
      else { return nil }
      return graph.focusRevision
    }
    return try await registry.readSelectedRemoteFiles(
      target: target, request: request,
      authorization: SSHSelectedRemoteFilesAuthorization(
        sourceIdentity: try registry.captureRemotePreviewSource(target: target),
        selectionRevision: graph.focusRevision, currentSelectionRevision: currentRevision))
  }

  /// One poll of an SSH tree root through the owner, authorised like a listing of it for the selected
  /// terminal pane. A tree under a selected diff or file preview is not watched here.
  func pollSSHTree(_ scope: LocalFileTreeWatchScope, after: UInt64) async throws -> SSHFileWatchChanges {
    guard let graph else { throw SSHRemoteFilesError.unavailable }
    let context = graph.actionContext()
    guard let root = ForwardedFilesTree.rootTarget(graph: graph, context: context),
      let target = root.remoteContext, SSHRemoteFilesRequest.pathsEqual(root.rootPath, scope.rootPath),
      root.sourcePaneContentID == scope.sourcePaneContentID,
      context.selectedPane?.id == target.paneContentID
    else { throw SSHRemoteFilesError.staleContext }
    let registry = graph.terminalRuntimeRegistry
    let generation = presentationGeneration
    let currentRevision: @MainActor @Sendable () -> UInt64? = { [weak self, weak graph] in
      guard let self, let graph, self.presentationGeneration == generation else { return nil }
      guard let current = ForwardedFilesTree.rootTarget(graph: graph, context: graph.actionContext()),
        current.hasSameRetargetIdentity(as: root)
      else { return nil }
      return graph.focusRevision
    }
    let response = try await registry.readRemoteIndex(
      target: target,
      request: .watch(root: scope.rootPath, after: after, noise: graph.filesSettings.noise),
      selected: SSHSelectedRemoteFilesAuthorization(
        sourceIdentity: try registry.captureRemotePreviewSource(target: target),
        selectionRevision: graph.focusRevision, currentSelectionRevision: currentRevision))
    guard case .watched(let changes) = response else { throw SSHRemoteFilesError.protocolFailure }
    return changes
  }

  /// One poll of an SSH preview's folder through the owner, authorised for as long as the preview
  /// is visible with the same file, whichever pane has the focus.
  func pollSSHPreview(_ scope: LocalFilePreviewWatchScope, after: UInt64) async throws
    -> SSHFileWatchChanges
  {
    guard let graph, let location = scope.context.location.remote,
      let target = sshPreviewTarget(location)
    else { throw SSHRemoteFilesError.staleContext }
    let registry = graph.terminalRuntimeRegistry
    let generation = presentationGeneration
    let currentRevision: @MainActor @Sendable (PaneContentID) -> UInt64? = { [weak self] paneID in
      guard let self, let graph = self.graph, self.presentationGeneration == generation,
        graph.isDisplayed, graph.servicesAvailable,
        graph.workspaceStore.selectedWorkspaceID == scope.workspaceID,
        let tab = graph.workspaceStore.selectedTabStore.selectedTab, tab.id == scope.workspaceTabID,
        tab.isPaneVisible(paneID),
        tab.paneContents.first(where: { $0.id == paneID })?.filePreviewContext?.location
          == .remote(location)
      else { return nil }
      return 0
    }
    guard currentRevision(scope.paneID) != nil else { throw SSHRemoteFilesError.staleContext }
    let response = try await registry.readRemoteIndex(
      target: target,
      request: .watchPaths(
        root: scope.recoveryRootPath, after: after, noise: graph.filesSettings.noise),
      captured: SSHCapturedPreviewReadAuthorization(
        previewPaneContentID: scope.paneID, sourceLaunchIdentity: location.launchIdentity,
        sourceIdentity: try registry.captureRemoteResourceSource(
          target: target, root: scope.recoveryRootPath),
        focusRevision: 0, requiresStableTerminalFocus: false,
        currentFocusRevision: currentRevision))
    guard case .watched(let changes) = response else { throw SSHRemoteFilesError.protocolFailure }
    return changes
  }

  func openSSHFilePreview(
    _ location: RemoteFileLocation, context: ActionContextSnapshot
  ) -> FilePreviewActionResult {
    guard let source = sshSource(location.sourcePaneContentID)?.pane,
      let resource = source.sshTerminalContext?.serverResource,
      let sessionID = sshPreviewTarget(location)?.remoteCapabilitySessionID
    else { return .unavailable(Self.unavailable) }
    return openSSHPreview(
      path: location.path, root: location.rootPath, source: source, resource: resource,
      sessionID: sessionID, context: context)
  }

  func openSSHSearchPreview(_ request: ActionRequest, focusedWindowID: String?) async
    -> ActionDispatchResult
  {
    guard let graph, graph.sessionWriter.acceptsStructuralActions else {
      return SSHPaletteFileSource.previewUnavailable
    }
    let context = graph.actionContext(focusedWindowID: focusedWindowID)
    guard let folder = sshPaletteFolder(in: context), case let target = folder.target,
      case .string(let paneID) = request.payload["pane_id"],
      paneID == target.paneContentID.rawValue,
      case .string(let sessionID) = request.payload["session_id"],
      sessionID == target.remoteCapabilitySessionID,
      case .string(let root) = request.payload["root_path"],
      SSHRemoteFilesRequest.pathsEqual(folder.root, root),
      case .string(let path) = request.payload["path"],
      let source = sshSource(target.paneContentID)?.pane,
      let resource = source.sshTerminalContext?.serverResource
    else { return SSHPaletteFileSource.previewUnavailable }
    switch await openSSHPreviewAsync(
      path: path, root: root, source: source, resource: resource,
      sessionID: sessionID, context: context)
    {
    case .succeeded:
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    case .unavailable(let reason): return .unavailable(reason)
    case .failed(let failure): return .failed(failure)
    }
  }

  func openSSHPreview(
    path: String, root: String, line: Int? = nil, source: PaneContentRecord,
    resource: ServerSSHConnectionResource, sessionID: String, context: ActionContextSnapshot
  ) -> FilePreviewActionResult {
    guard
      let location = capturedSSHLocation(
        path: path, root: root, source: source, resource: resource, sessionID: sessionID)
    else { return .unavailable(Self.unavailable) }
    return openPreview(.remote(location), line: line, context: context)
  }

  /// Returns once the preview is open, for the caller that must run after it holds the keyboard.
  private func openSSHPreviewAsync(
    path: String, root: String, source: PaneContentRecord,
    resource: ServerSSHConnectionResource, sessionID: String, context: ActionContextSnapshot
  ) async -> FilePreviewActionResult {
    guard
      let location = capturedSSHLocation(
        path: path, root: root, source: source, resource: resource, sessionID: sessionID),
      let opener = previewOpener(in: context)
    else { return .unavailable(Self.unavailable) }
    return await opener.open(.remote(location), line: nil, context: context)
  }

  private func capturedSSHLocation(
    path: String, root: String, source: PaneContentRecord,
    resource: ServerSSHConnectionResource, sessionID: String
  ) -> RemoteFileLocation? {
    guard let graph, let identity = source.sshTerminalContext?.launchIdentity,
      graph.terminalRuntimeRegistry.managedSSHResource(for: source.id) == resource,
      let location = try? RemoteFileLocation(
        sourcePaneContentID: source.id, launchIdentity: identity,
        rootPath: root, path: path),
      let target = sshPreviewTarget(location), target.remoteCapabilitySessionID == sessionID,
      let runtime = previews.remoteRuntime
    else { return nil }
    do {
      try runtime.capture(location, target: target)
      guard runtime.isCurrent(location) else { return nil }
    } catch {
      return nil
    }
    return location
  }

  func sshTreePreviewTarget(
    _ location: RemoteFileLocation, paneID: PaneContentID
  ) -> TerminalContextTarget? {
    if case .failed = previews.model(for: paneID)?.state { return nil }
    return sshPreviewTarget(location)
  }

  private func sshPreviewTarget(_ location: RemoteFileLocation) -> TerminalContextTarget? {
    guard let graph, graph.isDisplayed, graph.servicesAvailable,
      let source = sshSource(location.sourcePaneContentID),
      let ssh = source.pane.sshTerminalContext, ssh.launchIdentity == location.launchIdentity,
      let resource = ssh.serverResource, resource.owner == graph.handshake.cursor.identity
    else { return nil }
    return graph.terminalRuntimeRegistry.managedSSHPreviewContext(
      location, resource: resource, workspaceID: source.workspaceID, tabID: source.tabID
    )?.contextTarget
  }

  /// The source may sit in any tab or workspace, like the owner's: a preview recovered to another
  /// SSH pane keeps reading through it.
  func sshSource(
    _ paneID: PaneContentID
  ) -> (pane: PaneContentRecord, workspaceID: WorkspaceID, tabID: WorkspaceTabID)? {
    guard let owner = graph?.workspaceStore.workspace(containingPaneContentID: paneID),
      let tabID = owner.workspaceTabID,
      let pane = owner.tabStore.tabs.first(where: { $0.id == tabID })?.paneContents
        .first(where: { $0.id == paneID })
    else { return nil }
    return (pane, owner.workspaceID, tabID)
  }

  private func openPreview(
    _ location: FilePreviewLocation, line: Int? = nil, context: ActionContextSnapshot
  ) -> FilePreviewActionResult {
    previewOpener(in: context)?.start(location, line: line, context: context)
      ?? .unavailable(Self.unavailable)
  }

  /// Nil unless the context is the tab this graph shows and the owner serves previews.
  private func previewOpener(in context: ActionContextSnapshot) -> FilePreviewOpener? {
    guard let graph, supports(Self.previewMethods),
      let tabID = context.workspaceTab?.id,
      let workspaceID = context.workspace?.id,
      workspaceID == graph.workspaceStore.selectedWorkspaceID,
      graph.workspaceStore.selectedTabStore.selectedTabID == tabID
    else { return nil }
    var opener = graph.filePreviewOpener()
    opener.arrived = { [weak self] paneID in self?.refreshPreviewIfFailed(paneID) }
    return opener
  }

  func liveCommentTarget(
    _ comment: ComposerSourceComment, location: RemoteFileLocation, tabID: WorkspaceTabID
  ) -> TerminalContextTarget? {
    guard let graph, supports(Self.previewMethods),
      graph.workspaceStore.selectedTabStore.selectedTabID == tabID,
      let live = sshPreviewTarget(location),
      let target = comment.remoteTarget?.rebindingManagedSSHConnection(to: live),
      (try? graph.terminalRuntimeRegistry.captureRemoteResourceSource(target: target, root: location.rootPath)) != nil
    else { return nil }
    return target
  }

  func openSSHComment(_ comment: ComposerSourceComment, tabID: WorkspaceTabID) -> FilePreviewActionResult {
    guard let graph, let location = boundSSHCommentLocation(comment, tabID: tabID)
    else { return .unavailable(Self.unavailable) }
    return openPreview(.remote(location), context: graph.actionContext())
  }

  /// Returns once the preview is open, for the caller that must run after it holds the keyboard.
  func openSSHCommentAsync(
    _ comment: ComposerSourceComment, tabID: WorkspaceTabID
  ) async -> FilePreviewActionResult {
    guard let graph, let location = boundSSHCommentLocation(comment, tabID: tabID),
      let opener = previewOpener(in: graph.actionContext())
    else { return .unavailable(Self.unavailable) }
    return await opener.open(.remote(location), line: nil, context: graph.actionContext())
  }

  private func boundSSHCommentLocation(
    _ comment: ComposerSourceComment, tabID: WorkspaceTabID
  ) -> RemoteFileLocation? {
    guard let graph, let location = comment.location.remote,
      let target = liveCommentTarget(comment, location: location, tabID: tabID),
      graph.workspaceStore.selectedTabStore.selectedTabID == tabID,
      let remoteRuntime = previews.remoteRuntime,
      (try? remoteRuntime.bindComment(location, target: target)) != nil
    else { return nil }
    return location
  }

  /// Reopening an unchanged pane skips reconciliation, so a preview that failed before
  /// its SSH helper was ready keeps its error until it is refreshed.
  private func refreshPreviewIfFailed(_ paneID: PaneContentID) {
    guard let model = previews.model(for: paneID), case .failed = model.state else { return }
    Task { [weak self, weak model] in
      guard let self, let model, previews.model(for: paneID) === model else { return }
      _ = await previews.refresh(paneID: paneID)
      tree.reconcile()
    }
  }

  func previewActions() -> FilePreviewActionHandlers {
    let external = FilePreviewExternalActions(
      modelLookup: previews.model(for:), allowsViewerPaths: false,
      copyToPasteboard: (graph?.pasteboard ?? .general).textWriter())
    return FilePreviewActionHandlers(
      openChooser: { _ in .unavailable(Self.unavailable) },
      createOrFocusPreview: { [weak self] location, line, context in
        self?.openPreview(location, line: line, context: context) ?? .unavailable(Self.unavailable)
      },
      createOrFocusPreviewAsync: { [weak self] location, line, context in
        await self?.openPreviewAsync(location, line: line, context: context)
          ?? .unavailable(Self.unavailable)
      },
      refresh: { [weak self] target in
        guard let self, supports(Self.previewMethods) else { return .unavailable(Self.unavailable) }
        let id = PaneContentID(target.paneID)
        guard let model = previews.model(for: id) else { return .unavailable(Self.unavailable) }
        Task { [weak self] in
          guard let self, previews.model(for: id) === model else { return }
          _ = await previews.refresh(paneID: id)
          tree.reconcile()
        }
        return .succeeded
      },
      copyPath: external.copyPath,
      copySelectionAvailability: external.copySelectionAvailability,
      copySelection: external.copySelection,
      localActionAvailability: external.localActionAvailability,
      revealInFinder: external.reveal,
      openExternally: external.open,
      openRemoteSibling: { [weak self] target, path, context in
        // The host comes from the clicked pane's own location; the payload only names a path.
        guard let self,
          let sibling = previews.model(for: PaneContentID(target.paneID))?.context.location.remote?
            .sibling(at: path)
        else { return .unavailable(Self.unavailable) }
        return openSSHFilePreview(sibling, context: context)
      },
      downloadAvailability: { [weak self] target in
        guard let self, supports(Self.previewMethods), downloads?() != nil else {
          return .unavailable(Self.unavailable)
        }
        let model = previews.model(for: PaneContentID(target.paneID))
        return FilePreviewDownloadService.availability(
          of: model?.context.location, forwarded: true, state: model?.state ?? .idle)
      },
      download: { [weak self] target in
        guard let self, supports(Self.previewMethods), let graph, let service = downloads?(),
          let location = previews.model(for: PaneContentID(target.paneID))?.context.location,
          FilePreviewDownloadService.isAvailable(location, forwarded: true)
        else { return .unavailable(Self.unavailable) }
        return service.download(location, serverID: graph.serverID) {
          try await graph.filePreviewDownloadReader(location)
        }
      })
  }
}

private struct ForwardedFilePreviewPane: View {
  let graph: ForwardedWorkspaceGraph
  let request: PaneContentRenderRequest

  var body: some View {
    if graph.sessionWriter.acceptsStructuralActions,
      graph.files.supports(ForwardedFilesRuntime.previewMethods)
    {
      FilePreviewRuntimePaneBridge(
        request: request, runtimeStore: graph.files.previews,
        composerProjection: graph.composerProjection(for:),
        sourceCommentActions: graph.sharedComposerComments(for: request.workspaceTabID) == nil
          ? .unavailable : graph.files.commentBridge.actions,
        allowsViewerPaths: false, downloadsForwardedFiles: true,
        dispatch: { graph.dispatch($0) })
    } else {
      ThemedUnavailableView("Preview unavailable", systemImage: "doc")
    }
  }
}

extension ForwardedWorkspaceGraph {
  /// Changes when the palette's workspace does: the graph, its presentation, the workspace or the tab.
  var paletteWorkspaceIdentity: AnyHashable {
    AnyHashable([
      AnyHashable(id), AnyHashable(files.presentationGeneration),
      AnyHashable(workspaceStore.selectedWorkspaceID), AnyHashable(tabStripModel.selectedTabID),
    ])
  }
}

extension IbudoRuntime {
  var paletteWorkspaceIdentity: AnyHashable {
    guard case .forwarded(let graph) = workspaceServices else { return workspaceServicesIdentity }
    return graph.paletteWorkspaceIdentity
  }

  var forwardedFiles: ForwardedFilesRuntime? {
    guard case .forwarded(let graph) = workspaceServices, remoteServers.isCurrent(graph) else {
      return nil
    }
    return graph.files
  }
}

extension ForwardedFilesRuntime {
  static var unavailablePresentation: FileTreePanelPresentation {
    var presentation = FileTreePanelPresentation(
      state: FileTreePanelState(directoryState: .unavailable(.serverOffline)),
      searchSnapshot: nil, isRefreshing: false, compactFailure: nil)
    presentation.allowsViewerPaths = false
    presentation.allowsSearch = false
    return presentation
  }
}
