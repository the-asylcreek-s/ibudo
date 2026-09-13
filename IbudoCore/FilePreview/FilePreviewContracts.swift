import Foundation

public enum LocalFileLocationValidationError: Error, Equatable, Sendable {
  case emptyPath
  case remotePath
  case relativePathWithoutRoot
  case nulByte
  case malformedPath
  case nonNormalizablePath
}

public struct LocalFileLocation: Sendable, Codable, Equatable, Hashable {
  public let path: String
  public let rootPath: String?

  public init(path: String, rootPath: String? = nil) throws {
    guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw LocalFileLocationValidationError.emptyPath
    }

    guard !path.contains("\u{0}") && !(rootPath?.contains("\u{0}") ?? false) else {
      throw LocalFileLocationValidationError.nulByte
    }

    if path.hasPrefix("/") {
      let normalizedPath = try Self.normalizedAbsolutePath(path)
      let normalizedRoot = try rootPath.map { try Self.normalizedAbsoluteRoot($0) }

      try Self.validateLexicalContainment(path: normalizedPath, root: normalizedRoot)

      self.path = normalizedPath
      self.rootPath = normalizedRoot
      return
    }

    if Self.hasMalformedFileURLPrefix(path) {
      throw LocalFileLocationValidationError.malformedPath
    }

    if Self.hasSchemePrefix(path) {
      throw LocalFileLocationValidationError.remotePath
    }

    if Self.hasKnownRemoteURLPrefix(path) {
      throw LocalFileLocationValidationError.remotePath
    }

    let normalizedRoot = try rootPath.map { try Self.normalizedAbsoluteRoot($0) }

    if !Self.hasSchemePrefix(path) && Self.hasRemoteLikePrefix(path) {
      throw LocalFileLocationValidationError.remotePath
    }

    guard let normalizedRoot else {
      if Self.hasSchemePrefix(path) {
        throw LocalFileLocationValidationError.remotePath
      }

      throw LocalFileLocationValidationError.relativePathWithoutRoot
    }

    let normalizedPath = try Self.normalizedAbsolutePath(
      Self.join(root: normalizedRoot, relativePath: path)
    )

    try Self.validateLexicalContainment(path: normalizedPath, root: normalizedRoot)

    self.path = normalizedPath
    self.rootPath = normalizedRoot
  }

  public var fileIdentity: String {
    path
  }

  public func matchesSameLocalFile(_ other: LocalFileLocation) -> Bool {
    fileIdentity == other.fileIdentity
  }

  public var isLexicallyContainedInRoot: Bool {
    guard let rootPath else {
      return true
    }

    return Self.isLexicallyContained(path: path, root: rootPath)
  }

  public var requiresResolvedRootContainmentCheck: Bool {
    rootPath != nil
  }

  private enum CodingKeys: String, CodingKey {
    case path
    case rootPath
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let path = try container.decode(String.self, forKey: .path)
    let rootPath = try container.decodeIfPresent(String.self, forKey: .rootPath)

    try self.init(path: path, rootPath: rootPath)
  }

  private static func normalizedAbsoluteRoot(_ rootPath: String) throws -> String {
    guard !rootPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw LocalFileLocationValidationError.nonNormalizablePath
    }

    return try normalizedAbsolutePath(rootPath)
  }

  private static func normalizedAbsolutePath(_ path: String) throws -> String {
    guard path.hasPrefix("/") else {
      throw LocalFileLocationValidationError.nonNormalizablePath
    }

    var components: [String] = []

    for component in path.split(separator: "/", omittingEmptySubsequences: false).dropFirst() {
      switch component {
      case "", ".":
        continue
      case "..":
        guard !components.isEmpty else {
          throw LocalFileLocationValidationError.nonNormalizablePath
        }
        components.removeLast()
      default:
        components.append(String(component))
      }
    }

    let normalized = "/" + components.joined(separator: "/")

    guard normalized.hasPrefix("/") else {
      throw LocalFileLocationValidationError.nonNormalizablePath
    }

    return normalized
  }

  private static func join(root: String, relativePath: String) -> String {
    root == "/" ? "/" + relativePath : root + "/" + relativePath
  }

  private static func validateLexicalContainment(path: String, root: String?) throws {
    guard let root else {
      return
    }

    guard isLexicallyContained(path: path, root: root) else {
      throw LocalFileLocationValidationError.nonNormalizablePath
    }
  }

  private static func isLexicallyContained(path: String, root: String) -> Bool {
    root == "/" || path == root || path.hasPrefix(root + "/")
  }

  private static func hasMalformedFileURLPrefix(_ path: String) -> Bool {
    path.lowercased().hasPrefix("file://")
  }

  private static func hasKnownRemoteURLPrefix(_ path: String) -> Bool {
    let lowercasedPath = path.lowercased()

    return lowercasedPath.hasPrefix("ssh://") || lowercasedPath.hasPrefix("sftp://")
  }

  private static func hasSchemePrefix(_ path: String) -> Bool {
    guard let schemeEnd = path.range(of: "://")?.lowerBound else {
      return false
    }

    return path[..<schemeEnd].allSatisfy { character in
      character.isLetter || character.isNumber || character == "+" || character == "-"
        || character == "."
    }
  }

  private static func hasRemoteLikePrefix(_ path: String) -> Bool {
    guard let colonIndex = path.firstIndex(of: ":") else {
      return false
    }

    let prefix = path[..<colonIndex]
    let afterColon = path.index(after: colonIndex)

    if prefix.contains("@") {
      return true
    }

    if startsLikeRemotePathTarget(path[afterColon...]) {
      return true
    }

    guard afterColon < path.endIndex, path[afterColon] == "/" else {
      return path[afterColon...].contains("/")
    }

    guard let slashIndex = path.firstIndex(of: "/") else {
      return true
    }

    return colonIndex < slashIndex
  }

  private static func startsLikeRemotePathTarget(_ target: Substring) -> Bool {
    guard let first = target.first else {
      return false
    }

    return first.isLetter || first == "." || first == "~"
  }
}

