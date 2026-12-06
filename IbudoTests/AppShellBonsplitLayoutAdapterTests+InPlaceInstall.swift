import Bonsplit
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

extension AppShellBonsplitLayoutAdapterTests {
  private typealias SlotSpec = (id: String, contents: [String])

  private func leaf(_ id: String) -> SerializedSplitLayoutNode {
    .leaf(slotID: PaneSlotID(id))
  }

  private func split(
    _ axis: SerializedSplitAxis, _ first: SerializedSplitLayoutNode,
    _ second: SerializedSplitLayoutNode
  ) -> SerializedSplitLayoutNode {
    .split(
      SerializedSplitLayoutBranch(
        id: "split-\(UUID().uuidString)", axis: axis, ratio: 0.5, first: first, second: second))
  }

  private func record(
    _ root: SerializedSplitLayoutNode, _ slots: [SlotSpec], selected: String? = nil
  ) -> WorkspaceTabRecord {
    let now = Date(timeIntervalSince1970: 1)
    let layout = WorkspaceTabLayoutState(
      root: root,
      selectedSlotID: PaneSlotID(selected ?? slots[0].id),
      slotRecords: slots.map { slot in
        PaneSlotRecord(
          id: PaneSlotID(slot.id), contentIDs: slot.contents.map { PaneContentID($0) },
          selectedContentID: PaneContentID(slot.contents[0]), createdAt: now, updatedAt: now)
      })
    return WorkspaceTabRecord(
      id: "tab-1", displayIndex: 1, fallbackTitle: "Terminal 1", layoutState: layout,
      paneContents: slots.flatMap(\.contents).enumerated().map { index, id in
        PaneContentRecord(
          id: PaneContentID(id), displayIndex: index + 1, kind: .terminal,
          fallbackTitle: "Terminal \(index + 1)")
      },
      focusState: WorkspaceTabFocusState(selectedPaneContentID: PaneContentID(slots[0].contents[0])),
      createdAt: now, updatedAt: now)
  }

  private func surfaceWithTwoSlots(
    _ harness: BonsplitSurfaceHarness
  ) -> BonsplitWorkspaceTabSurface {
    let surface = harness.makeSurface()
    surface.installRestoredTab(
      record(
        split(.horizontal, leaf("slot-1"), leaf("slot-2")),
        [("slot-1", ["pane-1"]), ("slot-2", ["pane-2"])]))
    return surface
  }

  private func paneID(_ surface: BonsplitWorkspaceTabSurface, slot: String) throws -> PaneID {
    try XCTUnwrap(surface.sourcePaneID(for: PaneSlotID(slot)))
  }

  private func tabID(_ surface: BonsplitWorkspaceTabSurface, content: String) throws -> TabID {
    try XCTUnwrap(surface.tabID(for: PaneContentID(content)))
  }

  func testCreateTabInSlotKeepsOtherPanesAndTabs() throws {
    let surface = surfaceWithTwoSlots(BonsplitSurfaceHarness())
    let before = BonsplitSurfaceSnapshot(surface)

    surface.installRestoredTab(
      record(
        split(.horizontal, leaf("slot-1"), leaf("slot-2")),
        [("slot-1", ["pane-1"]), ("slot-2", ["pane-2", "pane-3"])]))

    XCTAssertEqual(surface.controller.allPaneIds, before.controllerPaneIDs)
    XCTAssertEqual(try tabID(surface, content: "pane-1"), before.tabIDMap.first { $1 == "pane-1" }?.key)
    XCTAssertEqual(try tabID(surface, content: "pane-2"), before.tabIDMap.first { $1 == "pane-2" }?.key)
    XCTAssertEqual(
      surface.paneID(for: PaneContentID("pane-3")), try paneID(surface, slot: "slot-2"))
    XCTAssertEqual(surface.mappedTabCount, 3)
  }

  func testCloseTabInSlotKeepsOtherPanesAndTabs() throws {
    let surface = surfaceWithTwoSlots(BonsplitSurfaceHarness())
    surface.installRestoredTab(
      record(
        split(.horizontal, leaf("slot-1"), leaf("slot-2")),
        [("slot-1", ["pane-1"]), ("slot-2", ["pane-2", "pane-3"])]))
    let before = BonsplitSurfaceSnapshot(surface)

    surface.installRestoredTab(
      record(
        split(.horizontal, leaf("slot-1"), leaf("slot-2")),
        [("slot-1", ["pane-1"]), ("slot-2", ["pane-2"])]))

    XCTAssertEqual(surface.controller.allPaneIds, before.controllerPaneIDs)
    XCTAssertNil(surface.tabID(for: PaneContentID("pane-3")))
    XCTAssertNil(surface.contentByID[PaneContentID("pane-3")])
    XCTAssertEqual(surface.mappedTabCount, 2)
    XCTAssertEqual(surface.controller.allTabIds.count, 2)
    XCTAssertEqual(try tabID(surface, content: "pane-2"), before.tabIDMap.first { $1 == "pane-2" }?.key)
  }

