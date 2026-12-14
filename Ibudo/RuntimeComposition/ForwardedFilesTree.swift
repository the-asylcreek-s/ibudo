import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import Observation

@MainActor @Observable
final class ForwardedFilesTree {
  private static let scanBudget = FileSearchScannerBudget()
  private let store: FileTreeRuntimeStore
  private let service: ServerFilesService
  private weak var graph: ForwardedWorkspaceGraph?
  private var target: FileTreeRuntimeTarget?
  @ObservationIgnored var onRootChanged: (() -> Void)?
  private var visibleTarget: FileTreeRuntimeTarget?
  private var visibleReason: FileTreeUnavailableReason?
  private var visibleTabID: WorkspaceTabID?
  private var scan: LocalFileSearchIndexResult?
  @ObservationIgnored private var lastPaletteSearchSession: Int?
  @ObservationIgnored private var indexTask: Task<LocalFileSearchIndexResult, Never>?
  @ObservationIgnored private var watchSearchRefreshTask: Task<Void, Never>?
  @ObservationIgnored private var nextWatchRefreshAt: ContinuousClock.Instant?
  @ObservationIgnored private var watchTask: Task<Void, Never>?
  @ObservationIgnored private var watchSubscription: (any LocalFileWatchSubscription)?
  /// Keeps the scan fresh while no Files panel watches the root, so a palette can reuse it.
  @ObservationIgnored private var searchWatchTask: Task<Void, Never>?
  @ObservationIgnored private var searchWatchIsLive = false
  @ObservationIgnored private var queryTask: Task<Void, Never>?
  private var querySnapshot: FileTreePanelSearchSnapshot?
  private var searchGeneration = UUID()

  init(graph: ForwardedWorkspaceGraph, service: ServerFilesService) {
    self.graph = graph
    self.service = service
    // The graph's handshake already names the owner; asking the server again costs a round trip per listing.
    let owner = graph.handshake.cursor.identity
    store = FileTreeRuntimeStore(loader: { await service.list($0, owner: owner) }, traceRecorder: nil)
    store.serverFiles = service
    store.configureRemote(
      loader: { [weak graph] target, request in
        await RemoteFileTreeLoader.list(target: target, request: request) { target, rpc in
          guard let graph else { throw SSHRemoteFilesError.unavailable }
          return try await graph.files.readSSHTree(target: target, request: rpc)
        }
      },
      resolver: { [weak graph] target, rpc in
        guard let graph, rpc.method == .resolve else { throw SSHRemoteFilesError.staleContext }
        return try await graph.files.readSSHTree(target: target, request: rpc)
      },
      launchIdentity: { [weak graph] paneID in
        graph?.workspaceStore.selectedTabStore.selectedTab?.paneContents
          .first { $0.id == paneID }?.sshTerminalContext?.launchIdentity
      })
    store.targetOverride = { [weak graph] context in
      guard let graph, case .target(let target) = Self.resolveRoot(graph: graph, context: context)
      else { return nil }
      return target
    }
    store.unavailableReasonOverride = { [weak graph] context in
      guard let graph,
        case .unavailable(let reason) = Self.resolveRoot(graph: graph, context: context)
      else { return .noTerminalContext }
      return reason
    }
  }

  enum RootResolution {
    case target(FileTreeRuntimeTarget)
    case unavailable(FileTreeUnavailableReason)
  }

  /// The panel shows the folder of the focused pane and never borrows another pane's.
  /// The pane records come from the owner's layout.
  static func resolveRoot(
    graph: ForwardedWorkspaceGraph, context: ActionContextSnapshot
  ) -> RootResolution {
    guard let tab = graph.workspaceStore.selectedTabStore.selectedTab,
      let tabID = context.workspaceTab?.id, tabID == tab.id,
      let workspaceID = context.workspace?.id,
      workspaceID == graph.workspaceStore.selectedWorkspaceID
    else { return .unavailable(.noTerminalContext) }
    guard let selected = tab.paneContents.first(where: { $0.id == context.selectedPane?.id })
    else { return .unavailable(.noFolder) }
    switch FocusedPaneFolder.resolve(selected) {
    case .terminal:
      return localTerminalTarget(
        graph: graph, context: context, tab: tab, sourceID: selected.id,
        workspaceID: workspaceID, tabID: tabID
      ).map { .target($0) } ?? .unavailable(.noTerminalContext)
    case .sshTerminal:
      return sshTarget(
        graph: graph, tab: tab, selected: selected, preview: nil, workspaceID: workspaceID,
        tabID: tabID)
    case .remotePreview(let preview):
      return sshTarget(
        graph: graph, tab: tab, selected: selected, preview: preview, workspaceID: workspaceID,
        tabID: tabID)
    case .local(let path, let title, let index):
      return .target(
        FileTreeRuntimeTarget(
          workspaceID: workspaceID, workspaceTabID: tabID, sourcePaneContentID: selected.id,
          sourcePaneTitle: title, sourcePaneIndex: index, rootPath: path))
    case .remoteDiff(let diffRoot):
      return sshTarget(
        graph: graph, tab: tab, selected: selected, preview: diffRoot, workspaceID: workspaceID,
        tabID: tabID)
    case .none:
      return .unavailable(.noFolder)
    }
  }

