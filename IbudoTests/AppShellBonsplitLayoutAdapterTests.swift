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
    content.titleOverride = "Receipt"
    surface.updatePaneContent(content)
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.title, "Receipt")
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.leadingBadge, "book")
    content.titleOverride = nil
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
    let context = DiffPaneContext(repoRoot: "/srv/project", repositoryID: GitRepositoryID(
      root: "/srv/project", endpoint: .ssh(identity)), sourceWorkspaceID: "workspace",
      sourceWorkspaceTabID: "tab", sourcePaneContentID: "closed-ssh")
    var content = PaneContentRecord(id: "pane-1", displayIndex: 1, kind: .diff,
      diffContext: context, fallbackTitle: "Changes")
    surface.updatePaneContent(content)
    var tab = try XCTUnwrap(surface.controller.tabs(inPane: paneID).first)
    XCTAssertEqual(tab.title, "project")
    XCTAssertEqual(tab.icon, "plus.forwardslash.minus")
    XCTAssertEqual(tab.leadingBadge, "mini")
    XCTAssertEqual(tab.tooltip, "mini\n/srv/project")
    if case .profile(let profileID, _, _) = identity { XCTAssertEqual(requestedProfile, profileID) }
    XCTAssertEqual(BonsplitWorkspaceTabSurface.diffConnectionLabel(for: context), "Captured server")
    content.titleOverride = "My review"
    surface.updatePaneContent(content)
    tab = try XCTUnwrap(surface.controller.tabs(inPane: paneID).first)
    XCTAssertEqual(tab.title, "My review")
    XCTAssertTrue(tab.hasCustomTitle)
    XCTAssertEqual(tab.leadingBadge, "mini")
    content.titleOverride = nil
    content.diffContext = DiffPaneContext(repoRoot: "/local/project", sourceWorkspaceID: "workspace",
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
      let context = DiffPaneContext(repoRoot: repository.root, repositoryID: repository,
        sourceWorkspaceID: "workspace", sourceWorkspaceTabID: "tab", sourcePaneContentID: "source",
        capturedSource: .commit(objectID: objectID))
      surface.updatePaneContent(PaneContentRecord(id: "pane-1", displayIndex: 1, kind: .diff,
        diffContext: context, fallbackTitle: "Changes"))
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
      PaneContentRecord(id: "pane-1", displayIndex: 1, kind: .diff,
        diffContext: .init(repoRoot: "/docs", repositoryID: .init(root: "/docs", endpoint: .ssh(identity)),
          sourceWorkspaceID: "workspace", sourceWorkspaceTabID: "tab", sourcePaneContentID: "ssh"),
        fallbackTitle: "Changes"),
      PaneContentRecord(id: "pane-1", displayIndex: 1, kind: .browser,
        browserContext: .init(currentURL: URL(string: "http://localhost:3000/"), sshPaneID: "ssh",
          sshLaunchIdentity: identity),
        fallbackTitle: "Browser"),
    ]
    for currentName in ["My server", "Renamed server"] {
      name = currentName
      for content in contents {
        surface.updatePaneContent(content)
        let tab = try XCTUnwrap(surface.controller.tabs(inPane: paneID).first)
        XCTAssertEqual(tab.leadingBadge, currentName)
        XCTAssertTrue(tab.tooltip?.contains(currentName) == true)
      }
    }
  }

  func testABrowserTabNamesItsSSHHostOnAnyPage() throws {
    let surface = BonsplitSurfaceHarness().makeSurface(sshProfileDisplayName: { _ in "gate" })
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)
    let identity = try SSHPaneLaunchIdentity.testProfile(address: "192.0.2.10")
    let tab = { (url: String?, host: SSHPaneLaunchIdentity?) in
      surface.updatePaneContent(
        PaneContentRecord(
          id: "pane-1", displayIndex: 1, kind: .browser,
          browserContext: .init(
            currentURL: url.flatMap(URL.init(string:)), sshPaneID: host == nil ? nil : "ssh", sshLaunchIdentity: host),
          fallbackTitle: "Browser"))
      return surface.controller.tabs(inPane: paneID).first
    }
    for url in ["http://localhost:3000/", "https://example.com/", nil] {
      XCTAssertEqual(tab(url, identity)?.leadingBadge, "gate")
      XCTAssertTrue(tab(url, identity)?.tooltip?.hasSuffix("localhost in this pane opens on gate") == true)
    }
    XCTAssertNil(tab("http://localhost:3000/", nil)?.leadingBadge)
    XCTAssertFalse(tab("http://localhost:3000/", nil)?.tooltip?.contains("opens on") == true)
  }

  func testABrowserTabShowsTheConnectionOfTheSSHPaneItsPageComesThrough() throws {
    let surface = BonsplitSurfaceHarness().makeSurface()
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)
    surface.updatePaneContent(
      PaneContentRecord(
        id: "pane-1", displayIndex: 1, kind: .browser,
        browserContext: .init(
          currentURL: URL(string: "http://localhost:3000/"), sshPaneID: "ssh",
          sshLaunchIdentity: try .testProfile(address: "192.0.2.10")),
        fallbackTitle: "Browser"))
    for (attention, tone) in [
      (SSHConnectionAttention.connecting, TabStatusTone.warning), (.lost, .error), (nil, nil),
    ] as [(SSHConnectionAttention?, TabStatusTone?)] {
      surface.refreshSSHAttention { id in
        XCTAssertEqual(id, "ssh")
        return attention
      }
      XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.leadingBadgeTone, tone)
    }
    surface.updatePaneContent(
      PaneContentRecord(
        id: "pane-1", displayIndex: 1, kind: .filePreview,
        filePreviewContext: .init(
          location: .remote(
            try RemoteFileLocation(
              sourcePaneContentID: "ssh", launchIdentity: .testProfile(address: "192.0.2.10"),
              rootPath: "/repo", path: "/repo/notes.txt"))),
        fallbackTitle: "notes.txt"))
    surface.refreshSSHAttention { id in
      XCTAssertEqual(id, "ssh")
      return .lost
    }
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.leadingBadgeTone, .error)
    // A pane that is gone is a lost connection.
    XCTAssertEqual(WorkspaceStore().sshAttention(of: "ssh"), .lost)
  }

  func testNoPlaceholderExistsForUnmappedWelcomeTabs() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    XCTAssertEqual(surface.controller.allTabIds.count, 1)
    XCTAssertNil(surface.placeholderItem(for: TabID()))
  }

  func testNestedDividerResizeClampsAndPreservesIbudoIDs() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    surface.controller.setContainerFrame(CGRect(x: 0, y: 0, width: 900, height: 600))

    harness.installNestedSplit(on: surface)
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

  func testFocusReconcileSetsSelectedSlotToFocusedBonsplitPane() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    harness.installSplit(on: surface)
    let firstPane = try XCTUnwrap(surface.paneID(for: "pane-1"))
    surface.controller.focusPane(firstPane)
    surface.reconcile()

    XCTAssertEqual(harness.appliedSnapshots.last?.selectedSlotID, "slot-1")
  }

  func testBonsplitFocusCallbackFocusesSelectedPaneContent() throws {
    let recorder = ActionDispatchRecorder()
    let harness = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch)
    let surface = harness.makeSurface()

    harness.installSplit(on: surface)
    let firstPane = try XCTUnwrap(surface.paneID(for: "pane-1"))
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

  func testBonsplitPaneCloseRequestsTheCloseActionAndChangesNothingLocally() throws {
    let recorder = ActionDispatchRecorder()
    let harness = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch)
    let surface = harness.makeSurface()

    harness.installSplit(on: surface)
    let closingPane = try XCTUnwrap(surface.paneID(for: "pane-2"))

    XCTAssertFalse(surface.controller.closePane(closingPane))

    XCTAssertEqual(recorder.requests.map(\.id), ["pane.close"])
    XCTAssertEqual(recorder.requests.first?.payload["pane_id"], .string("pane-2"))
    XCTAssertEqual(surface.ibudoPaneCount, 2)
    XCTAssertEqual(surface.mappedTabCount, 2)
  }

  func testBonsplitTabCloseRequestsTheCloseActionAndChangesNothingLocally() throws {
    let recorder = ActionDispatchRecorder()
    let harness = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch)
    let surface = harness.makeSurface()

    harness.installSplit(on: surface)
    let closingTab = try XCTUnwrap(surface.tabID(for: "pane-2"))

    XCTAssertFalse(surface.controller.closeTab(closingTab))

    XCTAssertEqual(recorder.requests.map(\.id), ["pane.close"])
    XCTAssertEqual(recorder.requests.first?.payload["pane_id"], .string("pane-2"))
    XCTAssertEqual(surface.ibudoPaneCount, 2)
    XCTAssertEqual(surface.mappedTabCount, 2)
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
    let surface = harness.makeSurface(initialTitleOverride: "Terminal")

    harness.installSplit(on: surface, titleOverride: "Terminal")
    _ = surface.reconcile()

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

  func testToggleMaximizeReturnsUnavailableForSinglePaneAndSucceedsAfterSplit() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    let singleResult = surface.performToggleMaximize(paneContentID: "pane-1")
    XCTAssertEqual(singleResult, .unavailable("single_pane_zoom_unavailable"))

    harness.installSplit(on: surface)

    let splitResult = surface.performToggleMaximize(paneContentID: "pane-1")
    XCTAssertEqual(splitResult, .succeeded)
    XCTAssertTrue(surface.controller.isSplitZoomed)
  }
}
