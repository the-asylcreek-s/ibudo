import Bonsplit
import CoreGraphics
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class AppShellBonsplitLayoutAdapterTests: XCTestCase {
  func testInitialSurfaceCleansWelcomeTabAndMapsOnePane() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    XCTAssertEqual(surface.ibudoPaneCount, 1)
    XCTAssertEqual(surface.mappedTabCount, 1)
    XCTAssertEqual(surface.controller.allTabIds.count, 1)
  }

  func testSurfaceUsesClearBonsplitLocalBackdrops() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    let appearance = surface.controller.configuration.appearance

    XCTAssertTrue(appearance.usesSharedBackdrop)
    XCTAssertEqual(appearance.chromeColors.backgroundHex, IbudoTheme.backgroundHex)
    XCTAssertEqual(appearance.chromeColors.tabBarBackgroundHex, "#00000000")
    XCTAssertEqual(appearance.chromeColors.splitButtonBackdropHex, "#00000000")
    XCTAssertEqual(appearance.chromeColors.paneBackgroundHex, "#00000000")
  }

  func testNoPlaceholderExistsForUnmappedWelcomeTabs() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    XCTAssertEqual(surface.controller.allTabIds.count, 1)
    XCTAssertNil(surface.placeholderItem(for: TabID()))
  }

  func testSplitRightCreatesTwoIbudoPaneSlotsAndHorizontalSnapshot() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    surface.splitRight(from: surface.controller.focusedPaneId!)

    XCTAssertEqual(surface.ibudoPaneCount, 2)
    XCTAssertEqual(harness.appliedSnapshots.last?.slotRecords.map(\.id), ["slot-1", "slot-2"])
    XCTAssertEqual(
      harness.appliedSnapshots.last?.slotRecords.flatMap(\.contentIDs), ["pane-1", "pane-2"])

    guard case .split(let branch) = harness.appliedSnapshots.last?.root else {
      return XCTFail("Expected split root")
    }
    XCTAssertEqual(branch.axis, .horizontal)
    XCTAssertEqual(branch.ratio, 0.5, accuracy: 0.001)
    XCTAssertEqual(branch.first.leafSlotID, "slot-1")
    XCTAssertEqual(branch.second.leafSlotID, "slot-2")
  }

  func testSplitRightFocusesCreatedPaneContent() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    surface.splitRight(from: surface.controller.focusedPaneId!)

    XCTAssertEqual(harness.focusedPaneContentIDs.last, "pane-2")
  }

  func testSplitPreservesExistingSlotCreationTimestamp() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    surface.splitRight(from: surface.controller.focusedPaneId!)

    XCTAssertEqual(
      harness.appliedSnapshots.last?.slotRecords.first { $0.id == "slot-1" }?.createdAt,
      Date(timeIntervalSince1970: 1)
    )
    XCTAssertNotEqual(
      harness.appliedSnapshots.last?.slotRecords.first { $0.id == "slot-2" }?.createdAt,
      Date(timeIntervalSince1970: 0)
    )
  }

  func testSplitDownCreatesVerticalBranch() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    surface.splitDown(from: surface.controller.focusedPaneId!)

    guard case .split(let branch) = harness.appliedSnapshots.last?.root else {
      return XCTFail("Expected split root")
    }
    XCTAssertEqual(branch.axis, .vertical)
    XCTAssertEqual(branch.ratio, 0.5, accuracy: 0.001)
    XCTAssertEqual(branch.first.leafSlotID, "slot-1")
    XCTAssertEqual(branch.second.leafSlotID, "slot-2")
  }

  func testNestedSplitPreservesExistingContentIDs() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    surface.splitRight(from: surface.controller.focusedPaneId!)
    let originalTabIDs = Set(harness.appliedSnapshots.last?.slotRecords.flatMap(\.contentIDs) ?? [])
    surface.splitDown(from: surface.controller.focusedPaneId!)

    let contentIDs = Set(harness.appliedSnapshots.last?.slotRecords.flatMap(\.contentIDs) ?? [])
    XCTAssertTrue(contentIDs.isSuperset(of: originalTabIDs))
    XCTAssertEqual(
      harness.appliedSnapshots.last?.slotRecords.map(\.id), ["slot-1", "slot-2", "slot-3"])
  }

  func testNestedDividerResizeClampsAndPreservesIbudoIDs() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    surface.controller.setContainerFrame(CGRect(x: 0, y: 0, width: 900, height: 600))

    surface.splitRight(from: surface.controller.focusedPaneId!)
    surface.splitDown(from: surface.controller.focusedPaneId!)
    surface.reconcile()

    guard
      let beforeResize = harness.appliedSnapshots.last,
      case .split(let rootBeforeResize) = beforeResize.root,
      case .split(let nestedBeforeResize) = rootBeforeResize.second,
      let splitID = UUID(uuidString: nestedBeforeResize.id)
    else {
      return XCTFail("Expected nested split before resize")
    }

    let slotIDsBeforeResize = beforeResize.slotRecords.map(\.id)
    let contentIDsBeforeResize = beforeResize.slotRecords.flatMap(\.contentIDs)
    let framesBeforeResize = beforeResize.lastGeometrySnapshot?.frames ?? []

    XCTAssertTrue(surface.controller.setDividerPosition(0.95, forSplit: splitID))
    surface.reconcile()

    guard
      let afterResize = harness.appliedSnapshots.last,
      case .split(let rootAfterResize) = afterResize.root,
      case .split(let nestedAfterResize) = rootAfterResize.second
    else {
      return XCTFail("Expected nested split after resize")
    }

    XCTAssertEqual(nestedAfterResize.ratio, 0.9, accuracy: 0.001)
    XCTAssertEqual(afterResize.slotRecords.map(\.id), slotIDsBeforeResize)
    XCTAssertEqual(afterResize.slotRecords.flatMap(\.contentIDs), contentIDsBeforeResize)
    XCTAssertNotEqual(afterResize.lastGeometrySnapshot?.frames, framesBeforeResize)
  }

  func testFocusReconcileSetsSelectedSlotToFocusedBonsplitPane() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    let firstPane = surface.controller.focusedPaneId!
    surface.splitRight(from: firstPane)
    surface.controller.focusPane(firstPane)
    surface.reconcile()

    XCTAssertEqual(harness.appliedSnapshots.last?.selectedSlotID, "slot-1")
  }

  func testBonsplitFocusCallbackFocusesSelectedPaneContent() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    let firstPane = surface.controller.focusedPaneId!
    surface.splitRight(from: firstPane)
    surface.controller.focusPane(firstPane)
    surface.splitTabBar(surface.controller, didFocusPane: firstPane)

    XCTAssertEqual(harness.focusedPaneContentIDs.last, "pane-1")
  }

  func testBonsplitPaneCloseClosesSelectedPaneContentThroughStorePath() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    let firstPane = surface.controller.focusedPaneId!
    surface.splitRight(from: firstPane)
    let closingPane = surface.controller.focusedPaneId!

    XCTAssertTrue(surface.controller.closePane(closingPane))

    XCTAssertEqual(harness.closedPaneContentIDs, ["pane-2"])
    XCTAssertEqual(surface.ibudoPaneCount, 1)
    XCTAssertEqual(surface.mappedTabCount, 1)
  }

  func testBonsplitTabCloseClosesMappedPaneContentThroughStorePath() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    surface.splitRight(from: surface.controller.focusedPaneId!)
    let closingTab = surface.controller.allTabIds.first {
      surface.placeholderItem(for: $0)?.id == "pane-2"
    }!

    XCTAssertTrue(surface.controller.closeTab(closingTab))

    XCTAssertEqual(harness.closedPaneContentIDs, ["pane-2"])
    XCTAssertEqual(surface.ibudoPaneCount, 1)
    XCTAssertEqual(surface.mappedTabCount, 1)
  }

  func testBonsplitTabCloseVetoesLastPaneWhenStoreRejectsClose() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    harness.closeResult = .lastPaneRejected

    XCTAssertFalse(surface.controller.closeTab(surface.controller.allTabIds[0]))

    XCTAssertEqual(harness.closedPaneContentIDs, ["pane-1"])
    XCTAssertEqual(surface.ibudoPaneCount, 1)
    XCTAssertEqual(surface.mappedTabCount, 1)
    XCTAssertEqual(surface.controller.allPaneIds.count, 1)
  }

  func testRecordsSplitAndValidationFailureCallbacks() async throws {
    let harness = BonsplitSurfaceHarness()
    let recorder = RecordingPaneLayoutLifecycleRecorder()
    let surface = harness.makeSurface(layoutLifecycleRecorder: recorder)
    harness.applyResult = .rejected("invalid_layout")

    surface.splitRight(from: surface.controller.focusedPaneId!)
    try await Task.sleep(for: .milliseconds(200))

    XCTAssertEqual(
      recorder.events,
      [
        "split_right:slot-1:slot-2:pane-2:split",
        "reconcile:slot-2:2",
        "validation_failed:slot-2:2:invalid_layout",
      ])
  }

  func testRejectedSplitRollsBackSurfaceToAcceptedLayout() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    harness.applyResult = .rejected("invalid_layout")

    surface.splitRight(from: surface.controller.focusedPaneId!)

    XCTAssertEqual(surface.ibudoPaneCount, 1)
    XCTAssertEqual(surface.mappedTabCount, 1)
    XCTAssertEqual(surface.controller.allPaneIds.count, 1)
    XCTAssertEqual(surface.controller.allTabIds.count, 1)

    harness.applyResult = .applied("tab-1")
    surface.reconcile()

    XCTAssertEqual(harness.appliedSnapshots.last?.slotRecords.map(\.id), ["slot-1"])
    XCTAssertEqual(harness.appliedSnapshots.last?.slotRecords.flatMap(\.contentIDs), ["pane-1"])
    XCTAssertEqual(harness.appliedSnapshots.last?.root.leafSlotID, "slot-1")
  }

  func testTabNotFoundSplitRollsBackSurfaceToAcceptedLayout() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    harness.applyResult = .tabNotFound("tab-missing")

    surface.splitRight(from: surface.controller.focusedPaneId!)

    XCTAssertEqual(surface.ibudoPaneCount, 1)
    XCTAssertEqual(surface.mappedTabCount, 1)
    XCTAssertEqual(surface.controller.allPaneIds.count, 1)
    XCTAssertEqual(surface.controller.allTabIds.count, 1)
    XCTAssertEqual(harness.focusedPaneContentIDs, [])
  }

  func testStaleFocusCallbackRecordsIgnoredFocusFailure() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    surface.splitTabBar(surface.controller, didFocusPane: PaneID())

    XCTAssertEqual(harness.ignoredFocusCallbacks.map(\.diagnosticSlotID), [nil])
    XCTAssertEqual(harness.focusedPaneContentIDs, [])
  }

  func testSnapshotConversionKeepsDuplicatePaneTitlesMappedToDistinctContent() {
    let harness = BonsplitSurfaceHarness()
    harness.reservedTitleOverride = "Terminal"
    let surface = harness.makeSurface(initialTitleOverride: "Terminal")

    surface.splitRight(from: surface.controller.focusedPaneId!)

    XCTAssertEqual(
      surface.controller.allTabIds.compactMap(surface.placeholderItem(for:)).map(\.title),
      [
        "Terminal",
        "Terminal",
      ])
    XCTAssertEqual(harness.appliedSnapshots.last?.slotRecords.map(\.id), ["slot-1", "slot-2"])
    XCTAssertEqual(
      harness.appliedSnapshots.last?.slotRecords.map(\.contentIDs),
      [
        ["pane-1"],
        ["pane-2"],
      ])
  }

  func testRapidProgrammaticSplitsDoNotSuppressLaterGeometryReconcile() async throws {
    let harness = BonsplitSurfaceHarness()
    let recorder = RecordingPaneLayoutLifecycleRecorder()
    let surface = harness.makeSurface(layoutLifecycleRecorder: recorder)

    surface.splitRight(from: surface.controller.focusedPaneId!)
    surface.splitDown(from: surface.controller.focusedPaneId!)
    try await Task.sleep(for: .milliseconds(350))

    let eventCountAfterProgrammaticSplits = recorder.events.count
    surface.splitTabBar(surface.controller, didChangeGeometry: surface.controller.layoutSnapshot())

    XCTAssertEqual(recorder.events.count, eventCountAfterProgrammaticSplits + 1)
    XCTAssertEqual(recorder.events.last, "reconcile:slot-3:3")
  }
}

