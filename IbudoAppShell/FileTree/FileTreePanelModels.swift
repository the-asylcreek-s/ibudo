import Foundation
import IbudoCommands
import IbudoCore

public struct FileTreePanelHeader: Equatable, Sendable {
  public let title: String
  public let tooltip: String
  public let sourceDetail: String?

  public init(title: String, tooltip: String, sourceDetail: String?) {
    self.title = title
    self.tooltip = tooltip
    self.sourceDetail = sourceDetail
  }
}

public enum FileTreePanelContent: Equatable, Sendable {
  case message(title: String, detail: String?)
  case rows(limited: Bool, totalEntryCount: Int)
}

public enum FileTreePanelSearchContent: Equatable, Sendable {
  case inactive
  case message(title: String, detail: String?)
  case results(limited: Bool, totalResultCount: Int)
}

public struct FileTreePanelSearchIdentity: Equatable, Sendable {
  public let workspaceID: WorkspaceID
  public let workspaceTabID: WorkspaceTabID
  public let rootPath: String
  public let sourcePaneContentID: PaneContentID
  public let rootGeneration: FileTreeContextGeneration

  public init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    rootPath: String,
    sourcePaneContentID: PaneContentID,
    rootGeneration: FileTreeContextGeneration
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.rootPath = rootPath
    self.sourcePaneContentID = sourcePaneContentID
    self.rootGeneration = rootGeneration
  }

  public static func validated(
    workspaceID: WorkspaceID?,
    workspaceTabID: WorkspaceTabID?,
    rootPath: String?,
    sourcePaneContentID: PaneContentID?,
    rootGeneration: FileTreeContextGeneration?
  ) -> FileTreePanelSearchIdentity? {
    guard
      let workspaceID,
      let workspaceTabID,
      let rootPath,
      let sourcePaneContentID,
      let rootGeneration
    else {
      return nil
    }
    return FileTreePanelSearchIdentity(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      rootPath: rootPath,
      sourcePaneContentID: sourcePaneContentID,
      rootGeneration: rootGeneration
    )
  }
}

public struct FileTreePanelSearchSnapshot: Equatable, Sendable {
  public let identity: FileTreePanelSearchIdentity
  public let status: FileSearchIndexStatus
  public let query: FileSearchQuery
  public let results: [FileSearchResult]
  public let hasAcceptedQueryPresentation: Bool
  public let isSearching: Bool

  public init(
    identity: FileTreePanelSearchIdentity,
    status: FileSearchIndexStatus,
    query: FileSearchQuery,
    results: [FileSearchResult],
    hasAcceptedQueryPresentation: Bool = false,
    isSearching: Bool = false
  ) {
    self.identity = identity
    self.status = status
    self.query = query
    self.results = results
    self.hasAcceptedQueryPresentation = hasAcceptedQueryPresentation
    self.isSearching = isSearching
  }

  public var rootPath: String { identity.rootPath }
}

public struct FileTreePanelCompactFailure: Equatable, Sendable {
  public let title: String
  public let detail: String

  public init(title: String, detail: String) {
    self.title = title
    self.detail = detail
  }
}

public struct FileTreePanelPresentation: Equatable, Sendable {
  public let state: FileTreePanelState
  public let searchSnapshot: FileTreePanelSearchSnapshot?
  public let isRefreshing: Bool
  public let compactFailure: FileTreePanelCompactFailure?

  public init(
    state: FileTreePanelState,
    searchSnapshot: FileTreePanelSearchSnapshot?,
    isRefreshing: Bool,
    compactFailure: FileTreePanelCompactFailure?
  ) {
    self.state = state
    self.searchSnapshot = searchSnapshot
    self.isRefreshing = isRefreshing
    self.compactFailure = compactFailure
  }

  public static let unavailable = FileTreePanelPresentation(
    state: FileTreePanelState(directoryState: .unavailable(.noTerminalContext)),
    searchSnapshot: nil,
    isRefreshing: false,
    compactFailure: nil
  )
}

public struct FileTreePanelSearchReissueToken: Equatable, Sendable {
  public let targetIdentity: FileTreePanelSearchIdentity?
  public let filters: FileTreeFilters
  public let query: FileSearchQuery

