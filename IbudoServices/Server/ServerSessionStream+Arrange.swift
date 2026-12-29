import Foundation
import IbudoCore

extension ServerSessionCommands {
  private struct MoveToSlotArguments: Encodable, Sendable {
    let paneID: String
    let targetSlotID: String
    let targetIndex: Int?
  }

  private struct ReorderInSlotArguments: Encodable, Sendable {
    let paneID: String
    let targetIndex: Int
  }

  private struct SplitWithPaneArguments: Encodable, Sendable {
    let paneID: String
    let targetSlotID: String
    let edge: PaneSplitDropEdge
  }

  private struct MoveToTabArguments: Encodable, Sendable {
    let paneID: String
    let targetPaneID: String
    let placement: PaneCreatePlacement
  }

  private struct SetRatioArguments: Encodable, Sendable {
    let workspaceTabID: String
    let branchID: String
    let ratio: Double
  }

  /// Asks the server to move the pane into a slot of its tab; a nil index appends.
  public func movePane(paneID: String, toSlot slotID: String, at index: Int?) async throws {
    _ = try await command(
      "pane.move_to_slot",
      arguments: MoveToSlotArguments(paneID: paneID, targetSlotID: slotID, targetIndex: index))
  }

  public func reorderPane(paneID: String, toIndex index: Int) async throws {
    _ = try await command(
      "pane.reorder_in_slot", arguments: ReorderInSlotArguments(paneID: paneID, targetIndex: index))
  }

  /// Asks the server to put the pane in a new slot on one edge of `slotID`.
  public func splitWithPane(paneID: String, slotID: String, edge: PaneSplitDropEdge) async throws {
    _ = try await command(
      "pane.split_with_pane",
      arguments: SplitWithPaneArguments(paneID: paneID, targetSlotID: slotID, edge: edge))
  }

  /// Asks the server to move the pane next to a pane in another tab of its workspace.
  public func movePaneToTab(
    paneID: String, targetPaneID: String, placement: PaneCreatePlacement = .sameSlot
  ) async throws {
    _ = try await command(
      "pane.move_to_tab",
      arguments: MoveToTabArguments(
        paneID: paneID, targetPaneID: targetPaneID, placement: placement))
  }

  /// Asks the server to set a divider, named by the branch id of the server's layout.
  public func setRatio(tabID: String, branchID: String, ratio: Double) async throws {
    _ = try await command(
      "layout.set_ratio",
      arguments: SetRatioArguments(workspaceTabID: tabID, branchID: branchID, ratio: ratio))
  }
}
