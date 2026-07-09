import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import Observation

typealias FileTreeRuntimeLoader =
  @Sendable (LocalFileTreeListRequest) async -> LocalFileTreeListResult
typealias FileTreeRuntimeListingFailureObserver =
  @MainActor @Sendable (LocalFileTreeListResult) -> Void

private struct FileTreeRuntimeLoadResult: Equatable {
  var accepted: Bool
  var loadedSuccessfully: Bool
}

struct FileTreeRuntimeTarget: Equatable, Sendable {
  var workspaceID: WorkspaceID
  var workspaceTabID: WorkspaceTabID
  var sourcePaneContentID: PaneContentID
  var sourcePaneTitle: String?
  var sourcePaneIndex: Int?
  var sourcePaneHasNvimContext = false
  var rootPath: String
  var providerGeneration: UInt64?

  func hasSameRetargetIdentity(as other: FileTreeRuntimeTarget) -> Bool {
    workspaceID == other.workspaceID
      && workspaceTabID == other.workspaceTabID
      && sourcePaneContentID == other.sourcePaneContentID
      && rootPath == other.rootPath
      && providerGeneration == other.providerGeneration
  }
}

@MainActor
@Observable
final class FileTreeRuntimeModel {
  private(set) var workspaceID: WorkspaceID
  private(set) var workspaceTabID: WorkspaceTabID
  private(set) var state = FileTreePanelState(directoryState: .unavailable(.noTerminalContext))
  private(set) var isClosed = false

  @ObservationIgnored private let loader: FileTreeRuntimeLoader
  @ObservationIgnored private let traceRecorder: RuntimeTraceRecorder?
  @ObservationIgnored private let listingFailureObserver: FileTreeRuntimeListingFailureObserver?
  @ObservationIgnored private var target: FileTreeRuntimeTarget?
  @ObservationIgnored private var currentRequestIdentities: [String: FileTreeRequestIdentity] = [:]
  @ObservationIgnored private var lastVisibleListingFailureKey: VisibleListingFailureKey?

