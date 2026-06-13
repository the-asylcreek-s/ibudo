import Foundation
import IbudoCore

public enum SerializedSplitAxis: String, Codable, Equatable, Sendable {
  case horizontal
  case vertical
}

public enum PaneSplitEdge: String, Codable, Equatable, Sendable {
  case right
  case down
}

public indirect enum SerializedSplitLayoutNode: Codable, Equatable, Sendable {
  case leaf(slotID: PaneSlotID)
  case split(SerializedSplitLayoutBranch)

  public var leafSlotID: PaneSlotID? {
    if case .leaf(let slotID) = self {
      return slotID
    }
    return nil
  }

  public var firstLeafSlotID: PaneSlotID {
    switch self {
    case .leaf(let slotID):
      slotID
    case .split(let branch):
      branch.first.firstLeafSlotID
    }
  }

  public var leafSlotIDs: [PaneSlotID] {
    switch self {
    case .leaf(let slotID):
      [slotID]
    case .split(let branch):
      branch.first.leafSlotIDs + branch.second.leafSlotIDs
    }
  }

  private enum CodingKeys: String, CodingKey {
    case kind
    case slotID
    case branch
  }

  private enum NodeKind: String, Codable {
    case leaf
    case split
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let kind = try container.decode(NodeKind.self, forKey: .kind)

    switch kind {
    case .leaf:
      self = .leaf(
        slotID: PaneSlotID(try container.decode(String.self, forKey: .slotID))
      )
    case .split:
      self = .split(
        try container.decode(SerializedSplitLayoutBranch.self, forKey: .branch)
      )
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)

    switch self {
    case .leaf(let slotID):
      try container.encode(NodeKind.leaf, forKey: .kind)
      try container.encode(slotID.rawValue, forKey: .slotID)
    case .split(let branch):
      try container.encode(NodeKind.split, forKey: .kind)
      try container.encode(branch, forKey: .branch)
    }
  }
}

public struct SerializedSplitLayoutBranch: Codable, Equatable, Sendable {
  public var id: String
  public var axis: SerializedSplitAxis
  public var ratio: Double
  public var first: SerializedSplitLayoutNode
  public var second: SerializedSplitLayoutNode

  public init(
    id: String,
    axis: SerializedSplitAxis,
    ratio: Double,
    first: SerializedSplitLayoutNode,
    second: SerializedSplitLayoutNode
  ) {
    self.id = id
    self.axis = axis
    self.ratio = ratio
    self.first = first
    self.second = second
  }
}

public struct PaneSlotRecord: Codable, Equatable, Sendable, Identifiable {
  public var id: PaneSlotID
  public var contentIDs: [PaneContentID]
  public var selectedContentID: PaneContentID?
  public var createdAt: Date
  public var updatedAt: Date

  public init(
    id: PaneSlotID,
    contentIDs: [PaneContentID],
    selectedContentID: PaneContentID?,
    createdAt: Date,
    updatedAt: Date
  ) {
    self.id = id
    self.contentIDs = contentIDs
    self.selectedContentID = selectedContentID
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }

  private enum CodingKeys: String, CodingKey {
    case id
    case contentIDs
    case selectedContentID
    case createdAt
    case updatedAt
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    id = PaneSlotID(try container.decode(String.self, forKey: .id))
    contentIDs =
      try container
      .decode([String].self, forKey: .contentIDs)
      .map { PaneContentID($0) }
    selectedContentID =
      try container
      .decodeIfPresent(String.self, forKey: .selectedContentID)
      .map { PaneContentID($0) }
    createdAt = try container.decode(Date.self, forKey: .createdAt)
    updatedAt = try container.decode(Date.self, forKey: .updatedAt)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)

