import CoreGraphics
import IbudoCore

/// Where a divider should go. It is named by the slots on its two sides, because its id changes
/// when the layout is rebuilt.
public struct SplitDividerMove: Equatable, Sendable {
  public let slots: Set<PaneSlotID>
  public let ratio: Double

  public init(slots: Set<PaneSlotID>, ratio: Double) {
    self.slots = slots
    self.ratio = ratio
  }
}

extension SerializedSplitLayoutNode {
  /// Moves the divider beside `slot` by `points`: the nearest one after it on that axis or, at the
  /// far edge, the nearest one before it. Nil when there is none. Both sides keep `minimum` points,
  /// so a divider with no room left stays where it is.
  public func movingDivider(
    beside slot: PaneSlotID, along axis: SerializedSplitAxis, by points: Double, in size: CGSize,
    minimum: Double
  ) -> SplitDividerMove? {
    let dividers = dividers(around: slot, along: axis, in: size)
    guard let divider = dividers.last(where: \.isAfterSlot) ?? dividers.last, divider.length > 0
    else { return nil }
    let least = min(minimum / divider.length, 0.5)
    func bounded(_ ratio: Double) -> Double { min(max(ratio, least), 1 - least) }
    return SplitDividerMove(
      slots: divider.slots, ratio: bounded(bounded(divider.ratio) + points / divider.length))
  }

  public func hasDivider(beside slot: PaneSlotID, along axis: SerializedSplitAxis) -> Bool {
    !dividers(around: slot, along: axis, in: .zero).isEmpty
  }

  /// Every divider placed so panes side by side share the width and stacked panes the height.
  public var evenDividers: [SplitDividerMove] {
    guard case .split(let branch) = self else { return [] }
    let first = branch.first.paneCount(along: branch.axis)
    let second = branch.second.paneCount(along: branch.axis)
    return [SplitDividerMove(slots: Set(leafSlotIDs), ratio: first / (first + second))]
      + branch.first.evenDividers + branch.second.evenDividers
  }

  private func paneCount(along axis: SerializedSplitAxis) -> Double {
    guard case .split(let branch) = self, branch.axis == axis else { return 1 }
    return branch.first.paneCount(along: axis) + branch.second.paneCount(along: axis)
  }

  private struct Divider {
    let slots: Set<PaneSlotID>
    let ratio: Double
    /// The points its two sides share.
    let length: Double
    let isAfterSlot: Bool
  }

  /// The dividers on `axis` whose split holds `slot`, outermost first.
  private func dividers(
    around slot: PaneSlotID, along axis: SerializedSplitAxis, in size: CGSize
  ) -> [Divider] {
    guard case .split(let branch) = self else { return [] }
    let isInFirst = branch.first.leafSlotIDs.contains(slot)
    guard isInFirst || branch.second.leafSlotIDs.contains(slot) else { return [] }
    let share = isInFirst ? branch.ratio : 1 - branch.ratio
    let isHorizontal = branch.axis == .horizontal
    let side = CGSize(
      width: size.width * (isHorizontal ? share : 1),
      height: size.height * (isHorizontal ? 1 : share))
    let inner = (isInFirst ? branch.first : branch.second)
      .dividers(around: slot, along: axis, in: side)
    guard branch.axis == axis else { return inner }
    let own = Divider(
      slots: Set(leafSlotIDs), ratio: branch.ratio,
      length: isHorizontal ? size.width : size.height, isAfterSlot: isInFirst)
    return [own] + inner
  }
}
