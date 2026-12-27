import Foundation
import IbudoAppShell
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import Observation

private struct FileTreeRuntimeLoadResult: Equatable {
  var accepted: Bool
  var loadedSuccessfully: Bool
}

@MainActor
@Observable
final class FileTreeRuntimeModel {
  private(set) var workspaceID: WorkspaceID
  private(set) var workspaceTabID: WorkspaceTabID
  private(set) var state = FileTreePanelState(directoryState: .unavailable(.noTerminalContext))
  private(set) var isClosed = false
  var revealRequest: FileTreeRevealRequest?

  @ObservationIgnored private let loader: FileTreeRuntimeLoader
  @ObservationIgnored private let traceRecorder: RuntimeTraceRecorder?
  @ObservationIgnored private let listingFailureObserver: FileTreeRuntimeListingFailureObserver?
  @ObservationIgnored private(set) var target: FileTreeRuntimeTarget?
  @ObservationIgnored var remoteLoader: RemoteFileTreeRuntimeLoader?
  @ObservationIgnored private var currentRequestIdentities: [String: FileTreeRequestIdentity] = [:]
  @ObservationIgnored private var lastVisibleListingFailureKey: VisibleListingFailureKey?
  @ObservationIgnored private let presentationRetention: FileTreePresentationRetention

