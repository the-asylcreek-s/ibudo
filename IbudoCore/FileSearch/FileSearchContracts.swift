import Foundation

public struct FileSearchIndexGeneration: Sendable, Codable, Equatable, Hashable, Comparable {
  public let rawValue: Int

  public static let initial = FileSearchIndexGeneration(0)

  public init(_ rawValue: Int) {
    self.rawValue = rawValue
  }

  public func next() -> FileSearchIndexGeneration {
    FileSearchIndexGeneration(rawValue + 1)
  }

  public static func < (lhs: FileSearchIndexGeneration, rhs: FileSearchIndexGeneration) -> Bool {
    lhs.rawValue < rhs.rawValue
  }
}

public struct FileSearchContentRevision: Sendable, Codable, Equatable, Hashable, Comparable {
  public let rawValue: Int

  public static let initial = FileSearchContentRevision(0)

  public init(_ rawValue: Int) {
    self.rawValue = rawValue
  }

  public func next() -> FileSearchContentRevision {
    FileSearchContentRevision(rawValue + 1)
  }

  public static func < (lhs: FileSearchContentRevision, rhs: FileSearchContentRevision) -> Bool {
    lhs.rawValue < rhs.rawValue
  }
}

public struct FileSearchQueryGeneration: Sendable, Codable, Equatable, Hashable, Comparable {
  public let rawValue: Int

  public static let initial = FileSearchQueryGeneration(0)

  public init(_ rawValue: Int) {
    self.rawValue = rawValue
  }

  public func next() -> FileSearchQueryGeneration {
    FileSearchQueryGeneration(rawValue + 1)
  }

  public static func < (lhs: FileSearchQueryGeneration, rhs: FileSearchQueryGeneration) -> Bool {
    lhs.rawValue < rhs.rawValue
  }
}

public struct FileSearchRecordID: Sendable, Codable, Equatable, Hashable, RawRepresentable,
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

public enum FileSearchLimitReason: String, Sendable, Codable, Equatable, Hashable {
  case recordCount
  case depth
  case elapsedTime
}

public enum FileSearchUnavailableReason: String, Sendable, Codable, Equatable, Hashable {
  case noSelectedRoot
  case remoteUnavailable
  case invalidPath
  case missing
  case unreadable
  case notDirectory
  case outsideRoot
  case storageUnavailable
  case staleResult
}

public enum FileSearchFailureReason: String, Sendable, Codable, Equatable, Hashable {
  case invalidPath
  case missing
  case unreadable
  case notDirectory
  case outsideRoot
  case failedIndexing
  case failedQuery
  case staleResult
  case unknown
}

public struct FileSearchIndexSummary: Sendable, Codable, Equatable, Hashable {
  public var indexedCount: Int
  public var skippedCount: Int
  public var limitedCount: Int
  public var maxDepthVisited: Int
  public var elapsedMilliseconds: Int
  public var limitReasons: Set<FileSearchLimitReason>

  public init(
    indexedCount: Int = 0,
    skippedCount: Int = 0,
    limitedCount: Int = 0,
    maxDepthVisited: Int = 0,
    elapsedMilliseconds: Int = 0,
    limitReasons: Set<FileSearchLimitReason> = []
  ) {
    self.indexedCount = max(0, indexedCount)
    self.skippedCount = max(0, skippedCount)
    self.limitedCount = max(0, limitedCount)
    self.maxDepthVisited = max(0, maxDepthVisited)
    self.elapsedMilliseconds = max(0, elapsedMilliseconds)
    self.limitReasons = limitReasons
  }
}

public enum FileSearchIndexStatus: Sendable, Codable, Equatable, Hashable {
  case idle
  case queued
  case indexing(FileSearchIndexSummary)
  case ready(FileSearchIndexSummary)
  case stale(FileSearchIndexSummary)
  case limited(FileSearchIndexSummary)
  case failed(FileSearchFailureReason, FileSearchIndexSummary?)
  case unavailable(FileSearchUnavailableReason)
}

public struct FileSearchRootIdentity: Sendable, Codable, Equatable, Hashable {
  public let workspaceID: WorkspaceID
  public let workspaceTabID: WorkspaceTabID
  public let rootPath: String
  public let sourcePaneContentID: PaneContentID
  public let rootGeneration: FileTreeContextGeneration
  public let indexGeneration: FileSearchIndexGeneration
  public let contentRevision: FileSearchContentRevision