  public init(
    targetIdentity: FileTreePanelSearchIdentity?,
    filters: FileTreeFilters,
    query: FileSearchQuery
  ) {
    self.targetIdentity = targetIdentity
    self.filters = filters
    self.query = query
  }
}

public struct FileTreePanelRow: Equatable, Identifiable, Sendable {
  public let id: FileTreeEntryID
  public let entry: FileTreeEntry
  public let depth: Int
  public let isContainer: Bool
  public let symbolName: String
  public let metadata: String?
  public let childState: FileTreePanelRowChildState

  public init(
    entry: FileTreeEntry,
    depth: Int = 0,
    childState: FileTreePanelRowChildState = .none
  ) {
    self.id = entry.id
    self.entry = entry
    self.depth = depth
    self.isContainer = FileTreePolicy.isContainerKind(entry.kind)
    self.symbolName = Self.symbolName(for: entry)
    self.metadata = Self.metadata(for: entry, childState: childState)
    self.childState = childState
  }

  private static func symbolName(for entry: FileTreeEntry) -> String {
    switch entry.kind {
    case .directory:
      "folder"
    case .package:
      "shippingbox"
    case .symlink:
      "arrow.trianglehead.branch"
    case .file:
      "doc"
    case .unknown:
      "questionmark.square"
    }
  }

  private static func metadata(for entry: FileTreeEntry, childState: FileTreePanelRowChildState)
    -> String?
  {
    switch childState {
    case .loading:
      return "loading"
    case .failed:
      return "failed"
    case .unavailable:
      return "unavailable"
    case .loaded(let limited, let totalEntryCount) where limited:
      return "\(totalEntryCount) entries"
    case .none, .unloaded, .loaded:
      break
    }
    if entry.isStaticNoise {
      return "noise"
    }
    guard let byteSize = entry.byteSize, !FileTreePolicy.isContainerKind(entry.kind) else {
      return nil
    }
    return ByteCountFormatter.string(fromByteCount: Int64(byteSize), countStyle: .file)
  }
}

public struct FileTreePanelSearchRow: Equatable, Identifiable, Sendable {
  public let id: FileSearchRecordID
  public let result: FileSearchResult
  public let basename: String
  public let relativePath: String
  public let absolutePath: String
  public let rootPath: String
  public let isContainer: Bool
  public let symbolName: String
  public let metadata: String?

  public init(result: FileSearchResult) {
    let record = result.record
    self.id = record.id
    self.result = result
    self.basename = record.basename
    self.relativePath = record.relativePath
    self.absolutePath = record.absolutePath
    self.rootPath = record.rootPath
    self.isContainer = FileTreePolicy.isContainerKind(record.kind)
    self.symbolName = Self.symbolName(for: record.kind)
    self.metadata = Self.metadata(for: record)
  }

  private static func symbolName(for kind: FileTreeEntryKind) -> String {
    switch kind {
    case .directory:
      "folder"
    case .package:
      "shippingbox"
    case .symlink:
      "arrow.trianglehead.branch"
    case .file:
      "doc"
    case .unknown:
      "questionmark.square"
    }
  }

  private static func metadata(for record: FileSearchRecord) -> String? {
    if record.isStaticNoise {
      return "noise"
    }
    guard let byteSize = record.byteSize, !FileTreePolicy.isContainerKind(record.kind) else {
      return nil
    }
    return ByteCountFormatter.string(fromByteCount: Int64(byteSize), countStyle: .file)
  }
}

public enum FileTreePanelRowChildState: Equatable, Sendable {
  case none
  case unloaded
  case loading
  case loaded(limited: Bool, totalEntryCount: Int)
  case failed(FileTreeFailureReason)
  case unavailable(FileTreeUnavailableReason)
}

public struct FileTreePanelModel: Equatable, Sendable {
  public let state: FileTreePanelState
  public let header: FileTreePanelHeader?
  public let visibleRows: [FileTreePanelRow]
  public let content: FileTreePanelContent
  public let searchSnapshot: FileTreePanelSearchSnapshot?
  public private(set) var isRefreshing: Bool
  public private(set) var compactFailure: FileTreePanelCompactFailure?