  init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    loader: @escaping FileTreeRuntimeLoader,
    traceRecorder: RuntimeTraceRecorder?,
    listingFailureObserver: FileTreeRuntimeListingFailureObserver? = nil
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.loader = loader
    self.traceRecorder = traceRecorder
    self.listingFailureObserver = listingFailureObserver
  }

  @discardableResult
  func retarget(_ target: FileTreeRuntimeTarget) -> Bool {
    isClosed = false
    workspaceID = target.workspaceID
    workspaceTabID = target.workspaceTabID

    if let currentTarget = self.target, currentTarget.hasSameRetargetIdentity(as: target) {
      self.target = target
      updateSourceDisplayMetadata(from: target)
      return shouldLoadCurrentRoot
    }

    let previousTarget = self.target
    let rootChanged = previousTarget?.rootPath != target.rootPath
    self.target = target
    currentRequestIdentities = [:]
    lastVisibleListingFailureKey = nil
    state.requestGeneration = state.requestGeneration.next()
    state.rootContext = try? FileTreeRootContext(
      workspaceID: target.workspaceID,
      workspaceTabID: target.workspaceTabID,
      rootPath: target.rootPath,
      sourcePaneContentID: target.sourcePaneContentID,
      sourcePaneTitle: target.sourcePaneTitle,
      sourcePaneIndex: target.sourcePaneIndex,
      sourcePaneHasNvimContext: target.sourcePaneHasNvimContext,
      contextGeneration: state.requestGeneration
    )
    state.directoryState = state.rootContext == nil ? .unavailable(.invalidPath) : .idle
    state.directoryStates = rootChanged ? [:] : retainedDirectoryStates(for: state.rootContext)
    traceRootState(
      state.rootContext == nil
        ? .unavailable(.invalidPath) : (previousTarget == nil ? .resolved : .retargeted),
      target: target
    )
    if rootChanged {
      pruneTransientSelection()
    }
    return state.rootContext != nil
  }

  private func updateSourceDisplayMetadata(from target: FileTreeRuntimeTarget) {
    guard var rootContext = state.rootContext else {
      return
    }
    rootContext.sourcePaneTitle = target.sourcePaneTitle
    rootContext.sourcePaneIndex = target.sourcePaneIndex
    rootContext.sourcePaneHasNvimContext = target.sourcePaneHasNvimContext
    state.rootContext = rootContext
  }

  func markUnavailable(
    _ reason: FileTreeUnavailableReason,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    target = nil
    currentRequestIdentities = [:]
    lastVisibleListingFailureKey = nil
    state.rootContext = nil
    state.directoryState = .unavailable(reason)
    state.directoryStates = [:]
    traceRootState(.unavailable(reason), target: nil)
  }

  @discardableResult
  func loadRoot() async -> Bool {
    guard let rootContext = state.rootContext else {
      return false
    }
    return await load(directoryPath: rootContext.rootPath)
  }

  @discardableResult
  func refresh(path: String) async -> Bool {
    await load(directoryPath: path)
  }

  @discardableResult
  func refreshForFileWatch(path: String) async -> Bool {
    await loadForFileWatch(directoryPath: path)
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
  }

  @discardableResult
  func shouldLoadExpandedDirectory(path: String) -> Bool {
    guard let rootContext = state.rootContext else {
      return false
    }
    let directoryPath: String
    do {
      directoryPath = try FileTreePolicy.validateLocalAbsolutePath(path)
      guard try FileTreePolicy.isLexicallyContained(path: directoryPath, root: rootContext.rootPath)
      else {
        return false
      }
    } catch {
      return false
    }
    switch state.directoryStates[directoryPath] {
    case nil, .idle, .failed, .unavailable:
      return currentRequestIdentities[directoryPath] == nil
    case .loading, .loaded:
      return false
    }
  }

  func select(_ entryID: FileTreeEntryID?) {
    state.selectedEntryID = entryID
  }

  func invalidateLoadedChildDirectoryStates() {
    guard let rootPath = state.rootContext?.rootPath else {
      state.directoryStates = [:]
      currentRequestIdentities = [:]
      return
    }
    state.directoryStates = state.directoryStates.filter { path, _ in path == rootPath }
    currentRequestIdentities = currentRequestIdentities.filter { path, _ in path == rootPath }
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
    guard
      let rootPath = state.rootContext?.rootPath,
      let entryID = try? FileTreePolicy.entryID(rootPath: rootPath, absolutePath: path)
    else {
      return false
    }
    return state.expandedEntryIDs.contains(entryID)
  }

  @discardableResult
  func toggleDotfiles() -> Bool {
    state.filters.showHiddenDotfiles.toggle()
    return true
  }

  @discardableResult
  func toggleStaticNoise() -> Bool {
    state.filters.showStaticNoise.toggle()
    return true
  }

  @discardableResult
  func apply(_ result: LocalFileTreeListResult) -> Bool {
    guard let identity = result.identity, accepts(identity) else {
      traceStaleResult(result.identity)
      return false
    }

    state.directoryStates[identity.directoryPath] = result.state
    if identity.directoryPath == identity.rootPath {
      state.directoryState = result.state
    }
    currentRequestIdentities[identity.directoryPath] = nil
    traceLoadCompleted(result)
    traceRootUnavailableResult(result)
    recordVisibleFailure(result)
    preserveVisibleSelection(for: identity)
    return true
  }

  private func load(directoryPath: String) async -> Bool {
    await loadResult(directoryPath: directoryPath).accepted
  }

  private func loadForFileWatch(directoryPath: String) async -> Bool {
    await loadResult(directoryPath: directoryPath).loadedSuccessfully
  }

  private func loadResult(directoryPath: String) async -> FileTreeRuntimeLoadResult {
    guard let rootContext = state.rootContext else {
      return FileTreeRuntimeLoadResult(accepted: false, loadedSuccessfully: false)
    }

    let requestID = FileTreeRequestID(UUID().uuidString)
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
    state.directoryStates[directoryPath] = .loading(identity)
    if directoryPath == rootContext.rootPath {
      state.directoryState = .loading(identity)
    }
    traceLoadStarted(request)
    let result = await loader(request)
    let accepted = apply(result)
    return FileTreeRuntimeLoadResult(
      accepted: accepted,
      loadedSuccessfully: accepted && result.loadedSuccessfully
    )
  }

  private func traceLoadStarted(_ request: LocalFileTreeListRequest) {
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

  private func retainedDirectoryStates(
    for rootContext: FileTreeRootContext?
  ) -> [String: FileTreeDirectoryState] {
    guard let rootContext else {
      return [:]
    }
    return state.directoryStates.filter { path, _ in
      (try? FileTreePolicy.isLexicallyContained(path: path, root: rootContext.rootPath)) == true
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
    let retainedEntryIDs = retainedEntryIDs(
      afterRefreshing: identity.directoryPath,
      rootPath: identity.rootPath,
      visibleEntryIDs: Set(listing.entries.map(\.id))
    )
    state.expandedEntryIDs = state.expandedEntryIDs.filter { retainedEntryIDs($0) }
    if let selectedEntryID = state.selectedEntryID, !retainedEntryIDs(selectedEntryID) {
      state.selectedEntryID = nearestRetainedAncestorEntryID(
        for: selectedEntryID,
        rootPath: identity.rootPath,
        refreshedDirectoryPath: identity.directoryPath,
        retainedEntryIDs: retainedEntryIDs
      )
    }
  }

  private func nearestRetainedAncestorEntryID(
    for entryID: FileTreeEntryID,
    rootPath: String,
    refreshedDirectoryPath: String,
    retainedEntryIDs: (FileTreeEntryID) -> Bool
  ) -> FileTreeEntryID? {
    let refreshedRelativePath =
      (try? FileTreePolicy.relativePath(
        rootPath: rootPath,
        absolutePath: refreshedDirectoryPath
      )) ?? ""
    var ancestorPath = parentRelativePath(of: entryID.rawValue)

    while let path = ancestorPath {
      guard !path.isEmpty else {
        return nil
      }
      let ancestorID = FileTreeEntryID(path)
      if path == refreshedRelativePath || retainedEntryIDs(ancestorID) {
        return ancestorID
      }
      ancestorPath = parentRelativePath(of: path)
    }

    return nil
  }

  private func retainedEntryIDs(
    afterRefreshing directoryPath: String,
    rootPath: String,
    visibleEntryIDs: Set<FileTreeEntryID>
  ) -> (FileTreeEntryID) -> Bool {
    let directoryRelativePath =
      (try? FileTreePolicy.relativePath(
        rootPath: rootPath,
        absolutePath: directoryPath
      )) ?? ""
    let visibleChildPrefixes = Set(
      visibleEntryIDs.compactMap {
        childPrefix($0, in: directoryRelativePath)
      })

    return { entryID in
      guard self.isInside(entryID, directoryRelativePath: directoryRelativePath) else {
        return true
      }
      guard let childPrefix = self.childPrefix(entryID, in: directoryRelativePath) else {
        return true
      }
      return visibleChildPrefixes.contains(childPrefix)
    }
  }

  private func isInside(
    _ entryID: FileTreeEntryID,
    directoryRelativePath: String
  ) -> Bool {
    directoryRelativePath.isEmpty || entryID.rawValue.hasPrefix(directoryRelativePath + "/")
  }

  private func childPrefix(
    _ entryID: FileTreeEntryID,
    in directoryRelativePath: String
  ) -> String? {
    let relativePath = entryID.rawValue
    guard directoryRelativePath.isEmpty else {
      let prefix = directoryRelativePath + "/"
      guard relativePath.hasPrefix(prefix) else {
        return nil
      }
      let childRemainder = relativePath.dropFirst(prefix.count)
      guard let firstComponent = childRemainder.split(separator: "/").first else {
        return nil
      }
      return prefix + firstComponent
    }
    return relativePath.split(separator: "/").first.map(String.init)
  }

  private func parentRelativePath(of relativePath: String) -> String? {
    guard !relativePath.isEmpty else {
      return nil
    }
    let components = relativePath.split(separator: "/")
    guard components.count > 1 else {
      return ""
    }
    return components.dropLast().joined(separator: "/")
  }

  private func absoluteDirectoryPath(for entryID: FileTreeEntryID, rootPath: String) -> String? {
    guard !entryID.rawValue.isEmpty else {
      return nil
    }
    let absolutePath = URL(fileURLWithPath: rootPath, isDirectory: true)
      .appendingPathComponent(entryID.rawValue, isDirectory: true)
      .standardizedFileURL
      .path
    guard (try? FileTreePolicy.isLexicallyContained(path: absolutePath, root: rootPath)) == true
    else {
      return nil
    }
    return absolutePath
  }

  private func traceStaleResult(_ identity: FileTreeRequestIdentity?) {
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