  public init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    rootPath: String,
    sourcePaneContentID: PaneContentID,
    rootGeneration: FileTreeContextGeneration = .initial,
    indexGeneration: FileSearchIndexGeneration = .initial,
    contentRevision: FileSearchContentRevision = .initial
  ) throws {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.rootPath = try FileTreePolicy.validateLocalAbsolutePath(rootPath)
    self.sourcePaneContentID = sourcePaneContentID
    self.rootGeneration = rootGeneration
    self.indexGeneration = indexGeneration
    self.contentRevision = contentRevision
  }

  fileprivate init(
    validatedWorkspaceID workspaceID: WorkspaceID,
    validatedWorkspaceTabID workspaceTabID: WorkspaceTabID,
    validatedRootPath rootPath: String,
    validatedSourcePaneContentID sourcePaneContentID: PaneContentID,
    validatedRootGeneration rootGeneration: FileTreeContextGeneration,
    validatedIndexGeneration indexGeneration: FileSearchIndexGeneration,
    validatedContentRevision contentRevision: FileSearchContentRevision
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.rootPath = rootPath
    self.sourcePaneContentID = sourcePaneContentID
    self.rootGeneration = rootGeneration
    self.indexGeneration = indexGeneration
    self.contentRevision = contentRevision
  }

  private enum CodingKeys: String, CodingKey {
    case workspaceID
    case workspaceTabID
    case rootPath
    case sourcePaneContentID
    case rootGeneration
    case indexGeneration
    case contentRevision
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    try self.init(
      workspaceID: try container.decode(WorkspaceID.self, forKey: .workspaceID),
      workspaceTabID: try container.decode(WorkspaceTabID.self, forKey: .workspaceTabID),
      rootPath: try container.decode(String.self, forKey: .rootPath),
      sourcePaneContentID: try container.decode(PaneContentID.self, forKey: .sourcePaneContentID),
      rootGeneration: try container.decodeIfPresent(
        FileTreeContextGeneration.self,
        forKey: .rootGeneration
      ) ?? .initial,
      indexGeneration: try container.decodeIfPresent(
        FileSearchIndexGeneration.self,
        forKey: .indexGeneration
      ) ?? .initial,
      contentRevision: try container.decodeIfPresent(
        FileSearchContentRevision.self,
        forKey: .contentRevision
      ) ?? .initial
    )
  }
}

public struct FileSearchRequestIdentity: Sendable, Codable, Equatable, Hashable {
  public let rootIdentity: FileSearchRootIdentity
  public let queryGeneration: FileSearchQueryGeneration

  public var workspaceID: WorkspaceID { rootIdentity.workspaceID }
  public var workspaceTabID: WorkspaceTabID { rootIdentity.workspaceTabID }
  public var rootPath: String { rootIdentity.rootPath }
  public var sourcePaneContentID: PaneContentID { rootIdentity.sourcePaneContentID }
  public var rootGeneration: FileTreeContextGeneration { rootIdentity.rootGeneration }
  public var indexGeneration: FileSearchIndexGeneration { rootIdentity.indexGeneration }
  public var contentRevision: FileSearchContentRevision { rootIdentity.contentRevision }

  public init(
    rootIdentity: FileSearchRootIdentity,
    queryGeneration: FileSearchQueryGeneration = .initial
  ) {
    self.rootIdentity = rootIdentity
    self.queryGeneration = queryGeneration
  }

  public func accepts(resultFor identity: FileSearchRequestIdentity) -> Bool {
    self == identity
  }

  public func withWorkspaceTabID(_ workspaceTabID: WorkspaceTabID) -> FileSearchRequestIdentity {
    withRootIdentity(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      rootPath: rootPath,
      sourcePaneContentID: sourcePaneContentID,
      rootGeneration: rootGeneration,
      indexGeneration: indexGeneration,
      contentRevision: contentRevision
    )
  }

  public func withRootPath(_ rootPath: String) throws -> FileSearchRequestIdentity {
    try FileSearchRequestIdentity(
      rootIdentity: FileSearchRootIdentity(
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        rootPath: rootPath,
        sourcePaneContentID: sourcePaneContentID,
        rootGeneration: rootGeneration,
        indexGeneration: indexGeneration,
        contentRevision: contentRevision
      ),
      queryGeneration: queryGeneration
    )
  }