public enum FilePreviewDetectedType: String, Sendable, Codable, Equatable {
  case text
  case image
  case quickLookCandidate = "quick_look_candidate"
  case binary
  case directory
  case missing
  case unreadable
  case unsupported
}

public enum FilePreviewMode: String, Sendable, Codable, Equatable {
  case automatic
  case text
  case image
  case quickLook = "quick_look"
  case metadata
}

public enum FilePreviewImageKind: String, Sendable, Codable, Equatable {
  case png
  case jpeg
  case gif
  case heic
  case tiff
  case bmp
  case unknown
}

public enum FilePreviewTextAvailability: Sendable, Codable, Equatable {
  case complete
  case truncated(availableBytes: Int, totalBytes: Int)
}

public enum FilePreviewResolution: Sendable, Codable, Equatable {
  case text(FilePreviewTextAvailability)
  case image(FilePreviewImageKind)
  case quickLookCandidate
  case binary
  case directory
  case missing
  case unreadable
  case unsupported
  case remoteUnavailable
  case remoteError
  case oversized(byteCount: Int, limit: Int)

  public var detectedType: FilePreviewDetectedType {
    switch self {
    case .text:
      .text
    case .image:
      .image
    case .quickLookCandidate:
      .quickLookCandidate
    case .binary:
      .binary
    case .directory:
      .directory
    case .missing:
      .missing
    case .unreadable:
      .unreadable
    case .unsupported, .oversized, .remoteUnavailable, .remoteError:
      .unsupported
    }
  }
}

public enum FilePreviewReadLimit: Sendable, Codable, Equatable {
  case bytes(Int)

  public var byteCount: Int {
    switch self {
    case .bytes(let byteCount):
      byteCount
    }
  }
}

public struct FilePreviewScrollPosition: Sendable, Codable, Equatable {
  public var line: Int
  public var column: Int
  public var verticalOffset: Double

  public init(line: Int = 0, column: Int = 0, verticalOffset: Double = 0) {
    self.line = max(0, line)
    self.column = max(0, column)
    self.verticalOffset = verticalOffset.isFinite ? max(0, verticalOffset) : 0
  }

  private enum CodingKeys: String, CodingKey {
    case line
    case column
    case verticalOffset
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    self.init(
      line: try container.decodeIfPresent(Int.self, forKey: .line) ?? 0,
      column: try container.decodeIfPresent(Int.self, forKey: .column) ?? 0,
      verticalOffset: try container.decodeIfPresent(Double.self, forKey: .verticalOffset) ?? 0
    )
  }
}

public struct FilePreviewSelection: Sendable, Codable, Equatable {
  public var start: Int
  public var end: Int

  public init(start: Int, end: Int) {
    self.start = max(0, min(start, end))
    self.end = max(0, max(start, end))
  }

  public init(range: Range<Int>) {
    self.init(start: range.lowerBound, end: range.upperBound)
  }

  private enum CodingKeys: String, CodingKey {
    case start
    case end
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    self.init(
      start: try container.decode(Int.self, forKey: .start),
      end: try container.decode(Int.self, forKey: .end)
    )
  }
}

public struct FilePreviewPersistedMetadata: Sendable, Codable, Equatable {
  public var displayName: String
  public var detectedType: FilePreviewDetectedType
  public var byteCount: Int?
  public var contentTypeIdentifier: String?

  public init(
    displayName: String,
    detectedType: FilePreviewDetectedType,
    byteCount: Int? = nil,
    contentTypeIdentifier: String? = nil
  ) {
    self.displayName = displayName
    self.detectedType = detectedType
    self.byteCount = byteCount.map { max(0, $0) }
    self.contentTypeIdentifier = contentTypeIdentifier
  }

  private enum CodingKeys: String, CodingKey {
    case displayName
    case detectedType
    case byteCount
    case contentTypeIdentifier
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    self.init(
      displayName: try container.decode(String.self, forKey: .displayName),
      detectedType: try container.decode(FilePreviewDetectedType.self, forKey: .detectedType),
      byteCount: try container.decodeIfPresent(Int.self, forKey: .byteCount),
      contentTypeIdentifier: try container.decodeIfPresent(
        String.self,
        forKey: .contentTypeIdentifier
      )
    )
  }
}

