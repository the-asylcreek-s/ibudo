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

  public init(
    state: FileTreePanelState = FileTreePanelState(directoryState: .unavailable(.noTerminalContext))
  ) {
    self.state = state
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

  public func copyPathRequest(for row: FileTreePanelRow) -> ActionRequest {
    ActionRequest(id: "file_tree.copy_path", payload: ["path": .string(row.entry.absolutePath)])
  }

  public func copyRelativePathRequest(for row: FileTreePanelRow) -> ActionRequest {
    var payload: [String: ActionPayload] = ["path": .string(row.entry.absolutePath)]
    if let rootPath = state.rootContext?.rootPath {
      payload["root_path"] = .string(rootPath)
    }
    return ActionRequest(id: "file_tree.copy_relative_path", payload: payload)
  }

  public func revealInFinderRequest(for row: FileTreePanelRow) -> ActionRequest {
    ActionRequest(
      id: "file_tree.reveal_in_finder", payload: ["path": .string(row.entry.absolutePath)])
  }

  public func openExternallyRequest(for row: FileTreePanelRow) -> ActionRequest {
    ActionRequest(
      id: "file_tree.open_externally", payload: ["path": .string(row.entry.absolutePath)])
  }

  public func toggleDotfilesRequest() -> ActionRequest {
    ActionRequest(id: "file_tree.toggle_dotfiles")
  }

  public func toggleNoiseRequest() -> ActionRequest {
    ActionRequest(id: "file_tree.toggle_noise")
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
  public var expandedEntryIDs: Set<FileTreeEntryID>
  public var lastLocalIntent: FileTreePanelLocalIntent

  public init(
    selectedEntryID: FileTreeEntryID? = nil,
    expandedEntryIDs: Set<FileTreeEntryID> = [],
    lastLocalIntent: FileTreePanelLocalIntent = .none
  ) {
    self.selectedEntryID = selectedEntryID
    self.expandedEntryIDs = expandedEntryIDs
    self.lastLocalIntent = lastLocalIntent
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