@MainActor
private final class BonsplitSurfaceHarness {
  private var nextPaneIndex = 2
  private(set) var appliedSnapshots: [WorkspaceTabLayoutState] = []
  private(set) var focusedPaneContentIDs: [PaneContentID] = []
  private(set) var closedPaneContentIDs: [PaneContentID] = []
  private(set) var ignoredFocusCallbacks: [(paneID: PaneContentID?, diagnosticSlotID: PaneSlotID?)] = []
  var applyResult: ApplyBonsplitLayoutSnapshotResult
  var closeResult: PaneContentCloseResult?
  var reservedTitleOverride: String?

  init(applyResult: ApplyBonsplitLayoutSnapshotResult = .applied("tab-1")) {
    self.applyResult = applyResult
  }

  func makeSurface(
    initialTitleOverride: String? = nil,
    layoutLifecycleRecorder: PaneLayoutLifecycleRecording? = nil
  ) -> BonsplitWorkspaceTabSurface {
    BonsplitWorkspaceTabSurface(
      workspaceTabID: "tab-1",
      layoutState: WorkspaceTabLayoutState.initial(
        slotID: "slot-1",
        paneContentID: "pane-1",
        now: Date(timeIntervalSince1970: 1)
      ),
      paneContents: [
        PaneContentRecord(
          id: "pane-1",
          displayIndex: 1,
          kind: .terminal,
          titleOverride: initialTitleOverride,
          fallbackTitle: "Terminal 1"
        )
      ],
      reservePane: reservePane,
      applySnapshot: { [weak self] snapshot, _ in
        self?.appliedSnapshots.append(snapshot)
        return self?.applyResult ?? .applied("tab-1")
      },
      focusPaneContent: { [weak self] paneID in
        self?.focusedPaneContentIDs.append(paneID)
        return .focused(paneID)
      },
      closePaneContent: { [weak self] paneID in
        self?.closedPaneContentIDs.append(paneID)
        return self?.closeResult ?? .closed(closedPaneContentID: paneID, focusedPaneContentID: nil)
      },
      recordIgnoredFocusCallback: { [weak self] paneID, selectedSlotID in
        self?.ignoredFocusCallbacks.append((paneID: paneID, diagnosticSlotID: selectedSlotID))
      },
      layoutLifecycleRecorder: layoutLifecycleRecorder
    )
  }