  func testMoveTabBetweenSlotsKeepsPaneIDs() throws {
    let surface = surfaceWithTwoSlots(BonsplitSurfaceHarness())
    surface.installRestoredTab(
      record(
        split(.horizontal, leaf("slot-1"), leaf("slot-2")),
        [("slot-1", ["pane-1", "pane-3"]), ("slot-2", ["pane-2"])]))
    let before = BonsplitSurfaceSnapshot(surface)
    let movedTab = try tabID(surface, content: "pane-3")

    surface.installRestoredTab(
      record(
        split(.horizontal, leaf("slot-1"), leaf("slot-2")),
        [("slot-1", ["pane-1"]), ("slot-2", ["pane-2", "pane-3"])]))

    XCTAssertEqual(surface.controller.allPaneIds, before.controllerPaneIDs)
    XCTAssertEqual(surface.paneIDMap, before.paneIDMap)
    XCTAssertEqual(try tabID(surface, content: "pane-3"), movedTab)
    XCTAssertEqual(surface.paneID(for: movedTab), try paneID(surface, slot: "slot-2"))
    XCTAssertEqual(try tabID(surface, content: "pane-1"), before.tabIDMap.first { $1 == "pane-1" }?.key)
  }

  func testSplitBesideLeafKeepsExistingPane() throws {
    for axis in [SerializedSplitAxis.horizontal, .vertical] {
      for newFirst in [true, false] {
        let surface = BonsplitSurfaceHarness().makeSurface()
        let existingPane = try paneID(surface, slot: "slot-1")
        let existingTab = try tabID(surface, content: "pane-1")
        let root =
          newFirst ? split(axis, leaf("slot-2"), leaf("slot-1")) : split(axis, leaf("slot-1"), leaf("slot-2"))

        surface.installRestoredTab(record(root, [("slot-1", ["pane-1"]), ("slot-2", ["pane-2"])]))

        let message = "axis \(axis) newFirst \(newFirst)"
        XCTAssertEqual(try paneID(surface, slot: "slot-1"), existingPane, message)
        XCTAssertEqual(try tabID(surface, content: "pane-1"), existingTab, message)
        XCTAssertEqual(surface.controller.allPaneIds.count, 2, message)
        let newTab = try tabID(surface, content: "pane-2")
        XCTAssertEqual(surface.paneID(for: newTab), try paneID(surface, slot: "slot-2"), message)
        XCTAssertNotEqual(try paneID(surface, slot: "slot-2"), existingPane, message)
        XCTAssertEqual(surface.contentByID[PaneContentID("pane-2")]?.id, "pane-2", message)
        guard case .split(let tree) = surface.controller.treeSnapshot() else {
          return XCTFail("expected a split \(message)")
        }
        XCTAssertEqual(tree.orientation, axis == .horizontal ? "horizontal" : "vertical", message)
        let snapshot = surface.currentLayoutSnapshot().root
        XCTAssertEqual(
          snapshot.leafSlotIDs, newFirst ? ["slot-2", "slot-1"] : ["slot-1", "slot-2"], message)
      }
    }
  }

  func testCloseSlotKeepsSurvivingPanes() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    let threeSlots = split(.horizontal, leaf("slot-1"), split(.vertical, leaf("slot-2"), leaf("slot-3")))
    surface.installRestoredTab(
      record(threeSlots, [("slot-1", ["pane-1"]), ("slot-2", ["pane-2"]), ("slot-3", ["pane-3"])]))
    let firstPane = try paneID(surface, slot: "slot-1")
    let thirdPane = try paneID(surface, slot: "slot-3")
    let firstTab = try tabID(surface, content: "pane-1")
    let thirdTab = try tabID(surface, content: "pane-3")

    surface.installRestoredTab(
      record(
        split(.horizontal, leaf("slot-1"), leaf("slot-3")),
        [("slot-1", ["pane-1"]), ("slot-3", ["pane-3"])]))