public struct FilePreviewPaneContext: Sendable, Codable, Equatable {
  public var location: FilePreviewLocation
  public var mode: FilePreviewMode
  public var scroll: FilePreviewScrollPosition
  public var selection: FilePreviewSelection?
  public var metadata: FilePreviewPersistedMetadata?

  public init(
    location: LocalFileLocation,
    mode: FilePreviewMode = .automatic,
    scroll: FilePreviewScrollPosition = FilePreviewScrollPosition(),
    selection: FilePreviewSelection? = nil,
    metadata: FilePreviewPersistedMetadata? = nil
  ) {
    self.location = .local(location)
    self.mode = mode
    self.scroll = scroll
    self.selection = selection
    self.metadata = metadata
  }

  public init(
    location: FilePreviewLocation,
    mode: FilePreviewMode = .automatic,
    scroll: FilePreviewScrollPosition = FilePreviewScrollPosition(),
    selection: FilePreviewSelection? = nil,
    metadata: FilePreviewPersistedMetadata? = nil
  ) {
    self.location = location
    self.mode = mode
    self.scroll = scroll
    self.selection = selection
    self.metadata = metadata
  }

}

public struct FilePreviewRequestGeneration: Sendable, Codable, Equatable, Hashable, Comparable {
  public let rawValue: Int

  public static let initial = FilePreviewRequestGeneration(0)

  public init(_ rawValue: Int) {
    self.rawValue = rawValue
  }

  public func next() -> FilePreviewRequestGeneration {
    FilePreviewRequestGeneration(rawValue + 1)
  }

  public static func < (lhs: FilePreviewRequestGeneration, rhs: FilePreviewRequestGeneration)
    -> Bool
  {
    lhs.rawValue < rhs.rawValue
  }
}

public struct FilePreviewRequestIdentity: Sendable, Equatable, Hashable {
  public let workspaceID: WorkspaceID
  public let tabID: WorkspaceTabID
  public let paneID: PaneContentID
  public let location: FilePreviewLocation
  public let generation: FilePreviewRequestGeneration

  public init(
    workspaceID: WorkspaceID,
    tabID: WorkspaceTabID,
    paneID: PaneContentID,
    location: FilePreviewLocation,
    generation: FilePreviewRequestGeneration
  ) {
    self.workspaceID = workspaceID
    self.tabID = tabID
    self.paneID = paneID
    self.location = location
    self.generation = generation
  }

  public init(
    workspaceID: WorkspaceID, tabID: WorkspaceTabID, paneID: PaneContentID,
    location: LocalFileLocation, generation: FilePreviewRequestGeneration
  ) {
    self.init(
      workspaceID: workspaceID, tabID: tabID, paneID: paneID,
      location: .local(location), generation: generation)
  }

  public func withLocation(_ location: LocalFileLocation) -> FilePreviewRequestIdentity {
    withLocation(.local(location))
  }

  public func accepts(resultFor identity: FilePreviewRequestIdentity) -> Bool {
    workspaceID == identity.workspaceID
      && tabID == identity.tabID
      && paneID == identity.paneID
      && location.matchesSameFile(identity.location)
      && generation == identity.generation
  }

  public func withWorkspaceID(_ workspaceID: WorkspaceID) -> FilePreviewRequestIdentity {
    FilePreviewRequestIdentity(
      workspaceID: workspaceID,
      tabID: tabID,
      paneID: paneID,
      location: location,
      generation: generation
    )
  }

  public func withTabID(_ tabID: WorkspaceTabID) -> FilePreviewRequestIdentity {
    FilePreviewRequestIdentity(
      workspaceID: workspaceID,
      tabID: tabID,
      paneID: paneID,
      location: location,
      generation: generation
    )
  }

  public func withGeneration(_ generation: FilePreviewRequestGeneration)
    -> FilePreviewRequestIdentity
  {
    FilePreviewRequestIdentity(
      workspaceID: workspaceID,
      tabID: tabID,
      paneID: paneID,
      location: location,
      generation: generation
    )
  }

  public func withPaneID(_ paneID: PaneContentID) -> FilePreviewRequestIdentity {
    FilePreviewRequestIdentity(
      workspaceID: workspaceID,
      tabID: tabID,
      paneID: paneID,
      location: location,
      generation: generation
    )
  }

  public func withLocation(_ location: FilePreviewLocation) -> FilePreviewRequestIdentity {
    FilePreviewRequestIdentity(
      workspaceID: workspaceID,
      tabID: tabID,
      paneID: paneID,
      location: location,
      generation: generation
    )
  }
}

public enum FilePreviewLoadState: Sendable, Equatable {
  case idle
  case loading(FilePreviewRequestIdentity)
  case ready(FilePreviewResolution, FilePreviewRequestIdentity)
  case failed(FilePreviewResolution, FilePreviewRequestIdentity)

  public var requestIdentity: FilePreviewRequestIdentity? {
    switch self {
    case .idle:
      nil
    case .loading(let identity), .ready(_, let identity), .failed(_, let identity):
      identity
    }
  }
}