  private func reservePane() -> ReservedPanePlaceholder {
    defer { nextPaneIndex += 1 }
    return ReservedPanePlaceholder(
      slotID: PaneSlotID("slot-\(nextPaneIndex)"),
      paneContent: PaneContentRecord(
        id: PaneContentID("pane-\(nextPaneIndex)"),
        displayIndex: nextPaneIndex,
        kind: .terminal,
        titleOverride: reservedTitleOverride,
        fallbackTitle: "Terminal \(nextPaneIndex)"
      )
    )
  }
}

private final class RecordingPaneLayoutLifecycleRecorder: PaneLayoutLifecycleRecording {
  private(set) var events: [String] = []

  func recordSplitRight(
    tabID: WorkspaceTabID,
    sourceSlotID: PaneSlotID?,
    createdSlotID: PaneSlotID,
    createdPaneContentID: PaneContentID,
    splitID: String?
  ) {
    events.append(
      "split_right:\(sourceSlotID?.rawValue ?? "nil"):\(createdSlotID.rawValue):\(createdPaneContentID.rawValue):\(splitID == nil ? "nil" : "split")"
    )
  }

  func recordSplitDown(
    tabID: WorkspaceTabID,
    sourceSlotID: PaneSlotID?,
    createdSlotID: PaneSlotID,
    createdPaneContentID: PaneContentID,
    splitID: String?
  ) {
    events.append(
      "split_down:\(sourceSlotID?.rawValue ?? "nil"):\(createdSlotID.rawValue):\(createdPaneContentID.rawValue):\(splitID == nil ? "nil" : "split")"
    )
  }

  func recordReconcile(tabID: WorkspaceTabID, selectedSlotID: PaneSlotID?, slotCount: Int) {
    events.append("reconcile:\(selectedSlotID?.rawValue ?? "nil"):\(slotCount)")
  }

  func recordValidationFailed(
    tabID: WorkspaceTabID,
    selectedSlotID: PaneSlotID?,
    slotCount: Int,
    reason: String
  ) {
    events.append("validation_failed:\(selectedSlotID?.rawValue ?? "nil"):\(slotCount):\(reason)")
  }
}
