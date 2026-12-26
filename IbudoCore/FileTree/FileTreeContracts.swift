import Foundation

public struct FileTreeContextGeneration: Sendable, Codable, Equatable, Hashable, Comparable {
  public let rawValue: Int

  public static let initial = FileTreeContextGeneration(0)

  public init(_ rawValue: Int) {
    self.rawValue = rawValue
  }

  public func next() -> FileTreeContextGeneration {
    FileTreeContextGeneration(rawValue + 1)
  }

  public static func < (lhs: FileTreeContextGeneration, rhs: FileTreeContextGeneration)
    -> Bool
  {
    lhs.rawValue < rhs.rawValue
  }
}

public struct FileTreeRequestID: Sendable, Codable, Equatable, Hashable, RawRepresentable,
  ExpressibleByStringLiteral
{
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  public init(_ rawValue: String) {
    self.rawValue = rawValue
  }

  public init(stringLiteral value: String) {
    rawValue = value
  }
}

public struct FileTreeEntryID: Sendable, Codable, Equatable, Hashable, RawRepresentable,
  ExpressibleByStringLiteral
{
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  public init(_ rawValue: String) {
    self.rawValue = rawValue
  }

  public init(stringLiteral value: String) {
    rawValue = value
  }
}

public enum FileTreeEntryKind: String, Sendable, Codable, Equatable {
  case directory
  case file
  case symlink
  case package
  case unknown
}

public enum FileTreeUnavailableReason: String, Sendable, Codable, Equatable {
  case noTerminalContext
  /// The focused pane, such as a browser, has no folder to show.
  case noFolder
  /// The other Mac that owns the workspace is not connected.
  case serverOffline
  case remoteUnavailable
  case invalidPath
  case missing
  case unreadable
  case notDirectory
  case outsideRoot
  case staleResult
}

public enum FileTreeFailureReason: String, Sendable, Codable, Equatable {
  case invalidPath
  case missing
  case unreadable
  case notDirectory
  case outsideRoot
  case failedListing
  case staleResult
  case unknown
}

public enum FileTreeRefreshFailureReason: Sendable, Codable, Equatable {
  case failed(FileTreeFailureReason)
  case unavailable(FileTreeUnavailableReason)
}

public enum FileTreeEntryChildState: Sendable, Codable, Equatable {
  case none
  case unloaded
  case loading
  case loaded
  case failed(FileTreeFailureReason)
  case unavailable(FileTreeUnavailableReason)
}

public struct FileTreeFilters: Sendable, Codable, Equatable {
  public var showHiddenDotfiles: Bool
  public var showStaticNoise: Bool
  /// The exact names that count as noise: the viewing Mac's `files.noise`.
  public var noise: [String]

  public init(
    showHiddenDotfiles: Bool = false, showStaticNoise: Bool = false,
    noise: [String] = FileTreePolicy.defaultNoiseNames
  ) {
    self.showHiddenDotfiles = showHiddenDotfiles
    self.showStaticNoise = showStaticNoise
    self.noise = noise
  }

  /// Whether the Dot or Noise filter leaves this name out.
  public func hides(_ name: String) -> Bool {
    !showHiddenDotfiles && FileTreePolicy.isHiddenDotfile(name)
      || !showStaticNoise && noise.contains(name)
  }
}

public struct FileTreeRootContext: Sendable, Codable, Equatable {
  public var workspaceID: WorkspaceID
  public var workspaceTabID: WorkspaceTabID
  public var rootPath: String
  /// The pane that established this root. Search and file watching key on it, so it stays put
  /// while other panes on the same folder take focus.
  public var sourcePaneContentID: PaneContentID
  /// The focused pane the header and pane-bound actions follow; nil means the source pane.
  public var focusedPaneContentID: PaneContentID?
  public var sourcePaneTitle: String?
  public var sourcePaneIndex: Int?
  public var isRemote: Bool
  public var remoteRootID: String?
  public var contextGeneration: FileTreeContextGeneration

  public var actingPaneContentID: PaneContentID { focusedPaneContentID ?? sourcePaneContentID }