  /// The tree target for the focused pane, if it has one.
  static func rootTarget(
    graph: ForwardedWorkspaceGraph, context: ActionContextSnapshot
  ) -> FileTreeRuntimeTarget? {
    guard case .target(let target) = resolveRoot(graph: graph, context: context) else { return nil }
    return target
  }

  /// Where a file opened without a root lands: the focused terminal, else the last one.
  static func localTerminalRoot(
    graph: ForwardedWorkspaceGraph, context: ActionContextSnapshot
  ) -> FileTreeRuntimeTarget? {
    guard let tab = graph.workspaceStore.selectedTabStore.selectedTab,
      let tabID = context.workspaceTab?.id, tabID == tab.id,
      let workspaceID = context.workspace?.id,
      workspaceID == graph.workspaceStore.selectedWorkspaceID
    else { return nil }
    let selected = tab.paneContents.first { $0.id == context.selectedPane?.id }
    guard
      let sourceID = selected?.kind == .terminal
        ? selected?.id : context.lastTerminalLikePane?.id ?? selected?.id
    else { return nil }
    return localTerminalTarget(
      graph: graph, context: context, tab: tab, sourceID: sourceID, workspaceID: workspaceID,
      tabID: tabID)
  }

  private static func sshTarget(
    graph: ForwardedWorkspaceGraph, tab: WorkspaceTabRecord, selected: PaneContentRecord,
    preview: RemoteFileLocation?, workspaceID: WorkspaceID, tabID: WorkspaceTabID
  ) -> RootResolution {
    let sourceID = preview?.sourcePaneContentID ?? selected.id
    let source = tab.paneContents.first { $0.id == sourceID }
    guard let launch = source?.sshTerminalContext?.launchIdentity else {
      return .unavailable(.remoteUnavailable)
    }
    if let preview {
      // A failed or relaunched preview owns no tree; only a focused SSH pane uses its live cwd.
      guard let target = graph.files.sshTreePreviewTarget(preview, paneID: selected.id) else {
        return .unavailable(.remoteUnavailable)
      }
      return .target(
        FileTreeRuntimeTarget(
          workspaceID: workspaceID, workspaceTabID: tabID, sourcePaneContentID: sourceID,
          sourcePaneTitle: "SSH", sourcePaneIndex: source?.displayIndex, rootPath: preview.rootPath,
          remoteContext: target, launchIdentity: launch))
    }
    guard let resolved = graph.liveSSHContext(paneID: sourceID, tabID: tabID),
      let target = FileTreeRuntimeTarget.ssh(
        resolved, launchIdentity: launch, sourcePaneIndex: source?.displayIndex, preview: nil)
    else { return .unavailable(.remoteUnavailable) }
    return .target(target)
  }

  private static func localTerminalTarget(
    graph: ForwardedWorkspaceGraph, context: ActionContextSnapshot, tab: WorkspaceTabRecord,
    sourceID: PaneContentID, workspaceID: WorkspaceID, tabID: WorkspaceTabID
  ) -> FileTreeRuntimeTarget? {
    let source = tab.paneContents.first { $0.id == sourceID }
    let resolved = context.lastTerminalLikePane?.resolvedTerminalContext
    let toolDirectory = resolved?.paneContentID == sourceID
      ? resolved?.localCWD.flatMap { try? FileTreePolicy.validateLocalAbsolutePath($0) } : nil
    let directory = toolDirectory ?? source.flatMap { graph.ownerDirectory(for: $0)?.path }
    guard
      let path = (directory.flatMap { try? FileTreePolicy.validateLocalAbsolutePath($0) })
        ?? (try? FileTreePolicy.validateLocalAbsolutePath(graph.handshake.info.home))
    else { return nil }
    return FileTreeRuntimeTarget(
      workspaceID: workspaceID, workspaceTabID: tabID, sourcePaneContentID: sourceID,
      sourcePaneTitle: source?.effectiveTitle, sourcePaneIndex: source?.displayIndex, rootPath: path
    )
  }