  public init(
    state: FileTreePanelState = FileTreePanelState(
      directoryState: .unavailable(.noTerminalContext)),
    searchSnapshot: FileTreePanelSearchSnapshot? = nil
  ) {
    self.state = state
    self.searchSnapshot = searchSnapshot
    self.isRefreshing =
      Self.isInitialLoading(state.directoryState)
      || !state.refreshIdentities.isEmpty
    self.compactFailure = nil
    self.header = state.rootContext.map(Self.header)

    switch state.directoryState {
    case .loaded(let listing, _):
      self.visibleRows = Self.flattenRows(
        entries: listing.entries,
        depth: 0,
        state: state
      )
      if listing.entries.isEmpty {
        self.content = .message(title: "Empty folder", detail: nil)
      } else {
        self.content = .rows(limited: listing.isLimited, totalEntryCount: listing.totalEntryCount)
      }
    case .loading:
      self.visibleRows = []
      self.content = .message(title: "Loading files", detail: nil)
    case .failed(let reason, _):
      self.visibleRows = []
      self.content = .message(title: "Unable to load files", detail: Self.display(reason))
    case .unavailable(let reason):
      self.visibleRows = []
      self.content = .message(title: Self.title(reason), detail: Self.detail(reason))
    case .idle:
      self.visibleRows = []
      self.content = .message(title: "Files unavailable", detail: nil)
    }
  }

  public init(presentation: FileTreePanelPresentation) {
    self.init(state: presentation.state, searchSnapshot: presentation.searchSnapshot)
    self.isRefreshing = presentation.isRefreshing
    self.compactFailure = presentation.compactFailure
  }

  public var visibleCommandIDs: [ActionID] {
    var ids: [ActionID] = [
      "file_tree.refresh",
      "file_tree.open_preview",
      "file_tree.copy_path",
      "file_tree.copy_relative_path",
      "file_tree.reveal_in_finder",
      "file_tree.open_externally",
      "file_tree.toggle_dotfiles",
      "file_tree.toggle_noise",
    ]
    if hasNvimOpenActions {
      ids.insert("tool.nvim.open_file", at: 2)
    }
    return ids
  }

  public var hasNvimOpenActions: Bool {
    state.rootContext?.sourcePaneHasNvimContext == true
  }

  public var selectedEntryID: FileTreeEntryID? {
    state.selectedEntryID
  }

  public func row(id: FileTreeEntryID) -> FileTreePanelRow? {
    visibleRows.first { $0.id == id }
  }

  public func visibleSearchRows(for viewState: FileTreePanelViewState) -> [FileTreePanelSearchRow] {
    guard viewState.hasActiveSearch else {
      return []
    }
    guard let searchSnapshot = currentSearchSnapshot(for: viewState),
      searchSnapshot.hasAcceptedQueryPresentation
    else {
      return []
    }
    return searchSnapshot.results
      .map(FileTreePanelSearchRow.init(result:))
      .filter { !$0.isContainer }
  }

  public func searchContent(for viewState: FileTreePanelViewState) -> FileTreePanelSearchContent {
    guard viewState.hasActiveSearch else {
      return .inactive
    }
    guard let searchSnapshot = currentSearchSnapshot(for: viewState) else {
      if state.rootContext != nil {
        return .message(title: "Searching files", detail: nil)
      }
      return .message(title: "Search unavailable", detail: nil)
    }
    let rows = visibleSearchRows(for: viewState)
    if searchSnapshot.isSearching && !searchSnapshot.hasAcceptedQueryPresentation {
      switch searchSnapshot.status {
      case .ready, .limited:
        return .message(title: "Searching files", detail: nil)
      case .idle, .queued, .indexing, .stale, .failed, .unavailable:
        break
      }
    }
    switch searchSnapshot.status {
    case .idle, .queued, .indexing:
      if rows.isEmpty {
        return .message(title: "Indexing files", detail: nil)
      }
      return .results(limited: false, totalResultCount: rows.count)
    case .ready:
      if rows.isEmpty {
        return .message(title: "No results", detail: nil)
      }
      return .results(limited: false, totalResultCount: rows.count)
    case .stale:
      if rows.isEmpty {
        return .message(title: "Stale results", detail: "Index refresh pending")
      }
      return .results(limited: false, totalResultCount: rows.count)
    case .limited:
      if rows.isEmpty {
        return .message(title: "No results", detail: "Index limited")
      }
      return .results(limited: true, totalResultCount: rows.count)
    case .failed(let reason, _):
      if searchSnapshot.hasAcceptedQueryPresentation {
        return rows.isEmpty
          ? .message(title: "No results", detail: nil)
          : .results(limited: false, totalResultCount: rows.count)
      }
      return .message(title: "Search failed", detail: Self.display(reason))
    case .unavailable(let reason):
      if reason == .storageUnavailable, searchSnapshot.hasAcceptedQueryPresentation {
        return rows.isEmpty
          ? .message(title: "No results", detail: nil)
          : .results(limited: false, totalResultCount: rows.count)
      }
      return .message(title: Self.title(reason), detail: Self.detail(reason))
    }
  }