  public func withSourcePaneContentID(_ sourcePaneContentID: PaneContentID)
    -> FileSearchRequestIdentity
  {
    withRootIdentity(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      rootPath: rootPath,
      sourcePaneContentID: sourcePaneContentID,
      rootGeneration: rootGeneration,
      indexGeneration: indexGeneration,
      contentRevision: contentRevision
    )
  }

  public func withRootGeneration(_ rootGeneration: FileTreeContextGeneration)
    -> FileSearchRequestIdentity
  {
    withRootIdentity(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      rootPath: rootPath,
      sourcePaneContentID: sourcePaneContentID,
      rootGeneration: rootGeneration,
      indexGeneration: indexGeneration,
      contentRevision: contentRevision
    )
  }

  public func withIndexGeneration(_ indexGeneration: FileSearchIndexGeneration)
    -> FileSearchRequestIdentity
  {
    withRootIdentity(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      rootPath: rootPath,
      sourcePaneContentID: sourcePaneContentID,
      rootGeneration: rootGeneration,
      indexGeneration: indexGeneration,
      contentRevision: contentRevision
    )
  }

  public func withQueryGeneration(_ queryGeneration: FileSearchQueryGeneration)
    -> FileSearchRequestIdentity
  {
    FileSearchRequestIdentity(rootIdentity: rootIdentity, queryGeneration: queryGeneration)
  }

  public func withContentRevision(_ contentRevision: FileSearchContentRevision)
    -> FileSearchRequestIdentity
  {
    withRootIdentity(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      rootPath: rootPath,
      sourcePaneContentID: sourcePaneContentID,
      rootGeneration: rootGeneration,
      indexGeneration: indexGeneration,
      contentRevision: contentRevision
    )
  }

  private func withRootIdentity(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    rootPath: String,
    sourcePaneContentID: PaneContentID,
    rootGeneration: FileTreeContextGeneration,
    indexGeneration: FileSearchIndexGeneration,
    contentRevision: FileSearchContentRevision
  ) -> FileSearchRequestIdentity {
    let identity = FileSearchRootIdentity(
      validatedWorkspaceID: workspaceID,
      validatedWorkspaceTabID: workspaceTabID,
      validatedRootPath: rootPath,
      validatedSourcePaneContentID: sourcePaneContentID,
      validatedRootGeneration: rootGeneration,
      validatedIndexGeneration: indexGeneration,
      validatedContentRevision: contentRevision
    )

    return FileSearchRequestIdentity(
      rootIdentity: identity,
      queryGeneration: queryGeneration
    )
  }
}

public struct FileSearchRecord: Sendable, Codable, Equatable, Hashable, Identifiable {
  public let id: FileSearchRecordID
  public let rootPath: String
  public let absolutePath: String
  public let relativePath: String
  public let basename: String
  public let kind: FileTreeEntryKind
  public let byteSize: Int?
  public let modificationDate: Date?
  public let isHidden: Bool
  public let isStaticNoise: Bool
  public let normalizedName: String
  public let normalizedRelativePath: String
  public let generation: FileSearchIndexGeneration

  public init(
    rootPath: String,
    absolutePath: String,
    kind: FileTreeEntryKind,
    byteSize: Int? = nil,
    modificationDate: Date? = nil,
    generation: FileSearchIndexGeneration = .initial
  ) throws {
    let normalizedRoot = try FileTreePolicy.validateLocalAbsolutePath(rootPath)
    let normalizedPath = try FileTreePolicy.validateLocalAbsolutePath(absolutePath)
    let relativePath = try FileTreePolicy.relativePath(
      rootPath: normalizedRoot,
      absolutePath: normalizedPath
    )
    let basename = FileTreePolicy.displayName(
      relativePath: relativePath,
      absolutePath: normalizedPath
    )

    self.id = FileSearchRecordID(FileSearchPolicy.normalizedRecordIdentityPath(relativePath))
    self.rootPath = normalizedRoot
    self.absolutePath = normalizedPath
    self.relativePath = relativePath
    self.basename = basename
    self.kind = kind
    self.byteSize = byteSize.map { max(0, $0) }
    self.modificationDate = modificationDate
    self.isHidden = FileSearchPolicy.isHiddenRelativePath(relativePath)
    self.isStaticNoise = FileSearchPolicy.isStaticNoiseRelativePath(relativePath)
    self.normalizedName = FileSearchPolicy.normalizedPathText(basename)
    self.normalizedRelativePath = FileSearchPolicy.normalizedPathText(relativePath)
    self.generation = generation
  }

