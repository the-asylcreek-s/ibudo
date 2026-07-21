import Foundation

public enum DiffFileStatus: String, Sendable, Codable, Equatable, CaseIterable {
  case added
  case modified
  case deleted
  case renamed
  case copied
  case typeChanged
  case unmerged
  case unknown
}

public enum DiffLineKind: String, Sendable, Codable, Equatable, CaseIterable {
  case context
  case addition
  case deletion
  case noNewline
}

public enum DiffSizeClass: String, Sendable, Codable, Equatable, CaseIterable {
  case normal
  case large
  case unrenderable
}

public enum DiffSizeReason: String, Sendable, Codable, Equatable, CaseIterable {
  case sourceBytes
  case fileCount
  case lineCount
  case maximumLineBytes
  case binary
  case generated
  case deletionHeavy
}

public struct DiffRange: Sendable, Codable, Equatable {
  public let start: Int
  public let count: Int

  public init(start: Int, count: Int) {
    self.start = start
    self.count = count
  }
}

public struct DiffStats: Sendable, Codable, Equatable {
  public let additions: Int
  public let deletions: Int

  public init(additions: Int, deletions: Int) {
    self.additions = additions
    self.deletions = deletions
  }
}

public struct DiffDocumentSummary: Sendable, Codable, Equatable {
  public let filesChanged: Int
  public let additions: Int
  public let deletions: Int

  public init(filesChanged: Int, additions: Int, deletions: Int) {
    self.filesChanged = filesChanged
    self.additions = additions
    self.deletions = deletions
  }
}

public struct DiffLine: Sendable, Codable, Equatable {
  public let lineID: String
  public let kind: DiffLineKind
  public let oldLineNumber: Int?
  public let newLineNumber: Int?
  public let content: String

  public init(
    lineID: String,
    kind: DiffLineKind,
    oldLineNumber: Int?,
    newLineNumber: Int?,
    content: String
  ) {
    self.lineID = lineID
    self.kind = kind
    self.oldLineNumber = oldLineNumber
    self.newLineNumber = newLineNumber
    self.content = content
  }
}

public struct DiffHunk: Sendable, Codable, Equatable {
  public let hunkID: String
  public let header: String
  public let oldRange: DiffRange
  public let newRange: DiffRange
  public let lines: [DiffLine]

  public init(
    hunkID: String,
    header: String,
    oldRange: DiffRange,
    newRange: DiffRange,
    lines: [DiffLine]
  ) {
    self.hunkID = hunkID
    self.header = header
    self.oldRange = oldRange
    self.newRange = newRange
    self.lines = lines
  }
}

public enum DiffFallback: Sendable, Codable, Equatable {
  case metadataOnly(reason: String)
  case boundedRawPatch(
    content: String,
    availableBytes: Int,
    totalBytes: Int,
    isTruncated: Bool
  )
  case unavailable(reason: String)

  fileprivate enum Kind: String, Codable {
    case metadataOnly
    case boundedRawPatch
    case unavailable
  }

  private enum CodingKeys: String, CodingKey {
    case type
    case reason
    case content
    case availableBytes
    case totalBytes
    case isTruncated
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let kind = try container.decode(Kind.self, forKey: .type)
    try DiffFallbackStrictCoding.rejectUnknownKeys(from: decoder, allowed: kind.allowedKeys)
    switch kind {
    case .metadataOnly:
      self = .metadataOnly(reason: try container.decode(String.self, forKey: .reason))
    case .boundedRawPatch:
      self = .boundedRawPatch(
        content: try container.decode(String.self, forKey: .content),
        availableBytes: try container.decode(Int.self, forKey: .availableBytes),
        totalBytes: try container.decode(Int.self, forKey: .totalBytes),
        isTruncated: try container.decode(Bool.self, forKey: .isTruncated)
      )
    case .unavailable:
      self = .unavailable(reason: try container.decode(String.self, forKey: .reason))
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .metadataOnly(let reason):
      try container.encode(Kind.metadataOnly, forKey: .type)
      try container.encode(reason, forKey: .reason)
    case .boundedRawPatch(let content, let availableBytes, let totalBytes, let isTruncated):
      try container.encode(Kind.boundedRawPatch, forKey: .type)
      try container.encode(content, forKey: .content)
      try container.encode(availableBytes, forKey: .availableBytes)
      try container.encode(totalBytes, forKey: .totalBytes)
      try container.encode(isTruncated, forKey: .isTruncated)
    case .unavailable(let reason):
      try container.encode(Kind.unavailable, forKey: .type)
      try container.encode(reason, forKey: .reason)
    }
  }
}