  public func searchStatusLabel(for viewState: FileTreePanelViewState) -> String? {
    guard viewState.hasActiveSearch, let searchSnapshot = currentSearchSnapshot(for: viewState)
    else {
      return nil
    }
    switch searchSnapshot.status {
    case .queued, .indexing:
      return "Indexing"
    case .stale:
      return "Stale"
    case .limited:
      return "Limited"
    case .failed:
      return "Failed"
    case .unavailable:
      return "Unavailable"
    case .idle, .ready:
      return nil
    }
  }

  public func refreshRequest(for row: FileTreePanelRow? = nil) -> ActionRequest {
    guard let row else {
      return ActionRequest(id: "file_tree.refresh")
    }
    return ActionRequest(
      id: "file_tree.refresh", payload: ["path": .string(row.entry.absolutePath)])
  }

  public func openPreviewRequest(for row: FileTreePanelRow) -> ActionRequest {
    var payload: [String: ActionPayload] = ["path": .string(row.entry.absolutePath)]
    if let rootPath = state.rootContext?.rootPath {
      payload["root_path"] = .string(rootPath)
    }
    return ActionRequest(id: "file_tree.open_preview", payload: payload)
  }

  public func openPreviewRequest(for row: FileTreePanelSearchRow) -> ActionRequest {
    ActionRequest(
      id: "file_preview.open",
      payload: [
        "path": .string(row.absolutePath),
        "root_path": .string(row.rootPath),
      ]
    )
  }

  public func primaryOpenRequest(for row: FileTreePanelSearchRow) -> ActionRequest {
    openInNvimRequest(for: row, mode: .currentWindow) ?? openPreviewRequest(for: row)
  }

  public func searchReissueToken(
    for viewState: FileTreePanelViewState
  ) -> FileTreePanelSearchReissueToken? {
    guard
      viewState.hasActiveSearch,
      let targetIdentity = targetSearchIdentity,
      searchSnapshot?.identity == targetIdentity
    else {
      return nil
    }
    return FileTreePanelSearchReissueToken(
      targetIdentity: targetIdentity,
      filters: state.filters,
      query: viewState.searchQueryRequest(model: self)
    )
  }

  public func openInNvimRequest(
    for row: FileTreePanelRow,
    mode: NvimOpenFileMode
  ) -> ActionRequest? {
    guard hasNvimOpenActions, !row.isContainer, let rootContext = state.rootContext else {
      return nil
    }
    return ActionRequest(
      id: "tool.nvim.open_file",
      payload: [
        "path": .string(row.entry.absolutePath),
        "mode": .string(mode.rawValue),
        "pane_id": .string(rootContext.sourcePaneContentID.rawValue),
      ]
    )
  }

  public func openInNvimRequest(
    for row: FileTreePanelSearchRow,
    mode: NvimOpenFileMode
  ) -> ActionRequest? {
    guard hasNvimOpenActions, let rootContext = state.rootContext else {
      return nil
    }
    return ActionRequest(
      id: "tool.nvim.open_file",
      payload: [
        "path": .string(row.absolutePath),
        "mode": .string(mode.rawValue),
        "pane_id": .string(rootContext.sourcePaneContentID.rawValue),
      ]
    )
  }

  public func copyPathRequest(for row: FileTreePanelRow) -> ActionRequest {
    ActionRequest(id: "file_tree.copy_path", payload: ["path": .string(row.entry.absolutePath)])
  }

  public func copyPathRequest(for row: FileTreePanelSearchRow) -> ActionRequest {
    ActionRequest(id: "file_tree.copy_path", payload: ["path": .string(row.absolutePath)])
  }

