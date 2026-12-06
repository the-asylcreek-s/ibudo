import IbudoCore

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

extension PaneSplitDropEdge {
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