  public init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    rootPath: String,
    sourcePaneContentID: PaneContentID,
    focusedPaneContentID: PaneContentID? = nil,
    sourcePaneTitle: String? = nil,
    sourcePaneIndex: Int? = nil,
    isRemote: Bool = false,
    remoteRootID: String? = nil,
    contextGeneration: FileTreeContextGeneration = .initial
  ) throws {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.rootPath = try FileTreePolicy.validateLocalAbsolutePath(rootPath)
    self.sourcePaneContentID = sourcePaneContentID
    self.focusedPaneContentID = focusedPaneContentID
    self.sourcePaneTitle = sourcePaneTitle
    self.sourcePaneIndex = sourcePaneIndex
    self.isRemote = isRemote
    self.remoteRootID = remoteRootID
    self.contextGeneration = contextGeneration
  }

  private enum CodingKeys: String, CodingKey {
    case workspaceID
    case workspaceTabID
    case rootPath
    case sourcePaneContentID
    case focusedPaneContentID
    case sourcePaneTitle
    case sourcePaneIndex
    case isRemote
    case remoteRootID
    case contextGeneration
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    try self.init(
      workspaceID: try container.decode(WorkspaceID.self, forKey: .workspaceID),
      workspaceTabID: try container.decode(WorkspaceTabID.self, forKey: .workspaceTabID),
      rootPath: try container.decode(String.self, forKey: .rootPath),
      sourcePaneContentID: try container.decode(PaneContentID.self, forKey: .sourcePaneContentID),
      focusedPaneContentID: try container.decodeIfPresent(
        PaneContentID.self, forKey: .focusedPaneContentID),
      sourcePaneTitle: try container.decodeIfPresent(String.self, forKey: .sourcePaneTitle),
      sourcePaneIndex: try container.decodeIfPresent(Int.self, forKey: .sourcePaneIndex),
      isRemote: try container.decodeIfPresent(Bool.self, forKey: .isRemote) ?? false,
      remoteRootID: try container.decodeIfPresent(String.self, forKey: .remoteRootID),
      contextGeneration: try container.decodeIfPresent(
        FileTreeContextGeneration.self,
        forKey: .contextGeneration
      ) ?? .initial
    )
  }
}

public struct FileTreeEntry: Sendable, Codable, Equatable, Identifiable {
  public var id: FileTreeEntryID
  public var name: String
  public var absolutePath: String
  public var relativePath: String
  public var kind: FileTreeEntryKind
  public var byteSize: Int?
  public var modificationDate: Date?
  public var isHidden: Bool
  public var childState: FileTreeEntryChildState

  public init(
    rootPath: String,
    absolutePath: String,
    kind: FileTreeEntryKind,
    byteSize: Int? = nil,
    modificationDate: Date? = nil,
    childState: FileTreeEntryChildState? = nil
  ) throws {
    let normalizedPath = try FileTreePolicy.validateLocalAbsolutePath(absolutePath)
    let relativePath = try FileTreePolicy.relativePath(
      rootPath: rootPath, absolutePath: normalizedPath)
    let name = FileTreePolicy.displayName(relativePath: relativePath, absolutePath: normalizedPath)

    self.id = try FileTreePolicy.entryID(rootPath: rootPath, absolutePath: normalizedPath)
    self.name = name
    self.absolutePath = normalizedPath
    self.relativePath = relativePath
    self.kind = kind
    self.byteSize = byteSize.map { max(0, $0) }
    self.modificationDate = modificationDate
    self.isHidden = FileTreePolicy.isHiddenDotfile(name)
    self.childState = childState ?? (FileTreePolicy.isContainerKind(kind) ? .unloaded : .none)
  }

  private enum CodingKeys: String, CodingKey {
    case id
    case name
    case absolutePath
    case relativePath
    case kind
    case byteSize
    case modificationDate
    case isHidden
    case childState
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let absolutePath = try FileTreePolicy.validateLocalAbsolutePath(
      container.decode(String.self, forKey: .absolutePath)
    )
    let relativePath = try Self.normalizedRelativePath(
      container.decode(String.self, forKey: .relativePath)
    )
    let kind = try container.decode(FileTreeEntryKind.self, forKey: .kind)
    guard Self.absolutePath(absolutePath, matchesTailIdentity: relativePath) else {
      throw FileTreePathValidationError.nonNormalizablePath
    }
    let name = FileTreePolicy.displayName(relativePath: relativePath, absolutePath: absolutePath)