  public func copyRelativePathRequest(for row: FileTreePanelRow) -> ActionRequest {
    var payload: [String: ActionPayload] = ["path": .string(row.entry.absolutePath)]
    if let rootPath = state.rootContext?.rootPath {
      payload["root_path"] = .string(rootPath)
    }
    return ActionRequest(id: "file_tree.copy_relative_path", payload: payload)
  }

  public func copyRelativePathRequest(for row: FileTreePanelSearchRow) -> ActionRequest {
    ActionRequest(
      id: "file_tree.copy_relative_path",
      payload: [
        "path": .string(row.absolutePath),
        "root_path": .string(row.rootPath),
      ]
    )
  }

  public func revealInFinderRequest(for row: FileTreePanelRow) -> ActionRequest {
    ActionRequest(
      id: "file_tree.reveal_in_finder", payload: ["path": .string(row.entry.absolutePath)])
  }

  public func revealInFinderRequest(for row: FileTreePanelSearchRow) -> ActionRequest {
    ActionRequest(
      id: "file_tree.reveal_in_finder", payload: ["path": .string(row.absolutePath)])
  }

  public func openExternallyRequest(for row: FileTreePanelRow) -> ActionRequest {
    ActionRequest(
      id: "file_tree.open_externally", payload: ["path": .string(row.entry.absolutePath)])
  }

  public func openExternallyRequest(for row: FileTreePanelSearchRow) -> ActionRequest {
    ActionRequest(
      id: "file_tree.open_externally", payload: ["path": .string(row.absolutePath)])
  }

  public func toggleDotfilesRequest() -> ActionRequest {
    ActionRequest(id: "file_tree.toggle_dotfiles")
  }

  public func toggleNoiseRequest() -> ActionRequest {
    ActionRequest(id: "file_tree.toggle_noise")
  }

  private func currentSearchSnapshot(
    for viewState: FileTreePanelViewState
  ) -> FileTreePanelSearchSnapshot? {
    guard searchSnapshot?.identity == targetSearchIdentity else {
      return nil
    }
    guard searchSnapshot?.query == viewState.searchQueryRequest(model: self) else {
      return nil
    }
    return searchSnapshot
  }

  private var targetSearchIdentity: FileTreePanelSearchIdentity? {
    state.rootContext.map {
      FileTreePanelSearchIdentity(
        workspaceID: $0.workspaceID,
        workspaceTabID: $0.workspaceTabID,
        rootPath: $0.rootPath,
        sourcePaneContentID: $0.sourcePaneContentID,
        rootGeneration: $0.contextGeneration
      )
    }
  }

  private static func header(_ context: FileTreeRootContext) -> FileTreePanelHeader {
    FileTreePanelHeader(
      title: URL(fileURLWithPath: context.rootPath).lastPathComponent,
      tooltip: homeRelativePath(context.rootPath),
      sourceDetail: sourceDetail(context)
    )
  }

  private static func flattenRows(
    entries: [FileTreeEntry],
    depth: Int,
    state: FileTreePanelState
  ) -> [FileTreePanelRow] {
    FileTreePolicy.visibleEntries(entries, filters: state.filters).flatMap { entry in
      let childState = rowChildState(for: entry, state: state)
      let row = FileTreePanelRow(entry: entry, depth: depth, childState: childState)
      guard
        row.isContainer,
        state.expandedEntryIDs.contains(entry.id),
        case .loaded(let listing, _) = state.directoryStates[entry.absolutePath]
      else {
        return [row]
      }
      return [row] + flattenRows(entries: listing.entries, depth: depth + 1, state: state)
    }
  }

  private static func rowChildState(
    for entry: FileTreeEntry,
    state: FileTreePanelState
  ) -> FileTreePanelRowChildState {
    guard FileTreePolicy.isContainerKind(entry.kind) else {
      return .none
    }
    switch state.directoryStates[entry.absolutePath] {
    case .loading:
      return .loading
    case .loaded(let listing, _):
      return .loaded(limited: listing.isLimited, totalEntryCount: listing.totalEntryCount)
    case .failed(let reason, _):
      return .failed(reason)
    case .unavailable(let reason):
      return .unavailable(reason)
    case .idle:
      return .unloaded
    case nil:
      return .unloaded
    }
  }

