import IbudoCore
import IbudoPaneRuntime
import Foundation
import Testing

func expectEqual<T: Equatable>(
  _ actual: T,
  _ expected: T,
  _ comment: String? = nil,
  file: StaticString = #filePath,
  line: UInt = #line
) {
  #expect(actual == expected, Comment(rawValue: comment ?? ""))
}

func expectNotEqual<T: Equatable>(
  _ actual: T,
  _ expected: T,
  file: StaticString = #filePath,
  line: UInt = #line
) {
  #expect(actual != expected)
}

extension WorkspaceTabStoreSwiftPMTests {
  func twoPaneSnapshot(
    selectedSlotID: PaneSlotID,
    secondPaneID: PaneContentID
  ) -> WorkspaceTabLayoutState {
    WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "split-1",
          axis: .horizontal,
          ratio: 0.5,
          first: .leaf(slotID: "slot-1"),
          second: .leaf(slotID: "slot-2")
        )
      ),
      selectedSlotID: selectedSlotID,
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
          contentIDs: [secondPaneID],
          selectedContentID: secondPaneID,
          createdAt: Date(timeIntervalSince1970: 2),
          updatedAt: Date(timeIntervalSince1970: 2)
        ),
      ]
    )
  }

  func twoPaneSnapshotWithoutSelectedContent(
    selectedSlotID: PaneSlotID,
    secondPaneID: PaneContentID
  ) -> WorkspaceTabLayoutState {
    WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "split-1",
          axis: .horizontal,
          ratio: 0.5,
          first: .leaf(slotID: "slot-1"),
          second: .leaf(slotID: "slot-2")
        )
      ),
      selectedSlotID: selectedSlotID,
      slotRecords: [
        PaneSlotRecord(
          id: "slot-1",
          contentIDs: ["pane-1"],
          selectedContentID: nil,
          createdAt: Date(timeIntervalSince1970: 1),
          updatedAt: Date(timeIntervalSince1970: 1)
        ),
        PaneSlotRecord(
          id: "slot-2",
          contentIDs: [secondPaneID],
          selectedContentID: nil,
          createdAt: Date(timeIntervalSince1970: 2),
          updatedAt: Date(timeIntervalSince1970: 2)
        ),
      ]
    )
  }

  func oneSlotStackSnapshot(secondPaneID: PaneContentID) -> WorkspaceTabLayoutState {
    WorkspaceTabLayoutState(
      root: .leaf(slotID: "slot-1"),
      selectedSlotID: "slot-1",
      slotRecords: [
        PaneSlotRecord(
          id: "slot-1",
          contentIDs: ["pane-1", secondPaneID],
          selectedContentID: "pane-1",
          createdAt: Date(timeIntervalSince1970: 1),
          updatedAt: Date(timeIntervalSince1970: 2)
        )
      ]
    )
  }

  func twoSlotStackSnapshot(
    selectedSlotID: PaneSlotID,
    firstSlotSecondPaneID: PaneContentID,
    secondSlotID: PaneSlotID,
    secondSlotPaneID: PaneContentID
  ) -> WorkspaceTabLayoutState {
    WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "split-1",
          axis: .horizontal,
          ratio: 0.5,
          first: .leaf(slotID: "slot-1"),
          second: .leaf(slotID: secondSlotID)
        )
      ),
      selectedSlotID: selectedSlotID,
      slotRecords: [
        PaneSlotRecord(
          id: "slot-1",
          contentIDs: ["pane-1", firstSlotSecondPaneID],
          selectedContentID: "pane-1",
          createdAt: Date(timeIntervalSince1970: 1),
          updatedAt: Date(timeIntervalSince1970: 2)
        ),
        PaneSlotRecord(
          id: secondSlotID,
          contentIDs: [secondSlotPaneID],
          selectedContentID: secondSlotPaneID,
          createdAt: Date(timeIntervalSince1970: 3),
          updatedAt: Date(timeIntervalSince1970: 3)
        ),
      ]
    )
  }

  func sameSlotFallbackSnapshot(
    selectedSlotID: PaneSlotID,
    otherSlotPaneID: PaneContentID,
    sameSlotPaneID: PaneContentID
  ) -> WorkspaceTabLayoutState {
    WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "split-1",
          axis: .horizontal,
          ratio: 0.5,
          first: .leaf(slotID: "slot-1"),
          second: .leaf(slotID: "slot-2")
        )
      ),
      selectedSlotID: selectedSlotID,
      slotRecords: [
        PaneSlotRecord(
          id: "slot-1",
          contentIDs: ["pane-1", sameSlotPaneID],
          selectedContentID: "pane-1",
          createdAt: Date(timeIntervalSince1970: 1),
          updatedAt: Date(timeIntervalSince1970: 3)
        ),
        PaneSlotRecord(
          id: "slot-2",
          contentIDs: [otherSlotPaneID],
          selectedContentID: otherSlotPaneID,
          createdAt: Date(timeIntervalSince1970: 2),
          updatedAt: Date(timeIntervalSince1970: 2)
        ),
      ]
    )
  }

  struct ThreeSlotSnapshotInput {
    let selectedSlotID: PaneSlotID
    let firstSlotSecondPaneID: PaneContentID
    let middleSlotID: PaneSlotID
    let middlePaneID: PaneContentID
    let lastSlotID: PaneSlotID
    let lastPaneID: PaneContentID
  }

  func threeSlotSnapshot(_ input: ThreeSlotSnapshotInput) -> WorkspaceTabLayoutState {
    WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "split-1",
          axis: .horizontal,
          ratio: 0.5,
          first: .leaf(slotID: "slot-1"),
          second: .split(
            SerializedSplitLayoutBranch(
              id: "split-2",
              axis: .horizontal,
              ratio: 0.5,
              first: .leaf(slotID: input.middleSlotID),
              second: .leaf(slotID: input.lastSlotID)
            )
          )
        )
      ),
      selectedSlotID: input.selectedSlotID,
      slotRecords: [
        PaneSlotRecord(
          id: "slot-1",
          contentIDs: ["pane-1", input.firstSlotSecondPaneID],
          selectedContentID: "pane-1",
          createdAt: Date(timeIntervalSince1970: 1),
          updatedAt: Date(timeIntervalSince1970: 2)
        ),
        PaneSlotRecord(
          id: input.middleSlotID,
          contentIDs: [input.middlePaneID],
          selectedContentID: input.middlePaneID,
          createdAt: Date(timeIntervalSince1970: 3),
          updatedAt: Date(timeIntervalSince1970: 3)
        ),
        PaneSlotRecord(
          id: input.lastSlotID,
          contentIDs: [input.lastPaneID],
          selectedContentID: input.lastPaneID,
          createdAt: Date(timeIntervalSince1970: 4),
          updatedAt: Date(timeIntervalSince1970: 4)
        ),
      ]
    )
  }

  func assertSelectedLayoutFocus(
    _ tab: WorkspaceTabRecord?,
    paneID: PaneContentID,
    slotID: PaneSlotID,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    expectEqual(tab?.layoutState.selectedSlotID, slotID, file: file, line: line)
    expectEqual(
      tab?.layoutState.slotRecords.first { $0.id == slotID }?.selectedContentID,
      paneID,
      file: file,
      line: line
    )
  }

  final class RecordingWorkspaceTabLifecycleRecorder: WorkspaceTabLifecycleRecording {
    private(set) var events: [(name: String, tabID: WorkspaceTabID)] = []

    func recordCreate(tabID: WorkspaceTabID) {
      events.append((name: "create", tabID: tabID))
    }

    func recordSelect(tabID: WorkspaceTabID) {
      events.append((name: "select", tabID: tabID))
    }

    func recordRename(tabID: WorkspaceTabID) {
      events.append((name: "rename", tabID: tabID))
    }

    func recordClose(tabID: WorkspaceTabID) {
      events.append((name: "close", tabID: tabID))
    }

    var eventNames: [String] {
      events.map(\.name)
    }

    var tabIDs: [String] {
      events.map { $0.tabID.rawValue }
    }
  }

  enum PaneLifecycleEvent: Equatable {
    case mounted(PaneContentID, Date)
    case focused(PaneContentID, Date)
    case closed(PaneContentID, Date)
    case failed(PaneContentID?, String, Date)
  }

  final class RecordingPaneContentLifecycleRecorder: PaneContentLifecycleRecording {
    private(set) var events: [PaneLifecycleEvent] = []
    private(set) var contexts: [PaneContentLifecycleContext] = []

    func reset() {
      events.removeAll()
      contexts.removeAll()
    }

    func recordMount(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date) {
      contexts.append(context)
      events.append(.mounted(paneID, date))
    }

    func recordFocus(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date) {
      contexts.append(context)
      events.append(.focused(paneID, date))
    }

    func recordClose(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date) {
      contexts.append(context)
      events.append(.closed(paneID, date))
    }

    func recordFailure(paneID: PaneContentID?, context: PaneContentLifecycleContext, at date: Date)
    {
      contexts.append(context)
      events.append(.failed(paneID, context.diagnosticCode ?? "", date))
    }
  }
}