    self.id = FileTreeEntryID(relativePath)
    self.name = name
    self.absolutePath = absolutePath
    self.relativePath = relativePath
    self.kind = kind
    self.byteSize = try container.decodeIfPresent(Int.self, forKey: .byteSize).map { max(0, $0) }
    self.modificationDate = try container.decodeIfPresent(Date.self, forKey: .modificationDate)
    self.isHidden = FileTreePolicy.isHiddenDotfile(name)
    self.childState =
      try container.decodeIfPresent(FileTreeEntryChildState.self, forKey: .childState)
      ?? (FileTreePolicy.isContainerKind(kind) ? .unloaded : .none)
  }

  private static func normalizedRelativePath(_ relativePath: String) throws -> String {
    guard !relativePath.contains("\u{0}") else {
      throw FileTreePathValidationError.nulByte
    }

    guard !relativePath.hasPrefix("/") else {
      throw FileTreePathValidationError.relativePath
    }

    var components: [String] = []

    for component in relativePath.split(separator: "/", omittingEmptySubsequences: false) {
      switch component {
      case "", ".":
        continue
      case "..":
        throw FileTreePathValidationError.nonNormalizablePath
      default:
        components.append(String(component))
      }
    }

    return components.joined(separator: "/")
  }

  private static func absolutePath(_ absolutePath: String, matchesTailIdentity relativePath: String)
    -> Bool
  {
    guard !relativePath.isEmpty else {
      return true
    }

    return absolutePath == "/" + relativePath || absolutePath.hasSuffix("/" + relativePath)
  }
}

public struct FileTreeRequestIdentity: Sendable, Codable, Equatable, Hashable {
  public let workspaceID: WorkspaceID
  public let workspaceTabID: WorkspaceTabID
  public let panelMode: PanelModeID
  public let rootPath: String
  public let directoryPath: String
  public let sourcePaneContentID: PaneContentID
  public let contextGeneration: FileTreeContextGeneration
  public let requestID: FileTreeRequestID

