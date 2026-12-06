import Foundation
import IbudoCore
import IbudoPaneRuntime

extension SerializedSplitLayoutNode {
  /// Every divider by the slots on its two sides: Bonsplit's split ids are not stable across installs.
  fileprivate var dividers: [Set<PaneSlotID>: (id: String, ratio: Double)] {
    guard case .split(let branch) = self else { return [:] }
    var result = branch.first.dividers.merging(branch.second.dividers) { first, _ in first }
    result[Set(leafSlotIDs)] = (branch.id, branch.ratio)
    return result
  }
}

extension SerializedSplitLayoutNode {
  /// This tree with each branch named as `other` names the branch over the same slots, so a
  /// layout read back from Bonsplit still carries the server's branch ids.
  fileprivate func keepingBranchIDs(from other: SerializedSplitLayoutNode) -> SerializedSplitLayoutNode {
    let known = other.dividers
    func rename(_ node: SerializedSplitLayoutNode) -> SerializedSplitLayoutNode {
      guard case .split(var branch) = node else { return node }
      branch.id = known[Set(node.leafSlotIDs)]?.id ?? branch.id
      branch.first = rename(branch.first)
      branch.second = rename(branch.second)
      return .split(branch)
    }
    return rename(self)
  }
}

extension BonsplitWorkspaceTabSurface {
  private static let dividerEpsilon = 0.001

  func isDividerMoved(_ ratio: Double, from baseline: Double) -> Bool {
    abs(ratio - baseline) > Self.dividerEpsilon
  }

  /// The layout Bonsplit shows, with the branch ids the store holds.
  func currentLayoutSnapshotKeepingBranchIDs() -> WorkspaceTabLayoutState {
    var snapshot = currentLayoutSnapshot()
    if let known = currentTabRecord()?.layoutState.root {
      snapshot.root = snapshot.root.keepingBranchIDs(from: known)
    }
    return snapshot
  }

  /// Notes the ratios Bonsplit reports now; later ones that differ are the user's.
  func recordDividerBaseline(keeping kept: [Set<PaneSlotID>: Double] = [:]) {
    dividerBaseline = currentLayoutSnapshot().root.dividers.mapValues(\.ratio)
      .merging(kept) { _, kept in kept }
  }

  /// Sends each divider the user moved to the server. The layout changes when its row arrives;
  /// if the server refuses, the tab is reinstalled so the divider goes back.
  func sendMovedDividers() {
    guard var baseline = dividerBaseline, let tab = currentTabRecord() else { return }
    let serverDividers = tab.layoutState.root.dividers
    var moves: [(branchID: String, ratio: Double)] = []
    for (slots, live) in currentLayoutSnapshot().root.dividers {
      guard let known = baseline[slots], isDividerMoved(live.ratio, from: known),
        let server = serverDividers[slots]
      else { continue }
      baseline[slots] = live.ratio
      moves.append((server.id, live.ratio))
    }
    guard !moves.isEmpty else { return }
    dividerBaseline = baseline
    let send = setDividerRatio
    Task { @MainActor [weak self] in
      var refused = false
      for move in moves {
        if await send(move.branchID, move.ratio) == false { refused = true }
      }
      guard refused, let self, let tab = self.currentTabRecord() else { return }
      self.installRestoredTab(tab, force: true)
    }
  }
}
