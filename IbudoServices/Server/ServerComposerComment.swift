import IbudoCore

public struct ServerComposerComment: Codable, Equatable, Sendable {
  public let id: String
  public let location: Location
  public let lineRange: ComposerSourceLineRange
  public let selectedText: String
  public let selectedTextWasTruncated: Bool
  public let commentText: String
  public let diffSide: DiffLineSide?
  public let diffProvenance: ComposerDiffProvenance?

  public init(_ comment: ComposerSourceComment) throws {
    id = comment.id.rawValue
    switch comment.location {
    case .local(let file), .ownerFile(let file):
      location = .ownerFile(file)
    case .remote(let file):
      guard let target = comment.remoteTarget else {
        throw ComposerSourceCommentValidationError.invalidSource
      }
      location = .ssh(file, sourceTarget: target)
    }
    lineRange = comment.lineRange
    selectedText = comment.selectedText
    selectedTextWasTruncated = comment.selectedTextWasTruncated
    commentText = comment.commentText
    diffSide = comment.diffSide
    diffProvenance = comment.diffProvenance
  }

  public func sourceComment() throws -> ComposerSourceComment {
    let file: ComposerSourceLocation
    let target: TerminalContextTarget?
    switch location {
    case .ownerFile(let local):
      file = .ownerFile(local)
      target = nil
    case .ssh(let remote, let sourceTarget):
      file = .remote(remote)
      target = sourceTarget
    }
    return try ComposerSourceComment(
      id: .init(id), location: file, lineRange: lineRange, selectedText: selectedText,
      selectedTextWasTruncated: selectedTextWasTruncated, commentText: commentText,
      diffSide: diffSide, diffProvenance: diffProvenance, remoteTarget: target)
  }

  public enum Location: Codable, Equatable, Sendable {
    case ownerFile(LocalFileLocation)
    case ssh(RemoteFileLocation, sourceTarget: TerminalContextTarget)

    private enum Kind: String, Codable { case ownerFile, ssh }
    private enum CodingKeys: String, CodingKey { case kind, sourceTarget }

    public init(from decoder: Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      switch try values.decode(Kind.self, forKey: .kind) {
      case .ownerFile:
        self = .ownerFile(try LocalFileLocation(from: decoder))
      case .ssh:
        self = .ssh(
          try RemoteFileLocation(from: decoder),
          sourceTarget: try values.decode(TerminalContextTarget.self, forKey: .sourceTarget))
      }
    }

    public func encode(to encoder: Encoder) throws {
      var values = encoder.container(keyedBy: CodingKeys.self)
      switch self {
      case .ownerFile(let file):
        try values.encode(Kind.ownerFile, forKey: .kind)
        try file.encode(to: encoder)
      case .ssh(let file, let target):
        try values.encode(Kind.ssh, forKey: .kind)
        try values.encode(target, forKey: .sourceTarget)
        try file.encode(to: encoder)
      }
    }
  }
}