extension DiffFallback.Kind {
  fileprivate var allowedKeys: Set<String> {
    switch self {
    case .metadataOnly, .unavailable:
      ["type", "reason"]
    case .boundedRawPatch:
      ["type", "content", "availableBytes", "totalBytes", "isTruncated"]
    }
  }
}

private struct DiffFallbackDynamicCodingKey: CodingKey {
  let stringValue: String
  let intValue: Int? = nil

  init?(stringValue: String) { self.stringValue = stringValue }
  init?(intValue: Int) { return nil }
}

private enum DiffFallbackStrictCoding {
  static func rejectUnknownKeys(from decoder: Decoder, allowed: Set<String>) throws {
    let container = try decoder.container(keyedBy: DiffFallbackDynamicCodingKey.self)
    guard container.allKeys.allSatisfy({ allowed.contains($0.stringValue) }) else {
      throw DecodingError.dataCorrupted(
        DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Unknown key")
      )
    }
  }
}

public struct DiffFile: Sendable, Codable, Equatable {
  public let fileID: String
  public let displayPath: String
  public let oldDisplayPath: String?
  public let status: DiffFileStatus
  public let stats: DiffStats
  public let language: String?
  public let isBinary: Bool
  public let isGenerated: Bool
  public let sizeClass: DiffSizeClass
  public let sizeReasons: [DiffSizeReason]
  public let hunks: [DiffHunk]?
  public let fallback: DiffFallback?
  public let lane: DiffLaneIdentity?

  public init(
    fileID: String,
    displayPath: String,
    oldDisplayPath: String?,
    status: DiffFileStatus,
    stats: DiffStats,
    language: String?,
    isBinary: Bool,
    isGenerated: Bool,
    sizeClass: DiffSizeClass,
    sizeReasons: [DiffSizeReason],
    hunks: [DiffHunk]?,
    fallback: DiffFallback?
  ) {
    self.init(
      fileID: fileID,
      displayPath: displayPath,
      oldDisplayPath: oldDisplayPath,
      status: status,
      stats: stats,
      language: language,
      isBinary: isBinary,
      isGenerated: isGenerated,
      sizeClass: sizeClass,
      sizeReasons: sizeReasons,
      hunks: hunks,
      fallback: fallback,
      lane: nil
    )
  }

  public init(
    fileID: String,
    displayPath: String,
    oldDisplayPath: String?,
    status: DiffFileStatus,
    stats: DiffStats,
    language: String?,
    isBinary: Bool,
    isGenerated: Bool,
    sizeClass: DiffSizeClass,
    sizeReasons: [DiffSizeReason],
    hunks: [DiffHunk]?,
    fallback: DiffFallback?,
    lane: DiffLaneIdentity?
  ) {
    self.fileID = fileID
    self.displayPath = displayPath
    self.oldDisplayPath = oldDisplayPath
    self.status = status
    self.stats = stats
    self.language = language
    self.isBinary = isBinary
    self.isGenerated = isGenerated
    self.sizeClass = sizeClass
    self.sizeReasons = sizeReasons
    self.hunks = hunks
    self.fallback = fallback
    self.lane = lane
  }
}

public struct DiffDocumentMeasurements: Sendable, Codable, Equatable {
  public let sourceBytes: Int
  public let fileCount: Int
  public let lineCount: Int
  public let maximumLineBytes: Int

  public init(sourceBytes: Int, fileCount: Int, lineCount: Int, maximumLineBytes: Int) {
    self.sourceBytes = sourceBytes
    self.fileCount = fileCount
    self.lineCount = lineCount
    self.maximumLineBytes = maximumLineBytes
  }
}

public struct DiffSizeClassification: Sendable, Codable, Equatable {
  public let sizeClass: DiffSizeClass
  public let reasons: [DiffSizeReason]

  public init(sizeClass: DiffSizeClass, reasons: [DiffSizeReason]) {
    self.sizeClass = sizeClass
    self.reasons = reasons
  }
}

