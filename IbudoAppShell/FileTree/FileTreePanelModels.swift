import Foundation
import IbudoCommands
import IbudoCore

public struct FileTreePanelModel: Equatable, Sendable {
  public let state: FileTreePanelState
  public let header: FileTreePanelHeader?
  public let visibleRows: [FileTreePanelRow]
  public let content: FileTreePanelContent
  public let searchSnapshot: FileTreePanelSearchSnapshot?
  public private(set) var isRefreshing: Bool
  public private(set) var compactFailure: FileTreePanelCompactFailure?
  private let allowsViewerPaths: Bool
  public private(set) var allowsPreview = true
  public private(set) var allowsSearch = true
  public private(set) var remoteHelperRetryAvailable = false
  public private(set) var uploadProfileID: UUID?
  private var nvimOpenPayload: [String: ActionPayload]?
  public private(set) var revealRequest: FileTreeRevealRequest?

  public init(
    state: FileTreePanelState = FileTreePanelState(
      directoryState: .unavailable(.noTerminalContext)),
    searchSnapshot: FileTreePanelSearchSnapshot? = nil,
    allowsViewerPaths: Bool = true
  ) {
    self.state = state
    self.allowsViewerPaths = allowsViewerPaths
    self.searchSnapshot = searchSnapshot
    self.isRefreshing =
      Self.isInitialLoading(state.directoryState)
      || !state.refreshIdentities.isEmpty
    self.compactFailure = nil
    self.header = state.rootContext.map { Self.header($0, allowsViewerPaths: allowsViewerPaths) }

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
    self.init(
      state: presentation.state, searchSnapshot: presentation.searchSnapshot,
      allowsViewerPaths: presentation.allowsViewerPaths)
    self.allowsPreview = presentation.allowsPreview
    self.allowsSearch = presentation.allowsSearch
    self.isRefreshing = presentation.isRefreshing
    self.compactFailure = presentation.compactFailure
    self.remoteHelperRetryAvailable = presentation.remoteHelperRetryAvailable
    self.uploadProfileID = presentation.uploadProfileID
    self.nvimOpenPayload = presentation.nvimOpenPayload
    self.revealRequest = presentation.revealRequest
  }

  public var uploadRequest: ActionRequest? {
    guard let root = state.rootContext, root.isRemote, let uploadProfileID else { return nil }
    return ActionRequest(id: "ssh.upload_files", payload: [
      "pane_id": .string(root.sourcePaneContentID.rawValue),
      "profile_id": .string(uploadProfileID.uuidString),
      "destination": .string(root.rootPath),
    ])
  }

  public var remoteRecoveryRequest: ActionRequest? {
    let keptListingFailure = state.rootContext.flatMap { state.refreshFailures[$0.rootPath] }
    guard remoteHelperRetryAvailable,
      state.directoryState == .unavailable(.remoteUnavailable)
        || keptListingFailure == .unavailable(.remoteUnavailable)
    else {
      return nil
    }
    return ActionRequest(id: "ssh.retry_remote_helper")
  }