  func reconcile() {
    guard let graph,
      graph.files.supports(ForwardedFilesRuntime.treeMethods)
        || graph.files.supports(ForwardedFilesRuntime.searchMethods)
    else {
      invalidate()
      return
    }
    let context = graph.actionContext()
    let next = Self.rootTarget(graph: graph, context: context)
    let rootChanged = !Self.sameRoot(target, next)
    defer { if rootChanged { onRootChanged?() } }
    if rootChanged {
      target = next
      clearSearch()
    }
    let panelTabID = context.activePanelMode == .files
      && graph.files.supports(ForwardedFilesRuntime.treeMethods) ? context.workspaceTab?.id : nil
    let visible = panelTabID == nil ? nil : next
    var reason: FileTreeUnavailableReason?
    if panelTabID != nil, visible == nil,
      case .unavailable(let unavailable) = Self.resolveRoot(graph: graph, context: context)
    {
      reason = unavailable
    }
    guard !Self.sameRoot(visibleTarget, visible) || visibleReason != reason
      || visibleTabID != panelTabID
    else {
      // The same folder under another pane keeps its tree; the header and the read target follow.
      if let visible, let panelTabID, visible != visibleTarget {
        visibleTarget = visible
        Task { [store] in
          await store.reconcileSelectedTab(context: context, liveTabIDs: [panelTabID])
        }
      }
      return
    }
    visibleTarget = visible
    visibleReason = reason
    visibleTabID = panelTabID
    stopWatch()
    queryTask?.cancel()
    querySnapshot = nil
    // Hiding the panel drops the models; moving between roots keeps them and their expansion.
    guard let panelTabID else {
      store.removeAll()
      return
    }

    let scope = visible.flatMap {
      try? LocalFileWatchScope.treeRoot(
        workspaceID: $0.workspaceID, workspaceTabID: $0.workspaceTabID,
        rootPath: $0.rootPath, sourcePaneContentID: $0.sourcePaneContentID)
    }
    let canWatch = visible?.remoteContext == nil
      && graph.files.supports(ForwardedFilesRuntime.watchMethods)
    watchTask = Task { [weak self, store, service] in
      guard !Task.isCancelled else { return }
      await store.reconcileSelectedTab(context: context, liveTabIDs: [panelTabID])
      guard canWatch, !Task.isCancelled, let scope,
        let model = store.model(for: panelTabID)
      else { return }
      let subscription = await LocalFileWatchService(
        source: ServerFilesWatchSource(service: service)
      )
      .startWatching(scope)
      defer { subscription.stop() }
      guard !Task.isCancelled else { return }
      self?.searchWatchTask?.cancel()
      self?.searchWatchTask = nil
      self?.searchWatchIsLive = false
      self?.watchSubscription = subscription
      var hasBaseline = false
      for await item in subscription.items {
        guard !Task.isCancelled, let self, store.model(for: panelTabID) === model
        else { return }
        guard case .event(let event) = item else { continue }
        // The first replay closes the gap between listing and subscription.
        if hasBaseline || scan != nil || indexTask != nil { scheduleWatchedSearchRefresh() }
        hasBaseline = true
        if event.kind == .directoryChanges {
          let decision = FileWatchRoutingPolicy.routeTreeEvent(event, panelState: model.state)
          model.invalidateDirectoryListings(for: event)
          for key in decision.refreshKeys {
            guard !Task.isCancelled else { return }
            // An earlier refresh may have pruned this folder, for example when its branch was deleted.
            guard key.directoryPath == model.state.rootContext?.rootPath
              || model.isExpandedDirectoryPath(key.directoryPath)
            else { continue }
            await model.refreshForFileWatch(path: key.directoryPath)
          }
        } else {
          await model.revalidateRootAndExpandedDirectories(forFileWatch: true)
        }
      }
    }
  }

  func invalidate() {
    target = nil
    visibleTarget = nil
    visibleReason = nil
    visibleTabID = nil
    stopWatch()
    store.removeAll()
    clearSearch()
  }