public struct DiffRenderBudget: Sendable, Codable, Equatable {
  public let normalSourceBytes: Int
  public let normalFileCount: Int
  public let normalLineCount: Int
  public let normalMaximumLineBytes: Int
  public let highlightSourceBytes: Int
  public let hardSourceBytes: Int
  public let hardFileCount: Int
  public let hardLineCount: Int
  public let hardMaximumLineBytes: Int

  public init(
    normalSourceBytes: Int,
    normalFileCount: Int,
    normalLineCount: Int,
    normalMaximumLineBytes: Int,
    highlightSourceBytes: Int,
    hardSourceBytes: Int,
    hardFileCount: Int,
    hardLineCount: Int,
    hardMaximumLineBytes: Int
  ) {
    self.normalSourceBytes = normalSourceBytes
    self.normalFileCount = normalFileCount
    self.normalLineCount = normalLineCount
    self.normalMaximumLineBytes = normalMaximumLineBytes
    self.highlightSourceBytes = highlightSourceBytes
    self.hardSourceBytes = hardSourceBytes
    self.hardFileCount = hardFileCount
    self.hardLineCount = hardLineCount
    self.hardMaximumLineBytes = hardMaximumLineBytes
  }

  public func classify(_ measurements: DiffDocumentMeasurements) -> DiffSizeClassification {
    let hardReasons = reasons(
      for: measurements,
      sourceBytes: hardSourceBytes,
      fileCount: hardFileCount,
      lineCount: hardLineCount,
      maximumLineBytes: hardMaximumLineBytes
    )
    if !hardReasons.isEmpty {
      return DiffSizeClassification(sizeClass: .unrenderable, reasons: hardReasons)
    }

    let normalReasons = reasons(
      for: measurements,
      sourceBytes: normalSourceBytes,
      fileCount: normalFileCount,
      lineCount: normalLineCount,
      maximumLineBytes: normalMaximumLineBytes
    )
    return DiffSizeClassification(
      sizeClass: normalReasons.isEmpty ? .normal : .large,
      reasons: normalReasons
    )
  }

  public func permitsHighlighting(sourceBytes: Int) -> Bool {
    sourceBytes <= highlightSourceBytes
  }

  private func reasons(
    for measurements: DiffDocumentMeasurements,
    sourceBytes: Int,
    fileCount: Int,
    lineCount: Int,
    maximumLineBytes: Int
  ) -> [DiffSizeReason] {
    var reasons: [DiffSizeReason] = []
    if measurements.sourceBytes > sourceBytes { reasons.append(.sourceBytes) }
    if measurements.fileCount > fileCount { reasons.append(.fileCount) }
    if measurements.lineCount > lineCount { reasons.append(.lineCount) }
    if measurements.maximumLineBytes > maximumLineBytes { reasons.append(.maximumLineBytes) }
    return reasons
  }
}

public struct DiffRenderPolicy: Sendable, Codable, Equatable {
  public let budget: DiffRenderBudget
  public let boundedFallbackBytes: Int

  public init(budget: DiffRenderBudget, boundedFallbackBytes: Int) {
    self.budget = budget
    self.boundedFallbackBytes = boundedFallbackBytes
  }
}

public struct DiffRendererCapabilities: Sendable, Codable, Equatable {
  public static let disabled = DiffRendererCapabilities(
    navigation: false,
    copy: false,
    fileAction: false,
    discardHunk: false,
    commentChip: false
  )

  public let navigation: Bool
  public let copy: Bool
  public let fileAction: Bool
  public let discardHunk: Bool
  public let commentChip: Bool

  public init(
    navigation: Bool = false,
    copy: Bool = false,
    fileAction: Bool = false,
    discardHunk: Bool = false,
    commentChip: Bool = false
  ) {
    self.navigation = navigation
    self.copy = copy
    self.fileAction = fileAction
    self.discardHunk = discardHunk
    self.commentChip = commentChip
  }
}

public struct DiffDocument: Sendable, Codable, Equatable {
  public let documentID: String
  public let sourceKey: String
  public let generation: Int
  public let files: [DiffFile]
  public let summary: DiffDocumentSummary
  public let renderPolicy: DiffRenderPolicy
  public let capabilities: DiffRendererCapabilities
  public let fileRail: DiffFileRailSnapshot?
  public let changesPane: ChangesPaneProjection?

