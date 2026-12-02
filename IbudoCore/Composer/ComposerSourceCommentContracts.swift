import Foundation

public struct ComposerSourceCommentID: Equatable, Hashable, Sendable {
  private let value: String

  public var rawValue: String {
    value
  }

  public init(_ value: String) {
    self.value = value
  }
}

public enum ComposerSourceLineRangeValidationError: Error, Equatable, Sendable {
  case invalidStartLine
  case invalidEndLine
  case descendingRange
}

public struct ComposerSourceLineRange: Codable, Equatable, Hashable, Sendable {
  public let startLine: Int
  public let endLine: Int

  public init(startLine: Int, endLine: Int) throws {
    guard startLine > 0 else {
      throw ComposerSourceLineRangeValidationError.invalidStartLine
    }
    guard endLine > 0 else {
      throw ComposerSourceLineRangeValidationError.invalidEndLine
    }
    guard startLine <= endLine else {
      throw ComposerSourceLineRangeValidationError.descendingRange
    }

    self.startLine = startLine
    self.endLine = endLine
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      startLine: values.decode(Int.self, forKey: .startLine),
      endLine: values.decode(Int.self, forKey: .endLine))
  }

  public var label: String {
    if startLine == endLine {
      return "L\(startLine)"
    }

    return "L\(startLine)-L\(endLine)"
  }
}

public enum ComposerSourceCommentValidationError: Error, Equatable, Sendable {
  case emptyCommentText
  case invalidSource
}

public struct ComposerDiffProvenance: Codable, Equatable, Sendable {
  public let sourceKey: String
  public let anchor: DiffSelectionAnchor
  public let selectedTextDigest: String
  public let lane: DiffLaneIdentity?
  public let changesContext: ChangesPaneContext?
  public let contextLines: Int

  public init(
    sourceKey: String, anchor: DiffSelectionAnchor, selectedTextDigest: String,
    lane: DiffLaneIdentity? = nil, changesContext: ChangesPaneContext? = nil, contextLines: Int = 3
  ) {
    self.sourceKey = sourceKey
    self.anchor = anchor
    self.selectedTextDigest = selectedTextDigest
    self.lane = lane
    self.changesContext = changesContext
    self.contextLines = min(10_000, max(3, contextLines))
  }

  private enum CodingKeys: String, CodingKey {
    case sourceKey, anchor, selectedTextDigest, lane, contextLines
    case changesContext = "diffContext"
  }

  /// The Diff pane was called Changes before IBD-361; the server may still hold comments in that shape.
  private enum LegacyCodingKeys: String, CodingKey {
    case changesContext
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let sourceKey = try container.decode(String.self, forKey: .sourceKey)
    self.init(
      // Comments captured under the removed Unstaged/Staged scopes, or before the IBD-361 rename, belong to
      // Uncommitted; `lane` keeps their side.
      sourceKey: Self.legacyUncommittedSourceKeys.contains(sourceKey)
        ? CapturedDiffSource.uncommittedDocumentSourceKey : sourceKey,
      anchor: try container.decode(DiffSelectionAnchor.self, forKey: .anchor),
      selectedTextDigest: try container.decode(String.self, forKey: .selectedTextDigest),
      lane: try container.decodeIfPresent(DiffLaneIdentity.self, forKey: .lane),
      changesContext: try container.decodeIfPresent(ChangesPaneContext.self, forKey: .changesContext)
        ?? decoder.container(keyedBy: LegacyCodingKeys.self)
        .decodeIfPresent(ChangesPaneContext.self, forKey: .changesContext),
      contextLines: try container.decodeIfPresent(Int.self, forKey: .contextLines) ?? 3)
  }

  private static let legacyUncommittedSourceKeys: Set<String> = [
    "git-changes:working_tree", "git-changes:staged", "git-changes:uncommitted",
  ]
}

public enum ComposerSourceLocation: Equatable, Sendable {
  case local(LocalFileLocation)
  case ownerFile(LocalFileLocation)
  case remote(RemoteFileLocation)

