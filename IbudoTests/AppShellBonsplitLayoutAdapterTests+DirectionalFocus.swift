import Bonsplit
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

extension AppShellBonsplitLayoutAdapterTests {
  /// Two slots side by side: slot-1 holds pane-1 (T1), slot-2 holds pane-2 and pane-3 (T2, T3).
  private func makeLeftOneRightTwoSurface() throws -> (
    harness: BonsplitSurfaceHarness, surface: BonsplitWorkspaceTabSurface
  ) {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    surface.splitRight(from: surface.controller.focusedPaneId!)
    _ = try XCTUnwrap(harness.appendPaneContent(to: surface, slotID: "slot-2"))
    return (harness, surface)
  }

  func testFocusLeftFromLastPaneInSlotMovesToPreviousPaneInSlot() throws {
    let (_, surface) = try makeLeftOneRightTwoSurface()

    XCTAssertTrue(surface.hasAdjacentPane(direction: .left, from: "pane-3"))
    XCTAssertEqual(
      surface.focusAdjacentTarget(direction: .left, from: "pane-3"), .succeeded("pane-2"))
  }

  func testFocusLeftFromFirstPaneInSlotCrossesToNeighbouringSlot() throws {
    let (_, surface) = try makeLeftOneRightTwoSurface()

    XCTAssertEqual(
      surface.focusAdjacentTarget(direction: .left, from: "pane-2"), .succeeded("pane-1"))
  }

  func testFocusRightFromFirstPaneLandsOnSelectedPaneOfNeighbouringSlot() throws {
    let (_, surface) = try makeLeftOneRightTwoSurface()
    let rightSlotID = try XCTUnwrap(surface.paneID(for: "pane-2"))
    surface.controller.selectTab(try XCTUnwrap(surface.tabID(for: "pane-3")))
    XCTAssertEqual(surface.selectedPaneContentID(for: rightSlotID), "pane-3")

    XCTAssertEqual(
      surface.focusAdjacentTarget(direction: .right, from: "pane-1"), .succeeded("pane-3"))
  }

  func testFocusRightMovesToNextPaneInSlotAndIsUnavailableFromLastPane() throws {
    let (_, surface) = try makeLeftOneRightTwoSurface()

    XCTAssertEqual(
      surface.focusAdjacentTarget(direction: .right, from: "pane-2"), .succeeded("pane-3"))
    XCTAssertFalse(surface.hasAdjacentPane(direction: .right, from: "pane-3"))
    XCTAssertEqual(
      surface.focusAdjacentTarget(direction: .right, from: "pane-3"),
      .unavailable("pane_adjacent_target_missing"))
  }

  func testFocusLeftAvailabilityMatchesTargetForNonFirstPaneWithoutNeighbouringSlot() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    _ = try XCTUnwrap(harness.appendPaneContent(to: surface, slotID: "slot-1"))

    XCTAssertTrue(surface.hasAdjacentPane(direction: .left, from: "pane-2"))
    XCTAssertEqual(
      surface.focusAdjacentTarget(direction: .left, from: "pane-2"), .succeeded("pane-1"))
    XCTAssertFalse(surface.hasAdjacentPane(direction: .left, from: "pane-1"))
  }

  func testFocusUpDownStaySlotToSlotAndIgnoreTabOrder() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    _ = try XCTUnwrap(harness.appendPaneContent(to: surface, slotID: "slot-1"))
    surface.splitDown(from: try XCTUnwrap(surface.paneID(for: "pane-1")))
    surface.controller.selectTab(try XCTUnwrap(surface.tabID(for: "pane-1")))

    XCTAssertEqual(
      surface.focusAdjacentTarget(direction: .down, from: "pane-2"), .succeeded("pane-3"))
    XCTAssertEqual(
      surface.focusAdjacentTarget(direction: .up, from: "pane-3"), .succeeded("pane-1"))
    XCTAssertTrue(surface.hasAdjacentPane(direction: .down, from: "pane-1"))
    XCTAssertFalse(surface.hasAdjacentPane(direction: .up, from: "pane-2"))
    XCTAssertEqual(
      surface.focusAdjacentTarget(direction: .up, from: "pane-2"),
      .unavailable("pane_adjacent_target_missing"))
  }

  func testAdjacentSlotFollowsTheGeometryInEveryDirection() {
    let surface = BonsplitSurfaceHarness().makeSurface()
    XCTAssertEqual(surface.performSplitDown(targetPaneContentID: "pane-1"), .succeeded)
    XCTAssertEqual(surface.adjacentSlotID(direction: .down, from: "pane-1"), "slot-2")
    XCTAssertEqual(surface.adjacentSlotID(direction: .up, from: "pane-2"), "slot-1")
    XCTAssertNil(surface.adjacentSlotID(direction: .up, from: "pane-1"))
    XCTAssertNil(surface.adjacentSlotID(direction: .left, from: "pane-2"))
  }
}