  public init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    panelMode: PanelModeID,
    rootPath: String,
    directoryPath: String,
    sourcePaneContentID: PaneContentID,
    contextGeneration: FileTreeContextGeneration,
    requestID: FileTreeRequestID
  ) throws {
    let normalizedRoot = try FileTreePolicy.validateLocalAbsolutePath(rootPath)
    let normalizedDirectory = try FileTreePolicy.validateLocalAbsolutePath(directoryPath)
    guard try FileTreePolicy.isLexicallyContained(path: normalizedDirectory, root: normalizedRoot)
    else {
      throw FileTreePathValidationError.outsideRoot
    }

    self.init(
      validatedWorkspaceID: workspaceID,
      validatedWorkspaceTabID: workspaceTabID,
      validatedPanelMode: panelMode,
      validatedRootPath: normalizedRoot,
      validatedDirectoryPath: normalizedDirectory,
      validatedSourcePaneContentID: sourcePaneContentID,
      validatedContextGeneration: contextGeneration,
      validatedRequestID: requestID
    )
  }

  private init(
    validatedWorkspaceID workspaceID: WorkspaceID,
    validatedWorkspaceTabID workspaceTabID: WorkspaceTabID,
    validatedPanelMode panelMode: PanelModeID,
    validatedRootPath rootPath: String,
    validatedDirectoryPath directoryPath: String,
    validatedSourcePaneContentID sourcePaneContentID: PaneContentID,
    validatedContextGeneration contextGeneration: FileTreeContextGeneration,
    validatedRequestID requestID: FileTreeRequestID
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.panelMode = panelMode
    self.rootPath = rootPath
    self.directoryPath = directoryPath
    self.sourcePaneContentID = sourcePaneContentID
    self.contextGeneration = contextGeneration
    self.requestID = requestID
  }

  public func accepts(resultFor identity: FileTreeRequestIdentity) -> Bool {
    self == identity
  }

  public func withWorkspaceID(_ workspaceID: WorkspaceID) -> FileTreeRequestIdentity {
    FileTreeRequestIdentity(
      validatedWorkspaceID: workspaceID,
      validatedWorkspaceTabID: workspaceTabID,
      validatedPanelMode: panelMode,
      validatedRootPath: rootPath,
      validatedDirectoryPath: directoryPath,
      validatedSourcePaneContentID: sourcePaneContentID,
      validatedContextGeneration: contextGeneration,
      validatedRequestID: requestID
    )
  }

  public func withWorkspaceTabID(_ workspaceTabID: WorkspaceTabID) -> FileTreeRequestIdentity {
    FileTreeRequestIdentity(
      validatedWorkspaceID: workspaceID,
      validatedWorkspaceTabID: workspaceTabID,
      validatedPanelMode: panelMode,
      validatedRootPath: rootPath,
      validatedDirectoryPath: directoryPath,
      validatedSourcePaneContentID: sourcePaneContentID,
      validatedContextGeneration: contextGeneration,
      validatedRequestID: requestID
    )
  }

  public func withPanelMode(_ panelMode: PanelModeID) -> FileTreeRequestIdentity {
    FileTreeRequestIdentity(
      validatedWorkspaceID: workspaceID,
      validatedWorkspaceTabID: workspaceTabID,
      validatedPanelMode: panelMode,
      validatedRootPath: rootPath,
      validatedDirectoryPath: directoryPath,
      validatedSourcePaneContentID: sourcePaneContentID,
      validatedContextGeneration: contextGeneration,
      validatedRequestID: requestID
    )
  }

  public func withRootPath(_ rootPath: String) throws -> FileTreeRequestIdentity {
    try FileTreeRequestIdentity(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      panelMode: panelMode,
      rootPath: rootPath,
      directoryPath: directoryPath,
      sourcePaneContentID: sourcePaneContentID,
      contextGeneration: contextGeneration,
      requestID: requestID
    )
  }

  public func withDirectoryPath(_ directoryPath: String) throws -> FileTreeRequestIdentity {
    try FileTreeRequestIdentity(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      panelMode: panelMode,
      rootPath: rootPath,
      directoryPath: directoryPath,
      sourcePaneContentID: sourcePaneContentID,
      contextGeneration: contextGeneration,
      requestID: requestID
    )
  }

  public func withSourcePaneContentID(_ sourcePaneContentID: PaneContentID)
    -> FileTreeRequestIdentity
  {
    FileTreeRequestIdentity(
      validatedWorkspaceID: workspaceID,
      validatedWorkspaceTabID: workspaceTabID,
      validatedPanelMode: panelMode,
      validatedRootPath: rootPath,
      validatedDirectoryPath: directoryPath,
      validatedSourcePaneContentID: sourcePaneContentID,
      validatedContextGeneration: contextGeneration,
      validatedRequestID: requestID
    )
  }

  public func withContextGeneration(_ contextGeneration: FileTreeContextGeneration)
    -> FileTreeRequestIdentity
  {
    FileTreeRequestIdentity(
      validatedWorkspaceID: workspaceID,
      validatedWorkspaceTabID: workspaceTabID,
      validatedPanelMode: panelMode,
      validatedRootPath: rootPath,
      validatedDirectoryPath: directoryPath,
      validatedSourcePaneContentID: sourcePaneContentID,
      validatedContextGeneration: contextGeneration,
      validatedRequestID: requestID
    )
  }

  public func withRequestID(_ requestID: FileTreeRequestID) -> FileTreeRequestIdentity {
    FileTreeRequestIdentity(
      validatedWorkspaceID: workspaceID,
      validatedWorkspaceTabID: workspaceTabID,
      validatedPanelMode: panelMode,
      validatedRootPath: rootPath,
      validatedDirectoryPath: directoryPath,
      validatedSourcePaneContentID: sourcePaneContentID,
      validatedContextGeneration: contextGeneration,
      validatedRequestID: requestID
    )
  }

  private enum CodingKeys: String, CodingKey {
    case workspaceID
    case workspaceTabID
    case panelMode
    case rootPath
    case directoryPath
    case sourcePaneContentID
    case contextGeneration
    case requestID
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let panelModeRawValue = try container.decode(String.self, forKey: .panelMode)
    guard let panelMode = PanelModeID(rawValue: panelModeRawValue) else {
      throw DecodingError.dataCorruptedError(
        forKey: .panelMode,
        in: container,
        debugDescription: "Unknown file tree panel mode"
      )
    }

    try self.init(
      workspaceID: try container.decode(WorkspaceID.self, forKey: .workspaceID),
      workspaceTabID: try container.decode(WorkspaceTabID.self, forKey: .workspaceTabID),
      panelMode: panelMode,
      rootPath: try container.decode(String.self, forKey: .rootPath),
      directoryPath: try container.decode(String.self, forKey: .directoryPath),
      sourcePaneContentID: try container.decode(PaneContentID.self, forKey: .sourcePaneContentID),
      contextGeneration: try container.decode(
        FileTreeContextGeneration.self, forKey: .contextGeneration),
      requestID: try container.decode(FileTreeRequestID.self, forKey: .requestID)
    )
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)

    try container.encode(workspaceID, forKey: .workspaceID)
    try container.encode(workspaceTabID, forKey: .workspaceTabID)
    try container.encode(panelMode.rawValue, forKey: .panelMode)
    try container.encode(rootPath, forKey: .rootPath)
    try container.encode(directoryPath, forKey: .directoryPath)
    try container.encode(sourcePaneContentID, forKey: .sourcePaneContentID)
    try container.encode(contextGeneration, forKey: .contextGeneration)
    try container.encode(requestID, forKey: .requestID)
  }
}