  public init(capturing location: FilePreviewLocation) {
    switch location {
    case .local(let file): self = .ownerFile(file)
    case .remote(let file): self = .remote(file)
    }
  }

  public var local: LocalFileLocation? {
    guard case .local(let file) = self else { return nil }
    return file
  }

  public var ownerFile: LocalFileLocation? {
    guard case .ownerFile(let file) = self else { return nil }
    return file
  }

  public var remote: RemoteFileLocation? { previewLocation.remote }
  public var path: String { previewLocation.path }
  public var rootPath: String? { previewLocation.rootPath }

  public var previewLocation: FilePreviewLocation {
    switch self {
    case .local(let file), .ownerFile(let file): .local(file)
    case .remote(let file): .remote(file)
    }
  }

  public func matchesPreview(_ location: FilePreviewLocation) -> Bool {
    previewLocation.matchesSameFile(location)
  }
}

public struct ComposerSourceComment: Equatable, Sendable {
  public static let selectedTextUTF8ByteLimit = 65_536

  public let id: ComposerSourceCommentID
  public let location: ComposerSourceLocation
  public let remoteTarget: TerminalContextTarget?
  public let lineRange: ComposerSourceLineRange
  public let selectedText: String
  public let selectedTextWasTruncated: Bool
  public let commentText: String
  public let diffSide: DiffLineSide?
  public let diffProvenance: ComposerDiffProvenance?

  public init(
    id: ComposerSourceCommentID,
    location: ComposerSourceLocation,
    lineRange: ComposerSourceLineRange,
    selectedText: String,
    selectedTextWasTruncated: Bool = false,
    commentText: String,
    diffSide: DiffLineSide? = nil,
    diffProvenance: ComposerDiffProvenance? = nil,
    remoteTarget: TerminalContextTarget? = nil
  ) throws {
    switch location {
    case .local, .ownerFile:
      guard remoteTarget == nil else { throw ComposerSourceCommentValidationError.invalidSource }
    case .remote(let remote):
      guard let remoteTarget, remoteTarget.locality == .remote,
        remoteTarget.paneContentID == remote.sourcePaneContentID,
        remoteTarget.remoteConnectionGeneration != nil,
        remoteTarget.remoteCapabilitySessionID != nil
      else { throw ComposerSourceCommentValidationError.invalidSource }
      if diffSide == nil {
        guard remoteTarget.path == remote.rootPath else {
          throw ComposerSourceCommentValidationError.invalidSource
        }
      } else {
        guard let context = diffProvenance?.changesContext,
          context.repositoryID
            == GitRepositoryID(root: remote.rootPath, endpoint: .ssh(remote.launchIdentity)),
          context.sourcePaneContentID == remote.sourcePaneContentID
        else { throw ComposerSourceCommentValidationError.invalidSource }
      }
    }
    let validatedCommentText = try Self.validatedCommentText(commentText)
    let selectedTextCapture = Self.captureSelectedText(selectedText)

    self.init(
      id: id,
      location: location,
      lineRange: lineRange,
      selectedText: selectedTextCapture.text,
      capturedTruncation: selectedTextWasTruncated || selectedTextCapture.wasTruncated,
      commentText: validatedCommentText,
      diffSide: diffSide,
      diffProvenance: diffProvenance,
      remoteTarget: remoteTarget
    )
  }

  public init(
    id: ComposerSourceCommentID, location: LocalFileLocation,
    lineRange: ComposerSourceLineRange, selectedText: String, commentText: String,
    diffSide: DiffLineSide? = nil, diffProvenance: ComposerDiffProvenance? = nil
  ) throws {
    try self.init(
      id: id, location: .local(location), lineRange: lineRange,
      selectedText: selectedText, commentText: commentText, diffSide: diffSide,
      diffProvenance: diffProvenance)
  }