  init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    loader: @escaping FileTreeRuntimeLoader,
    traceRecorder: RuntimeTraceRecorder?,
    listingFailureObserver: FileTreeRuntimeListingFailureObserver? = nil,
    presentationRetention: FileTreePresentationRetention = FileTreePresentationRetention(),
    startingFilters: FileTreeFilters = FileTreeFilters()
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.loader = loader
    self.traceRecorder = traceRecorder
    self.listingFailureObserver = listingFailureObserver
    self.presentationRetention = presentationRetention
    state.filters = startingFilters
  }

  @discardableResult
  func retarget(_ target: FileTreeRuntimeTarget) -> Bool {
    isClosed = false
    workspaceID = target.workspaceID
    workspaceTabID = target.workspaceTabID

    if let currentTarget = self.target, currentTarget.hasSameTreeIdentity(as: target) {
      self.target = target
      updateSourceDisplayMetadata(from: target)
      return shouldLoadCurrentRoot || hasRemoteUnavailableListing
    }

    cacheCurrentPresentation()
    let previousTarget = self.target
    if target.remoteContext != nil || previousTarget?.remoteContext != nil {
      // Without a snapshot, a remote `/work` must not inherit a local `/work`'s expansion,
      // nor the reverse.
      state = FileTreePanelState(
        filters: state.filters, requestGeneration: state.requestGeneration)
    }
    let normalizedRootPath = try? FileTreePolicy.validateLocalAbsolutePath(target.rootPath)
    let rootChanged = state.rootContext?.rootPath != normalizedRootPath
    self.target = target
    currentRequestIdentities = [:]
    lastVisibleListingFailureKey = nil
    state.refreshIdentities = [:]
    state.refreshFailures = [:]
    state.requestGeneration = state.requestGeneration.next()
    state.rootContext = try? FileTreeRootContext(
      workspaceID: target.workspaceID,
      workspaceTabID: target.workspaceTabID,
      rootPath: target.rootPath,
      sourcePaneContentID: target.sourcePaneContentID,
      focusedPaneContentID: target.sourcePaneContentID,
      sourcePaneTitle: target.sourcePaneTitle,
      sourcePaneIndex: target.sourcePaneIndex,
      isRemote: target.remoteContext != nil,
      remoteRootID: target.remoteContext == nil ? nil : UUID().uuidString,
      contextGeneration: state.requestGeneration
    )
    state.directoryState = state.rootContext == nil ? .unavailable(.invalidPath) : .idle
    state.directoryStates = [:]
    let snapshotKey = FileTreeSnapshotKey(target)
    if let snapshotKey, let rootContext = state.rootContext {
      restorePresentation(key: snapshotKey, rootContext: rootContext)
    }
    traceRootState(
      state.rootContext == nil
        ? .unavailable(.invalidPath) : (previousTarget == nil ? .resolved : .retargeted),
      target: target
    )
    if rootChanged, snapshotKey.map(presentationRetention.hasSnapshot(for:)) != true {
      pruneTransientSelection()
    }
    presentationRetention.evictInactiveSnapshots(activeKey: snapshotKey)
    return state.rootContext != nil
  }

  private func updateSourceDisplayMetadata(from target: FileTreeRuntimeTarget) {
    guard let currentRootContext = state.rootContext else {
      return
    }
    var rootContext = currentRootContext
    rootContext.focusedPaneContentID = target.sourcePaneContentID
    rootContext.sourcePaneTitle = target.sourcePaneTitle
    rootContext.sourcePaneIndex = target.sourcePaneIndex
    if rootContext != currentRootContext {
      state.rootContext = rootContext
    }
  }

  func markUnavailable(
    _ reason: FileTreeUnavailableReason,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID
  ) {
    cacheCurrentPresentation()
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    target = nil
    currentRequestIdentities = [:]
    lastVisibleListingFailureKey = nil
    state.rootContext = nil
    state.directoryState = .unavailable(reason)
    state.directoryStates = [:]
    state.refreshIdentities = [:]
    state.refreshFailures = [:]
    traceRootState(.unavailable(reason), target: nil)
  }

  /// Keeps a listed SSH tree on screen while its connection is down. The failure on the root shows
  /// the warning and makes the next connection read it again.
  func holdDisconnected() {
    guard let rootPath = state.rootContext?.rootPath else { return }
    currentRequestIdentities = [:]
    state.refreshIdentities = [:]
    state.directoryStates = state.directoryStates.filter {
      if case .loading = $0.value { false } else { true }
    }
    state.refreshFailures[rootPath] = .unavailable(.remoteUnavailable)
  }

  @discardableResult
  func loadRoot() async -> Bool {
    guard let rootContext = state.rootContext else {
      return false
    }
    return await load(directoryPath: rootContext.rootPath)
  }

  /// A remote read can come back refused because focus moved to the same folder's preview or diff
  /// before the retarget ran. The retarget then asks for those listings again.
  var hasRemoteUnavailableListing: Bool {
    guard state.rootContext?.isRemote == true else { return false }
    return state.refreshFailures.values.contains(.unavailable(.remoteUnavailable))
      || state.directoryStates.contains { path, directoryState in
        directoryState == .unavailable(.remoteUnavailable) && isPresentationVisibleDirectoryPath(path)
      }
  }

  /// `rereadingRemoteUnavailable` is for a retarget; a file-watch refresh keeps skipping them,
  /// and only local trees are watched.
  @discardableResult
  func revalidateRootAndExpandedDirectories(
    forFileWatch: Bool = false, rereadingRemoteUnavailable: Bool = false
  ) async -> Bool {
    guard let rootContext = state.rootContext else {
      return false
    }
    let rootResult = await loadResult(directoryPath: rootContext.rootPath, forFileWatch: forFileWatch)
    guard rootResult.loadedSuccessfully, hasSameLoadIdentity(as: rootContext) else {
      return rootResult.accepted
    }
    // Folders read independently, so a few run at once; a remote tree pays a round trip for each.
    var identityChanged = false
    await withTaskGroup(of: Void.self) { group in
      var running = 0
      for directoryPath in expandedDirectoryPathsForReload() {
        if running == Self.maximumConcurrentRevalidations {
          await group.next()
          running -= 1
        }
        guard hasSameLoadIdentity(as: rootContext) else {
          identityChanged = true
          break
        }
        guard
          shouldRevalidateExpandedDirectory(
            path: directoryPath, includingRemoteUnavailable: rereadingRemoteUnavailable)
        else {
          continue
        }
        group.addTask {
          _ = await self.loadResult(directoryPath: directoryPath, forFileWatch: forFileWatch)
        }
        running += 1
      }
      await group.waitForAll()
    }
    return identityChanged ? rootResult.accepted : true
  }

  private static let maximumConcurrentRevalidations = 4

  private func hasSameLoadIdentity(as rootContext: FileTreeRootContext) -> Bool {
    guard let currentRootContext = state.rootContext else {
      return false
    }
    return currentRootContext.workspaceID == rootContext.workspaceID
      && currentRootContext.workspaceTabID == rootContext.workspaceTabID
      && currentRootContext.rootPath == rootContext.rootPath
      && currentRootContext.sourcePaneContentID == rootContext.sourcePaneContentID
      && currentRootContext.contextGeneration == rootContext.contextGeneration
  }

  @discardableResult
  func refresh(path: String) async -> Bool {
    await load(directoryPath: path)
  }

  @discardableResult
  func refreshForFileWatch(path: String) async -> Bool {
    await loadResult(directoryPath: path, forFileWatch: true).loadedSuccessfully
  }

  func invalidateDirectoryListings(for event: LocalFileWatchEvent) {
    guard !event.invalidatedDirectories.isEmpty else { return }
    let paths = state.directoryStates.keys.filter(event.invalidatesDirectory(at:))
    for path in paths {
      state.directoryStates[path] = nil
      state.refreshIdentities[path] = nil
      state.refreshFailures[path] = nil
      currentRequestIdentities[path] = nil
      if path == state.rootContext?.rootPath {
        state.directoryState = .idle
      }
    }
    presentationRetention.invalidateListings(where: event.invalidatesDirectory(at:))
  }

  func close() {
    isClosed = true
    target = nil
    currentRequestIdentities = [:]
    lastVisibleListingFailureKey = nil
    state = FileTreePanelState(directoryState: .unavailable(.noTerminalContext))
  }

  func toggleExpansion(_ entryID: FileTreeEntryID) {
    if state.expandedEntryIDs.contains(entryID) {
      state.expandedEntryIDs.remove(entryID)
    } else {
      state.expandedEntryIDs.insert(entryID)
    }
    pruneInvisibleRefreshFailures()
    cacheCurrentPresentation()
  }

  func loadOpenedDirectory(path: String) async {
    guard let rootContext = state.rootContext else { return }
    // A collapsed branch does not receive watch refreshes. Revalidate its
    // listings when they become visible again, keeping cached rows on screen.
    let directories = [path] + expandedDirectoryPathsForReload().filter { $0.hasPrefix(path + "/") }
    for directory in directories {
      guard hasSameLoadIdentity(as: rootContext) else { return }
      guard isExpandedDirectoryPath(directory) else { continue }
      // A pending request may have read the directory before it was collapsed.
      _ = await loadResult(directoryPath: directory, forFileWatch: hasAcceptedListing(at: directory))
    }
  }

  func select(_ entryID: FileTreeEntryID?) {
    state.selectedEntryID = entryID
    cacheCurrentPresentation()
  }

  func invalidateLoadedChildDirectoryStates() {
    guard let rootPath = state.rootContext?.rootPath else {
      state.directoryStates = [:]
      currentRequestIdentities = [:]
      state.refreshIdentities = [:]
      state.refreshFailures = [:]
      return
    }
    state.directoryStates = state.directoryStates.filter { path, _ in path == rootPath }
    currentRequestIdentities = currentRequestIdentities.filter { path, _ in path == rootPath }
    state.refreshIdentities = state.refreshIdentities.filter { path, _ in path == rootPath }
    state.refreshFailures = state.refreshFailures.filter { path, _ in path == rootPath }
  }

  func expandedDirectoryPathsForReload() -> [String] {
    guard let rootPath = state.rootContext?.rootPath else {
      return []
    }
    return state.expandedEntryIDs
      .sorted { $0.rawValue.localizedStandardCompare($1.rawValue) == .orderedAscending }
      .compactMap { absoluteDirectoryPath(for: $0, rootPath: rootPath) }
  }

  func isExpandedDirectoryPath(_ path: String) -> Bool {
    guard let rootPath = state.rootContext?.rootPath else { return false }
    return FileTreePolicy.isExpandedDirectoryPath(
      path,
      rootPath: rootPath,
      expandedEntryIDs: state.expandedEntryIDs
    )
  }

  private func shouldRevalidateExpandedDirectory(
    path: String, includingRemoteUnavailable: Bool
  ) -> Bool {
    guard currentRequestIdentities[path] == nil, isExpandedDirectoryPath(path) else {
      return false
    }
    switch state.directoryStates[path] {
    case nil, .loaded, .failed:
      return true
    case .unavailable(.remoteUnavailable):
      return includingRemoteUnavailable
    default:
      return false
    }
  }

  @discardableResult
  func toggleDotfiles() -> Bool {
    state.filters.showHiddenDotfiles.toggle()
    cacheCurrentPresentation()
    return true
  }

  @discardableResult
  func toggleStaticNoise() -> Bool {
    state.filters.showStaticNoise.toggle()
    cacheCurrentPresentation()
    return true
  }

  /// The loaded listings were filtered with the old names, so expanded folders are read again.
  func noiseNamesDidChange(_ noise: [String]) {
    state.filters.noise = noise
    invalidateLoadedChildDirectoryStates()
    cacheCurrentPresentation()
    Task { await revalidateRootAndExpandedDirectories() }
  }

  @discardableResult
  func apply(_ result: LocalFileTreeListResult, forFileWatch: Bool = false) -> Bool {
    guard let identity = result.identity, accepts(identity) else {
      clearTransientActivity(for: result.identity)
      traceStaleResult(result.identity)
      return false
    }

    let path = identity.directoryPath
    currentRequestIdentities[path] = nil
    if forFileWatch,
      state.refreshIdentities[path] == nil,
      state.refreshFailures[path] == nil,
      case .loaded(let currentListing, _) = state.directoryStates[path],
      case .loaded(let refreshedListing, _) = result.state,
      currentListing == refreshedListing
    {
      traceLoadCompleted(result)
      recordVisibleFailure(result)
      return true
    }

    let acceptedState = acceptedDirectoryState(for: result)
    state.directoryStates[path] = acceptedState
    if identity.directoryPath == identity.rootPath {
      state.directoryState = acceptedState
    }
    state.refreshIdentities[path] = nil
    traceLoadCompleted(result)
    traceRootUnavailableResult(result)
    recordVisibleFailure(result)
    preserveVisibleSelection(for: identity)
    pruneInvisibleRefreshFailures()
    cacheCurrentPresentation()
    return true
  }

  private func cacheCurrentPresentation() {
    guard state.rootContext != nil, let key = target.flatMap(FileTreeSnapshotKey.init) else {
      return
    }
    presentationRetention.retain(state: state, for: key)
  }

  private func restorePresentation(
    key: FileTreeSnapshotKey,
    rootContext: FileTreeRootContext
  ) {
    guard
      let reconciliation = presentationRetention.reconcile(
        key: key,
        rootContext: rootContext
      )
    else {
      return
    }
    state.directoryStates = reconciliation.directoryStates
    state.directoryState = state.directoryStates[rootContext.rootPath] ?? .idle
    state.expandedEntryIDs = reconciliation.expandedEntryIDs
    state.selectedEntryID = reconciliation.selectedEntryID
    // The names follow the config, not the snapshot.
    var filters = reconciliation.filters
    filters.noise = state.filters.noise
    state.filters = filters
    state.refreshFailures = reconciliation.refreshFailures
  }

  private func load(directoryPath: String) async -> Bool {
    await loadResult(directoryPath: directoryPath).accepted
  }

  private func loadResult(
    directoryPath: String, forFileWatch: Bool = false
  ) async -> FileTreeRuntimeLoadResult {
    guard let rootContext = state.rootContext else {
      return FileTreeRuntimeLoadResult(accepted: false, loadedSuccessfully: false)
    }

    let requestID = rootContext.makeRequestID()
    let identity: FileTreeRequestIdentity
    do {
      identity = try FileTreeRequestIdentity(
        workspaceID: rootContext.workspaceID,
        workspaceTabID: rootContext.workspaceTabID,
        panelMode: .files,
        rootPath: rootContext.rootPath,
        directoryPath: directoryPath,
        sourcePaneContentID: rootContext.sourcePaneContentID,
        contextGeneration: rootContext.contextGeneration,
        requestID: requestID
      )
    } catch {
      state.directoryState = .unavailable(.invalidPath)
      return FileTreeRuntimeLoadResult(accepted: false, loadedSuccessfully: false)
    }

    let request = LocalFileTreeListRequest(
      identity: identity,
      filters: state.filters
    )

    currentRequestIdentities[directoryPath] = identity
    let hasListing = hasAcceptedListing(at: directoryPath)
    if !forFileWatch || !hasListing {
      state.refreshIdentities[directoryPath] = identity
    }
    if !hasListing {
      state.directoryStates[directoryPath] = .loading(identity)
      if directoryPath == rootContext.rootPath {
        state.directoryState = .loading(identity)
      }
    }
    traceLoadStarted(request)
    let result: LocalFileTreeListResult
    let startedTarget = target
    if let remoteContext = startedTarget?.remoteContext {
      result = await remoteLoader?(remoteContext, request)
        ?? RemoteFileTreeLoader.unavailable(request)
    } else {
      result = await loader(request)
    }
    // Focus can move to the same folder's preview or diff mid-read, which ends the read's
    // authorisation with the old target. That is not a failure: ask again under the new one.
    if startedTarget?.remoteContext != nil, target != startedTarget, accepts(identity),
      case .unavailable = result.state
    {
      return await loadResult(directoryPath: directoryPath, forFileWatch: forFileWatch)
    }
    let accepted = apply(result, forFileWatch: forFileWatch)
    return FileTreeRuntimeLoadResult(
      accepted: accepted,
      loadedSuccessfully: accepted && result.loadedSuccessfully
    )
  }
}