  public init(
    documentID: String,
    sourceKey: String,
    generation: Int,
    files: [DiffFile],
    summary: DiffDocumentSummary,
    renderPolicy: DiffRenderPolicy,
    capabilities: DiffRendererCapabilities
  ) {
    self.init(
      documentID: documentID,
      sourceKey: sourceKey,
      generation: generation,
      files: files,
      summary: summary,
      renderPolicy: renderPolicy,
      capabilities: capabilities,
      fileRail: nil,
      changesPane: nil
    )
  }

  public init(
    documentID: String,
    sourceKey: String,
    generation: Int,
    files: [DiffFile],
    summary: DiffDocumentSummary,
    renderPolicy: DiffRenderPolicy,
    capabilities: DiffRendererCapabilities,
    fileRail: DiffFileRailSnapshot?,
    changesPane: ChangesPaneProjection? = nil
  ) {
    self.documentID = documentID
    self.sourceKey = sourceKey
    self.generation = generation
    self.files = files
    self.summary = summary
    self.renderPolicy = renderPolicy
    self.capabilities = capabilities
    self.fileRail = fileRail
    self.changesPane = changesPane
  }
}

public struct DiffDocumentRequest: Sendable, Codable, Equatable {
  public let requestID: String
  public let paneID: String
  public let documentID: String
  public let generation: Int

  public init(requestID: String, paneID: String, documentID: String, generation: Int) {
    self.requestID = requestID
    self.paneID = paneID
    self.documentID = documentID
    self.generation = generation
  }
}

public enum DiffDocumentProviderFailure: String, Sendable, Codable, Equatable {
  case unavailable
  case staleGeneration
}

public struct DiffDocumentResult: Sendable, Codable, Equatable {
  public let request: DiffDocumentRequest
  public let document: DiffDocument?
  public let failure: DiffDocumentProviderFailure?

  public init(
    request: DiffDocumentRequest,
    document: DiffDocument?,
    failure: DiffDocumentProviderFailure?
  ) {
    self.request = request
    self.document = document
    self.failure = failure
  }
}

public enum DiffDocumentProviderOperationError: Error, Sendable, Equatable {
  case cancelled
  case waiterLimitExceeded
}

public protocol DiffDocumentProviderOperation: AnyObject, Sendable {
  var isComplete: Bool { get }
  func value() async throws -> DiffDocumentResult
  func cancel()
}

public final class DiffDocumentProviderOperationTicket:
  DiffDocumentProviderOperation, @unchecked Sendable
{
  public let request: DiffDocumentRequest

  private let lock = NSLock()
  private var result: Result<DiffDocumentResult, any Error>?
  private var waiter: CheckedContinuation<DiffDocumentResult, any Error>?

  public init(request: DiffDocumentRequest) {
    self.request = request
  }

  public var isComplete: Bool {
    lock.withLock { result != nil }
  }

  public func value() async throws -> DiffDocumentResult {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let immediate: Result<DiffDocumentResult, any Error>? = lock.withLock {
          if let result { return result }
          guard waiter == nil else {
            return .failure(DiffDocumentProviderOperationError.waiterLimitExceeded)
          }
          waiter = continuation
          return nil
        }
        if let immediate { continuation.resume(with: immediate) }
      }
    } onCancel: {
      cancel()
    }
  }

  public func cancel() {
    complete(.failure(DiffDocumentProviderOperationError.cancelled))
  }

  public func succeed(
    document: DiffDocument?,
    failure: DiffDocumentProviderFailure?
  ) {
    complete(
      .success(DiffDocumentResult(request: request, document: document, failure: failure)))
  }

  public func fail(_ error: any Error) {
    complete(.failure(error))
  }

  private func complete(_ result: Result<DiffDocumentResult, any Error>) {
    let continuation = lock.withLock {
      guard self.result == nil else {
        return nil as CheckedContinuation<DiffDocumentResult, any Error>?
      }
      self.result = result
      let continuation = waiter
      waiter = nil
      return continuation
    }
    continuation?.resume(with: result)
  }
}

public protocol DiffDocumentProviding: Sendable {
  func beginDocumentRequest(
    _ request: DiffDocumentRequest
  ) -> any DiffDocumentProviderOperation
}