  private static func sourceDetail(_ context: FileTreeRootContext) -> String? {
    guard let title = context.sourcePaneTitle else {
      return context.sourcePaneIndex.map { "Pane \($0)" }
    }
    guard let index = context.sourcePaneIndex else {
      return title
    }
    return "\(title) \(index)"
  }

  private static func homeRelativePath(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    guard path == home || path.hasPrefix(home + "/") else {
      return path
    }
    return "~" + path.dropFirst(home.count)
  }

  private static func title(_ reason: FileTreeUnavailableReason) -> String {
    switch reason {
    case .noTerminalContext:
      "No terminal context"
    case .remoteUnavailable:
      "Remote unavailable"
    case .invalidPath:
      "Invalid path"
    case .missing:
      "Folder missing"
    case .unreadable:
      "Folder unreadable"
    case .notDirectory:
      "Not a folder"
    case .outsideRoot:
      "Outside root"
    case .staleResult:
      "Files unavailable"
    }
  }

  private static func title(_ reason: FileSearchUnavailableReason) -> String {
    switch reason {
    case .noSelectedRoot:
      "Search unavailable"
    case .remoteUnavailable:
      "Remote unavailable"
    case .invalidPath:
      "Invalid path"
    case .missing:
      "Folder missing"
    case .unreadable:
      "Folder unreadable"
    case .notDirectory:
      "Not a folder"
    case .outsideRoot:
      "Outside root"
    case .storageUnavailable:
      "Search unavailable"
    case .staleResult:
      "Search unavailable"
    }
  }

  private static func detail(_ reason: FileTreeUnavailableReason) -> String? {
    switch reason {
    case .noTerminalContext:
      "Focus a terminal pane to browse local files."
    case .remoteUnavailable:
      "Remote file trees are not available yet."
    case .invalidPath:
      "The terminal path is not a valid local folder."
    case .missing:
      "The terminal folder no longer exists."
    case .unreadable:
      "The terminal folder cannot be read."
    case .notDirectory:
      "The terminal path is not a folder."
    case .outsideRoot:
      "The path is outside the active root."
    case .staleResult:
      nil
    }
  }

  private static func detail(_ reason: FileSearchUnavailableReason) -> String? {
    switch reason {
    case .noSelectedRoot:
      "No local Files root is selected."
    case .remoteUnavailable:
      "Remote file search is not available yet."
    case .invalidPath:
      "The terminal path is not a valid local folder."
    case .missing:
      "The terminal folder no longer exists."
    case .unreadable:
      "The terminal folder cannot be read."
    case .notDirectory:
      "The terminal path is not a folder."
    case .outsideRoot, .staleResult:
      nil
    case .storageUnavailable:
      "The file index is unavailable."
    }
  }

  private static func display(_ reason: FileTreeFailureReason) -> String {
    switch reason {
    case .invalidPath:
      "Invalid path"
    case .missing:
      "Missing"
    case .unreadable:
      "Unreadable"
    case .notDirectory:
      "Not a folder"
    case .outsideRoot:
      "Outside root"
    case .failedListing:
      "Listing failed"
    case .staleResult:
      "Stale result"
    case .unknown:
      "Unknown error"
    }
  }

  private static func isInitialLoading(_ state: FileTreeDirectoryState) -> Bool {
    if case .loading = state {
      return true
    }
    return false
  }

  private static func display(_ reason: FileSearchFailureReason) -> String {
    switch reason {
    case .invalidPath:
      "Invalid path"
    case .missing:
      "Missing"
    case .unreadable:
      "Unreadable"
    case .notDirectory:
      "Not a folder"
    case .outsideRoot:
      "Outside root"
    case .failedIndexing:
      "Indexing failed"
    case .failedQuery:
      "Query failed"
    case .staleResult:
      "Stale result"
    case .unknown:
      "Unknown error"
    }
  }
}

public enum FileTreePanelKeyboardIntent: Equatable, Sendable {
  case moveUp
  case moveDown
  case collapseLeft
  case expandRight
  case primaryAction
  case refresh
}

public enum FileTreePanelLocalIntent: Equatable, Sendable {
  case none
  case selected(FileTreeEntryID)
  case expanded(FileTreeEntryID)
  case collapsed(FileTreeEntryID)
  case dispatch(ActionRequest)