  private func stopWatch() {
    watchTask?.cancel()
    watchTask = nil
    watchSubscription?.stop()
    watchSubscription = nil
  }

  private func invalidateSearchResults() {
    let previousQuery = querySnapshot
    clearSearch()
    if let previousQuery { updateSearch(previousQuery.query, identity: previousQuery.identity) }
  }

  private func scheduleWatchedSearchRefresh() {
    guard watchSearchRefreshTask == nil, scan != nil || indexTask != nil else { return }
    watchSearchRefreshTask = Task { [weak self, indexTask] in
      _ = await indexTask?.value
      // A busy root pauses between rebuilds; a quiet one refreshes at once.
      if let resumeAt = self?.nextWatchRefreshAt {
        try? await ContinuousClock().sleep(until: resumeAt)
      }
      guard !Task.isCancelled, let self else { return }
      watchSearchRefreshTask = nil
      scan = nil
      if let snapshot = querySnapshot, !snapshot.query.normalizedText.isEmpty {
        updateSearch(snapshot.query, identity: snapshot.identity, preservingResults: true)
      } else {
        querySnapshot = nil
      }
    }
  }

  private static func sameRoot(
    _ current: FileTreeRuntimeTarget?, _ next: FileTreeRuntimeTarget?
  ) -> Bool {
    guard let current, let next else { return current == nil && next == nil }
    return current.hasSameTreeIdentity(as: next)
  }

  /// Started with the scan, so the baseline event closes no gap and only later events refresh it.
  /// The Files panel's own watch, when there is one, covers the same root.
  private func watchRootForSearch(_ target: FileTreeRuntimeTarget) {
    guard searchWatchTask == nil, watchSubscription == nil,
      graph?.files.supports(ForwardedFilesRuntime.watchMethods) == true,
      let scope = try? LocalFileWatchScope.treeRoot(
        workspaceID: target.workspaceID, workspaceTabID: target.workspaceTabID,
        rootPath: target.rootPath, sourcePaneContentID: target.sourcePaneContentID)
    else { return }
    searchWatchTask = Task { [weak self, service] in
      let subscription = await LocalFileWatchService(
        source: ServerFilesWatchSource(service: service)
      )
      .startWatching(scope)
      defer { subscription.stop() }
      guard !Task.isCancelled else { return }
      var hasBaseline = false
      for await item in subscription.items {
        guard !Task.isCancelled, let self else { return }
        guard case .event = item else { continue }
        if hasBaseline {
          scheduleWatchedSearchRefresh()
        } else {
          hasBaseline = true
          searchWatchIsLive = true
        }
      }
      if !Task.isCancelled {
        self?.searchWatchIsLive = false
        self?.searchWatchTask = nil
      }
    }
  }

  private func clearSearch() {
    searchWatchTask?.cancel()
    searchWatchTask = nil
    searchWatchIsLive = false
    searchGeneration = UUID()
    watchSearchRefreshTask?.cancel()
    watchSearchRefreshTask = nil
    nextWatchRefreshAt = nil
    indexTask?.cancel()
    indexTask = nil
    scan = nil
    queryTask?.cancel()
    queryTask = nil
    querySnapshot = nil
  }

  var rootPath: String? { target?.rootPath }

  private var model: FileTreeRuntimeModel? {
    visibleTabID.flatMap { store.model(for: $0) }
  }

  func presentation() -> FileTreePanelPresentation {
    var result = makeFileTreePanelPresentation(
      treeState: model?.state
        ?? FileTreePanelState(directoryState: .unavailable(visibleReason ?? .remoteUnavailable)),
      searchSnapshot: searchIdentity.map {
        querySnapshot
          ?? FileTreePanelSearchSnapshot(
            identity: $0, status: scan?.status ?? .idle, query: FileSearchQuery(rawText: ""),
            results: [])
      },
      searchWorkIdentities: [])
    if let graph {
      result.remoteHelperRetryAvailable = graph.remoteHelperRetryTarget(graph.actionContext()) != nil
      if let root = result.state.rootContext {
        let context = graph.actionContext()
        result.offerNvimOpen(
          graph.tools.nvimFilePayload(in: context, paneKind: root.isRemote ? .sshTerminal : .terminal),
          context: context)
      }
    }
    result.allowsViewerPaths = false
    result.allowsPreview = graph?.files.supports(ForwardedFilesRuntime.previewMethods) == true
    result.allowsSearch = target?.remoteContext == nil
      && graph?.files.supports(ForwardedFilesRuntime.searchMethods) == true
    if let graph, let root = result.state.rootContext, root.isRemote,
      let resource = graph.terminalRuntimeRegistry.managedSSHResource(for: root.sourcePaneContentID),
      resource.owner == graph.handshake.cursor.identity,
      let profileID = UUID(uuidString: resource.profileID),
      graph.managedSSHCopyInventory.matches(root.sourcePaneContentID, profileID: profileID)
    {
      result.uploadProfileID = profileID
    }
    return result
  }

