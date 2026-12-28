import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import Observation

@MainActor @Observable
final class ForwardedFilesTree {
  private static let scanBudget = FileSearchScannerBudget()
  let store: FileTreeRuntimeStore
  private let service: ServerFilesService
  private weak var graph: ForwardedWorkspaceGraph?
  private var target: FileTreeRuntimeTarget?
  @ObservationIgnored var onRootChanged: (() -> Void)?
  private var visibleTarget: FileTreeRuntimeTarget?
  private var visibleReason: FileTreeUnavailableReason?
  private var visibleTabID: WorkspaceTabID?
  /// The owner scan of the root, held as the mirror it feeds; only its revision lives here.
  @ObservationIgnored private var searchMirror = FileSearchMirror()
  @ObservationIgnored private(set) var searchRoot: FileSearchRootIdentity?
  @ObservationIgnored private var searchStatus: FileSearchIndexStatus = .idle
  /// Bumps when the mirror holds a new snapshot.
  @ObservationIgnored private(set) var searchRevision = 0
  @ObservationIgnored private var rootIndex: FileSearchRootIndex?
  @ObservationIgnored private var indexTask: Task<Void, Never>?
  /// Called when a new scan lands, so an open palette can search it.
  @ObservationIgnored var onIndexChanged: (() -> Void)?
  @ObservationIgnored private var watchTask: Task<Void, Never>?
  @ObservationIgnored private var watchSubscription: (any LocalFileWatchSubscription)?
  /// The owner's change reports for the published scan, which keep the mirror current.
  @ObservationIgnored private var indexFeed: FileSearchIndexFeed?
  @ObservationIgnored private var queryTask: Task<Void, Never>?
  private var querySnapshot: FileTreePanelSearchSnapshot?
  private var searchGeneration = UUID()
  /// Set by `pause` to the noise names the kept trees were read with, until the next reconcile.
  @ObservationIgnored private var pausedNoise: [String]?