    XCTAssertEqual(Set(surface.controller.allPaneIds), [firstPane, thirdPane])
    XCTAssertEqual(try tabID(surface, content: "pane-1"), firstTab)
    XCTAssertEqual(try tabID(surface, content: "pane-3"), thirdTab)
    XCTAssertNil(surface.tabID(for: PaneContentID("pane-2")))
    XCTAssertEqual(surface.mappedTabCount, 2)
    XCTAssertEqual(Set(surface.paneIDMap.values), ["slot-1", "slot-3"])
  }

  func testMoveEmptyingItsSlotKeepsSurvivingPanes() throws {
    let surface = BonsplitSurfaceHarness().makeSurface()
    let threeSlots = split(.horizontal, leaf("slot-1"), split(.vertical, leaf("slot-2"), leaf("slot-3")))
    surface.installRestoredTab(
      record(threeSlots, [("slot-1", ["pane-1"]), ("slot-2", ["pane-2"]), ("slot-3", ["pane-3"])]))
    let firstPane = try paneID(surface, slot: "slot-1")
    let thirdPane = try paneID(surface, slot: "slot-3")
    let movedTab = try tabID(surface, content: "pane-2")
    let firstTab = try tabID(surface, content: "pane-1")
    let incoming = record(
      split(.horizontal, leaf("slot-1"), leaf("slot-3")),
      [("slot-1", ["pane-1"]), ("slot-3", ["pane-3", "pane-2"])])
    XCTAssertEqual(
      surface.installPlan(current: surface.currentLayoutSnapshot(), incoming: incoming.layoutState),
      .inPlace(.moveClosingSlot("pane-2", to: "slot-3")))

    surface.installRestoredTab(incoming)

    XCTAssertEqual(Set(surface.controller.allPaneIds), [firstPane, thirdPane])
    XCTAssertEqual(try tabID(surface, content: "pane-2"), movedTab)
    XCTAssertEqual(try tabID(surface, content: "pane-1"), firstTab)
    XCTAssertEqual(surface.paneID(for: movedTab), thirdPane)
    XCTAssertEqual(Set(surface.paneIDMap.values), ["slot-1", "slot-3"])
    XCTAssertEqual(surface.mappedTabCount, 3)
  }

  func testSplitWithAnExistingPaneKeepsEveryPaneAndTab() throws {
    for axis in [SerializedSplitAxis.horizontal, .vertical] {
      for newFirst in [true, false] {
        let surface = BonsplitSurfaceHarness().makeSurface()
        surface.installRestoredTab(record(leaf("slot-1"), [("slot-1", ["pane-1", "pane-2"])]))
        let existingPane = try paneID(surface, slot: "slot-1")
        let movedTab = try tabID(surface, content: "pane-2")
        let firstTab = try tabID(surface, content: "pane-1")
        let root =
          newFirst ? split(axis, leaf("slot-2"), leaf("slot-1")) : split(axis, leaf("slot-1"), leaf("slot-2"))
        let incoming = record(root, [("slot-1", ["pane-1"]), ("slot-2", ["pane-2"])])
        let message = "axis \(axis) newFirst \(newFirst)"
        XCTAssertEqual(
          surface.installPlan(current: surface.currentLayoutSnapshot(), incoming: incoming.layoutState),
          .inPlace(
            .splitMoving(
              content: "pane-2", existing: "slot-1", new: "slot-2", axis: axis, newFirst: newFirst)),
          message)

        surface.installRestoredTab(incoming)

        XCTAssertEqual(try paneID(surface, slot: "slot-1"), existingPane, message)
        XCTAssertEqual(try tabID(surface, content: "pane-2"), movedTab, message)
        XCTAssertEqual(try tabID(surface, content: "pane-1"), firstTab, message)
        XCTAssertEqual(surface.paneID(for: movedTab), try paneID(surface, slot: "slot-2"), message)
        XCTAssertEqual(surface.controller.allPaneIds.count, 2, message)
        XCTAssertEqual(
          surface.currentLayoutSnapshot().root.leafSlotIDs,
          newFirst ? ["slot-2", "slot-1"] : ["slot-1", "slot-2"], message)
      }
    }
  }

  func testSplitWithALonePaneClosesItsSlotAndKeepsTheOthers() throws {
    let surface = surfaceWithTwoSlots(BonsplitSurfaceHarness())
    let threeSlots = split(.horizontal, leaf("slot-1"), split(.vertical, leaf("slot-2"), leaf("slot-3")))
    surface.installRestoredTab(
      record(threeSlots, [("slot-1", ["pane-1"]), ("slot-2", ["pane-2"]), ("slot-3", ["pane-3"])]))
    let firstPane = try paneID(surface, slot: "slot-1")
    let thirdPane = try paneID(surface, slot: "slot-3")
    let movedTab = try tabID(surface, content: "pane-2")
    let incoming = record(
      split(.horizontal, leaf("slot-1"), split(.vertical, leaf("slot-3"), leaf("slot-4"))),
      [("slot-1", ["pane-1"]), ("slot-3", ["pane-3"]), ("slot-4", ["pane-2"])])
    XCTAssertEqual(
      surface.installPlan(current: surface.currentLayoutSnapshot(), incoming: incoming.layoutState),
      .inPlace(
        .splitMoving(
          content: "pane-2", existing: "slot-3", new: "slot-4", axis: .vertical, newFirst: false)))

    surface.installRestoredTab(incoming)

    XCTAssertEqual(surface.controller.allPaneIds.count, 3)
    XCTAssertEqual(try paneID(surface, slot: "slot-1"), firstPane)
    XCTAssertEqual(try paneID(surface, slot: "slot-3"), thirdPane)
    XCTAssertEqual(try tabID(surface, content: "pane-2"), movedTab)
    XCTAssertEqual(surface.paneID(for: movedTab), try paneID(surface, slot: "slot-4"))
    XCTAssertEqual(Set(surface.paneIDMap.values), ["slot-1", "slot-3", "slot-4"])
  }

  func testInPlaceApplyDoesNotWriteBack() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = surfaceWithTwoSlots(harness)
    let steps: [(SerializedSplitLayoutNode, [SlotSpec])] = [
      (split(.horizontal, leaf("slot-1"), leaf("slot-2")), [("slot-1", ["pane-1"]), ("slot-2", ["pane-2", "pane-3"])]),
      (split(.horizontal, leaf("slot-1"), leaf("slot-2")), [("slot-1", ["pane-1", "pane-3"]), ("slot-2", ["pane-2"])]),
      (split(.horizontal, leaf("slot-1"), leaf("slot-2")), [("slot-1", ["pane-1"]), ("slot-2", ["pane-2"])]),
      (leaf("slot-1"), [("slot-1", ["pane-1"])]),
    ]

    for (root, slots) in steps {
      surface.installRestoredTab(record(root, slots))
    }

    XCTAssertTrue(harness.appliedSnapshots.isEmpty)
    XCTAssertEqual(surface.controller.allPaneIds.count, 1)
  }

  func testKeyboardFocusStaysOnUntouchedPane() throws {
    let surface = surfaceWithTwoSlots(BonsplitSurfaceHarness())
    surface.setKeyboardFocusedPaneContentID("pane-1")
    let firstPane = try paneID(surface, slot: "slot-1")

    surface.installRestoredTab(
      record(
        split(.horizontal, leaf("slot-1"), leaf("slot-2")),
        [("slot-1", ["pane-1"]), ("slot-2", ["pane-2", "pane-3"])], selected: "slot-2"))
    XCTAssertEqual(surface.controller.keyboardFocusedPaneId, firstPane)

    surface.setKeyboardFocusedPaneContentID("pane-2")
    surface.installRestoredTab(record(leaf("slot-1"), [("slot-1", ["pane-1"])]))
    XCTAssertNil(surface.controller.keyboardFocusedPaneId)
  }

  func testCombinedDifferencesRebuild() {
    let surface = BonsplitSurfaceHarness().makeSurface()
    let two = { self.split(.horizontal, self.leaf("slot-1"), self.leaf("slot-2")) }
    let three = {
      self.split(
        .horizontal, self.leaf("slot-1"),
        self.split(.vertical, self.leaf("slot-2"), self.leaf("slot-3")))
    }
    let cases: [(name: String, current: WorkspaceTabRecord, incoming: WorkspaceTabRecord)] = [
      (
        "add and remove in different slots",
        record(two(), [("slot-1", ["pane-1"]), ("slot-2", ["pane-2", "pane-3"])]),
        record(two(), [("slot-1", ["pane-1", "pane-4"]), ("slot-2", ["pane-2"])])
      ),
      (
        "split beside and add in an existing slot",
        record(leaf("slot-1"), [("slot-1", ["pane-1"])]),
        record(two(), [("slot-1", ["pane-1", "pane-3"]), ("slot-2", ["pane-2"])])
      ),
      (
        "close slot and move",
        record(
          three(),
          [("slot-1", ["pane-1", "pane-4"]), ("slot-2", ["pane-2"]), ("slot-3", ["pane-3"])]),
        record(
          split(.horizontal, leaf("slot-1"), leaf("slot-3")),
          [("slot-1", ["pane-1"]), ("slot-3", ["pane-3", "pane-4"])])
      ),
    ]
    for item in cases {
      XCTAssertEqual(
        surface.installPlan(current: item.current.layoutState, incoming: item.incoming.layoutState),
        .rebuild, item.name)
    }
  }

  func testUnrelatedShapeChangeStillRebuilds() throws {
    let surface = surfaceWithTwoSlots(BonsplitSurfaceHarness())
    let before = BonsplitSurfaceSnapshot(surface)
    let firstTab = try tabID(surface, content: "pane-1")

    surface.installRestoredTab(
      record(
        split(.vertical, leaf("slot-1"), leaf("slot-2")),
        [("slot-1", ["pane-1"]), ("slot-2", ["pane-2"])]))

    XCTAssertNotEqual(Set(surface.controller.allPaneIds), Set(before.controllerPaneIDs))
    XCTAssertNotEqual(try tabID(surface, content: "pane-1"), firstTab)
    XCTAssertEqual(surface.ibudoPaneCount, 2)
    XCTAssertEqual(surface.mappedTabCount, 2)
  }
}
