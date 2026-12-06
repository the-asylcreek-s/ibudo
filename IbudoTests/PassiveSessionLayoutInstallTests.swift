import AppKit
import IbudoCore
@_spi(WorkspaceLifecycle) import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import SwiftUI
import XCTest

@testable import Bonsplit
@testable import IbudoAppShell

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
    _ = tabStore.renamePaneContent(surviving, in: tabID, title: "Saved pane title")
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
    _ = writer.selectedTabStore.renamePaneContent(surviving, in: tabID, title: "Peer pane title")
    _ = writer.renameWorkspace(workspaceID, name: "Renamed", now: now)
    let rows = try snapshots.snapshot(from: writer, selectedWindowID: "window", now: now)
    let writesBeforeInstall = sharedWrites
    XCTAssertGreaterThan(writesBeforeInstall, 0)
    let projectionRevision = projection.viewMenuAvailabilityRevision

    let installed = try AppShellRestorer.installAuthoritativeLayout(
      rows, in: viewer, projection: projection, terminalRegistry: terminalRegistry,
      defaultTerminalCWD: "/repo", isGraphActive: true,
      savedPaneTitles: SessionViewStateRows.paneTitles(in: initial)
    )

    XCTAssertEqual(installed.removedPanes.map(\.content.id), [removed])
    XCTAssertTrue(installed.insertedPanes.isEmpty)
    XCTAssertEqual(viewer.selectedWorkspace?.name, "Renamed")
    XCTAssertEqual(tabStore.selectedTab?.effectiveTitle, "Viewer label")
    let survivingTab = try XCTUnwrap(controller.allTabIds.first {
      surface.placeholderItem(for: $0)?.id == surviving
    })
    XCTAssertEqual(controller.tab(survivingTab)?.title, "Peer pane title")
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
    XCTAssertEqual(sharedWrites, beforeDrag, "A divider change goes to the server as a command")
  }


  func testWorkspaceRenamePreservesViewerTerminalAndSSHState() throws {
    let now = Date(timeIntervalSince1970: 10)
    let viewer = WorkspaceStore(defaultTerminalCWD: "/repo", now: now)
    _ = viewer.createWorkspace(name: "Original", now: now)
    let workspaceID = viewer.selectedWorkspaceID
    let tabs = viewer.selectedTabStore
    let tabID = tabs.selectedTabID
    var terminal = try XCTUnwrap(tabs.selectedTab?.paneContents.first)
    let terminalCWD = "/repo/viewer-cwd"
    terminal.terminalContext?.reportedCWD = terminalCWD
    terminal.terminalContext?.shellIntegrationStatus = .injected
    _ = tabs.replacePaneContent(terminal.id, with: terminal, in: tabID)

    let profile = try SSHProfile(
      id: UUID(), displayName: "Test SSH", address: "test.invalid",
      createdAt: now, updatedAt: now
    )
    guard case .created(let sshID) = tabs.createSSHTerminalPane(
      launchIdentity: try SSHPaneLaunchIdentity(profile: profile), now: now
    ) else { return XCTFail("Could not create the fixture SSH pane") }
    var ssh = try XCTUnwrap(tabs.selectedTab?.paneContents.first { $0.id == sshID })
    var sshContext = try XCTUnwrap(ssh.sshTerminalContext)
    let connectionID = UUID().uuidString
    sshContext.serverResource = ServerSSHConnectionResource(
      owner: ServerIdentity(serverID: "server", epoch: "epoch"),
      connectionID: connectionID, generation: UUID().uuidString,
      terminalID: "ssh-\(connectionID)", profileID: profile.id.uuidString,
      profileRevision: profile.profileRevision
    )
    sshContext.reportedRemoteCWD = RemoteLocation(
      authority: profile.address, path: "/viewer/ssh", trust: .reported
    )
    let generation = SSHCapabilityConnectionGeneration()
    sshContext.remoteConnectionGeneration = generation
    sshContext.updateRemoteCapabilitySessionID("viewer-helper")
    sshContext.remoteCapabilityState = .ready
    sshContext.remoteCapabilityDiagnostic = .deadline
    sshContext.remoteCapabilitySummary = try SSHRemoteCapabilitySessionSummary(
      protocolCategory: .version1, helperVersionCategory: .bundledCompatible,
      capabilities: [.control, .filesystemTransport]
    )
    sshContext.processState = .running
    sshContext.startupProgress = SSHStartupProgress(
      paneContentID: sshID, processGeneration: SSHProcessGeneration(),
      capabilityGeneration: generation, startedAt: now
    )
    ssh.sshTerminalContext = sshContext
    _ = tabs.replacePaneContent(sshID, with: ssh, in: tabID)

    let snapshots = SessionSnapshotProjection()
    let initial = try snapshots.snapshot(from: viewer, selectedWindowID: "window", now: now)
    let restore = try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
      from: initial, restoreOnStartup: .lastSession
    )
    let writer = WorkspaceStore(
      restoredWorkspaces: try XCTUnwrap(AppShellRestorer.restoredWorkspaceRecords(from: restore)),
      selectedWorkspaceID: workspaceID
    )
    _ = writer.renameWorkspace(workspaceID, name: "Renamed", now: now)
    var writerTerminal = try XCTUnwrap(
      writer.selectedTabStore.selectedTab?.paneContents.first { $0.id == terminal.id })
    writerTerminal.terminalContext?.requestedCWD = "/repo/committed"
    writerTerminal.terminalContext?.reportedCWD = "/repo/writer-cwd"
    _ = writer.selectedTabStore.replacePaneContent(terminal.id, with: writerTerminal, in: tabID)
    var writerSSH = try XCTUnwrap(
      writer.selectedTabStore.selectedTab?.paneContents.first { $0.id == sshID })
    writerSSH.sshTerminalContext?.closePending = true
    _ = writer.selectedTabStore.replacePaneContent(sshID, with: writerSSH, in: tabID)
    let rows = try snapshots.snapshot(from: writer, selectedWindowID: "window", now: now)

    _ = try AppShellRestorer.installAuthoritativeLayout(
      rows, in: viewer, projection: WorkspaceTabActionContextProjection(workspaceTabStore: tabs),
      terminalRegistry: TerminalRuntimeRegistry(adapter: RecordingClosePolicyTerminalRuntimeAdapter()),
      defaultTerminalCWD: "/repo", isGraphActive: true
    )

    XCTAssertEqual(viewer.selectedWorkspace?.name, "Renamed")
    let installedTerminal = try XCTUnwrap(tabs.selectedTab?.paneContents.first { $0.id == terminal.id })
    XCTAssertEqual(installedTerminal.terminalContext?.requestedCWD, "/repo/committed")
    XCTAssertEqual(installedTerminal.terminalContext?.reportedCWD, terminalCWD)
    XCTAssertEqual(installedTerminal.terminalContext?.shellIntegrationStatus, .injected)
    let installedSSH = try XCTUnwrap(tabs.selectedTab?.paneContents.first { $0.id == sshID })
    XCTAssertEqual(installedSSH.sshTerminalContext?.closePending, false)
    XCTAssertEqual(installedSSH.sshTerminalContext, sshContext)
  }


  func testSameTopologyInstallKeepsCommittedDividerRatioWithoutSaving() throws {
    let now = Date(timeIntervalSince1970: 10)
    let viewer = WorkspaceStore(defaultTerminalCWD: "/repo", now: now)
    let tabs = viewer.selectedTabStore
    let tabID = tabs.selectedTabID
    let paneID = try XCTUnwrap(tabs.selectedTab?.paneContents.first?.id)
    let setup = WorkspaceTabActionContextProjection(workspaceTabStore: tabs)
    let setupSurface = try XCTUnwrap(setup.selectedBonsplitSurface())
    XCTAssertEqual(setupSurface.performSplitRight(targetPaneContentID: paneID), .succeeded)

    var sharedWrites = 0
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: tabs, onSessionLayoutChanged: { sharedWrites += 1 }
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let snapshots = SessionSnapshotProjection()
    let initial = try snapshots.snapshot(from: viewer, selectedWindowID: "window", now: now)
    let restore = try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
      from: initial, restoreOnStartup: .lastSession
    )
    let writer = WorkspaceStore(
      restoredWorkspaces: try XCTUnwrap(AppShellRestorer.restoredWorkspaceRecords(from: restore)),
      selectedWorkspaceID: viewer.selectedWorkspaceID
    )
    var layout = try XCTUnwrap(writer.selectedTabStore.selectedTab?.layoutState)
    guard case .split(var split) = layout.root else { return XCTFail("Expected a split layout") }
    split.ratio = 0.05
    layout.root = .split(split)
    XCTAssertEqual(writer.selectedTabStore.applyBonsplitLayoutSnapshot(layout), .applied(tabID))
    let rows = try snapshots.snapshot(from: writer, selectedWindowID: "window", now: now)

    _ = try AppShellRestorer.installAuthoritativeLayout(
      rows, in: viewer, projection: projection,
      terminalRegistry: TerminalRuntimeRegistry(adapter: RecordingClosePolicyTerminalRuntimeAdapter()),
      defaultTerminalCWD: "/repo", isGraphActive: true
    )
    XCTAssertTrue(projection.selectedBonsplitSurface() === surface)
    guard case .split(let installed) = surface.currentLayoutSnapshot().root else {
      return XCTFail("Expected an installed split layout")
    }
    XCTAssertEqual(installed.ratio, 0.05, accuracy: 0.000001)
    surface.splitTabBar(surface.controller, didChangeGeometry: surface.controller.layoutSnapshot())
    XCTAssertEqual(sharedWrites, 0)

    let unmountedProjection = WorkspaceTabActionContextProjection(
      workspaceTabStore: tabs, onSessionLayoutChanged: { sharedWrites += 1 }
    )
    _ = try AppShellRestorer.installAuthoritativeLayout(
      rows, in: viewer, projection: unmountedProjection,
      terminalRegistry: TerminalRuntimeRegistry(adapter: RecordingClosePolicyTerminalRuntimeAdapter()),
      defaultTerminalCWD: "/repo", isGraphActive: true
    )
    let mounted = try XCTUnwrap(unmountedProjection.selectedBonsplitSurface())
    guard case .split(let mountedSplit) = mounted.currentLayoutSnapshot().root else {
      return XCTFail("Expected the split layout on first mount")
    }
    XCTAssertEqual(mountedSplit.ratio, 0.05, accuracy: 0.000001)
    mounted.splitTabBar(mounted.controller, didChangeGeometry: mounted.controller.layoutSnapshot())
    XCTAssertEqual(sharedWrites, 0)
  }


  func testHostedLaunchRestoreKeepsDividerRatio() throws {
    try assertHostedRestoredDivider(.launch)
  }

  func testLaunchRestoreKeepsExtremeDividerRatiosAndHonorsPaneMinimum() throws {
    let initial = WorkspaceStore(defaultTerminalCWD: "/repo")
    for savedRatio in [0.05, 0.95, 0.01] {
      let rows = try splitRows(from: initial, ratio: savedRatio)
      let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
        from: rows, restoreOnStartup: .lastSession
      )
      let viewer = WorkspaceStore(
        restoredWorkspaces: try XCTUnwrap(AppShellRestorer.restoredWorkspaceRecords(from: plan)),
        selectedWorkspaceID: try XCTUnwrap(plan.selectedWorkspaceID)
      )
      let projection = WorkspaceTabActionContextProjection(workspaceTabStore: viewer.selectedTabStore)
      let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
      XCTAssertEqual(try dividerRatio(in: surface), savedRatio, accuracy: 0.000001)

      let window = mount(surface, width: 1_440)
      defer { window.close() }
      RunLoop.current.run(until: Date().addingTimeInterval(0.35))
      let (width, availableWidth) = try nativeDividerGeometry(in: window)
      let minimum = surface.controller.configuration.appearance.minimumPaneWidth
      let expectedWidth = min(max(availableWidth * savedRatio, minimum), availableWidth - minimum)
      XCTAssertEqual(width, expectedWidth, accuracy: 1)
      XCTAssertEqual(try dividerRatio(in: surface), savedRatio, accuracy: 0.000001)
    }
  }

  func testHostedPassiveTopologyRebuildKeepsDividerRatioWithoutSaving() throws {
    try assertHostedRestoredDivider(.topologyRebuild)
  }

  func testHostedFirstMountAfterInstallKeepsDividerRatioWithoutSaving() throws {
    try assertHostedRestoredDivider(.firstMount)
  }

  func testHostedResizeAfterUnchangedInstallDoesNotSave() throws {
    try assertHostedRestoredDivider(.unchangedInstall)
  }

  func testHostedInteractiveSplitRequestsEntryAnimationAndOpensAtHalf() throws {
    let viewer = WorkspaceStore(defaultTerminalCWD: "/repo")
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: viewer.selectedTabStore)
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let pane = try XCTUnwrap(viewer.selectedTabStore.selectedTab?.paneContents.first)
    surface.controller.configuration.appearance.enableAnimations = true
    let window = mount(surface)
    defer { window.close() }

    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: pane.id), .succeeded)
    guard case .split(let split) = surface.controller.internalController.rootNode else {
      return XCTFail("Expected an interactive split")
    }
    XCTAssertEqual(split.animationOrigin, .fromSecond)
    XCTAssertEqual(split.dividerPosition, 0.5)
    RunLoop.current.run(until: Date().addingTimeInterval(0.35))
    XCTAssertNil(split.animationOrigin)
    XCTAssertEqual(try dividerRatio(in: surface), 0.5, accuracy: 0.000001)
    XCTAssertEqual(try nativeDividerRatio(in: window), 0.5, accuracy: 0.015)
  }

  private enum HostedRestorePath: String {
    case launch
    case topologyRebuild
    case firstMount
    case unchangedInstall
  }

  private func assertHostedRestoredDivider(_ path: HostedRestorePath) throws {
    let initial = WorkspaceStore(defaultTerminalCWD: "/repo")
    let rows = try splitRows(from: initial)
    let viewer: WorkspaceStore
    if path == .launch || path == .unchangedInstall {
      let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
        from: rows, restoreOnStartup: .lastSession
      )
      viewer = WorkspaceStore(
        restoredWorkspaces: try XCTUnwrap(AppShellRestorer.restoredWorkspaceRecords(from: plan)),
        selectedWorkspaceID: try XCTUnwrap(plan.selectedWorkspaceID)
      )
    } else {
      viewer = initial
    }
    var sharedWrites = 0
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: viewer.selectedTabStore, onSessionLayoutChanged: { sharedWrites += 1 }
    )
    let registry = TerminalRuntimeRegistry(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
    var window: NSWindow?
    defer { window?.close() }

    if path == .topologyRebuild {
      let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
      window = mount(surface)
      XCTAssertEqual(surface.ibudoPaneCount, 1)
    }
    if path == .unchangedInstall {
      window = mount(try XCTUnwrap(projection.selectedBonsplitSurface()))
      RunLoop.current.run(until: Date().addingTimeInterval(0.35))
    }
    let writesBeforeInstall = sharedWrites
    if path != .launch {
      _ = try AppShellRestorer.installAuthoritativeLayout(
        rows, in: viewer, projection: projection, terminalRegistry: registry,
        defaultTerminalCWD: "/repo", isGraphActive: true
      )
    }
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertEqual(try dividerRatio(in: surface), 0.25, accuracy: 0.000001)
    if window == nil {
      window = mount(surface)
    }
    let mountedWindow = try XCTUnwrap(window)
    RunLoop.current.run(until: Date().addingTimeInterval(0.35))
    let mountRatio = try dividerRatio(in: surface)
    let mountWrites = sharedWrites - writesBeforeInstall
    mountedWindow.setContentSize(NSSize(width: 950, height: 600))
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))

    let ratio = try dividerRatio(in: surface)
    let nativeRatio = try nativeDividerRatio(in: mountedWindow)
    let writes = sharedWrites - writesBeforeInstall
    print("Hosted \(path.rawValue) after mount: ratio=\(mountRatio) callbacks=\(mountWrites); "
      + "after resize: ratio=\(ratio) nativeRatio=\(nativeRatio) callbacks=\(writes)")
    XCTAssertEqual(mountRatio, 0.25, accuracy: 0.000001)
    XCTAssertEqual(ratio, 0.25, accuracy: 0.000001)
    XCTAssertEqual(nativeRatio, 0.25, accuracy: 0.015)
    if path != .launch {
      XCTAssertEqual(writes, 0)
    }
  }

  private func splitRows(from viewer: WorkspaceStore, ratio: Double = 0.25) throws -> SessionRowSnapshot {
    let tabs = viewer.selectedTabStore
    var tab = try XCTUnwrap(tabs.selectedTab)
    let first = try XCTUnwrap(tab.layoutState.slotRecords.first)
    let reserved = tabs.reservePlaceholderPaneIdentity(inheritingFrom: first.selectedContentID)
    let now = Date()
    tab.paneContents.append(reserved.paneContent)
    tab.layoutState.root = .split(SerializedSplitLayoutBranch(
      id: UUID().uuidString, axis: .horizontal, ratio: ratio,
      first: .leaf(slotID: first.id), second: .leaf(slotID: reserved.slotID)
    ))
    tab.layoutState.slotRecords.append(PaneSlotRecord(
      id: reserved.slotID, contentIDs: [reserved.paneContent.id],
      selectedContentID: reserved.paneContent.id, createdAt: now, updatedAt: now
    ))
    let writer = WorkspaceTabStore(restoredTabs: [tab], selectedTabID: tab.id)
    return try SessionSnapshotProjection().snapshot(from: writer, selectedWindowID: "window", now: now)
  }

  private func mount(_ surface: BonsplitWorkspaceTabSurface, width: CGFloat = 900) -> NSWindow {
    let view = NSHostingView(rootView: BonsplitPaneLayoutView(surface: surface))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: width, height: 600),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = view
    window.makeKeyAndOrderFront(nil)
    return window
  }

  private func dividerRatio(in surface: BonsplitWorkspaceTabSurface) throws -> Double {
    let ratio: Double? = if case .split(let split) = surface.currentLayoutSnapshot().root {
      split.ratio
    } else {
      nil
    }
    return try XCTUnwrap(ratio, "Expected a split in the hosted fixture")
  }

  private func nativeDividerRatio(in window: NSWindow) throws -> CGFloat {
    let (width, availableWidth) = try nativeDividerGeometry(in: window)
    return width / availableWidth
  }

  private func nativeDividerGeometry(in window: NSWindow) throws -> (CGFloat, CGFloat) {
    func findSplit(in view: NSView) -> NSSplitView? {
      (view as? NSSplitView) ?? view.subviews.lazy.compactMap(findSplit(in:)).first
    }
    let view = try XCTUnwrap(window.contentView)
    let split = try XCTUnwrap(findSplit(in: view))
    let first = try XCTUnwrap(split.arrangedSubviews.first)
    let available = split.bounds.width - split.dividerThickness
    XCTAssertGreaterThan(available, 0)
    return (first.frame.width, available)
  }


  func testDeletingInstalledWorkspaceReleasesItsUnshownTabStore() throws {
    let viewer = WorkspaceStore(defaultTerminalCWD: "/repo")
    _ = viewer.createWorkspace(name: "Delete me")
    let workspaceID = viewer.selectedWorkspaceID
    weak var deletedStore = viewer.selectedTabStore
    let registry = BonsplitWorkspaceTabSurfaceRegistry()
    registry.installRestoredTabs(in: viewer.workspaces, previousTabStores: [:], activeTabID: nil)
    guard case .planned(let plan) = viewer.deletionPlan(for: workspaceID) else {
      return XCTFail("Expected a workspace deletion plan")
    }

    XCTAssertEqual(
      viewer.commitDeletionClosingTabs(plan),
      .deleted(workspaceID, selectedWorkspaceID: WorkspaceStore.defaultWorkspaceID)
    )
    let currentTabs = viewer.selectedTabStore
    registry.transitionSelection(
      to: currentTabs.selectedTabID, activeTabIDs: Set(currentTabs.tabs.map(\.id))
    )
    XCTAssertNil(deletedStore)
  }

}