  init(graph: ForwardedWorkspaceGraph, service: ServerFilesService) {
    self.graph = graph
    self.service = service
    // The graph's handshake already names the owner; asking the server again costs a round trip per listing.
    let owner = graph.handshake.cursor.identity
    store = FileTreeRuntimeStore(loader: { await service.list($0, owner: owner) }, traceRecorder: nil)
    store.serverFiles = service
    store.filesSettings = { [weak graph] in graph?.filesSettings ?? IbudoConfig.Files() }
    store.panelMemory = graph.fileTreePanelMemory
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
        graph: graph, selected: selected, preview: nil, workspaceID: workspaceID, tabID: tabID)
    case .remotePreview(let preview):
      return sshTarget(
        graph: graph, selected: selected, preview: preview, workspaceID: workspaceID, tabID: tabID)
    case .local(let path, let title, let index):
      return .target(
        FileTreeRuntimeTarget(
          workspaceID: workspaceID, workspaceTabID: tabID, sourcePaneContentID: selected.id,
          sourcePaneTitle: title, sourcePaneIndex: index, rootPath: path))
    case .remoteDiff(let diffRoot):
      return sshTarget(
        graph: graph, selected: selected, preview: diffRoot, workspaceID: workspaceID, tabID: tabID)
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
    graph: ForwardedWorkspaceGraph, selected: PaneContentRecord, preview: RemoteFileLocation?,
    workspaceID: WorkspaceID, tabID: WorkspaceTabID
  ) -> RootResolution {
    let sourceID = preview?.sourcePaneContentID ?? selected.id
    let source = graph.files.sshSource(sourceID)?.pane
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
        resolved, workspaceID: workspaceID, workspaceTabID: tabID, launchIdentity: launch,
        sourcePaneIndex: source?.displayIndex, preview: nil)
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
    // A hidden or dropped graph keeps what it holds; layout batches still arrive for it.
    guard let graph, graph.isDisplayed, graph.servicesAvailable else { return }
    guard
      graph.files.supports(ForwardedFilesRuntime.treeMethods)
        || graph.files.supports(ForwardedFilesRuntime.searchMethods)
    else {
      invalidate()
      return
    }
    store.panelMemory.forgetTabs(
      except: Set(graph.workspaceStore.workspaces.flatMap { $0.tabStore.tabs.map(\.id) }))
    let context = graph.actionContext()
    let next = Self.rootTarget(graph: graph, context: context)
    let rootChanged = !Self.sameRoot(target, next)
    let keptNoise = pausedNoise
    let resumed = keptNoise != nil
    pausedNoise = nil
    defer {
      store.sshSearch.revalidate()
      if rootChanged { onRootChanged?() }
    }
    if rootChanged {
      target = next
      clearSearch()
    }
    if let keptNoise, keptNoise != graph.filesSettings.noise {
      store.noiseNamesDidChange()
      invalidateSearchResults()
    } else if resumed, !rootChanged {
      resumeSearch()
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
    guard resumed || !Self.sameRoot(visibleTarget, visible) || visibleReason != reason
      || visibleTabID != panelTabID
    else {
      // The same folder under another pane keeps its tree; the header and the read target follow.
      // A read refused while a new pane's context settled is retried by the next reconcile, and a
      // tree kept through a drop is checked again: the focus can move to another dropped pane.
      if let panelTabID,
        visible != visibleTarget || store.model(for: panelTabID)?.hasRemoteUnavailableListing == true
      {
        visibleTarget = visible
        Task { [store] in
          await store.reconcileSelectedTab(context: context, liveTabIDs: [panelTabID])
        }
      }
      return
    }
    // A return to the same tree keeps the query it was showing.
    if !resumed || visibleTabID != panelTabID {
      querySnapshot = nil
      queryTask?.cancel()
    }
    visibleTarget = visible
    visibleReason = reason
    visibleTabID = panelTabID
    stopWatch()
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
    let canWatch =
      visible?.remoteContext == nil
      ? graph.files.supports(ForwardedFilesRuntime.watchMethods)
      : graph.files.supports(ForwardedFilesRuntime.sshTreeWatchMethods)
    let source: any LocalFileWatchSource =
      visible?.remoteContext == nil
      ? ServerFilesWatchSource(service: service)
      : SSHFilesWatchSource { [weak files = graph.files] scope, after in
        guard let files else { throw SSHRemoteFilesError.unavailable }
        return try await files.pollSSHTree(scope, after: after)
      }
    watchTask = Task { [weak self, store, source] in
      guard !Task.isCancelled else { return }
      await store.reconcileSelectedTab(context: context, liveTabIDs: [panelTabID])
      // A watch rereads the folders with its first answer; without one a kept tree stays stale.
      if resumed, !canWatch, !Task.isCancelled {
        await store.model(for: panelTabID)?.revalidateRootAndExpandedDirectories()
      }
      guard canWatch, !Task.isCancelled, let scope,
        let model = store.model(for: panelTabID)
      else { return }
      let subscription = await LocalFileWatchService(source: source).startWatching(scope)
      defer { subscription.stop() }
      guard !Task.isCancelled else { return }
      self?.watchSubscription = subscription
      for await item in subscription.items {
        guard !Task.isCancelled, let self, store.model(for: panelTabID) === model
        else { return }
        guard case .event(let event) = item else { continue }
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

  /// Stops reading from the owner and keeps the trees, the search index and the query.
  func pause() {
    if pausedNoise == nil { pausedNoise = graph?.filesSettings.noise }
    stopWatch()
    stopSearchWork()
    store.sshSearch.suspend()
  }

  /// The feed ended with the pause, so the kept index is scanned again.
  private func resumeSearch() {
    if searchRevision > 0 {
      requestedRootIndex().want()
      _ = startOwnerScan(markingStale: true)
    } else {
      indexDidChange()
    }
  }

  func invalidate() {
    pausedNoise = nil
    target = nil
    visibleTarget = nil
    visibleReason = nil
    visibleTabID = nil
    stopWatch()
    store.removeAll()
    clearSearch()
    store.sshSearch.end()
  }

  private func stopWatch() {
    watchTask?.cancel()
    watchTask = nil
    watchSubscription?.stop()
    watchSubscription = nil
  }

  func invalidateSearchResults() {
    let previousQuery = querySnapshot
    clearSearch()
    if let previousQuery { updateSearch(previousQuery.query, identity: previousQuery.identity) }
  }

  private static func sameRoot(
    _ current: FileTreeRuntimeTarget?, _ next: FileTreeRuntimeTarget?
  ) -> Bool {
    guard let current, let next else { return current == nil && next == nil }
    return current.hasSameTreeIdentity(as: next)
  }

  private func stopSearchWork() {
    indexFeed?.cancel()
    indexFeed = nil
    searchGeneration = UUID()
    rootIndex = nil
    indexTask?.cancel()
    indexTask = nil
    queryTask?.cancel()
    queryTask = nil
  }

  private func clearSearch() {
    stopSearchWork()
    searchMirror = FileSearchMirror()
    searchRoot = nil
    searchStatus = .idle
    searchRevision = 0
    querySnapshot = nil
  }

  var rootPath: String? { target?.rootPath }

  private var model: FileTreeRuntimeModel? {
    // Offline nothing reconciles, so a tab switch is read from the workspace itself.
    let tabID =
      graph?.servicesAvailable == false
      ? graph?.workspaceStore.selectedTabStore.selectedTabID : visibleTabID
    return tabID.flatMap { store.model(for: $0) }
  }

  func presentation() -> FileTreePanelPresentation {
    let reason = graph?.servicesAvailable == false ? .serverOffline : visibleReason
    var result = makeFileTreePanelPresentation(
      treeState: model?.state
        ?? FileTreePanelState(directoryState: .unavailable(reason ?? .remoteUnavailable)),
      searchSnapshot: remoteRoot.map { store.sshSearch.snapshot(for: $0.searchIdentity) }
        ?? searchIdentity.map {
          querySnapshot
            ?? FileTreePanelSearchSnapshot(
              identity: $0, status: searchStatus, query: FileSearchQuery(rawText: ""),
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
    result.revealRequest = model?.revealRequest
    result.allowsViewerPaths = false
    result.allowsPreview = shows(ForwardedFilesRuntime.previewMethods)
    result.allowsSearch = shows(
      target?.remoteContext == nil
        ? ForwardedFilesRuntime.searchMethods : ForwardedFilesRuntime.sshSearchMethods)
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

  private var remoteRoot: FileTreeRootContext? {
    model?.state.rootContext.flatMap { $0.isRemote ? $0 : nil }
  }

  /// For display only: the panel keeps what a shown server offers while it is offline.
  private func shows(_ methods: Set<String>) -> Bool {
    graph?.isDisplayed == true && graph?.offers(methods) == true
  }

  private var searchIdentity: FileTreePanelSearchIdentity? {
    guard shows(ForwardedFilesRuntime.searchMethods),
      let root = model?.state.rootContext, !root.isRemote
    else { return nil }
    return root.searchIdentity
  }

  func updateSearch(_ query: FileSearchQuery, identity: FileTreePanelSearchIdentity) {
    if let remoteRoot {
      if remoteRoot.searchIdentity == identity { store.sshSearch.update(query, identity: identity) }
      return
    }
    store.sshSearch.end()
    updateSearch(
      query, identity: identity,
      preservingResults: querySnapshot?.identity == identity && querySnapshot?.query == query)
  }

  private func updateSearch(
    _ query: FileSearchQuery, identity: FileTreePanelSearchIdentity, preservingResults: Bool
  ) {
    guard !Task.isCancelled, searchIdentity == identity else { return }
    queryTask?.cancel()
    if !preservingResults {
      querySnapshot = FileTreePanelSearchSnapshot(
        identity: identity, status: searchStatus == .idle ? .queued : searchStatus, query: query,
        results: [],
        isSearching: !query.normalizedText.isEmpty)
    }
    guard !query.normalizedText.isEmpty else { return }
    let generation = searchGeneration
    queryTask = Task { [weak self] in
      guard let self, let index = await index(for: identity.workspaceTabID) else { return }
      // A snapshot landing mid-query makes the answer stale; ask again.
      var ranked: FileSearchMirrorResult?
      while !Task.isCancelled {
        ranked = try? await index.mirror.query(query, limit: query.limit)
        if ranked == nil || ranked?.revision == searchRevision { break }
      }
      guard !Task.isCancelled, self.searchIdentity == identity, generation == searchGeneration
      else { return }
      querySnapshot = FileTreePanelSearchSnapshot(
        identity: identity, status: index.status, query: query, results: ranked?.results ?? [],
        hasAcceptedQueryPresentation: ranked != nil)
    }
  }

  /// Whether the tree still holds this index: the revision restarts at 0 on a root change, so it only counts
  /// within one root.
  func holds(_ index: SearchIndex) -> Bool { searchRevision == index.revision && searchRoot == index.root }

  /// What a search reads: the mirror to rank in, and where the scan stands.
  struct SearchIndex {
    let root: FileSearchRootIdentity?
    let status: FileSearchIndexStatus
    let mirror: FileSearchMirror
    let revision: Int
  }

  /// Asks for the root's index and returns what is searchable now. It waits for a scan only when
  /// there is nothing to search yet, or when `retryingFailedScan` asks for a fresh one: a caller
  /// with no palette session to retire a failed scan, such as local control.
  func index(
    for tabID: WorkspaceTabID, paletteSessionID: Int? = nil, retryingFailedScan: Bool = false
  ) async -> SearchIndex? {
    guard currentIndex(for: tabID) != nil else { return nil }
    let generation = searchGeneration
    let rebuild = requestedRootIndex().request(
      paletteSessionID: paletteSessionID, retryingFailed: retryingFailedScan)
    if let rebuild, searchRevision == 0 || retryingFailedScan { await rebuild.value }
    guard generation == searchGeneration else { return nil }
    return currentIndex(for: tabID)
  }

  /// What `index(for:)` would return right now, without asking for a scan or waiting for one.
  func currentIndex(for tabID: WorkspaceTabID) -> SearchIndex? {
    guard !Task.isCancelled, graph?.files.supports(ForwardedFilesRuntime.searchMethods) == true,
      let target, target.workspaceTabID == tabID, target.remoteContext == nil
    else { return nil }
    return SearchIndex(
      root: searchRoot, status: searchStatus, mirror: searchMirror, revision: searchRevision)
  }

  private func requestedRootIndex() -> FileSearchRootIndex {
    if let rootIndex { return rootIndex }
    let index = FileSearchRootIndex(host: self)
    rootIndex = index
    return index
  }

  private func startOwnerScan(markingStale: Bool) -> Task<Void, Never>? {
    guard indexTask == nil, let target, let graph else { return indexTask }
    let generation = searchGeneration
    let request = LocalFileSearchIndexRequest(
      workspaceID: target.workspaceID, workspaceTabID: target.workspaceTabID,
      rootPath: target.rootPath, sourcePaneContentID: target.sourcePaneContentID,
      noise: graph.filesSettings.noise, budget: Self.scanBudget)
    // The mirror keeps serving the last snapshot until the new one lands.
    if markingStale, let summary = searchStatus.completedSummary {
      searchStatus = .stale(summary)
    } else if searchRevision == 0 {
      searchStatus = .queued
    }
    let mirror = searchMirror
    let task = Task { [weak self, service] in
      let result = await service.rebuild(request)
      guard let self, generation == searchGeneration else { return }
      searchRoot = result.rootIdentity ?? searchRoot
      searchStatus = result.status
      switch result.status {
      case .ready, .limited:
        let revision = await mirror.replace(records: result.records)
        // A kept mirror must keep its revision, or a later query never matches it.
        guard mirror === searchMirror else { return }
        searchRevision = revision
        guard generation == searchGeneration else { return }
        follow(
          result.feed, status: result.status, rootPath: request.rootPath,
          indexGeneration: request.indexGeneration)
      default:
        indexFeed?.cancel()
        indexFeed = nil
      }
      indexTask = nil
      indexDidChange()
    }
    indexTask = task
    return task
  }

  /// Tells the palette the index changed, and asks again for an open query.
  private func indexDidChange() {
    onIndexChanged?()
    if let snapshot = querySnapshot, !snapshot.query.normalizedText.isEmpty {
      updateSearch(snapshot.query, identity: snapshot.identity, preservingResults: true)
    }
  }

  /// Follows the owner's change reports for a scan just published, or stops following when there
  /// are none (a root the owner scans once and does not watch).
  private func follow(
    _ token: FileSearchIndexFeedToken?, status: FileSearchIndexStatus, rootPath: String,
    indexGeneration: FileSearchIndexGeneration
  ) {
    indexFeed?.cancel()
    indexFeed = nil
    guard let token else { return }
    let generation = searchGeneration
    let service = service
    indexFeed = FileSearchIndexFeed(
      token: token, limited: status.completedSummary?.limitReasons ?? [],
      fetch: { token in
        try await service.indexChanges(
          rootPath: rootPath, token: token, generation: indexGeneration)
      },
      apply: { [weak self] delta, limited in
        await self?.applyDelta(delta, limited: limited, generation: generation)
      },
      reset: { [weak self] in
        guard let self, generation == searchGeneration else { return }
        indexFeed = nil
        _ = startOwnerScan(markingStale: true)
      })
  }

  private func applyDelta(
    _ delta: FileSearchDelta, limited: Set<FileSearchLimitReason>, generation: UUID
  ) async {
    let mirror = searchMirror
    let update = await mirror.apply(delta: delta)
    guard mirror === searchMirror else { return }
    searchRevision = update.revision
    guard generation == searchGeneration else { return }
    searchStatus = searchStatus.updated(recordCount: update.recordCount, limited: limited)
    indexDidChange()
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
          if remoteRoot != nil { store.sshSearch.refresh() }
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

extension ForwardedFilesTree: FileSearchIndexHost {
  var indexStatus: FileSearchIndexStatus { searchStatus }
  var reportsChanges: Bool { indexFeed?.isLive == true }
  var inFlightRebuild: Task<Void, Never>? { indexTask }

  /// The root index exists only after a request, so it is always wanted and never marks stale.
  func markIndexStale() {}

  func startRebuild() -> Task<Void, Never>? { startOwnerScan(markingStale: false) }

  func rebuildStale() -> Task<Void, Never>? { startOwnerScan(markingStale: true) }
}
