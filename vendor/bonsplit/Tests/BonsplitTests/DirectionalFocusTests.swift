import XCTest

@testable import Bonsplit

@MainActor
final class DirectionalFocusTests: XCTestCase {
  /// [L | R1 | R2], where R1/R2 is a nested split inside the right slot.
  func testFocusLeftFromNestedRightPaneLandsOnNearestPane() throws {
    let controller = BonsplitController()
    let left = try XCTUnwrap(controller.focusedPaneId)
    let right1 = try XCTUnwrap(controller.splitPane(left, orientation: .horizontal))
    let right2 = try XCTUnwrap(controller.splitPane(right1, orientation: .horizontal))

    XCTAssertEqual(controller.adjacentPane(to: right2, direction: .left), right1)
    XCTAssertEqual(controller.adjacentPane(to: right1, direction: .left), left)
    XCTAssertEqual(controller.adjacentPane(to: left, direction: .right), right1)
    XCTAssertEqual(controller.adjacentPane(to: right1, direction: .right), right2)

    controller.focusPane(right2)
    controller.navigateFocus(direction: .left)
    XCTAssertEqual(controller.focusedPaneId, right1)
  }

  /// [A | B/C | D]: the nearest column is stacked, so no single pane overlaps the focused one fully.
  func testHorizontalNavigationStaysInAdjacentColumn() throws {
    let controller = BonsplitController()
    let center = try XCTUnwrap(controller.focusedPaneId)
    let right = try XCTUnwrap(
      controller.splitPane(
        center, orientation: .horizontal, withTab: Tab(title: "Right"), insertFirst: false))
    let left = try XCTUnwrap(
      controller.splitPane(
        center, orientation: .horizontal, withTab: Tab(title: "Left"), insertFirst: true))
    let up = try XCTUnwrap(
      controller.splitPane(
        center, orientation: .vertical, withTab: Tab(title: "Up"), insertFirst: true))
    let down = try XCTUnwrap(
      controller.splitPane(
        center, orientation: .vertical, withTab: Tab(title: "Down"), insertFirst: false))
    let adjacentColumn: Set<PaneID> = [up, center, down]

    let fromRight = try XCTUnwrap(controller.adjacentPane(to: right, direction: .left))
    XCTAssertTrue(adjacentColumn.contains(fromRight))
    let fromLeft = try XCTUnwrap(controller.adjacentPane(to: left, direction: .right))
    XCTAssertTrue(adjacentColumn.contains(fromLeft))
  }

  /// A pane that only touches the focused pane's corner must lose to the one that overlaps it.
  func testDiagonalPaneDoesNotBeatOverlappingPane() throws {
    let controller = BonsplitController()
    let topLeft = try XCTUnwrap(controller.focusedPaneId)
    let topRight = try XCTUnwrap(controller.splitPane(topLeft, orientation: .horizontal))
    let bottomRight = try XCTUnwrap(controller.splitPane(topRight, orientation: .vertical))
    let bottomLeft = try XCTUnwrap(controller.splitPane(topLeft, orientation: .vertical))

    XCTAssertEqual(controller.adjacentPane(to: bottomRight, direction: .left), bottomLeft)
    XCTAssertEqual(controller.adjacentPane(to: topRight, direction: .left), topLeft)
    XCTAssertEqual(controller.adjacentPane(to: bottomLeft, direction: .right), bottomRight)
    XCTAssertEqual(controller.adjacentPane(to: topLeft, direction: .right), topRight)
  }

  /// Rows whose dividers are nearly aligned (0.3 above, 0.301 below): the pane across the row
  /// boundary must not win on distance over the pane beside the focused one.
  func testNearlyAlignedDividersKeepFocusInTheSameRow() throws {
    let controller = BonsplitController()
    let topLeft = try XCTUnwrap(controller.focusedPaneId)
    let bottomLeft = try XCTUnwrap(controller.splitPane(topLeft, orientation: .vertical))
    let topRight = try XCTUnwrap(controller.splitPane(topLeft, orientation: .horizontal))
    let bottomRight = try XCTUnwrap(controller.splitPane(bottomLeft, orientation: .horizontal))

    guard case .split(let rows) = controller.treeSnapshot(),
      case .split(let top) = rows.first, case .split(let bottom) = rows.second
    else { return XCTFail("Expected two split rows") }
    let topSplit = try XCTUnwrap(UUID(uuidString: top.id))
    let bottomSplit = try XCTUnwrap(UUID(uuidString: bottom.id))
    controller.setDividerPosition(0.3, forSplit: topSplit, fromExternal: true)
    controller.setDividerPosition(0.301, forSplit: bottomSplit, fromExternal: true)

    XCTAssertEqual(controller.adjacentPane(to: topRight, direction: .left), topLeft)
    XCTAssertEqual(controller.adjacentPane(to: bottomRight, direction: .left), bottomLeft)
  }
}
