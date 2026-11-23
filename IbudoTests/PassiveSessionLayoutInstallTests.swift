import AppKit
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime
import XCTest

@MainActor
final class PassiveSessionLayoutInstallTests: XCTestCase {
  func testInstallKeepsSurvivingHostAndFocusWhileDetachingRemovedPane() throws {
    let now = Date(timeIntervalSince1970: 10)
    let viewer = WorkspaceStore(defaultTerminalCWD: "/repo", now: now)
    _ = viewer.createWorkspace(name: "Original", now: now)
    let workspaceID = viewer.selectedWorkspaceID
    let tabStore = viewer.selectedTabStore
    let tabID = tabStore.selectedTabID
    _ = tabStore.renameTab(tabID, title: "Viewer label", now: now)
    let surviving = try XCTUnwrap(tabStore.selectedTab?.paneContents.first?.id)
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let terminalRegistry = TerminalRuntimeRegistry(adapter: adapter)
    let bootstrap = TerminalRuntimeBootstrap(registry: terminalRegistry, defaultTerminalCWD: "/repo")
    bootstrap.prepareExistingTerminals(in: tabStore)
    var terminated: [PaneContentID] = []
    adapter.onTerminate = { terminated.append($0) }
    var sharedWrites = 0
    let surfaces = BonsplitWorkspaceTabSurfaceRegistry()
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: tabStore,
      bonsplitSurfaceRegistry: surfaces,
      terminalRuntimeBootstrap: bootstrap,
      onSessionLayoutChanged: { sharedWrites += 1 }
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let controller = surface.controller
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: surviving), .succeeded)
    let removed = try XCTUnwrap(tabStore.selectedTab?.paneContents.first { $0.id != surviving }?.id)
    let survivingHost = terminalRegistry.hostView(for: surviving)
    let removedContainer = TerminalHostContainerView(
      registry: terminalRegistry, paneContentID: removed, isFocused: false
    )
    let removedHost = terminalRegistry.hostView(for: removed)
    XCTAssertTrue(removedHost.superview === removedContainer)
    XCTAssertTrue(terminalRegistry.isLive(removed))
    _ = tabStore.selectPaneContent(surviving, in: tabID)
    surface.setKeyboardFocusedPaneContentID(surviving)
    XCTAssertTrue(terminalRegistry.focus(surviving))

    let snapshots = SessionSnapshotProjection()
    let initial = try snapshots.snapshot(from: viewer, selectedWindowID: "window", now: now)
    let restore = try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
      from: initial, restoreOnStartup: .lastSession
    )
    let writer = WorkspaceStore(
      restoredWorkspaces: try XCTUnwrap(AppShellRestorer.restoredWorkspaceRecords(from: restore)),
      selectedWorkspaceID: viewer.selectedWorkspaceID
    )
    _ = writer.selectedTabStore.closePaneContent(removed, in: tabID)
    _ = writer.renameWorkspace(workspaceID, name: "Renamed", now: now)
    let rows = try snapshots.snapshot(from: writer, selectedWindowID: "window", now: now)
    let writesBeforeInstall = sharedWrites
    XCTAssertGreaterThan(writesBeforeInstall, 0)
    let projectionRevision = projection.viewMenuAvailabilityRevision

    let installed = try AppShellRestorer.installAuthoritativeLayout(
      rows, in: viewer, projection: projection, terminalRegistry: terminalRegistry,
      defaultTerminalCWD: "/repo", isGraphActive: true
    )

    XCTAssertEqual(installed.removedPanes.map(\.content.id), [removed])
    XCTAssertTrue(installed.insertedPanes.isEmpty)
    XCTAssertEqual(viewer.selectedWorkspace?.name, "Renamed")
    XCTAssertEqual(tabStore.selectedTab?.effectiveTitle, "Viewer label")
    XCTAssertEqual(tabStore.selectedTab?.focusState.selectedPaneContentID, surviving)
    XCTAssertEqual(projection.viewMenuAvailabilityRevision, projectionRevision + 1)
    XCTAssertTrue(surfaces.surface(for: tabID) === surface)
    XCTAssertTrue(surface.controller === controller)
    XCTAssertEqual(surface.ibudoPaneCount, 1)
    XCTAssertTrue(surface.isKeyboardFocusedPaneContentID(surviving))
    XCTAssertEqual(terminalRegistry.focusedPaneID, surviving)
    XCTAssertTrue(terminalRegistry.hostView(for: surviving) === survivingHost)
    XCTAssertFalse(terminalRegistry.hostView(for: removed) === removedHost)
    XCTAssertNil(removedHost.superview)
    XCTAssertFalse(terminalRegistry.isLive(removed))
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [removed])
    XCTAssertEqual(adapter.focusedPaneContentIDs, [surviving])
    XCTAssertTrue(adapter.closeRequests.isEmpty)
    XCTAssertTrue(terminated.isEmpty)
    XCTAssertEqual(sharedWrites, writesBeforeInstall)
  }

  func testFirstGeometryOfUnshownFallbackTabDoesNotSave() throws {
    let now = Date(timeIntervalSince1970: 10)
    let viewer = WorkspaceStore(defaultTerminalCWD: "/repo", now: now)
    let tabs = viewer.selectedTabStore
    let fallbackID = tabs.selectedTabID
    let paneID = try XCTUnwrap(tabs.selectedTab?.paneContents.first?.id)
    let setup = WorkspaceTabActionContextProjection(workspaceTabStore: tabs)
    let setupSurface = try XCTUnwrap(setup.selectedBonsplitSurface())
    XCTAssertEqual(setupSurface.performSplitRight(targetPaneContentID: paneID), .succeeded)
    _ = tabs.createTab(now: now)
    let removedID = tabs.selectedTabID

    let snapshots = SessionSnapshotProjection()
    let initial = try snapshots.snapshot(from: viewer, selectedWindowID: "window", now: now)
    let restore = try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
      from: initial, restoreOnStartup: .lastSession
    )
    let writer = WorkspaceStore(
      restoredWorkspaces: try XCTUnwrap(AppShellRestorer.restoredWorkspaceRecords(from: restore)),
      selectedWorkspaceID: viewer.selectedWorkspaceID
    )
    XCTAssertEqual(writer.selectedTabStore.closeTab(removedID), .closed(selectedTabID: fallbackID))
    let rows = try snapshots.snapshot(from: writer, selectedWindowID: "window", now: now)

    var sharedWrites = 0
    let registry = BonsplitWorkspaceTabSurfaceRegistry()
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: tabs, bonsplitSurfaceRegistry: registry,
      onSessionLayoutChanged: { sharedWrites += 1 }
    )
    XCTAssertNil(registry.surface(for: fallbackID))
    _ = try AppShellRestorer.installAuthoritativeLayout(
      rows, in: viewer, projection: projection,
      terminalRegistry: TerminalRuntimeRegistry(adapter: RecordingClosePolicyTerminalRuntimeAdapter()),
      defaultTerminalCWD: "/repo", isGraphActive: true
    )
    XCTAssertEqual(tabs.selectedTabID, fallbackID)
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let controller = surface.controller
    surface.splitTabBar(controller, didChangeGeometry: controller.layoutSnapshot())
    XCTAssertEqual(sharedWrites, 0, "First geometry report must not save the installed layout")

    guard case .split(let split) = controller.treeSnapshot() else {
      return XCTFail("Fallback tab must have a divider")
    }
    XCTAssertTrue(controller.setDividerPosition(0.7, forSplit: try XCTUnwrap(UUID(uuidString: split.id))))
    let beforeDrag = sharedWrites
    surface.splitTabBar(controller, didChangeGeometry: controller.layoutSnapshot())
    XCTAssertEqual(sharedWrites, beforeDrag + 1, "A divider change must save")
  }

}