  /// For a scanner that built the paths itself: `rootPath` and `absolutePath` are already normalized,
  /// `absolutePath` lies under `rootPath`, and `relativePath` is their difference. Nothing is
  /// re-validated, which the throwing initializer costs several path splits per record.
  public init(
    validatedRootPath rootPath: String,
    absolutePath: String,
    relativePath: String,
    basename: String,
    kind: FileTreeEntryKind,
    byteSize: Int? = nil,
    modificationDate: Date? = nil,
    isHidden: Bool,
    isStaticNoise: Bool,
    generation: FileSearchIndexGeneration = .initial
  ) {
    self.id = FileSearchRecordID(FileSearchPolicy.normalizedRecordIdentityPath(relativePath))
    self.rootPath = rootPath
    self.absolutePath = absolutePath
    self.relativePath = relativePath
    self.basename = basename
    self.kind = kind
    self.byteSize = byteSize.map { max(0, $0) }
    self.modificationDate = modificationDate
    self.isHidden = isHidden
    self.isStaticNoise = isStaticNoise
    self.normalizedName = FileSearchPolicy.normalizedPathText(basename)
    self.normalizedRelativePath = FileSearchPolicy.normalizedPathText(relativePath)
    self.generation = generation
  }

  public init?(
    storedID: FileSearchRecordID,
    rootPath: String,
    absolutePath: String,
    relativePath: String,
    basename: String,
    kind: FileTreeEntryKind,
    byteSize: Int?,
    modificationDate: Date?,
    isHidden: Bool,
    isStaticNoise: Bool,
    normalizedName: String,
    normalizedRelativePath: String,
    generation: FileSearchIndexGeneration
  ) {
    let derivedAbsolutePath =
      relativePath.isEmpty
      ? rootPath
      : rootPath == "/" ? "/" + relativePath : rootPath + "/" + relativePath

    guard
      Self.isNormalizedAbsolutePath(rootPath),
      Self.isNormalizedRelativePath(relativePath),
      absolutePath == derivedAbsolutePath,
      FileTreePolicy.displayName(
        relativePath: relativePath,
        absolutePath: absolutePath
      ) == basename,
      storedID
        == FileSearchRecordID(
          FileSearchPolicy.normalizedRecordIdentityPath(relativePath)
        ),
      byteSize.map({ $0 >= 0 }) ?? true,
      isHidden == FileSearchPolicy.isHiddenRelativePath(relativePath),
      isStaticNoise == FileSearchPolicy.isStaticNoiseRelativePath(relativePath),
      normalizedName == FileSearchPolicy.normalizedPathText(basename),
      normalizedRelativePath == FileSearchPolicy.normalizedPathText(relativePath)
    else {
      return nil
    }

    self.id = storedID
    self.rootPath = rootPath
    self.absolutePath = absolutePath
    self.relativePath = relativePath
    self.basename = basename
    self.kind = kind
    self.byteSize = byteSize
    self.modificationDate = modificationDate
    self.isHidden = isHidden
    self.isStaticNoise = isStaticNoise
    self.normalizedName = normalizedName
    self.normalizedRelativePath = normalizedRelativePath
    self.generation = generation
  }

  private static func isNormalizedAbsolutePath(_ path: String) -> Bool {
    guard path.hasPrefix("/"), !path.contains("\u{0}") else {
      return false
    }
    guard path != "/" else {
      return true
    }
    guard !path.hasSuffix("/") else {
      return false
    }
    return path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
      .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
  }

  private static func isNormalizedRelativePath(_ path: String) -> Bool {
    guard !path.contains("\u{0}"), !path.hasPrefix("/"), !path.hasSuffix("/") else {
      return false
    }
    guard !path.isEmpty else {
      return true
    }
    return path.split(separator: "/", omittingEmptySubsequences: false)
      .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
  }