  public var remoteRecoveryDetail: String? {
    guard remoteRecoveryRequest != nil else { return nil }
    return "Retry remote file access for the selected SSH pane."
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
      ids.insert(RemoteToolActions.openNvim, at: 2)
    }
    if !viewerPathActionsAvailable {
      ids.removeAll { $0 == "file_tree.reveal_in_finder" || $0 == "file_tree.open_externally" }
    }
    return ids
  }

  public var isRemote: Bool {
    state.rootContext?.isRemote == true || state.directoryState == .unavailable(.remoteUnavailable)
  }

  public var viewerPathActionsAvailable: Bool { allowsViewerPaths && !isRemote }

  /// A remote tree with no root keeps its message and retry on screen instead.
  public var showsSearchField: Bool { allowsSearch && !(isRemote && state.rootContext == nil) }

  public var hasNvimOpenActions: Bool { nvimOpenPayload != nil }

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
    case .limited(let summary):
      if rows.isEmpty {
        return .message(
          title: "No results",
          detail: "Searched \(summary.indexedCount.formatted()) items, nearest folders first. "
            + "Open a smaller folder to search everything.")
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
      return "Partial"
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
      return boundRequest(id: "file_tree.refresh")
    }
    return boundRequest(
      id: "file_tree.refresh", payload: ["path": .string(row.entry.absolutePath)])
  }

  public func openPreviewRequest(for row: FileTreePanelRow) -> ActionRequest {
    var payload: [String: ActionPayload] = ["path": .string(row.entry.absolutePath)]
    if let rootPath = state.rootContext?.rootPath {
      payload["root_path"] = .string(rootPath)
    }
    return boundRequest(id: "file_tree.open_preview", payload: payload)
  }

  public func openPreviewRequest(for row: FileTreePanelSearchRow) -> ActionRequest {
    // `file_preview.open` reads this Mac's disk, so an SSH result opens through the tree.
    boundRequest(
      id: state.rootContext?.isRemote == true ? "file_tree.open_preview" : "file_preview.open",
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
    guard !row.isContainer else { return nil }
    return openInNvimRequest(path: row.entry.absolutePath, mode: mode)
  }

  public func openInNvimRequest(
    for row: FileTreePanelSearchRow,
    mode: NvimOpenFileMode
  ) -> ActionRequest? {
    openInNvimRequest(path: row.absolutePath, mode: mode)
  }

  /// One request for every pane: the payload names the nvim the owning server or SSH session reported.
  private func openInNvimRequest(path: String, mode: NvimOpenFileMode) -> ActionRequest? {
    guard var payload = nvimOpenPayload else { return nil }
    payload["remote_path"] = .string(path)
    payload["open_mode"] = .string(mode.rawValue)
    return ActionRequest(id: RemoteToolActions.openNvim, payload: payload)
  }

  public func copyPathRequest(for row: FileTreePanelRow) -> ActionRequest {
    boundRequest(id: "file_tree.copy_path", payload: ["path": .string(row.entry.absolutePath)])
  }

  public func copyPathRequest(for row: FileTreePanelSearchRow) -> ActionRequest {
    boundRequest(id: "file_tree.copy_path", payload: ["path": .string(row.absolutePath)])
  }

  public func copyRelativePathRequest(for row: FileTreePanelRow) -> ActionRequest {
    var payload: [String: ActionPayload] = ["path": .string(row.entry.absolutePath)]
    if let rootPath = state.rootContext?.rootPath {
      payload["root_path"] = .string(rootPath)
    }
    return boundRequest(id: "file_tree.copy_relative_path", payload: payload)
  }

  public func copyRelativePathRequest(for row: FileTreePanelSearchRow) -> ActionRequest {
    boundRequest(
      id: "file_tree.copy_relative_path",
      payload: [
        "path": .string(row.absolutePath),
        "root_path": .string(row.rootPath),
      ]
    )
  }

  public func revealInFinderRequest(for row: FileTreePanelRow) -> ActionRequest {
    boundRequest(
      id: "file_tree.reveal_in_finder", payload: ["path": .string(row.entry.absolutePath)])
  }

  public func revealInFinderRequest(for row: FileTreePanelSearchRow) -> ActionRequest {
    boundRequest(
      id: "file_tree.reveal_in_finder", payload: ["path": .string(row.absolutePath)])
  }

  public func openExternallyRequest(for row: FileTreePanelRow) -> ActionRequest {
    boundRequest(
      id: "file_tree.open_externally", payload: ["path": .string(row.entry.absolutePath)])
  }

  public func openExternallyRequest(for row: FileTreePanelSearchRow) -> ActionRequest {
    boundRequest(
      id: "file_tree.open_externally", payload: ["path": .string(row.absolutePath)])
  }

  public func toggleDotfilesRequest() -> ActionRequest {
    ActionRequest(id: "file_tree.toggle_dotfiles")
  }

  public func toggleNoiseRequest() -> ActionRequest {
    ActionRequest(id: "file_tree.toggle_noise")
  }

  private func boundRequest(id: ActionID, payload: [String: ActionPayload] = [:]) -> ActionRequest {
    var payload = payload
    if let token = state.rootContext?.remoteRootID, id.rawValue.hasPrefix("file_tree.") {
      payload["remote_root_id"] = .string(token)
    }
    return ActionRequest(id: id, payload: payload)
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

  private static func header(
    _ context: FileTreeRootContext, allowsViewerPaths: Bool
  ) -> FileTreePanelHeader {
    FileTreePanelHeader(
      title: (context.rootPath as NSString).lastPathComponent,
      tooltip: context.isRemote || !allowsViewerPaths
        ? context.rootPath : homeRelativePath(context.rootPath),
      sourceDetail: sourceDetail(context)
    )
  }

  private static func flattenRows(
    entries: [FileTreeEntry],
    depth: Int,
    state: FileTreePanelState
  ) -> [FileTreePanelRow] {
    var rows: [FileTreePanelRow] = []
    appendRows(entries: entries, depth: depth, state: state, into: &rows)
    return rows
  }

  /// Appends into one array; concatenating each subtree's rows copied them once per depth level.
  private static func appendRows(
    entries: [FileTreeEntry],
    depth: Int,
    state: FileTreePanelState,
    into rows: inout [FileTreePanelRow]
  ) {
    for entry in FileTreePolicy.visibleEntries(entries, filters: state.filters) {
      let childState = rowChildState(for: entry, state: state)
      let row = FileTreePanelRow(
        entry: entry, depth: depth, childState: childState,
        isNoise: state.filters.noise.contains(entry.name))
      rows.append(row)
      guard
        row.isContainer,
        state.expandedEntryIDs.contains(entry.id),
        case .loaded(let listing, _) = state.directoryStates[entry.absolutePath]
      else {
        continue
      }
      appendRows(entries: listing.entries, depth: depth + 1, state: state, into: &rows)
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

  public static func title(_ reason: FileTreeUnavailableReason) -> String {
    switch reason {
    case .noTerminalContext:
      "No terminal context"
    case .noFolder:
      "No folder for this pane"
    case .serverOffline:
      "Remote server offline"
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
    case .staleResult:
      "Search unavailable"
    }
  }

  public static func detail(_ reason: FileTreeUnavailableReason) -> String? {
    switch reason {
    case .noTerminalContext:
      "Focus a terminal pane to browse files."
    case .noFolder:
      "Focus a terminal, file preview or diff pane to browse files."
    case .serverOffline:
      "Reconnect to the other Mac to browse its files."
    case .remoteUnavailable:
      "Connect the source SSH pane, then press Return there to report its current folder."
    case .invalidPath:
      "The pane's path is not a valid local folder."
    case .missing:
      "The pane's folder no longer exists."
    case .unreadable:
      "The pane's folder cannot be read."
    case .notDirectory:
      "The pane's path is not a folder."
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
      "The SSH folder can't be reached. Refresh, or reconnect the SSH pane."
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