  func select(_ id: FileTreeEntryID?) { model?.select(id) }

  private var searchIdentity: FileTreePanelSearchIdentity? {
    guard graph?.files.supports(ForwardedFilesRuntime.searchMethods) == true,
      let root = model?.state.rootContext, !root.isRemote
    else { return nil }
    return FileTreePanelSearchIdentity(
      workspaceID: root.workspaceID, workspaceTabID: root.workspaceTabID, rootPath: root.rootPath,
      sourcePaneContentID: root.sourcePaneContentID, rootGeneration: root.contextGeneration)
  }

  func updateSearch(_ query: FileSearchQuery, identity: FileTreePanelSearchIdentity) {
    updateSearch(query, identity: identity, preservingResults: false)
  }

  private func updateSearch(
    _ query: FileSearchQuery, identity: FileTreePanelSearchIdentity, preservingResults: Bool
  ) {
    guard !Task.isCancelled, searchIdentity == identity else { return }
    queryTask?.cancel()
    if !preservingResults {
      querySnapshot = FileTreePanelSearchSnapshot(
        identity: identity, status: scan?.status ?? .queued, query: query, results: [],
        isSearching: !query.normalizedText.isEmpty)
    }
    guard !query.normalizedText.isEmpty else { return }
    queryTask = Task { [weak self] in
      guard let self, let index = await index(for: identity.workspaceTabID),
        let root = index.rootIdentity
      else { return }
      let ranked = try? await FileSearchQueryService().query(
        records: index.records, root: root, query: query, limit: query.limit)
      guard !Task.isCancelled, self.searchIdentity == identity else { return }
      querySnapshot = FileTreePanelSearchSnapshot(
        identity: identity, status: index.status, query: query, results: ranked?.results ?? [],
        hasAcceptedQueryPresentation: ranked != nil)
    }
  }

  /// `retryingFailedScan` is for callers with no palette session to retire a failed scan, such as
  /// local control: a scan that failed or was unavailable is dropped, so the owner is asked again.
  func index(
    for tabID: WorkspaceTabID, paletteSessionID: Int? = nil, retryingFailedScan: Bool = false
  ) async -> LocalFileSearchIndexResult? {
    guard !Task.isCancelled, graph?.files.supports(ForwardedFilesRuntime.searchMethods) == true,
      let target, target.workspaceTabID == tabID, target.remoteContext == nil
    else { return nil }
    if retryingFailedScan, scan?.searchFailed == true { invalidateSearchResults() }
    if let paletteSessionID, lastPaletteSearchSession != paletteSessionID {
      if case .failed? = scan?.status {
        invalidateSearchResults()
      } else if watchSubscription == nil, !searchWatchIsLive,
        scan != nil || lastPaletteSearchSession != nil
      {
        // Nothing reports changes under the root, so the scan may be stale.
        invalidateSearchResults()
      }
      lastPaletteSearchSession = paletteSessionID
    }
    // Palette keystrokes can use the completed scan while a watch refresh waits.
    if let scan { return scan }
    let generation = searchGeneration
    let task: Task<LocalFileSearchIndexResult, Never>
    if let indexTask {
      task = indexTask
    } else {
      let request = LocalFileSearchIndexRequest(
        workspaceID: target.workspaceID, workspaceTabID: tabID, rootPath: target.rootPath,
        sourcePaneContentID: target.sourcePaneContentID, budget: Self.scanBudget)
      task = Task { [weak self, service] in
        let startedAt = ContinuousClock.now
        let result = await service.rebuild(request)
        if let self, generation == searchGeneration {
          indexTask = nil
          scan = result
          let completedAt = ContinuousClock.now
          nextWatchRefreshAt = completedAt + max(.seconds(1), (completedAt - startedAt) * 10)
        }
        return result
      }
      indexTask = task
      watchRootForSearch(target)
    }
    let result = await task.value
    return !Task.isCancelled && generation == searchGeneration ? result : nil
  }

