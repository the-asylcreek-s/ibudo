import Bonsplit
import CoreGraphics
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class AppShellBonsplitLayoutAdapterTests: XCTestCase {
  func testRemotePreviewTabKeepsSourceOnTitleUpdateAndLocalReplacementClearsIt() throws {
    let surface = BonsplitSurfaceHarness().makeSurface()
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)
    var content = PaneContentRecord(
      id: "pane-1", displayIndex: 1, kind: .filePreview,
      filePreviewContext: .init(
        location: .remote(
          try RemoteFileLocation(
            sourcePaneContentID: "ssh", launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "book"),
            rootPath: "/documents", path: "/documents/invoice.pdf"))),
      fallbackTitle: "invoice.pdf")
    surface.updatePaneContent(content)
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.title, "invoice.pdf")
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.leadingBadge, "book")
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.icon, "doc.text")
    surface.updatePaneContentTitle(paneContentID: "pane-1", titleOverride: "Receipt")
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.title, "Receipt")
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.leadingBadge, "book")
    content.filePreviewContext = .init(
      location: try LocalFileLocation(path: "/documents/invoice.pdf"))
    surface.updatePaneContent(content)
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.title, "invoice.pdf")
    XCTAssertNil(surface.controller.tabs(inPane: paneID).first?.leadingBadge)
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.icon, "doc.text")
  }

  func testChangesTabKeepsCapturedSSHBadgeSeparateFromCustomTitleAndClearsOnLocalReplacement() throws {
    let identity = try SSHPaneLaunchIdentity(profile: SSHProfile(
      displayName: "Captured server", address: "offline.example", createdAt: .distantPast, updatedAt: .distantPast))
    var requestedProfile: UUID?
    let surface = BonsplitSurfaceHarness().makeSurface(sshProfileDisplayName: { requestedProfile = $0; return "mini" })
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)
    let context = ChangesPaneContext(repoRoot: "/srv/project", repositoryID: GitRepositoryID(
      root: "/srv/project", endpoint: .ssh(identity)), sourceWorkspaceID: "workspace",
      sourceWorkspaceTabID: "tab", sourcePaneContentID: "closed-ssh")
    var content = PaneContentRecord(id: "pane-1", displayIndex: 1, kind: .changes,
      changesContext: context, fallbackTitle: "Changes")
    surface.updatePaneContent(content)
    var tab = try XCTUnwrap(surface.controller.tabs(inPane: paneID).first)
    XCTAssertEqual(tab.title, "project")
    XCTAssertEqual(tab.icon, "plus.forwardslash.minus")
    XCTAssertEqual(tab.leadingBadge, "mini")
    XCTAssertEqual(tab.tooltip, "mini\n/srv/project")
    if case .profile(let profileID, _, _) = identity { XCTAssertEqual(requestedProfile, profileID) }
    XCTAssertEqual(BonsplitWorkspaceTabSurface.changesConnectionLabel(for: context), "Captured server")
    surface.updatePaneContentTitle(paneContentID: "pane-1", titleOverride: "My review")
    tab = try XCTUnwrap(surface.controller.tabs(inPane: paneID).first)
    XCTAssertEqual(tab.title, "My review")
    XCTAssertTrue(tab.hasCustomTitle)
    XCTAssertEqual(tab.leadingBadge, "mini")
    content.changesContext = ChangesPaneContext(repoRoot: "/local/project", sourceWorkspaceID: "workspace",
      sourceWorkspaceTabID: "tab", sourcePaneContentID: "local")
    surface.updatePaneContent(content)
    tab = try XCTUnwrap(surface.controller.tabs(inPane: paneID).first)
    XCTAssertNil(tab.leadingBadge)
    XCTAssertEqual(tab.tooltip, "/local/project")
    XCTAssertEqual(tab.icon, "plus.forwardslash.minus")
  }

  func testBonsplitBadgeMetadataIsOptionalAndCanBeCleared() throws {
    let controller = BonsplitSurfaceHarness().makeSurface().controller
    let tabID = try XCTUnwrap(controller.createTab(title: "project", icon: "plus.forwardslash.minus",
      leadingBadge: "mini", tooltip: "mini\n/srv/project"))
    let paneID = try XCTUnwrap(controller.focusedPaneId)
    XCTAssertEqual(controller.tabs(inPane: paneID).first(where: { $0.id == tabID })?.leadingBadge, "mini")
    controller.updateTab(tabID, leadingBadge: .some(nil), tooltip: .some(nil))
    XCTAssertNil(controller.tabs(inPane: paneID).first(where: { $0.id == tabID })?.leadingBadge)
    let plain = try XCTUnwrap(controller.createTab(title: "Terminal"))
    XCTAssertNil(controller.tabs(inPane: paneID).first(where: { $0.id == plain })?.leadingBadge)
    XCTAssertNil(controller.tabs(inPane: paneID).first(where: { $0.id == plain })?.tooltip)
  }

  func testCommitTooltipShowsHashConnectionAndPathWithoutRepeatingFolderName() throws {
    let surface = BonsplitSurfaceHarness().makeSurface(sshProfileDisplayName: { _ in "mini" })
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let remote = GitRepositoryID(root: "/srv/project",
      endpoint: .ssh(try SSHPaneLaunchIdentity.testProfile(address: "mini")))
    for repository in [GitRepositoryID(root: "/local/project"), remote] {
      let context = ChangesPaneContext(repoRoot: repository.root, repositoryID: repository,
        sourceWorkspaceID: "workspace", sourceWorkspaceTabID: "tab", sourcePaneContentID: "source",
        capturedSource: .commit(objectID: objectID))
      surface.updatePaneContent(PaneContentRecord(id: "pane-1", displayIndex: 1, kind: .changes,
        changesContext: context, fallbackTitle: "Changes"))
      let tab = try XCTUnwrap(surface.controller.tabs(inPane: paneID).first)
      XCTAssertEqual(tab.title, "aaaaaaa · project")
      XCTAssertEqual(tab.tooltip, repository == remote ? "aaaaaaa\nmini\n/srv/project" : "aaaaaaa\n/local/project")
    }
  }

  func testSSHTabBadgeUsesConnectionNameAndRefreshesIndependentlyOfTitle() throws {
    let surface = BonsplitSurfaceHarness().makeSurface()
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)
    var content = PaneContentRecord(
      id: "pane-1", displayIndex: 1, kind: .sshTerminal,
      sshTerminalContext: .init(
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "192.0.2.10"),
        resolvedDisplayLabel: "My server"),
      fallbackTitle: "shell")
    surface.updatePaneContent(content)
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.title, "shell")
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.leadingBadge, "My server")
    content.sshTerminalContext?.resolvedDisplayLabel = "Renamed server"
    surface.updatePaneContent(content)
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.leadingBadge, "Renamed server")
  }

  func testRemoteBadgesResolveCurrentProfileNameBeforePaneLabelsRefresh() throws {
    var name = "My server"
    let surface = BonsplitSurfaceHarness().makeSurface(sshProfileDisplayName: { _ in name })
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)
    let identity = try SSHPaneLaunchIdentity.testProfile(address: "192.0.2.10")
    let contents = [
      PaneContentRecord(id: "pane-1", displayIndex: 1, kind: .sshTerminal,
        sshTerminalContext: .init(launchIdentity: identity), fallbackTitle: "shell"),
      PaneContentRecord(id: "pane-1", displayIndex: 1, kind: .filePreview,
        filePreviewContext: .init(location: .remote(try RemoteFileLocation(
          sourcePaneContentID: "ssh", launchIdentity: identity, rootPath: "/docs", path: "/docs/file"))),
        fallbackTitle: "file"),
      PaneContentRecord(id: "pane-1", displayIndex: 1, kind: .changes,
        changesContext: .init(repoRoot: "/docs", repositoryID: .init(root: "/docs", endpoint: .ssh(identity)),
          sourceWorkspaceID: "workspace", sourceWorkspaceTabID: "tab", sourcePaneContentID: "ssh"),
        fallbackTitle: "Changes"),
    ]
    for currentName in ["My server", "Renamed server"] {
      name = currentName
      for content in contents {
        surface.updatePaneContent(content)
        let tab = try XCTUnwrap(surface.controller.tabs(inPane: paneID).first)
        XCTAssertEqual(tab.leadingBadge, currentName)
        XCTAssertTrue(tab.tooltip?.hasPrefix(currentName) == true)
      }
    }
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
    let recorder = ActionDispatchRecorder()
    let harness = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch)
    let surface = harness.makeSurface()

    let firstPane = surface.controller.focusedPaneId!
    surface.splitRight(from: firstPane)
    let focusedCountBefore = harness.focusedPaneContentIDs.count
    let requestCountBefore = recorder.requests.count
    surface.controller.focusPane(firstPane)

    XCTAssertEqual(recorder.requests.count, requestCountBefore + 1)
    let request = recorder.requests[requestCountBefore]
    XCTAssertEqual(request.id, "pane.focus")
    XCTAssertEqual(request.payload["workspace_tab_id"], .string("tab-1"))
    XCTAssertEqual(request.payload["pane_id"], .string("pane-1"))
    XCTAssertEqual(harness.focusedPaneContentIDs.count, focusedCountBefore)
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

  func testRecordsSplitAndValidationFailureCallbacks() {
    let harness = BonsplitSurfaceHarness()
    let recorder = RecordingPaneLayoutLifecycleRecorder()
    let surface = harness.makeSurface(layoutLifecycleRecorder: recorder)
    let now = Date(timeIntervalSince1970: 1)
    surface.programmaticSplitSuppressionNow = { now }
    harness.applyResult = .rejected("invalid_layout")

    surface.splitRight(from: surface.controller.focusedPaneId!)
    surface.splitTabBar(surface.controller, didChangeGeometry: surface.controller.layoutSnapshot())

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

  func testRapidProgrammaticSplitsDoNotSuppressLaterGeometryReconcile() {
    let harness = BonsplitSurfaceHarness()
    let recorder = RecordingPaneLayoutLifecycleRecorder()
    let surface = harness.makeSurface(layoutLifecycleRecorder: recorder)
    var now = Date(timeIntervalSince1970: 1)
    surface.programmaticSplitSuppressionNow = { now }

    surface.splitRight(from: surface.controller.focusedPaneId!)
    surface.splitDown(from: surface.controller.focusedPaneId!)

    let eventCountAfterProgrammaticSplits = recorder.events.count
    surface.splitTabBar(surface.controller, didChangeGeometry: surface.controller.layoutSnapshot())
    XCTAssertEqual(recorder.events.count, eventCountAfterProgrammaticSplits)

    now.addTimeInterval(0.25)
    surface.splitTabBar(surface.controller, didChangeGeometry: surface.controller.layoutSnapshot())

    XCTAssertEqual(recorder.events.count, eventCountAfterProgrammaticSplits + 1)
    XCTAssertEqual(recorder.events.last, "reconcile:slot-3:3")
  }

  func testSplitRightOperationCreatesAndFocusesNewPane() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    let result = surface.performSplitRight(targetPaneContentID: "pane-1")

    XCTAssertEqual(result, .succeeded)
    XCTAssertEqual(surface.ibudoPaneCount, 2)
    XCTAssertEqual(surface.mappedTabCount, 2)
    XCTAssertEqual(harness.focusedPaneContentIDs.last, "pane-2")
  }

  func testFocusInSlotSelectsSecondVisibleTab() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    _ = try XCTUnwrap(harness.appendPaneContent(to: surface, slotID: "slot-1"))

    let result = surface.performFocusInSlot(index: 2, from: "pane-1")

    XCTAssertEqual(result, .succeeded)
    XCTAssertEqual(harness.focusedPaneContentIDs.last, "pane-2")
  }

  func testFocusInSlotFollowsVisibleOrderAfterSameSlotReorder() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    _ = try XCTUnwrap(harness.appendPaneContent(to: surface, slotID: "slot-1"))
    _ = try XCTUnwrap(harness.appendPaneContent(to: surface, slotID: "slot-1"))
    let paneID = try XCTUnwrap(surface.paneID(for: "pane-1"))
    let thirdTabID = try XCTUnwrap(surface.tabID(for: "pane-3"))

    XCTAssertTrue(surface.controller.reorderTab(thirdTabID, toIndex: 0))
    let result = surface.performFocusInSlot(index: 1, from: "pane-1")

    XCTAssertEqual(result, .succeeded)
    XCTAssertEqual(harness.focusedPaneContentIDs.last, "pane-3")
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.id, thirdTabID)
  }

  func testFocusInSlotNineWithFewerThanNineTabsIsUnavailableWithoutMutation() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    _ = try XCTUnwrap(harness.appendPaneContent(to: surface, slotID: "slot-1"))
    let before = BonsplitSurfaceSnapshot(surface)
    let focusedCountBefore = harness.focusedPaneContentIDs.count

    let result = surface.performFocusInSlot(index: 9, from: "pane-1")

    XCTAssertEqual(result, .unavailable("pane_slot_index_not_found"))
    XCTAssertEqual(BonsplitSurfaceSnapshot(surface), before)
    XCTAssertEqual(harness.focusedPaneContentIDs.count, focusedCountBefore)
  }

  func testFocusInSlotNineSelectsNinthPaneContent() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    for _ in 2...9 {
      _ = try XCTUnwrap(harness.appendPaneContent(to: surface, slotID: "slot-1"))
    }

    let result = surface.performFocusInSlot(index: 9, from: "pane-1")

    XCTAssertEqual(result, .succeeded)
    XCTAssertEqual(harness.focusedPaneContentIDs.last, "pane-9")
  }

  func testFocusInSlotMissingTabMapEntryIsUnavailableWithoutMutation() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    _ = try XCTUnwrap(harness.appendPaneContent(to: surface, slotID: "slot-1"))
    let secondTabID = try XCTUnwrap(surface.tabID(for: "pane-2"))
    surface.tabIDMap[secondTabID] = nil
    let before = BonsplitSurfaceSnapshot(surface)
    let focusedCountBefore = harness.focusedPaneContentIDs.count

    let result = surface.performFocusInSlot(index: 2, from: "pane-1")

    XCTAssertEqual(result, .unavailable("pane_tab_not_found"))
    XCTAssertEqual(BonsplitSurfaceSnapshot(surface), before)
    XCTAssertEqual(harness.focusedPaneContentIDs.count, focusedCountBefore)
  }

  func testCloseRemovesMappingsAndControllerTabForNonLastPaneAndRejectsLastPane() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    _ = surface.performSplitRight(targetPaneContentID: "pane-1")

    let closeResult = surface.performClose(paneContentID: "pane-2")
    XCTAssertEqual(closeResult, .succeeded)
    XCTAssertEqual(surface.ibudoPaneCount, 1)
    XCTAssertEqual(surface.mappedTabCount, 1)
    XCTAssertEqual(surface.controller.allTabIds.count, 1)
    XCTAssertEqual(harness.closedPaneContentIDs, ["pane-2"])

    harness.closeResult = .lastPaneRejected
    let lastCloseResult = surface.performClose(paneContentID: "pane-1")
    XCTAssertEqual(lastCloseResult, .unavailable("last_pane_rejected"))
    XCTAssertEqual(surface.ibudoPaneCount, 1)
    XCTAssertEqual(surface.mappedTabCount, 1)
    XCTAssertEqual(surface.controller.allTabIds.count, 1)
    XCTAssertEqual(harness.closedPaneContentIDs, ["pane-2"])
  }

  func testMoveToSlotPreservesPaneContentIDAndRemovesCollapsedSourceSlotMapping() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    let result = surface.performMoveToSlot(
      paneContentID: "pane-1",
      targetSlotID: "slot-2",
      targetIndex: nil
    )

    XCTAssertEqual(result, .succeeded)
    XCTAssertEqual(
      Set(
        surface.controller.allTabIds.compactMap { surface.placeholderItem(for: $0)?.id }.map(
          \.rawValue)),
      Set(["pane-1", "pane-2"]))
    XCTAssertEqual(surface.ibudoPaneCount, 1)
    XCTAssertEqual(surface.mappedTabCount, 2)
    XCTAssertEqual(surface.controller.allPaneIds.count, 1)
    XCTAssertFalse(surface.paneIDMap.values.contains("slot-1"))
    XCTAssertEqual(Set(surface.paneIDMap.values), Set([PaneSlotID("slot-2")]))
  }

  func testSplitWithPaneMovingOnlyTabRemovesCollapsedSourceSlotMapping() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    let result = surface.performSplitWithPane(
      paneContentID: "pane-1",
      targetSlotID: "slot-2",
      edge: .right
    )

    XCTAssertEqual(result, .succeeded)
    XCTAssertEqual(
      Set(
        surface.controller.allTabIds.compactMap { surface.placeholderItem(for: $0)?.id }.map(
          \.rawValue)),
      Set(["pane-1", "pane-2"]))
    XCTAssertEqual(surface.ibudoPaneCount, 2)
    XCTAssertEqual(surface.mappedTabCount, 2)
    XCTAssertEqual(surface.controller.allPaneIds.count, 2)
    XCTAssertFalse(surface.paneIDMap.values.contains("slot-1"))
    XCTAssertEqual(
      Set(surface.paneIDMap.values), Set([PaneSlotID("slot-2"), PaneSlotID("slot-3")]))
  }

  func testRejectedMoveToSlotRestoresSourcePaneWhenMoveCollapsesIt() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    let before = BonsplitSurfaceSnapshot(surface)

    harness.applyResult = .rejected("invalid_layout")
    let result = surface.performMoveToSlot(
      paneContentID: "pane-1",
      targetSlotID: "slot-2",
      targetIndex: nil
    )

    XCTAssertEqual(result, .rejected("pane_operation_rejected"))
    XCTAssertEqual(surface.ibudoPaneCount, 2)
    XCTAssertEqual(surface.mappedTabCount, 2)
    XCTAssertEqual(surface.controller.allPaneIds.count, 2)
    XCTAssertEqual(surface.controller.allTabIds.count, 2)
    XCTAssertEqual(BonsplitSurfaceSnapshot(surface), before)

    harness.applyResult = .applied("tab-1")
    XCTAssertEqual(surface.reconcile(), .applied("tab-1"))
    XCTAssertEqual(harness.appliedSnapshots.last?.slotRecords.map(\.id), ["slot-1", "slot-2"])
    XCTAssertEqual(
      harness.appliedSnapshots.last?.slotRecords.map(\.contentIDs),
      [[PaneContentID("pane-1")], [PaneContentID("pane-2")]]
    )
  }

  func testPostOptimisticRejectedMoveToSlotRestoresAcceptedLayoutState() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    let appendedPaneContentID = try XCTUnwrap(
      harness.appendPaneContent(to: surface, slotID: "slot-1"))
    XCTAssertEqual(appendedPaneContentID, "pane-2")
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    let before = BonsplitSurfaceSnapshot(surface)
    let acceptedLayoutState = try XCTUnwrap(harness.persistedLayoutState)
    let sourcePaneID = try XCTUnwrap(surface.paneID(for: "pane-1"))
    XCTAssertEqual(surface.controller.tabs(inPane: sourcePaneID).count, 2)

    harness.applyResults = [
      .applied("tab-1"),
      .rejected("invalid_layout"),
      .applied("tab-1"),
    ]
    let result = surface.performMoveToSlot(
      paneContentID: "pane-1",
      targetSlotID: "slot-3",
      targetIndex: nil
    )

    XCTAssertEqual(result, .rejected("pane_operation_rejected"))
    XCTAssertEqual(BonsplitSurfaceSnapshot(surface), before)
    XCTAssertEqual(harness.persistedLayoutState?.root, acceptedLayoutState.root)
    XCTAssertEqual(harness.persistedLayoutState?.selectedSlotID, acceptedLayoutState.selectedSlotID)
    XCTAssertEqual(
      harness.persistedLayoutState?.slotRecords.map(\.id),
      acceptedLayoutState.slotRecords.map(\.id)
    )
    XCTAssertEqual(
      harness.persistedLayoutState?.slotRecords.map(\.contentIDs),
      acceptedLayoutState.slotRecords.map(\.contentIDs)
    )
    XCTAssertEqual(
      harness.persistedLayoutState?.slotRecords.map(\.selectedContentID),
      acceptedLayoutState.slotRecords.map(\.selectedContentID)
    )
  }

  func testRejectedSplitWithPaneLeavesMappedTabCountUnchanged() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    let beforeTabCount = surface.mappedTabCount

    harness.applyResult = .rejected("invalid_layout")
    let result = surface.performSplitWithPane(
      paneContentID: "pane-2",
      targetSlotID: "slot-1",
      edge: .right
    )

    XCTAssertEqual(result, .rejected("pane_operation_rejected"))
    XCTAssertEqual(surface.mappedTabCount, beforeTabCount)
    XCTAssertEqual(surface.controller.allPaneIds.count, 2)
    XCTAssertEqual(surface.controller.allTabIds.count, 2)

    harness.applyResult = .applied("tab-1")
    XCTAssertEqual(surface.reconcile(), .applied("tab-1"))
    XCTAssertEqual(harness.appliedSnapshots.last?.slotRecords.map(\.id), ["slot-1", "slot-2"])
    XCTAssertEqual(
      Set(harness.appliedSnapshots.last?.slotRecords.flatMap(\.contentIDs) ?? []),
      Set([PaneContentID("pane-1"), PaneContentID("pane-2")])
    )
  }

  func testRejectedSplitWithPaneRestoresStackedSourceSlot() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    _ = surface.performMoveToSlot(
      paneContentID: "pane-2",
      targetSlotID: "slot-1",
      targetIndex: nil
    )
    XCTAssertEqual(surface.controller.allPaneIds.count, 1)
    XCTAssertEqual(surface.controller.allTabIds.count, 2)

    harness.applyResult = .rejected("invalid_layout")
    let result = surface.performSplitWithPane(
      paneContentID: "pane-2",
      targetSlotID: "slot-1",
      edge: .right
    )

    XCTAssertEqual(result, .rejected("pane_operation_rejected"))

    harness.applyResult = .applied("tab-1")
    XCTAssertEqual(surface.reconcile(), .applied("tab-1"))
    XCTAssertEqual(harness.appliedSnapshots.last?.slotRecords.map(\.id), ["slot-1"])
    XCTAssertEqual(
      Set(harness.appliedSnapshots.last?.slotRecords.first?.contentIDs ?? []),
      Set([PaneContentID("pane-1"), PaneContentID("pane-2")])
    )
    XCTAssertEqual(surface.controller.allTabIds.count, 2)
  }

  func testToggleMaximizeReturnsUnavailableForSinglePaneAndSucceedsAfterSplit() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    let singleResult = surface.performToggleMaximize(paneContentID: "pane-1")
    XCTAssertEqual(singleResult, .unavailable("single_pane_zoom_unavailable"))

    _ = surface.performSplitRight(targetPaneContentID: "pane-1")

    let splitResult = surface.performToggleMaximize(paneContentID: "pane-1")
    XCTAssertEqual(splitResult, .succeeded)
    XCTAssertTrue(surface.controller.isSplitZoomed)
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
      let splitLabel = splitID == nil ? "nil" : "split"
      events.append(
        "split_right:\(sourceSlotID?.rawValue ?? "nil")"
          + ":\(createdSlotID.rawValue)"
          + ":\(createdPaneContentID.rawValue)"
          + ":\(splitLabel)"
      )
    }

    func recordSplitDown(
      tabID: WorkspaceTabID,
      sourceSlotID: PaneSlotID?,
      createdSlotID: PaneSlotID,
      createdPaneContentID: PaneContentID,
      splitID: String?
    ) {
      let splitLabel = splitID == nil ? "nil" : "split"
      events.append(
        "split_down:\(sourceSlotID?.rawValue ?? "nil")"
          + ":\(createdSlotID.rawValue)"
          + ":\(createdPaneContentID.rawValue)"
          + ":\(splitLabel)"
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

}
