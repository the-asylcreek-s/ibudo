import IbudoCore

public enum PaneTitleMutationResult: Equatable, Sendable {
  case renamed(PaneContentID)
  case cleared(PaneContentID)
  case invalidTitle
  case tabNotFound(WorkspaceTabID)
  case paneNotFound(PaneContentID)
}

public enum PaneMaximizeResult: Equatable, Sendable {
  case maximized(PaneContentID)
  case restored
  case unavailableSinglePane
  case tabNotFound(WorkspaceTabID)
  case paneNotFound(PaneContentID)
}

public enum PaneSlotReorderResult: Equatable, Sendable {
  case reordered(paneContentID: PaneContentID, targetIndex: Int)
  case noOp(paneContentID: PaneContentID)
  case paneNotFound(PaneContentID)
}

public enum PaneSplitDropEdge: String, Sendable, Codable, Equatable {
  case left
  case right
  case up
  case down

  public var splitEdge: PaneSplitEdge {
    switch self {
    case .right, .left:
      .right
    case .down, .up:
      .down
    }
  }

  public var insertsFirst: Bool {
    self == .left || self == .up
  }
}