    try container.encode(id.rawValue, forKey: .id)
    try container.encode(contentIDs.map(\.rawValue), forKey: .contentIDs)
    try container.encodeIfPresent(selectedContentID?.rawValue, forKey: .selectedContentID)
    try container.encode(createdAt, forKey: .createdAt)
    try container.encode(updatedAt, forKey: .updatedAt)
  }

  @discardableResult
  public mutating func reorderContent(
    _ paneID: PaneContentID,
    toIndex targetIndex: Int,
    now: Date = Date()
  ) -> PaneSlotReorderResult {
    guard let sourceIndex = contentIDs.firstIndex(of: paneID) else {
      return .paneNotFound(paneID)
    }

    let clampedIndex = max(0, min(targetIndex, contentIDs.count))
    if clampedIndex == sourceIndex || clampedIndex == sourceIndex + 1 {
      return .noOp(paneContentID: paneID)
    }

    let removedPaneID = contentIDs.remove(at: sourceIndex)
    let adjustedIndex = clampedIndex > sourceIndex ? clampedIndex - 1 : clampedIndex
    contentIDs.insert(removedPaneID, at: adjustedIndex)
    selectedContentID = paneID
    updatedAt = now
    return .reordered(paneContentID: paneID, targetIndex: adjustedIndex)
  }
}

public struct LayoutGeometrySnapshot: Codable, Equatable, Sendable {
  public var frames: [LayoutFrame]
  public var capturedAt: Date

  public init(frames: [LayoutFrame], capturedAt: Date) {
    self.frames = frames
    self.capturedAt = capturedAt
  }
}

public struct LayoutFrame: Codable, Equatable, Sendable {
  public var slotID: PaneSlotID
  public var x: Double
  public var y: Double
  public var width: Double
  public var height: Double

  public init(slotID: PaneSlotID, x: Double, y: Double, width: Double, height: Double) {
    self.slotID = slotID
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }

  private enum CodingKeys: String, CodingKey {
    case slotID
    case x
    case y
    case width
    case height
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    slotID = PaneSlotID(try container.decode(String.self, forKey: .slotID))
    x = try container.decode(Double.self, forKey: .x)
    y = try container.decode(Double.self, forKey: .y)
    width = try container.decode(Double.self, forKey: .width)
    height = try container.decode(Double.self, forKey: .height)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)

    try container.encode(slotID.rawValue, forKey: .slotID)
    try container.encode(x, forKey: .x)
    try container.encode(y, forKey: .y)
    try container.encode(width, forKey: .width)
    try container.encode(height, forKey: .height)
  }
}

public enum PaneLayoutValidationResult: Equatable, Sendable {
  case valid
  case invalid(String)
}

public struct ReservedPanePlaceholder: Equatable, Sendable {
  public var slotID: PaneSlotID
  public var paneContent: PaneContentRecord

  public init(slotID: PaneSlotID, paneContent: PaneContentRecord) {
    self.slotID = slotID
    self.paneContent = paneContent
  }
}

public enum ApplyBonsplitLayoutSnapshotResult: Equatable, Sendable {
  case applied(WorkspaceTabID)
  case rejected(String)
  case tabNotFound(WorkspaceTabID)
}

public struct WorkspaceTabLayoutState: Codable, Equatable, Sendable {
  public var version: Int
  public var root: SerializedSplitLayoutNode
  public var selectedSlotID: PaneSlotID?
  public var slotRecords: [PaneSlotRecord]
  public var lastGeometrySnapshot: LayoutGeometrySnapshot?

  public init(
    version: Int = 1,
    root: SerializedSplitLayoutNode,
    selectedSlotID: PaneSlotID?,
    slotRecords: [PaneSlotRecord],
    lastGeometrySnapshot: LayoutGeometrySnapshot? = nil
  ) {
    self.version = version
    self.root = root
    self.selectedSlotID = selectedSlotID
    self.slotRecords = slotRecords
    self.lastGeometrySnapshot = lastGeometrySnapshot
  }

