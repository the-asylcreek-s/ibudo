import Foundation

public enum DiffRendererContentState: String, Sendable, Codable, Equatable {
  case current
  case stale
}

public struct DiffRendererIdentity: Sendable, Codable, Equatable {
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

public struct DiffFocusedTargetAnchor: Sendable, Codable, Equatable {
  public let fileID: String
  public let hunkID: String?
  public let lineID: String?

  public init(fileID: String, hunkID: String?, lineID: String?) {
    self.fileID = fileID
    self.hunkID = hunkID
    self.lineID = lineID
  }
}

public enum DiffLineSide: String, Sendable, Codable, Equatable {
  case old
  case new
}

public struct DiffLineAnchor: Sendable, Codable, Equatable {
  public let fileID: String
  public let lineID: String
  public let side: DiffLineSide
  public let offset: Int

  public init(fileID: String, lineID: String, side: DiffLineSide, offset: Int) {
    self.fileID = fileID
    self.lineID = lineID
    self.side = side
    self.offset = offset
  }

  private enum CodingKeys: String, CodingKey { case fileID, lineID, side, offset }

  public init(from decoder: Decoder) throws {
    try DiffBridgeStrictCoding.rejectUnknownKeys(
      from: decoder, allowed: ["fileID", "lineID", "side", "offset"])
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      fileID: try container.decode(String.self, forKey: .fileID),
      lineID: try container.decode(String.self, forKey: .lineID),
      side: try container.decode(DiffLineSide.self, forKey: .side),
      offset: try container.decode(Int.self, forKey: .offset))
  }
}

public struct DiffSelectionAnchor: Sendable, Codable, Equatable {
  public let start: DiffLineAnchor
  public let end: DiffLineAnchor

  public init(start: DiffLineAnchor, end: DiffLineAnchor) {
    self.start = start
    self.end = end
  }

  private enum CodingKeys: String, CodingKey { case start, end }

  public init(from decoder: Decoder) throws {
    try DiffBridgeStrictCoding.rejectUnknownKeys(from: decoder, allowed: ["start", "end"])
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      start: try container.decode(DiffLineAnchor.self, forKey: .start),
      end: try container.decode(DiffLineAnchor.self, forKey: .end))
  }
}

public struct DiffRestoreHints: Sendable, Codable, Equatable {
  public let focusedTarget: DiffFocusedTargetAnchor?
  public let selection: DiffSelectionAnchor?

  public init(focusedTarget: DiffFocusedTargetAnchor?, selection: DiffSelectionAnchor?) {
    self.focusedTarget = focusedTarget
    self.selection = selection
  }
}