  private enum CodingKeys: String, CodingKey {
    case id
    case rootPath
    case absolutePath
    case relativePath
    case basename
    case kind
    case byteSize
    case modificationDate
    case isHidden
    case isStaticNoise
    case normalizedName
    case normalizedRelativePath
    case generation
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    try self.init(
      rootPath: try container.decode(String.self, forKey: .rootPath),
      absolutePath: try container.decode(String.self, forKey: .absolutePath),
      kind: try container.decode(FileTreeEntryKind.self, forKey: .kind),
      byteSize: try container.decodeIfPresent(Int.self, forKey: .byteSize),
      modificationDate: try container.decodeIfPresent(Date.self, forKey: .modificationDate),
      generation: try container.decodeIfPresent(FileSearchIndexGeneration.self, forKey: .generation)
        ?? .initial
    )
  }
}

public struct FileSearchQuery: Sendable, Codable, Equatable, Hashable {
  public let rawText: String
  public let normalizedText: String
  public let normalizedWords: [String]
  public let includeHidden: Bool
  public let includeStaticNoise: Bool
  public let limit: Int

  public init(
    rawText: String,
    includeHidden: Bool = false,
    includeStaticNoise: Bool = false,
    limit: Int = FileSearchPolicy.defaultQueryLimit
  ) {
    self.rawText = rawText
    self.normalizedText = FileSearchPolicy.normalizedPathText(rawText)
    self.normalizedWords = FileSearchPolicy.normalizedQueryWords(rawText)
    self.includeHidden = includeHidden
    self.includeStaticNoise = includeStaticNoise
    self.limit = FileSearchPolicy.clampedQueryLimit(limit)
  }

  private enum CodingKeys: String, CodingKey {
    case rawText
    case normalizedText
    case normalizedWords
    case includeHidden
    case includeStaticNoise
    case limit
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    self.init(
      rawText: try container.decode(String.self, forKey: .rawText),
      includeHidden: try container.decodeIfPresent(Bool.self, forKey: .includeHidden) ?? false,
      includeStaticNoise: try container.decodeIfPresent(Bool.self, forKey: .includeStaticNoise)
        ?? false,
      limit: try container.decodeIfPresent(Int.self, forKey: .limit)
        ?? FileSearchPolicy.defaultQueryLimit
    )
  }
}

public struct FileSearchMatchRange: Sendable, Codable, Equatable, Hashable {
  public let location: Int
  public let length: Int

  public init(location: Int, length: Int) {
    self.location = max(0, location)
    self.length = max(0, length)
  }
}

public struct FileSearchResult: Sendable, Codable, Equatable, Hashable {
  public let record: FileSearchRecord
  public let score: Int
  public let matchedRanges: [FileSearchMatchRange]

  public init(record: FileSearchRecord, score: Int, matchedRanges: [FileSearchMatchRange] = []) {
    self.record = record
    self.score = max(0, score)
    self.matchedRanges = matchedRanges
  }
}

public struct FileSearchSnapshot: Sendable, Codable, Equatable, Hashable {
  public let identity: FileSearchRootIdentity
  public let requestIdentity: FileSearchRequestIdentity
  public let status: FileSearchIndexStatus
  public let query: FileSearchQuery
  public let results: [FileSearchResult]

  public init(
    identity: FileSearchRootIdentity,
    requestIdentity: FileSearchRequestIdentity,
    status: FileSearchIndexStatus,
    query: FileSearchQuery,
    results: [FileSearchResult]
  ) {
    self.identity = requestIdentity.rootIdentity
    self.requestIdentity = requestIdentity
    self.status = status
    self.query = query
    self.results = results
  }

  public init(
    requestIdentity: FileSearchRequestIdentity,
    status: FileSearchIndexStatus,
    query: FileSearchQuery,
    results: [FileSearchResult]
  ) {
    self.init(
      identity: requestIdentity.rootIdentity,
      requestIdentity: requestIdentity,
      status: status,
      query: query,
      results: results
    )
  }

  private enum CodingKeys: String, CodingKey {
    case identity
    case requestIdentity
    case status
    case query
    case results
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    try self.init(
      identity: container.decode(FileSearchRootIdentity.self, forKey: .identity),
      requestIdentity: container.decode(FileSearchRequestIdentity.self, forKey: .requestIdentity),
      status: container.decode(FileSearchIndexStatus.self, forKey: .status),
      query: container.decode(FileSearchQuery.self, forKey: .query),
      results: container.decode([FileSearchResult].self, forKey: .results)
    )
  }
}