  private enum CodingKeys: String, CodingKey {
    case version
    case root
    case selectedSlotID
    case slotRecords
    case lastGeometrySnapshot
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    version = try container.decode(Int.self, forKey: .version)
    root = try container.decode(SerializedSplitLayoutNode.self, forKey: .root)
    selectedSlotID =
      try container
      .decodeIfPresent(String.self, forKey: .selectedSlotID)
      .map { PaneSlotID($0) }
    slotRecords = try container.decode([PaneSlotRecord].self, forKey: .slotRecords)
    lastGeometrySnapshot = try container.decodeIfPresent(
      LayoutGeometrySnapshot.self,
      forKey: .lastGeometrySnapshot
    )
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)

    try container.encode(version, forKey: .version)
    try container.encode(root, forKey: .root)
    try container.encodeIfPresent(selectedSlotID?.rawValue, forKey: .selectedSlotID)
    try container.encode(slotRecords, forKey: .slotRecords)
    try container.encodeIfPresent(lastGeometrySnapshot, forKey: .lastGeometrySnapshot)
  }

  public static func initial(
    slotID: PaneSlotID,
    paneContentID: PaneContentID,
    now: Date
  ) -> WorkspaceTabLayoutState {
    WorkspaceTabLayoutState(
      root: .leaf(slotID: slotID),
      selectedSlotID: slotID,
      slotRecords: [
        PaneSlotRecord(
          id: slotID,
          contentIDs: [paneContentID],
          selectedContentID: paneContentID,
          createdAt: now,
          updatedAt: now
        )
      ]
    )
  }

  public func validationResult(contentIDs: Set<PaneContentID> = []) -> PaneLayoutValidationResult {
    if version != 1 {
      return .invalid("unsupported_version")
    }

    let treeSlotIDs = root.leafSlotIDs
    if Set(treeSlotIDs).count != treeSlotIDs.count {
      return .invalid("duplicate_slot_ids")
    }

    let recordSlotIDs = slotRecords.map(\.id)
    if Set(recordSlotIDs).count != recordSlotIDs.count {
      return .invalid("duplicate_slot_records")
    }

    let treeSlotIDSet = Set(treeSlotIDs)
    let recordSlotIDSet = Set(recordSlotIDs)
    if !treeSlotIDSet.isSubset(of: recordSlotIDSet) {
      return .invalid("missing_slot_records")
    }
    if !recordSlotIDSet.isSubset(of: treeSlotIDSet) {
      return .invalid("extra_slot_records")
    }

    if let selectedSlotID, !treeSlotIDSet.contains(selectedSlotID) {
      return .invalid("selected_slot_missing")
    }

    if !root.hasFiniteRatios {
      return .invalid("non_finite_ratio")
    }
    if !root.hasUsableRatios {
      return .invalid("out_of_range_ratio")
    }

    let slotContentIDs = slotRecords.flatMap(\.contentIDs)
    if slotRecords.contains(where: { $0.contentIDs.isEmpty }) {
      return .invalid("empty_slot_content")
    }

    if Set(slotContentIDs).count != slotContentIDs.count {
      return .invalid("duplicate_content_ids")
    }

    if !contentIDs.isEmpty && !Set(slotContentIDs).isSubset(of: contentIDs) {
      return .invalid("missing_content_records")
    }

    for slotRecord in slotRecords {
      if let selectedContentID = slotRecord.selectedContentID,
        !slotRecord.contentIDs.contains(selectedContentID)
      {
        return .invalid("selected_content_missing")
      }
    }

    return .valid
  }

  public func validationResult(contentIDs: [PaneContentID]) -> PaneLayoutValidationResult {
    validationResult(contentIDs: Set(contentIDs))
  }
}

extension SerializedSplitLayoutNode {
  fileprivate var hasFiniteRatios: Bool {
    switch self {
    case .leaf:
      true
    case .split(let branch):
      branch.ratio.isFinite && branch.first.hasFiniteRatios && branch.second.hasFiniteRatios
    }
  }

  fileprivate var hasUsableRatios: Bool {
    switch self {
    case .leaf:
      true
    case .split(let branch):
      branch.ratio > 0 && branch.ratio < 1 && branch.first.hasUsableRatios
        && branch.second.hasUsableRatios
    }
  }
}