public struct FileTreeDirectoryListing: Sendable, Codable, Equatable {
  public var entries: [FileTreeEntry]
  public var isLimited: Bool
  public var totalEntryCount: Int
  public var rowLimit: Int
  /// Names that no path can carry, such as Finder's custom icon file `Icon\r`.
  public var omitted: [String] = []

  public init(
    entries: [FileTreeEntry],
    isLimited: Bool,
    totalEntryCount: Int,
    rowLimit: Int = FileTreePolicy.defaultRowLimit
  ) {
    self.entries = entries
    self.isLimited = isLimited
    self.totalEntryCount = max(0, totalEntryCount)
    self.rowLimit = max(0, rowLimit)
  }

  private enum CodingKeys: String, CodingKey {
    case entries
    case isLimited
    case totalEntryCount
    case rowLimit
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let decodedEntries = try container.decode([FileTreeEntry].self, forKey: .entries)
    let decodedIsLimited = try container.decode(Bool.self, forKey: .isLimited)
    let decodedTotalEntryCount = try container.decode(Int.self, forKey: .totalEntryCount)
    let decodedRowLimit =
      try container.decodeIfPresent(Int.self, forKey: .rowLimit) ?? FileTreePolicy.defaultRowLimit
    let rowLimit = max(0, decodedRowLimit)
    let entries = Array(decodedEntries.prefix(rowLimit))
    let totalEntryCount = max(decodedEntries.count, decodedTotalEntryCount)

    self.entries = entries
    self.isLimited =
      decodedIsLimited || decodedEntries.count > rowLimit
      || totalEntryCount > entries.count
    self.totalEntryCount = totalEntryCount
    self.rowLimit = rowLimit
  }
}

public enum FileTreeDirectoryState: Sendable, Codable, Equatable {
  case idle
  case loading(FileTreeRequestIdentity)
  case loaded(FileTreeDirectoryListing, FileTreeRequestIdentity)
  case failed(FileTreeFailureReason, FileTreeRequestIdentity)
  case unavailable(FileTreeUnavailableReason)

  public var requestIdentity: FileTreeRequestIdentity? {
    switch self {
    case .idle, .unavailable:
      nil
    case .loading(let identity), .loaded(_, let identity), .failed(_, let identity):
      identity
    }
  }
}

public struct FileTreePanelState: Sendable, Codable, Equatable {
  public var rootContext: FileTreeRootContext?
  public var directoryState: FileTreeDirectoryState
  public var directoryStates: [String: FileTreeDirectoryState]
  public var refreshIdentities: [String: FileTreeRequestIdentity]
  public var refreshFailures: [String: FileTreeRefreshFailureReason]
  public var expandedEntryIDs: Set<FileTreeEntryID>
  public var selectedEntryID: FileTreeEntryID?
  public var filters: FileTreeFilters
  public var requestGeneration: FileTreeContextGeneration

  public init(
    rootContext: FileTreeRootContext? = nil,
    directoryState: FileTreeDirectoryState = .idle,
    directoryStates: [String: FileTreeDirectoryState] = [:],
    refreshIdentities: [String: FileTreeRequestIdentity] = [:],
    refreshFailures: [String: FileTreeRefreshFailureReason] = [:],
    expandedEntryIDs: Set<FileTreeEntryID> = [],
    selectedEntryID: FileTreeEntryID? = nil,
    filters: FileTreeFilters = FileTreeFilters(),
    requestGeneration: FileTreeContextGeneration = .initial
  ) {
    self.rootContext = rootContext
    self.directoryState = directoryState
    self.directoryStates = directoryStates
    self.refreshIdentities = refreshIdentities
    self.refreshFailures = refreshFailures
    self.expandedEntryIDs = expandedEntryIDs
    self.selectedEntryID = selectedEntryID
    self.filters = filters
    self.requestGeneration = requestGeneration
  }
}
