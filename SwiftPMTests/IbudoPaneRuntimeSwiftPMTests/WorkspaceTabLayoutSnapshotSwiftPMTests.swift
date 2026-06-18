import IbudoCore
import IbudoPaneRuntime
import Foundation
import Testing

@MainActor
struct WorkspaceTabLayoutSnapshotSwiftPMTests {
  @Test func testInitialLayoutSnapshotHasOneSlotAndOneContent() {
    let state = WorkspaceTabLayoutState.initial(
      slotID: "slot-1",
      paneContentID: "pane-1",
      now: Date(timeIntervalSince1970: 1)
    )

    expectEqual(state.version, 1)
    expectEqual(state.root, .leaf(slotID: "slot-1"))
    expectEqual(state.selectedSlotID, "slot-1")
    expectEqual(state.slotRecords.map(\.id), ["slot-1"])
    expectEqual(state.slotRecords[0].contentIDs, ["pane-1"])
    expectEqual(state.slotRecords[0].selectedContentID, "pane-1")
    expectEqual(state.validationResult(contentIDs: ["pane-1"]), .valid)
  }

  @Test func testSnapshotRoundTripsThroughJSON() throws {
    let state = WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "split-1",
          axis: .horizontal,
          ratio: 0.5,
          first: .leaf(slotID: "slot-1"),
          second: .leaf(slotID: "slot-2")
        )
      ),
      selectedSlotID: "slot-2",
      slotRecords: [
        PaneSlotRecord(
          id: "slot-1",
          contentIDs: ["pane-1"],
          selectedContentID: "pane-1",
          createdAt: Date(timeIntervalSince1970: 1),
          updatedAt: Date(timeIntervalSince1970: 1)
        ),
        PaneSlotRecord(
          id: "slot-2",
          contentIDs: ["pane-2"],
          selectedContentID: "pane-2",
          createdAt: Date(timeIntervalSince1970: 2),
          updatedAt: Date(timeIntervalSince1970: 2)
        ),
      ],
      lastGeometrySnapshot: LayoutGeometrySnapshot(
        frames: [
          LayoutFrame(
            slotID: "slot-1",
            x: 0,
            y: 0,
            width: 400,
            height: 300
          ),
          LayoutFrame(
            slotID: "slot-2",
            x: 400,
            y: 0,
            width: 400,
            height: 300
          ),
        ],
        capturedAt: Date(timeIntervalSince1970: 3)
      )
    )

    let data = try JSONEncoder().encode(state)
    let decoded = try JSONDecoder().decode(WorkspaceTabLayoutState.self, from: data)

    expectEqual(decoded, state)
  }

  @Test func testValidationRejectsDuplicateSlotIDsInTree() {
    let state = WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "split-1",
          axis: .horizontal,
          ratio: 0.5,
          first: .leaf(slotID: "slot-1"),
          second: .leaf(slotID: "slot-1")
        )
      ),
      selectedSlotID: "slot-1",
      slotRecords: [
        PaneSlotRecord(
          id: "slot-1",
          contentIDs: ["pane-1"],
          selectedContentID: "pane-1",
          createdAt: Date(timeIntervalSince1970: 1),
          updatedAt: Date(timeIntervalSince1970: 1)
        )
      ]
    )

    expectEqual(state.validationResult(contentIDs: ["pane-1"]), .invalid("duplicate_slot_ids"))
  }

  @Test func testValidationRejectsMissingSlotRecords() {
    let state = WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "split-1",
          axis: .vertical,
          ratio: 0.5,
          first: .leaf(slotID: "slot-1"),
          second: .leaf(slotID: "slot-2")
        )
      ),
      selectedSlotID: "slot-1",
      slotRecords: [
        PaneSlotRecord(
          id: "slot-1",
          contentIDs: ["pane-1"],
          selectedContentID: "pane-1",
          createdAt: Date(timeIntervalSince1970: 1),
          updatedAt: Date(timeIntervalSince1970: 1)
        )
      ]
    )

    expectEqual(state.validationResult(contentIDs: ["pane-1"]), .invalid("missing_slot_records"))
  }

  @Test func testValidationRejectsUnsupportedVersion() {
    var state = WorkspaceTabLayoutState.initial(
      slotID: "slot-1",
      paneContentID: "pane-1",
      now: Date(timeIntervalSince1970: 1)
    )
    state.version = 2

    expectEqual(state.validationResult(contentIDs: ["pane-1"]), .invalid("unsupported_version"))
  }

  @Test func testValidationRejectsNonFiniteRatios() {
    let state = WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "split-1",
          axis: .horizontal,
          ratio: .infinity,
          first: .leaf(slotID: "slot-1"),
          second: .leaf(slotID: "slot-2")
        )
      ),
      selectedSlotID: "slot-1",
      slotRecords: [
        PaneSlotRecord(
          id: "slot-1",
          contentIDs: ["pane-1"],
          selectedContentID: "pane-1",
          createdAt: Date(timeIntervalSince1970: 1),
          updatedAt: Date(timeIntervalSince1970: 1)
        ),
        PaneSlotRecord(
          id: "slot-2",
          contentIDs: ["pane-2"],
          selectedContentID: "pane-2",
          createdAt: Date(timeIntervalSince1970: 2),
          updatedAt: Date(timeIntervalSince1970: 2)
        ),
      ]
    )

    expectEqual(
      state.validationResult(contentIDs: ["pane-1", "pane-2"]), .invalid("non_finite_ratio"))
  }

  @Test func testValidationRejectsOutOfRangeRatios() {
    for ratio in [-0.1, 0, 1, 1.1] {
      let state = WorkspaceTabLayoutState(
        root: .split(
          SerializedSplitLayoutBranch(
            id: "split-1",
            axis: .horizontal,
            ratio: ratio,
            first: .leaf(slotID: "slot-1"),
            second: .leaf(slotID: "slot-2")
          )
        ),
        selectedSlotID: "slot-1",
        slotRecords: [
          PaneSlotRecord(
            id: "slot-1",
            contentIDs: ["pane-1"],
            selectedContentID: "pane-1",
            createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 1)
          ),
          PaneSlotRecord(
            id: "slot-2",
            contentIDs: ["pane-2"],
            selectedContentID: "pane-2",
            createdAt: Date(timeIntervalSince1970: 2),
            updatedAt: Date(timeIntervalSince1970: 2)
          ),
        ]
      )

      expectEqual(
        state.validationResult(contentIDs: ["pane-1", "pane-2"]),
        .invalid("out_of_range_ratio"),
        "Expected ratio \(ratio) to be rejected"
      )
    }
  }

  @Test func testValidationRejectsEmptySlotContent() {
    let state = WorkspaceTabLayoutState(
      root: .leaf(slotID: "slot-1"),
      selectedSlotID: "slot-1",
      slotRecords: [
        PaneSlotRecord(
          id: "slot-1",
          contentIDs: [],
          selectedContentID: nil,
          createdAt: Date(timeIntervalSince1970: 1),
          updatedAt: Date(timeIntervalSince1970: 1)
        )
      ]
    )

    expectEqual(state.validationResult(contentIDs: []), .invalid("empty_slot_content"))
  }
}