  public var actionRequest: ActionRequest? {
    if case .dispatch(let request) = self {
      return request
    }
    return nil
  }
}

public struct FileTreePanelViewState: Equatable, Sendable {
  public var selectedEntryID: FileTreeEntryID?
  public var selectedSearchResultID: FileSearchRecordID?
  public var expandedEntryIDs: Set<FileTreeEntryID>
  public var lastLocalIntent: FileTreePanelLocalIntent
  public var searchQuery: String

  public init(
    selectedEntryID: FileTreeEntryID? = nil,
    selectedSearchResultID: FileSearchRecordID? = nil,
    expandedEntryIDs: Set<FileTreeEntryID> = [],
    lastLocalIntent: FileTreePanelLocalIntent = .none,
    searchQuery: String = ""
  ) {
    self.selectedEntryID = selectedEntryID
    self.selectedSearchResultID = selectedSearchResultID
    self.expandedEntryIDs = expandedEntryIDs
    self.lastLocalIntent = lastLocalIntent
    self.searchQuery = searchQuery
  }

  public var hasActiveSearch: Bool {
    !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  public func searchQueryRequest(model: FileTreePanelModel) -> FileSearchQuery {
    FileSearchQuery(
      rawText: searchQuery,
      includeHidden: model.state.filters.showHiddenDotfiles,
      includeStaticNoise: model.state.filters.showStaticNoise
    )
  }

  @discardableResult
  public mutating func reconcileSearchSelection(
    model: FileTreePanelModel
  ) -> FileSearchRecordID? {
    guard hasActiveSearch else {
      selectedSearchResultID = nil
      return nil
    }
    let rows = model.visibleSearchRows(for: self)
    guard !rows.isEmpty else {
      selectedSearchResultID = nil
      return nil
    }
    if let selectedSearchResultID, rows.contains(where: { $0.id == selectedSearchResultID }) {
      return selectedSearchResultID
    }
    selectedSearchResultID = rows[0].id
    return selectedSearchResultID
  }

  @discardableResult
  public mutating func moveSearchSelection(
    by offset: Int,
    model: FileTreePanelModel
  ) -> FileSearchRecordID? {
    let rows = model.visibleSearchRows(for: self)
    guard !rows.isEmpty else {
      selectedSearchResultID = nil
      return nil
    }
    let currentIndex = selectedSearchResultID.flatMap { selectedID in
      rows.firstIndex { $0.id == selectedID }
    }
    let nextIndex: Int
    if let currentIndex {
      nextIndex = min(max(currentIndex + offset, 0), rows.count - 1)
    } else {
      nextIndex = offset < 0 ? rows.count - 1 : 0
    }
    selectedSearchResultID = rows[nextIndex].id
    return selectedSearchResultID
  }

  @discardableResult
  public mutating func selectSearchResult(
    _ rowID: FileSearchRecordID,
    model: FileTreePanelModel
  ) -> FileSearchRecordID? {
    guard model.visibleSearchRows(for: self).contains(where: { $0.id == rowID }) else {
      return nil
    }
    selectedSearchResultID = rowID
    return rowID
  }

  public func selectedSearchResultPrimaryAction(
    model: FileTreePanelModel
  ) -> ActionRequest? {
    guard
      let selectedSearchResultID,
      let row = model.visibleSearchRows(for: self).first(where: {
        $0.id == selectedSearchResultID
      })
    else {
      return nil
    }
    return model.primaryOpenRequest(for: row)
  }

  @discardableResult
  public mutating func select(
    rowID: FileTreeEntryID,
    model: FileTreePanelModel
  ) -> FileTreePanelLocalIntent {
    guard model.row(id: rowID) != nil else {
      lastLocalIntent = .none
      return .none
    }
    selectedEntryID = rowID
    lastLocalIntent = .selected(rowID)
    return lastLocalIntent
  }

  @discardableResult
  public mutating func toggleExpansion(
    rowID: FileTreeEntryID,
    model: FileTreePanelModel
  ) -> FileTreePanelLocalIntent {
    guard let row = model.row(id: rowID), row.isContainer else {
      lastLocalIntent = .none
      return .none
    }
    lastLocalIntent = .dispatch(model.openPreviewRequest(for: row))
    return lastLocalIntent
  }

  @discardableResult
  public mutating func handle(
    _ intent: FileTreePanelKeyboardIntent,
    model: FileTreePanelModel
  ) -> FileTreePanelLocalIntent {
    selectedEntryID = model.selectedEntryID
    switch intent {
    case .moveUp:
      return moveSelection(offset: -1, model: model)
    case .moveDown:
      return moveSelection(offset: 1, model: model)
    case .collapseLeft:
      guard
        let selectedEntryID,
        let row = model.row(id: selectedEntryID)
      else {
        lastLocalIntent = .none
        return .none
      }
      if row.isContainer, model.state.expandedEntryIDs.contains(selectedEntryID) {
        lastLocalIntent = .dispatch(model.openPreviewRequest(for: row))
        return lastLocalIntent
      }
      return selectParent(of: row, model: model)
    case .expandRight:
      guard let selectedEntryID, let row = model.row(id: selectedEntryID), row.isContainer else {
        lastLocalIntent = .none
        return .none
      }
      guard !model.state.expandedEntryIDs.contains(selectedEntryID) else {
        lastLocalIntent = .none
        return .none
      }
      lastLocalIntent = .dispatch(model.openPreviewRequest(for: row))
      return lastLocalIntent
    case .primaryAction:
      guard let selectedEntryID, let row = model.row(id: selectedEntryID) else {
        lastLocalIntent = .none
        return .none
      }
      if row.isContainer {
        return toggleExpansion(rowID: selectedEntryID, model: model)
      }
      lastLocalIntent = .dispatch(model.openPreviewRequest(for: row))
      return lastLocalIntent
    case .refresh:
      lastLocalIntent = .dispatch(model.refreshRequest())
      return lastLocalIntent
    }
  }

  @discardableResult
  public mutating func performKeyboardIntent(
    _ intent: FileTreePanelKeyboardIntent,
    model: FileTreePanelModel,
    dispatch: (ActionRequest) -> ActionDispatchResult,
    selectEntry: (FileTreeEntryID?) -> Void
  ) -> FileTreePanelLocalIntent {
    let localIntent = handle(intent, model: model)
    switch localIntent {
    case .selected(let entryID):
      selectEntry(entryID)
    case .dispatch(let request):
      _ = dispatch(request)
    case .none, .expanded, .collapsed:
      break
    }
    return localIntent
  }

  @discardableResult
  public mutating func primaryAction(
    rowID: FileTreeEntryID,
    model: FileTreePanelModel
  ) -> FileTreePanelLocalIntent {
    guard let row = model.row(id: rowID) else {
      lastLocalIntent = .none
      return .none
    }
    if row.isContainer {
      return toggleExpansion(rowID: rowID, model: model)
    }
    lastLocalIntent = .dispatch(model.openPreviewRequest(for: row))
    return lastLocalIntent
  }

  private mutating func moveSelection(
    offset: Int,
    model: FileTreePanelModel
  ) -> FileTreePanelLocalIntent {
    guard !model.visibleRows.isEmpty else {
      lastLocalIntent = .none
      return .none
    }
    let currentIndex = selectedEntryID.flatMap { selectedID in
      model.visibleRows.firstIndex { $0.id == selectedID }
    }
    let nextIndex: Int
    if let currentIndex {
      nextIndex = min(max(currentIndex + offset, 0), model.visibleRows.count - 1)
    } else {
      nextIndex = offset < 0 ? model.visibleRows.count - 1 : 0
    }
    let nextID = model.visibleRows[nextIndex].id
    selectedEntryID = nextID
    lastLocalIntent = .selected(nextID)
    return lastLocalIntent
  }

  private mutating func selectParent(
    of row: FileTreePanelRow,
    model: FileTreePanelModel
  ) -> FileTreePanelLocalIntent {
    guard
      let currentIndex = model.visibleRows.firstIndex(where: { $0.id == row.id }),
      let parent = model.visibleRows[..<currentIndex].last(where: { $0.depth < row.depth })
    else {
      lastLocalIntent = .none
      return .none
    }
    selectedEntryID = parent.id
    lastLocalIntent = .selected(parent.id)
    return lastLocalIntent
  }
}
