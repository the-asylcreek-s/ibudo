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

/// Asks the panel to scroll to a revealed folder. A nil entry is the root.
public struct FileTreeRevealRequest: Equatable, Sendable {
  public let entryID: FileTreeEntryID?
  public let requestedAt: ContinuousClock.Instant

  public init(entryID: FileTreeEntryID?, requestedAt: ContinuousClock.Instant = .now) {
    self.entryID = entryID
    self.requestedAt = requestedAt
  }
}

public struct FileTreePanelPresentation: Equatable, Sendable {
  public var allowsViewerPaths = true
  public var allowsPreview = true
  public var allowsSearch = true
  public var remoteHelperRetryAvailable = false
  public var uploadProfileID: UUID?
  /// The nvim of the pane the tree follows, as `tool.remote.nvim.open` scope; nil when it has none.
  public var nvimOpenPayload: [String: ActionPayload]?
  public var revealRequest: FileTreeRevealRequest?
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
