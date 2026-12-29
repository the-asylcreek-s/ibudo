import CoreGraphics
import IbudoCore
import Testing

@testable import IbudoPaneRuntime

struct SplitDividerMovesSwiftPMTests {
  private static let size = CGSize(width: 1000, height: 800)

  private static func split(
    _ axis: SerializedSplitAxis, _ ratio: Double, _ first: SerializedSplitLayoutNode,
    _ second: SerializedSplitLayoutNode
  ) -> SerializedSplitLayoutNode {
    .split(.init(id: "b", axis: axis, ratio: ratio, first: first, second: second))
  }

  private static func leaf(_ id: String) -> SerializedSplitLayoutNode { .leaf(slotID: PaneSlotID(id)) }

  /// `a | (b over (c | d))`: b spans the right half, c and d share its lower part.
  private static let nested = split(
    .horizontal, 0.4, leaf("a"),
    split(.vertical, 0.5, leaf("b"), split(.horizontal, 0.5, leaf("c"), leaf("d"))))

  private static func move(
    _ root: SerializedSplitLayoutNode, _ slot: String, _ axis: SerializedSplitAxis, _ points: Double
  ) -> SplitDividerMove? {
    root.movingDivider(
      beside: PaneSlotID(slot), along: axis, by: points, in: size, minimum: 100)
  }

  @Test(arguments: [
    // The divider after the slot moves, whichever way the arrow points.
    ("a", SerializedSplitAxis.horizontal, 30.0, ["a", "b", "c", "d"], 0.43),
    ("a", .horizontal, -30, ["a", "b", "c", "d"], 0.37),
    ("b", .vertical, 40, ["b", "c", "d"], 0.55),
    // Points are counted on the 600 the inner split has, not on the whole tab.
    ("c", .horizontal, 30, ["c", "d"], 0.55),
    // At the far edge, the divider before the slot moves.
    ("d", .horizontal, 30, ["c", "d"], 0.55),
    ("b", .horizontal, 30, ["a", "b", "c", "d"], 0.43),
    ("d", .vertical, 40, ["b", "c", "d"], 0.55),
  ])
  func theArrowMovesTheNearestDivider(
    slot: String, axis: SerializedSplitAxis, points: Double, slots: [String], ratio: Double
  ) throws {
    let move = try #require(Self.move(Self.nested, slot, axis, points))
    #expect(move.slots == Set(slots.map { PaneSlotID($0) }))
    #expect(abs(move.ratio - ratio) < 0.0001)
  }

  @Test func aSlotWithoutADividerOnThatAxisHasNothingToMove() {
    #expect(Self.move(Self.nested, "a", .vertical, 30) == nil)
    #expect(Self.move(Self.nested, "missing", .horizontal, 30) == nil)
    #expect(Self.move(Self.leaf("a"), "a", .horizontal, 30) == nil)
  }

  @Test func bothSidesKeepTheSmallestSize() {
    let row = { (ratio: Double) in Self.split(.horizontal, ratio, Self.leaf("a"), Self.leaf("b")) }
    #expect(Self.move(row(0.12), "a", .horizontal, -30)?.ratio == 0.1)
    #expect(Self.move(row(0.88), "a", .horizontal, 30)?.ratio == 0.9)
    // A smaller stored ratio shows at the limit, so the next press moves on from there.
    #expect(Self.move(row(0.02), "a", .horizontal, 30).map { abs($0.ratio - 0.13) < 0.0001 } == true)
    // Too narrow for both: they share it.
    let narrow = row(0.5).movingDivider(
      beside: "a", along: .horizontal, by: 30, in: CGSize(width: 150, height: 800), minimum: 100)
    #expect(narrow?.ratio == 0.5)
  }

  @Test func evenDividersShareEachRowAndColumn() {
    let row = Self.split(
      .horizontal, 0.7, Self.leaf("a"),
      Self.split(
        .horizontal, 0.2, Self.leaf("b"), Self.split(.vertical, 0.9, Self.leaf("c"), Self.leaf("d"))))
    #expect(
      row.evenDividers == [
        SplitDividerMove(slots: ["a", "b", "c", "d"], ratio: 1.0 / 3),
        SplitDividerMove(slots: ["b", "c", "d"], ratio: 0.5),
        SplitDividerMove(slots: ["c", "d"], ratio: 0.5),
      ])
    #expect(Self.leaf("a").evenDividers.isEmpty)
  }
}