extension FileTreeRuntimeModel {
  private func traceLoadStarted(_ request: LocalFileTreeListRequest) {
    guard !(request.requestID.rawValue.hasPrefix("remote-")) else { return }
    traceRecorder?.startSpan(
      name: "file.tree.load_started",
      category: .asyncService,
      attributes: traceAttributes(
        requestID: request.requestID.rawValue,
        workspaceID: request.workspaceID.rawValue,
        workspaceTabID: request.workspaceTabID.rawValue,
        sourcePaneContentID: request.sourcePaneContentID.rawValue,
        contextGeneration: request.contextGeneration.rawValue,
        rootPath: LocalFileTreeDiagnostics.displayPath(request.rootPath),
        directoryPath: LocalFileTreeDiagnostics.displayPath(request.directoryPath)
      )
    ).finish()
  }

  private func traceLoadCompleted(_ result: LocalFileTreeListResult) {
    guard !(result.identity?.requestID.rawValue.hasPrefix("remote-") == true) else { return }
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "file_tree.result_state": .string(result.diagnostics.resultState.rawValue),
      "file_tree.returned_row_count": .number(Double(result.diagnostics.returnedRowCount)),
      "file_tree.total_entry_count": .number(Double(result.diagnostics.totalEntryCount)),
      "file_tree.row_limit": .number(Double(result.diagnostics.rowLimit)),
      "file_tree.is_limited": .bool(result.diagnostics.isLimited),
      "file_tree.executed_on_main_thread": .bool(result.diagnostics.executedOnMainThread),
    ]
    attributes.merge(
      traceAttributes(
        requestID: result.diagnostics.requestID,
        workspaceID: result.diagnostics.workspaceID,
        workspaceTabID: result.diagnostics.workspaceTabID,
        sourcePaneContentID: result.diagnostics.sourcePaneContentID,
        contextGeneration: result.diagnostics.contextGeneration,
        rootPath: result.diagnostics.rootPath,
        directoryPath: result.diagnostics.directoryPath
      )
    ) { current, _ in current }
    if let diagnosticCode = diagnosticCode(for: result.state) {
      attributes["diagnostic.code"] = .string(diagnosticCode)
    }
    traceRecorder?.startSpan(
      name: "file.tree.load_completed",
      category: .asyncService,
      attributes: attributes
    ).finish()
  }

  private func traceAttributes(
    requestID: String,
    workspaceID: String,
    workspaceTabID: String,
    sourcePaneContentID: String,
    contextGeneration: Int,
    rootPath: String,
    directoryPath: String
  ) -> [String: RuntimeTraceAttributeValue] {
    [
      "workspace.id": .string(workspaceID),
      "workspace_tab.id": .string(workspaceTabID),
      "pane.id": .string(sourcePaneContentID),
      "root.path": .string(rootPath),
      "directory.path": .string(directoryPath),
      "request.id": .string(requestID),
      "context.generation": .number(Double(contextGeneration)),
    ]
  }

  private enum RootTraceState {
    case resolved
    case retargeted
    case unavailable(FileTreeUnavailableReason)

    var name: String {
      switch self {
      case .resolved:
        "file.tree.root_resolved"
      case .retargeted:
        "file.tree.root_retargeted"
      case .unavailable(.remoteUnavailable):
        "file.tree.root_remote_unavailable"
      case .unavailable(.noTerminalContext):
        "file.tree.root_no_context"
      case .unavailable:
        "file.tree.root_unavailable"
      }
    }

    var rootState: String {
      switch self {
      case .resolved:
        "resolved"
      case .retargeted:
        "retargeted"
      case .unavailable(let reason):
        reason == .remoteUnavailable
          ? "remote_unavailable" : reason == .noTerminalContext ? "no_context" : "unavailable"
      }
    }

    var diagnosticCode: String? {
      switch self {
      case .resolved, .retargeted:
        nil
      case .unavailable(let reason):
        reason.rawValue
      }
    }
  }

  private func traceRootState(_ traceState: RootTraceState, target: FileTreeRuntimeTarget?) {
    guard target?.remoteContext == nil else { return }
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "workspace.id": .string(workspaceID.rawValue),
      "workspace_tab.id": .string(workspaceTabID.rawValue),
      "file_tree.root_state": .string(traceState.rootState),
      "context.generation": .number(Double(state.requestGeneration.rawValue)),
    ]
    if let target {
      attributes["pane.id"] = .string(target.sourcePaneContentID.rawValue)
      attributes["root.path"] = .string(LocalFileTreeDiagnostics.displayPath(target.rootPath))
      if let providerGeneration = target.providerGeneration {
        attributes["provider.generation"] = .number(Double(providerGeneration))
      }
    }
    if let diagnosticCode = traceState.diagnosticCode {
      attributes["diagnostic.code"] = .string(diagnosticCode)
    }
    traceRecorder?.startSpan(
      name: traceState.name,
      category: .asyncService,
      attributes: attributes
    ).finish()
  }

  private func traceRootUnavailableResult(_ result: LocalFileTreeListResult) {
    guard !(result.identity?.requestID.rawValue.hasPrefix("remote-") == true) else { return }
    guard case .unavailable(let reason) = result.state else {
      return
    }
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "workspace.id": .string(result.diagnostics.workspaceID),
      "workspace_tab.id": .string(result.diagnostics.workspaceTabID),
      "pane.id": .string(result.diagnostics.sourcePaneContentID),
      "root.path": .string(result.diagnostics.rootPath),
      "directory.path": .string(result.diagnostics.directoryPath),
      "file_tree.root_state": .string("unavailable"),
      "request.id": .string(result.diagnostics.requestID),
      "context.generation": .number(Double(result.diagnostics.contextGeneration)),
      "diagnostic.code": .string(reason.rawValue),
    ]
    if let target, let providerGeneration = target.providerGeneration {
      attributes["provider.generation"] = .number(Double(providerGeneration))
    }
    traceRecorder?.startSpan(
      name: "file.tree.root_unavailable",
      category: .asyncService,
      attributes: attributes
    ).finish()
  }

  private func diagnosticCode(for state: FileTreeDirectoryState) -> String? {
    switch state {
    case .failed(let reason, _):
      reason.rawValue
    case .unavailable(let reason):
      reason.rawValue
    case .idle, .loading, .loaded:
      nil
    }
  }

  private func recordVisibleFailure(_ result: LocalFileTreeListResult) {
    guard !(result.identity?.requestID.rawValue.hasPrefix("remote-") == true) else { return }
    guard let failureKey = VisibleListingFailureKey(result) else {
      lastVisibleListingFailureKey = nil
      return
    }
    guard failureKey != lastVisibleListingFailureKey else {
      return
    }
    lastVisibleListingFailureKey = failureKey
    listingFailureObserver?(result)
  }

  private var shouldLoadCurrentRoot: Bool {
    switch state.directoryState {
    case .idle, .unavailable:
      state.rootContext != nil
    case .loading, .loaded, .failed:
      false
    }
  }

  private func accepts(_ identity: FileTreeRequestIdentity) -> Bool {
    guard !isClosed, let currentRequestIdentity = currentRequestIdentities[identity.directoryPath]
    else {
      return false
    }
    return !FileTreePolicy.isStale(resultFor: identity, current: currentRequestIdentity)
  }

  private func acceptedDirectoryState(
    for result: LocalFileTreeListResult
  ) -> FileTreeDirectoryState {
    guard let identity = result.identity else {
      return result.state
    }
    switch result.state {
    case .loaded:
      state.refreshFailures[identity.directoryPath] = nil
      return result.state
    case .failed(let reason, _):
      if case .loaded(let listing, let acceptedIdentity) =
        state.directoryStates[identity.directoryPath]
      {
        state.refreshFailures[identity.directoryPath] =
          isPresentationVisibleDirectoryPath(identity.directoryPath) ? .failed(reason) : nil
        return .loaded(listing, acceptedIdentity)
      }
      state.refreshFailures[identity.directoryPath] = nil
      return result.state
    case .unavailable(let reason):
      if case .loaded(let listing, let acceptedIdentity) =
        state.directoryStates[identity.directoryPath]
      {
        state.refreshFailures[identity.directoryPath] =
          isPresentationVisibleDirectoryPath(identity.directoryPath) ? .unavailable(reason) : nil
        return .loaded(listing, acceptedIdentity)
      }
      state.refreshFailures[identity.directoryPath] = nil
      return result.state
    case .idle, .loading:
      state.refreshFailures[identity.directoryPath] = nil
      return result.state
    }
  }

  private func hasAcceptedListing(at directoryPath: String) -> Bool {
    if case .loaded = state.directoryStates[directoryPath] {
      return true
    }
    return false
  }

  private func pruneInvisibleRefreshFailures() {
    state.refreshFailures = state.refreshFailures.filter { directoryPath, _ in
      isPresentationVisibleDirectoryPath(directoryPath)
    }
  }

  private func isPresentationVisibleDirectoryPath(_ directoryPath: String) -> Bool {
    directoryPath == state.rootContext?.rootPath || isExpandedDirectoryPath(directoryPath)
  }

  private func clearTransientActivity(for identity: FileTreeRequestIdentity?) {
    guard let identity else {
      return
    }
    if state.refreshIdentities[identity.directoryPath] == identity {
      state.refreshIdentities[identity.directoryPath] = nil
    }
    if currentRequestIdentities[identity.directoryPath] == identity {
      currentRequestIdentities[identity.directoryPath] = nil
    }
  }

  private func pruneTransientSelection() {
    state.expandedEntryIDs = []
    state.selectedEntryID = nil
  }

  private func preserveVisibleSelection(for identity: FileTreeRequestIdentity) {
    guard case .loaded(let listing, _) = state.directoryStates[identity.directoryPath] else {
      return
    }
    let reconciliation = presentationRetention.reconcileSelection(
      expandedEntryIDs: state.expandedEntryIDs,
      selectedEntryID: state.selectedEntryID,
      refreshedDirectoryPath: identity.directoryPath,
      rootPath: identity.rootPath,
      visibleEntryIDs: Set(listing.entries.map(\.id))
    )
    state.expandedEntryIDs = reconciliation.expandedEntryIDs
    state.selectedEntryID = reconciliation.selectedEntryID
  }

  private func absoluteDirectoryPath(for entryID: FileTreeEntryID, rootPath: String) -> String? {
    guard !entryID.rawValue.isEmpty else {
      return nil
    }
    let path = (rootPath as NSString).appendingPathComponent(entryID.rawValue)
    return try? LocalFileLocation(path: path, rootPath: rootPath).path
  }

  private func traceStaleResult(_ identity: FileTreeRequestIdentity?) {
    guard identity?.requestID.rawValue.hasPrefix("remote-") != true else { return }
    var attributes: [String: RuntimeTraceAttributeValue] = [:]
    if let identity {
      attributes = [
        "workspace.id": .string(identity.workspaceID.rawValue),
        "workspace_tab.id": .string(identity.workspaceTabID.rawValue),
        "pane.id": .string(identity.sourcePaneContentID.rawValue),
        "directory.path": .string(LocalFileTreeDiagnostics.displayPath(identity.directoryPath)),
        "request.id": .string(identity.requestID.rawValue),
        "context.generation": .number(Double(identity.contextGeneration.rawValue)),
      ]
    }
    traceRecorder?.startSpan(
      name: "file.tree.stale_result_discarded",
      category: .asyncService,
      attributes: attributes
    ).finish()
  }
}

extension LocalFileTreeListResult {
  fileprivate var loadedSuccessfully: Bool {
    if case .loaded = state {
      return true
    }
    return false
  }
}

private struct VisibleListingFailureKey: Hashable {
  var workspaceID: String
  var workspaceTabID: String
  var sourcePaneContentID: String
  var rootPath: String
  var directoryPath: String
  var resultState: LocalFileTreeResultState
  var diagnosticCode: String

  init?(_ result: LocalFileTreeListResult) {
    let diagnosticCode: String
    switch result.state {
    case .failed(let reason, _):
      diagnosticCode = reason.rawValue
    case .unavailable(let reason):
      diagnosticCode = reason.rawValue
    case .idle, .loading, .loaded:
      return nil
    }
    workspaceID = result.diagnostics.workspaceID
    workspaceTabID = result.diagnostics.workspaceTabID
    sourcePaneContentID = result.diagnostics.sourcePaneContentID
    rootPath = result.diagnostics.rootPath
    directoryPath = result.diagnostics.directoryPath
    resultState = result.diagnostics.resultState
    self.diagnosticCode = diagnosticCode
  }
}
