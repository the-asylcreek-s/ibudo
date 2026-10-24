import IbudoCore

/// Positions are one-based. A cancellation keeps newPosition equal to oldPosition.
public struct WorkspaceTabDragCancellation: Equatable, Sendable {
  public enum Reason: String, Sendable {
    case notDropped = "not_dropped"
    case modelChanged = "model_changed"
    case viewRemoved = "view_removed"
  }

  public let tabID: WorkspaceTabID
  public let beforeTabID: WorkspaceTabID?
  public let hadDestination: Bool
  public let oldPosition: Int
  public let proposedPosition: Int?
  public let reason: Reason
}