  func actions() -> FileTreeActionHandlers {
    let external = FileTreeExternalActions(
      copyToPasteboard: (graph?.pasteboard ?? .general).textWriter())
    let rootAvailability: ActionAvailabilityEvaluator = { [weak self] _, _ in
      MainActor.assumeIsolated {
        self?.rootPath == nil
          ? .unavailable(
            ActionUnavailable(
              reason: "No Files panel root is available.",
              diagnosticCode: "missing_file_tree_root"))
          : .available
      }
    }
    return FileTreeActionHandlers(
      availability: rootAvailability,
      toggleAvailability: { request, context in
        let panel = FileTreeActionHandlers.activeFilesPanelAvailability(request, context)
        return panel == .available ? rootAvailability(request, context) : panel
      },
      refresh: { [weak self] target, context in
        guard let self else { return .unavailable(ForwardedFilesRuntime.unavailable) }
        if target.path == nil || target.path == model?.state.rootContext?.rootPath {
          invalidateSearchResults()
        }
        return store.refresh(target, context: context)
      },
      openPreview: { [weak self] target, context in
        guard let self, let graph else { return .unavailable(ForwardedFilesRuntime.unavailable) }
        guard graph.files.supports(ForwardedFilesRuntime.previewMethods) else {
          // The listing already identifies folders. Expanding one only needs files.list/page.
          return store.openPreview(target, context: context) { _, _ in
            .unavailable(ForwardedFilesRuntime.unavailable)
          }
        }
        return store.performServerAction(target, context: context, followsLinkedFiles: true) {
          [weak graph] in
          let result = self.store.openPreview(
            target, context: context, openRemotePreview: { location, context in
              graph?.files.openSSHFilePreview(location, context: context)
                ?? .unavailable(ForwardedFilesRuntime.unavailable)
            }
          ) { location, context in
            guard let graph else { return .unavailable(ForwardedFilesRuntime.unavailable) }
            var payload: [String: ActionPayload] = ["path": .string(location.path)]
            if let root = location.rootPath { payload["root_path"] = .string(root) }
            return graph.dispatch(
              ActionRequest(id: "file_preview.open", payload: payload), context: context
            )
            .filePreviewActionResult
          }
          switch result {
          case .unavailable(let refusal) where !refusal.isRemoteWorkspaceRefusal:
            GestureFailurePresenter.report(result: refusal.diagnosticCode)
          case .failed(let failure): GestureFailurePresenter.report(result: failure.diagnostic.diagnosticCode)
          case .succeeded, .unavailable: break
          }
          return result
        }
      },
      copyPath: { [weak self] target, context in
        self?.copyPath(target, context: context, external: external)
          ?? .unavailable(ForwardedFilesRuntime.unavailable)
      },
      copyRelativePath: { [weak self] target, context in
        self?.copyPath(target, context: context, external: external)
          ?? .unavailable(ForwardedFilesRuntime.unavailable)
      },
      revealInFinder: { _, _ in .unavailable(ForwardedFilesRuntime.unavailable) },
      openExternally: { _, _ in .unavailable(ForwardedFilesRuntime.unavailable) },
      toggleDotfiles: { [weak self] target, context in
        self?.store.toggleDotfiles(target, context: context)
          ?? .unavailable(ForwardedFilesRuntime.unavailable)
      },
      toggleNoise: { [weak self] target, context in
        self?.store.toggleNoise(target, context: context)
          ?? .unavailable(ForwardedFilesRuntime.unavailable)
      })
  }

  private func copyPath(
    _ request: FileTreeActionTarget, context: ActionContextSnapshot,
    external: FileTreeExternalActions
  ) -> FileTreeActionResult {
    guard let target, target.workspaceID == context.workspace?.id,
      target.workspaceTabID == context.workspaceTab?.id,
      let path = request.path, request.rootPath == nil || request.rootPath == target.rootPath,
      let relative = try? FileTreePolicy.relativePath(rootPath: target.rootPath, absolutePath: path)
    else { return .unavailable(ForwardedFilesRuntime.unavailable) }
    return external.copy(
      request.actionID == "file_tree.copy_path" ? path : relative, actionID: request.actionID)
  }
}

extension LocalFileSearchIndexResult {
  /// The owner scan did not produce an index to search.
  var searchFailed: Bool {
    switch status {
    case .failed, .unavailable: true
    default: false
    }
  }
}