  public func matchesLiveRemoteTarget(_ live: TerminalContextTarget?) -> Bool {
    if remoteTarget == live { return true }
    guard let captured = remoteTarget, let live, live.locality == .remote,
      live.remoteConnectionGeneration != nil,
      let sessionID = captured.remoteCapabilitySessionID, !sessionID.isEmpty
    else { return false }
    // Managed SSH viewers assign their own capability generation to the same owner helper.
    return live.remoteCapabilitySessionID == sessionID
      && live.paneContentID == captured.paneContentID && live.path == captured.path
      && live.cwdSource == captured.cwdSource && live.remoteSession == captured.remoteSession
      && live.remoteTool == captured.remoteTool && live.registrationGeneration == captured.registrationGeneration
  }

  public func updatingCommentText(_ commentText: String) throws -> ComposerSourceComment {
    ComposerSourceComment(
      id: id,
      location: location,
      lineRange: lineRange,
      selectedText: selectedText,
      capturedTruncation: selectedTextWasTruncated,
      commentText: try Self.validatedCommentText(commentText),
      diffSide: diffSide,
      diffProvenance: diffProvenance,
      remoteTarget: remoteTarget
    )
  }

  private init(
    id: ComposerSourceCommentID,
    location: ComposerSourceLocation,
    lineRange: ComposerSourceLineRange,
    selectedText: String,
    capturedTruncation: Bool,
    commentText: String,
    diffSide: DiffLineSide?,
    diffProvenance: ComposerDiffProvenance?,
    remoteTarget: TerminalContextTarget?
  ) {
    self.id = id
    self.location = location
    self.remoteTarget = remoteTarget
    self.lineRange = lineRange
    self.selectedText = selectedText
    self.selectedTextWasTruncated = capturedTruncation
    self.commentText = commentText
    self.diffSide = diffSide
    self.diffProvenance = diffProvenance
  }

  public var displayPath: String {
    Self.displayPath(for: location)
  }

  public static func displayPath(for location: LocalFileLocation) -> String {
    displayPath(for: .local(location))
  }

  public static func displayPath(for location: ComposerSourceLocation) -> String {
    guard let rootPath = location.rootPath,
      rootPath == "/" || location.path == rootPath || location.path.hasPrefix(rootPath + "/")
    else {
      return location.path
    }

    guard location.path != rootPath else {
      return location.path
    }

    let relativePath =
      rootPath == "/"
      ? String(location.path.dropFirst())
      : String(location.path.dropFirst(rootPath.count + 1))
    return relativePath.isEmpty ? location.path : relativePath
  }

  public var rangeLabel: String {
    diffSide.map { "\($0.rawValue):\(lineRange.label)" } ?? lineRange.label
  }

  public var displayLabel: String {
    "\(displayPath):\(rangeLabel)"
  }

  public var serializedLabel: String {
    "\(Self.escapeSerializedPath(location.path)):\(rangeLabel)"
  }

  private static func validatedCommentText(_ text: String) throws -> String {
    let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedText.isEmpty else {
      throw ComposerSourceCommentValidationError.emptyCommentText
    }

    return trimmedText
  }

  private static func captureSelectedText(_ text: String) -> (text: String, wasTruncated: Bool) {
    guard text.utf8.count > selectedTextUTF8ByteLimit else {
      return (text, false)
    }

    var prefix = Array(text.utf8.prefix(selectedTextUTF8ByteLimit))
    if let captured = String(bytes: prefix, encoding: .utf8) {
      return (captured, true)
    }
    while !prefix.isEmpty {
      prefix.removeLast()
      if let captured = String(bytes: prefix, encoding: .utf8) {
        return (captured, true)
      }
    }

    return ("", true)
  }

  private static func escapeSerializedPath(_ path: String) -> String {
    path.unicodeScalars.reduce(into: "") { escaped, scalar in
      switch scalar.value {
      case 0x5C:
        escaped += "\\\\"
      case 0x0D:
        escaped += "\\r"
      case 0x0A:
        escaped += "\\n"
      default:
        escaped.unicodeScalars.append(scalar)
      }
    }
  }
}
