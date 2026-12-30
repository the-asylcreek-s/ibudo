import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

extension RemoteServersRuntimeTests {
  func testOfflineRotationKeepsTheGraphAndItsTerminals() async throws {
    let remoteID = "mini-installation"
    let old = ServerIdentity(serverID: remoteID, epoch: "old")
    let new = ServerIdentity(serverID: remoteID, epoch: "new")
    let rows = ServerSessionSnapshot(rows: try SessionRestoreFixture.validTwoTabRows())
    let first = SessionPersistenceTransport(replies: [.layout("first", rows)], identity: old)
    let next = SessionPersistenceTransport(
      replies: [
        .unavailable("storage_bootstrap_required"), .layout("after-rotation", rows), .conflict,
        .layout("after-conflict", rows),
      ], identity: old)
    let restarted = SessionPersistenceTransport(
      replies: [.layout("restarted", rows)], identity: new)
    let viewer = SessionPersistenceTransport(replies: [])
    var reads = 0
    let runtime = RemoteServersRuntime(client: .init(transport: viewer)) { _, epoch in
      reads += 1
      let owner = epoch == new.epoch ? restarted : reads == 1 ? first : next
      return try await Self.load(owner, epoch: epoch)
    }
    var adapters: [RecordingClosePolicyTerminalRuntimeAdapter] = []
    var terminations: [PaneContentID] = []
    configure(runtime) { connection in
      guard case .forwarded = connection else {
        XCTFail("A remote graph must use a forwarded connection")
        return RecordingClosePolicyTerminalRuntimeAdapter()
      }
      let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
      adapter.onTerminate = { terminations.append($0) }
      adapters.append(adapter)
      return adapter
    }
    let savedID = UUID()
    runtime.apply(try listing(savedID, owner: old), identity: viewer.identity)
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    let previous = try XCTUnwrap(runtime.graph(for: remoteID))
    let selected = ServerResourceReference(serverID: remoteID, resourceID: "base")
    assertSuccess(runtime.dispatchSwitcherAction(.select(selected), confirmation: .none))
    XCTAssertTrue(runtime.activeGraph === previous)
    let surface = try XCTUnwrap(previous.selectedSurface())
    XCTAssertEqual(adapters[0].prepareRequests.first?.remoteCWD, "/repo")
    XCTAssertTrue(adapters[0].prepareRequests.allSatisfy { $0.environment.isEmpty })

    runtime.apply(try listing(savedID, owner: old, connected: false), identity: viewer.identity)
    XCTAssertTrue(runtime.activeGraph === previous)
    XCTAssertEqual(runtime.workspaceSections.first?.status, .offline)
    XCTAssertTrue(runtime.workspaceSections.first?.workspaces.isEmpty == true)
    XCTAssertEqual(
      previous.dispatch(ActionRequest(id: "workspace.create")),
      .unavailable(ForwardedWorkspaceGraph.offlineAction))
    XCTAssertEqual(
      previous.dispatch(
        ActionRequest(
          id: "pane.split_right",
          payload: ["workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-a")])),
      .unavailable(ForwardedWorkspaceGraph.offlineAction))
    XCTAssertEqual(previous.workspaceStore.selectedTabStore.selectedTab?.paneContents.count, 2)
    assertSuccess(
      previous.dispatch(
        ActionRequest(
          id: "workspace_tab.select", payload: ["workspace_tab_id": .string("tab-b")])))
    let oldCalls = await first.submissions.map(\.method)
    XCTAssertEqual(oldCalls, ["read"])

    runtime.apply(
      try listing(savedID, owner: old, socket: "/fixture/rotated.sock"), identity: viewer.identity)
    let blocked = WorkspaceSwitcherSection.Status.unavailable(
      reason: "Open ibùdó on Mini to prepare its workspace storage.")
    try await waitUntil { runtime.workspaceSections.first?.status == blocked }
    XCTAssertTrue(runtime.workspaceSections.first?.workspaces.isEmpty == true)
    try await runtime.retry(serverID: remoteID)
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    XCTAssertTrue(runtime.graph(for: remoteID) === previous)
    XCTAssertTrue(runtime.activeGraph === previous)
    XCTAssertEqual(previous.tabStripModel.selectedTabID, "tab-b")
    XCTAssertEqual(adapters.count, 1)
    XCTAssertTrue(adapters[0].destroyedPaneContentIDs.isEmpty)
    XCTAssertTrue(adapters[0].closeRequests.isEmpty)
    XCTAssertNil(runtime.graph(for: viewer.identity.serverID))
    _ = previous.dispatch(
      ActionRequest(id: "workspace_tab.select", payload: ["workspace_tab_id": .string("tab-a")]))
    XCTAssertTrue(previous.selectedSurface() === surface)

    let newCalls = await next.submissions
    XCTAssertEqual(newCalls.map(\.method), ["read", "read"])

    runtime.apply(try listing(savedID, owner: new), identity: viewer.identity)
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    let rebuilt = try XCTUnwrap(runtime.graph(for: remoteID))
    XCTAssertFalse(rebuilt === previous)
    XCTAssertTrue(previous.retired)
    XCTAssertEqual(Set(adapters[0].destroyedPaneContentIDs), ["pane-a", "pane-b", "pane-c"])

    runtime.apply(try listing(nil, owner: old), identity: viewer.identity)
    XCTAssertNil(runtime.graph(for: remoteID))
    XCTAssertNil(runtime.activeServerID)
    XCTAssertNil(runtime.activeGraph)
    XCTAssertTrue(terminations.isEmpty)
    XCTAssertTrue(runtime.workspaceSections.isEmpty)
    XCTAssertEqual(Set(adapters[1].destroyedPaneContentIDs), ["pane-a", "pane-b", "pane-c"])
    let localCalls = await viewer.submissions
    XCTAssertTrue(localCalls.isEmpty)
  }

  func testAReconnectInstallsRowsThatChangedMeanwhile() async throws {
    let owner = ServerIdentity(serverID: "mini-installation", epoch: "old")
    let rows = try twoWorkspaceRows()
    var changed = rows
    changed.workspaces[1] = try SessionRestoreFixture.workspaceRow(
      id: "project", position: 2, name: "Renamed", selectedTabID: "tab-b")
    let transport = SessionPersistenceTransport(
      replies: [
        .layout("first", .init(rows: rows)), .layout("second", .init(rows: changed)),
      ], identity: owner)
    let viewer = SessionPersistenceTransport(replies: [])
    let runtime = RemoteServersRuntime(client: .init(transport: viewer)) { _, epoch in
      try await Self.load(transport, epoch: epoch)
    }
    configure(runtime) { _ in RecordingClosePolicyTerminalRuntimeAdapter() }
    let savedID = UUID()
    runtime.apply(try listing(savedID, owner: owner), identity: viewer.identity)
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    let graph = try XCTUnwrap(runtime.graph(for: owner.serverID))

    runtime.apply(try listing(savedID, owner: owner, connected: false), identity: viewer.identity)
    runtime.apply(try listing(savedID, owner: owner), identity: viewer.identity)
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }

    XCTAssertTrue(runtime.graph(for: owner.serverID) === graph)
    XCTAssertEqual(
      runtime.workspaceSections.first?.workspaces.map(\.name), ["base", "Renamed"])
    XCTAssertTrue(graph.servicesAvailable)
  }

  func testTheOfflineCardNamesTheMacOnScreenUntilItIsBack() async throws {
    ForwardedOutage.delayForTesting = .zero
    let owner = ServerIdentity(serverID: "mini-installation", epoch: "old")
    let rows = ServerSessionSnapshot(rows: try twoWorkspaceRows())
    let transport = SessionPersistenceTransport(
      replies: [
        .layout("first", rows), .layout("first", rows),
        .unavailable("storage_bootstrap_required"), .layout("first", rows),
      ], identity: owner)
    let viewer = SessionPersistenceTransport(replies: [])
    let runtime = RemoteServersRuntime(client: .init(transport: viewer)) { _, epoch in
      try await Self.load(transport, epoch: epoch)
    }
    configure(runtime) { _ in RecordingClosePolicyTerminalRuntimeAdapter() }
    let savedID = UUID()
    runtime.apply(try listing(savedID, owner: owner), identity: viewer.identity)
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    let graph = try XCTUnwrap(runtime.graph(for: owner.serverID))

    // Another Mac's outage is no news for the local workspace.
    runtime.apply(try listing(savedID, owner: owner, connected: false), identity: viewer.identity)
    try await waitUntil { graph.outage.isShown }
    XCTAssertNil(runtime.offlineNotice)

    let selected = ServerResourceReference(serverID: owner.serverID, resourceID: "base")
    runtime.apply(try listing(savedID, owner: owner), identity: viewer.identity)
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    assertSuccess(runtime.dispatchSwitcherAction(.select(selected), confirmation: .none))
    XCTAssertNil(runtime.offlineNotice)

    runtime.apply(try listing(savedID, owner: owner, connected: false), identity: viewer.identity)
    try await waitUntil {
      runtime.offlineNotice == .init(name: "Mini", isReconnecting: false)
    }
    XCTAssertTrue(graph.outage.covers("pane-a"))

    // The server does not try this one again, so the card must not say it does.
    runtime.apply(
      try listing(
        savedID, owner: owner, connected: false, hasProfile: false, reason: "not_paired"),
      identity: viewer.identity)
    XCTAssertEqual(runtime.offlineNotice?.problem, "The other Mac no longer accepts this one.")

    // The Mac answers, but nothing tries again by itself, so the card must not say it does.
    runtime.apply(try listing(savedID, owner: owner), identity: viewer.identity)
    try await waitUntil {
      runtime.offlineNotice
        == .init(
          name: "Mini", problem: "Open ibùdó on Mini to prepare its workspace storage.",
          isReconnecting: false)
    }
    runtime.reconnectDisplayedServer()
    try await waitUntil { runtime.offlineNotice == nil }
    XCTAssertEqual(runtime.workspaceSections.first?.status, .connected)
  }

  func testAnotherServerOnTheSameRowStartsWithNothingKept() async throws {
    let mini = ServerIdentity(serverID: "mini-installation", epoch: "old")
    let studio = ServerIdentity(serverID: "studio-installation", epoch: "old")
    let rows = ServerSessionSnapshot(rows: try twoWorkspaceRows())
    let miniOwner = SessionPersistenceTransport(replies: [.layout("first", rows)], identity: mini)
    let studioOwner = SessionPersistenceTransport(
      replies: [.layout("first", rows)], identity: studio)
    let viewer = SessionPersistenceTransport(replies: [])
    var reads = 0
    let runtime = RemoteServersRuntime(client: .init(transport: viewer)) { _, epoch in
      reads += 1
      return try await Self.load(reads == 1 ? miniOwner : studioOwner, epoch: epoch)
    }
    configure(runtime) { _ in RecordingClosePolicyTerminalRuntimeAdapter() }
    let savedID = UUID()
    runtime.apply(try listing(savedID, owner: mini), identity: viewer.identity)
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    let previous = try XCTUnwrap(runtime.graph(for: mini.serverID))

    runtime.apply(try listing(savedID, owner: studio), identity: viewer.identity)
    try await waitUntil { previous.retired }
    let graph = try XCTUnwrap(runtime.graph(for: studio.serverID))

    XCTAssertTrue(previous.retired)
    XCTAssertFalse(graph.imagePreviews === previous.imagePreviews)
    XCTAssertFalse(graph.gitPanelMemory === previous.gitPanelMemory)
    XCTAssertFalse(graph.fileTreePanelMemory === previous.fileTreePanelMemory)
  }

  func testNothingAskedBeforeADropActsAfterIt() async throws {
    let owner = ServerIdentity(serverID: "mini-installation", epoch: "old")
    let rows = ServerSessionSnapshot(rows: try twoWorkspaceRows())
    let transport = SessionPersistenceTransport(
      replies: [.layout("first", rows), .layout("first", rows)], identity: owner)
    let viewer = SessionPersistenceTransport(replies: [])
    let runtime = RemoteServersRuntime(client: .init(transport: viewer)) { _, epoch in
      try await Self.load(transport, epoch: epoch)
    }
    configure(runtime) { _ in RecordingClosePolicyTerminalRuntimeAdapter() }
    let savedID = UUID()
    runtime.apply(try listing(savedID, owner: owner), identity: viewer.identity)
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    let project = ServerResourceReference(serverID: owner.serverID, resourceID: "project")
    assertSuccess(runtime.dispatchSwitcherAction(.select(project), confirmation: .none))
    let graph = try XCTUnwrap(runtime.activeGraph)
    let delete = ActionRequest(
      id: "workspace.delete", payload: ["workspace_id": .string("project")])
    let asking = graph.standInPaneCreateServer()
    asking.confirmedDeletes = ["project"]
    let asked = try await graph.dispatchAsync(delete)
    guard case .requiresConfirmation(let prompt) = asked else {
      return XCTFail("Expected a confirmation, got \(asked)")
    }
    let route = try XCTUnwrap(
      runtime.actionRoute(ActionRequest(id: "workspace.create"), context: graph.actionContext()))
    let shown = runtime.switcherModel(local: .placeholder).selectedItem?.graphID
    let picked = try XCTUnwrap(
      runtime.copyPickerServers(origin: .init(owner: .server(owner.serverID), pane: nil)).first)
    XCTAssertTrue(picked.isCurrent())

    runtime.apply(try listing(savedID, owner: owner, connected: false), identity: viewer.identity)
    runtime.apply(try listing(savedID, owner: owner), identity: viewer.identity)
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    XCTAssertTrue(runtime.graph(for: owner.serverID) === graph)

    let server = graph.standInPaneCreateServer()
    server.confirmedDeletes = ["project"]
    let offline = ActionDispatchResult.unavailable(ForwardedWorkspaceGraph.offlineAction)
    XCTAssertFalse(picked.isCurrent())
    XCTAssertEqual(route.dispatch(.none), offline)
    XCTAssertEqual(
      runtime.dispatchSwitcherAction(
        .rename(project, name: "Late", graphID: shown), confirmation: .none), offline)
    let confirmed = try await graph.dispatchAsync(delete, confirmation: .confirmed(prompt.id))
    XCTAssertEqual(confirmed, offline)
    XCTAssertTrue(server.deletedWorkspaces.isEmpty)

    // Asked again on the new connection, the same prompt works.
    guard case .requiresConfirmation(let again) = try await graph.dispatchAsync(delete) else {
      return XCTFail("Expected the delete to ask again")
    }
    assertSuccess(try await graph.dispatchAsync(delete, confirmation: .confirmed(again.id)))
    XCTAssertEqual(server.deletedWorkspaces, ["project"])
  }

  func testThePopupFollowsARebuiltGraphAndEndsWithItsServer() async throws {
    let old = ServerIdentity(serverID: "mini-installation", epoch: "old")
    let new = ServerIdentity(serverID: "mini-installation", epoch: "new")
    let rows = ServerSessionSnapshot(rows: try SessionRestoreFixture.validTwoTabRows())
    let first = SessionPersistenceTransport(replies: [.layout("first", rows)], identity: old)
    let second = SessionPersistenceTransport(replies: [.layout("second", rows)], identity: new)
    let viewer = ServerIdentity(serverID: "local", epoch: "local-process")
    let local = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in }, defaultTerminalCWD: "/local-home",
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    let servers = RemoteServersRuntime(client: .init(transport: LocalRequestSpy())) { _, epoch in
      try await Self.load(epoch == "old" ? first : second, epoch: epoch)
    }
    local.remoteServers = servers
    configure(servers) { _ in RecordingClosePolicyTerminalRuntimeAdapter() }
    servers.onGraphsChanged = { local.panePopup.reconcile() }
    let id = UUID()
    servers.apply(try listing(id, owner: old), identity: viewer)
    try await waitUntil { servers.workspaceSections.first?.status == .connected }
    let previous = try XCTUnwrap(servers.graph(for: old.serverID))
    let workspaceID = previous.workspaceStore.selectedWorkspaceID
    assertSuccess(
      servers.dispatchSwitcherAction(
        .select(.init(serverID: old.serverID, resourceID: workspaceID.rawValue)),
        confirmation: .none))
    let pane = try XCTUnwrap(
      previous.workspaceStore.selectedTabStore.selectedTab?.paneContents.first?.id)
    local.panePopup.open(pane)
    XCTAssertEqual(previous.terminalRuntimeRegistry.popup.paneIDs, [pane])

    servers.apply(try listing(id, owner: new), identity: viewer)
    try await waitUntil { servers.workspaceSections.first?.status == .connected }
    let rebuilt = try XCTUnwrap(servers.graph(for: old.serverID))

    XCTAssertFalse(rebuilt === previous)
    XCTAssertEqual(previous.terminalRuntimeRegistry.popup.paneIDs, [])
    XCTAssertEqual(rebuilt.terminalRuntimeRegistry.popup.paneIDs, [pane])
    XCTAssertEqual(local.panePopup.current?.paneID, pane)

    servers.apply(try listing(nil, owner: new), identity: viewer)

    XCTAssertNil(local.panePopup.current)
    XCTAssertEqual(rebuilt.terminalRuntimeRegistry.popup.paneIDs, [])
  }

  func testTheFloatingPaneFollowsARebuiltGraphAndEndsWithItsServer() async throws {
    let old = ServerIdentity(serverID: "mini-installation", epoch: "old")
    let new = ServerIdentity(serverID: "mini-installation", epoch: "new")
    let rows = ServerSessionSnapshot(rows: try SessionRestoreFixture.validTwoTabRows())
    let first = SessionPersistenceTransport(replies: [.layout("first", rows)], identity: old)
    var second = first
    let viewer = ServerIdentity(serverID: "local", epoch: "local-process")
    let local = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in }, defaultTerminalCWD: "/local-home",
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    let servers = RemoteServersRuntime(client: .init(transport: LocalRequestSpy())) { _, epoch in
      try await Self.load(epoch == "old" ? first : second, epoch: epoch)
    }
    local.remoteServers = servers
    configure(servers) { _ in RecordingClosePolicyTerminalRuntimeAdapter() }
    servers.onGraphsChanged = { local.floatingPane.reconcile() }
    let id = UUID()
    servers.apply(try listing(id, owner: old), identity: viewer)
    try await waitUntil { servers.workspaceSections.first?.status == .connected }
    let previous = try XCTUnwrap(servers.graph(for: old.serverID))
    assertSuccess(
      servers.dispatchSwitcherAction(
        .select(.init(serverID: old.serverID, resourceID: "base")), confirmation: .none))
    let owner = previous.standInPaneCreateServer()
    defer { local.floatingPane.panel?.dismiss() }
    local.floatingPane.open()
    try await waitUntil { local.floatingPane.paneID != nil }
    let pane = try XCTUnwrap(local.floatingPane.paneID)
    let tab = try XCTUnwrap(previous.workspaceStore.selectedTabStore.floatingTabID)

    // The restarted server lists the floating tab as any other, in place of the second one.
    let listed = String(decoding: try JSONEncoder().encode(rows), as: UTF8.self)
      .replacingOccurrences(of: "tab-b", with: tab.rawValue)
      .replacingOccurrences(of: "pane-c", with: pane.rawValue)
    let restarted = try JSONDecoder().decode(ServerSessionSnapshot.self, from: Data(listed.utf8))
    second = SessionPersistenceTransport(replies: [.layout("second", restarted)], identity: new)
    servers.apply(try listing(id, owner: new), identity: viewer)
    try await waitUntil { servers.workspaceSections.first?.status == .connected }
    let rebuilt = try XCTUnwrap(servers.graph(for: old.serverID))

    XCTAssertFalse(rebuilt === previous)
    XCTAssertNil(previous.terminalRuntimeRegistry.floatingPaneID)
    XCTAssertEqual(rebuilt.terminalRuntimeRegistry.floatingPaneID, pane)
    XCTAssertEqual(rebuilt.workspaceStore.selectedTabStore.floatingTabID, tab)
    XCTAssertEqual(rebuilt.workspaceStore.selectedTabStore.visibleTabs.map(\.id), ["tab-a"])
    XCTAssertEqual(local.floatingPane.paneID, pane)

    servers.apply(try listing(nil, owner: new), identity: viewer)

    XCTAssertNil(local.floatingPane.paneID)
    XCTAssertNil(rebuilt.terminalRuntimeRegistry.floatingPaneID)
    XCTAssertTrue(owner.closedTabs.isEmpty)
  }
}

@MainActor
final class ForwardedOutageTests: XCTestCase {
  override func tearDown() {
    ForwardedOutage.delayForTesting = nil
    super.tearDown()
  }

  func testAShortDropShowsNothing() async throws {
    ForwardedOutage.delayForTesting = .milliseconds(20)
    let outage = ForwardedOutage()
    outage.setServerOffline(true)
    XCTAssertFalse(outage.isShown)
    outage.setServerOffline(false)

    try await Task.sleep(for: .milliseconds(40))
    XCTAssertFalse(outage.isShown)
  }

  func testTerminalsThatNoticeFirstAreCoveredBeforeTheRest() async throws {
    ForwardedOutage.delayForTesting = .zero
    let outage = ForwardedOutage()
    outage.setOfflineTerminals(["terminal"])
    for _ in 0..<200 where !outage.isShown { try await Task.sleep(for: .milliseconds(2)) }
    XCTAssertTrue(outage.covers("terminal"))
    XCTAssertFalse(outage.covers("preview"))

    outage.setServerOffline(true)
    XCTAssertTrue(outage.covers("preview"))

    // Terminals attach again a moment after the server is back.
    outage.setServerOffline(false)
    XCTAssertTrue(outage.covers("terminal"))
    XCTAssertFalse(outage.covers("preview"))
    outage.setOfflineTerminals([])
    XCTAssertFalse(outage.isShown)
  }
}

@MainActor
final class ForwardedReconnectGitTests: ForwardedGitWorkspaceTestCase {
  func testAReconnectKeepsGitAndReadsItAgain() async throws {
    let fixture = try await makeLocalGitFixture()
    let graph = try await connectedRemote(fixture)
    let git = try XCTUnwrap(graph.git)

    try fixture.applyListing(connected: false)
    XCTAssertEqual(ownerFiles(graph), ["owner.txt"])
    await fixture.remote.changeFile(to: "after.txt")
    try await reconnect(fixture)

    XCTAssertTrue(fixture.servers.activeGraph === graph)
    XCTAssertTrue(graph.git === git)
    try await waitUntil { self.ownerFiles(graph) == ["after.txt"] }
  }

  func testAGitWriteCaughtByADropDoesNotRunAfterIt() async throws {
    let (notices, bell) = recordingGitNotices()
    GitRuntimeComposition.notices = notices
    defer { GitRuntimeComposition.notices = nil }
    let fixture = try await makeLocalGitFixture()
    let graph = try await connectedRemote(fixture)
    await fixture.remote.pauseNextStage()
    addTeardownBlock { await fixture.remote.resumeStage() }
    assertSuccess(graph.dispatch(ActionRequest(id: "git.stage_all")))
    try await fixture.remote.waitForPausedStage()
    // Queued behind the stage.
    dispatchCapturedGitPanelAction(
      ActionRequest(id: "git.create_stash", payload: ["target": .string("tracked")]),
      context: graph.actionContext(), runtime: fixture.runtime,
      tracing: appActionTraceContext(runtime: fixture.runtime, recorder: AppLifecycleLogger.shared),
      completion: { _ in })
    let queue = try XCTUnwrap(graph.git).assembly.operationQueue
    try await waitUntil { await queue.pendingOperations().count == 2 }

    try fixture.applyListing(connected: false)
    try await reconnect(fixture)
    await fixture.remote.resumeStage()
    try await forceBackgroundRefresh(on: fixture.remote)

    try await waitUntil { bell.items.contains { $0.app == "Couldn't stash changes" } }
    let stashes = await fixture.remote.stashAttempts
    XCTAssertEqual(stashes, 0)
    let told = bell.items.filter { $0.app?.localizedCaseInsensitiveContains("stash") == true }
    XCTAssertEqual(told.map(\.app), ["Couldn't stash changes"])
    XCTAssertEqual(
      told.map(\.message), ["The connection dropped before this could start, so nothing changed."])
    // Nothing is left spinning: the same write is offered and runs again.
    try await waitUntil {
      if case .succeeded = graph.dispatch(ActionRequest(id: "git.stage_all")) { return true }
      return false
    }
    try await waitUntil { await fixture.remote.stagedPaths == ["--all", "--all"] }
  }

  func testAFetchQueuedWhenTheLinkDropsSaysNothingWasSent() async throws {
    try await assertAFetchCaughtByADropSaysNothingWasSent { fixture in
      try fixture.applyListing(connected: false)
      await fixture.remote.resumeStage()
    }
  }

  func testAFetchStillInItsChecksWhenTheLinkDropsSaysNothingWasSent() async throws {
    try await assertAFetchCaughtByADropSaysNothingWasSent { fixture in
      await fixture.remote.pauseNextRead(of: "refs/heads/main")
      await fixture.remote.resumeStage()
      try await fixture.remote.waitForPausedRefRead()
      try fixture.applyListing(connected: false)
      await fixture.remote.resumeRefRead()
    }
  }

  /// `drop` starts with the fetch queued behind a stage that is held up.
  private func assertAFetchCaughtByADropSaysNothingWasSent(
    _ drop: @MainActor (LocalGitFixture) async throws -> Void
  ) async throws {
    let (notices, bell) = recordingGitNotices()
    GitRuntimeComposition.remoteSyncNotifier = notices
    defer { GitRuntimeComposition.remoteSyncNotifier = nil }
    let fixture = try await makeLocalGitFixture()
    await fixture.remote.publishTrackingBranch()
    let graph = try await connectedRemote(fixture)
    await fixture.remote.pauseNextStage()
    addTeardownBlock {
      await fixture.remote.resumeStage()
      await fixture.remote.resumeRefRead()
    }
    assertSuccess(graph.dispatch(ActionRequest(id: "git.stage_all")))
    try await fixture.remote.waitForPausedStage()
    assertSuccess(
      try await graph.dispatchAsync(
        ActionRequest(id: "git.fetch", payload: ["remote": .string("origin")])))
    let queue = try XCTUnwrap(graph.git).assembly.operationQueue
    try await waitUntil { await queue.pendingOperations().count == 2 }

    try await drop(fixture)

    try await waitUntil { bell.items.first?.app == "Fetch failed" }
    XCTAssertEqual(
      bell.items.map(\.message),
      ["The connection dropped before this could start. Nothing was sent."])
    let commands = await fixture.remote.gitCommands
    XCTAssertFalse(commands.contains { $0.first == "fetch" })
  }

  func testADropWhileADiffPaneOpensSaysItMayStillOpen() async throws {
    var alerts: [String] = []
    let presenter = GestureFailurePresenter { title, message in alerts.append("\(title): \(message)") }
    try await GestureFailurePresenter.$override.withValue(presenter) {
      let fixture = try await makeLocalGitFixture()
      let graph = try await connectedRemote(fixture)
      graph.serveDiffOpens().store = { _ in
        try fixture.applyListing(connected: false)
        throw ServerServiceError.disconnected
      }
      dispatchCapturedGitPanelAction(
        ActionRequest(id: "git.open_diff_pane"), context: graph.actionContext(),
        runtime: fixture.runtime, tracing: ActionDispatchTraceContext(), completion: { _ in })
      try await waitUntil { !alerts.isEmpty }
    }
    XCTAssertEqual(
      alerts,
      [
        "Action not confirmed: The connection dropped before the server confirmed the action. "
          + "Check before you repeat it."
      ])
  }

  func testADropWhileADeleteIsStillPreparingItsQuestionIsReported() async throws {
    let alerts = try await alertsDeletingABranch { fixture, delete in
      await fixture.remote.pauseNextRead(of: "refs/heads")
      delete { _ in
        XCTFail("A dropped link must not ask")
        return false
      }
      try await fixture.remote.waitForPausedRefRead()
      try fixture.applyListing(connected: false)
      await fixture.remote.resumeRefRead()
    }
    XCTAssertEqual(alerts, [ForwardedWorkspaceGraph.offlineAction.reason])
  }

  func testADropNoticedOnlyOnceADeleteIsConfirmedIsReported() async throws {
    let alerts = try await alertsDeletingABranch { fixture, delete in
      delete { _ in
        // The dialog holds the main actor, so a drop behind it lands after the answer.
        Task { @MainActor in try fixture.applyListing(connected: false) }
        return true
      }
    }
    XCTAssertEqual(
      alerts, ["The connection dropped before this could start, so nothing changed."])
  }

  private func alertsDeletingABranch(
    _ drop: @MainActor (
      LocalGitFixture,
      _ delete: @MainActor (@escaping @MainActor (ActionConfirmationPrompt) -> Bool) -> Void
    ) async throws -> Void
  ) async throws -> [String] {
    var alerts: [String] = []
    let presenter = GestureFailurePresenter { _, message in alerts.append(message) }
    try await GestureFailurePresenter.$override.withValue(presenter) {
      let fixture = try await makeLocalGitFixture()
      await fixture.remote.setPaletteBranch("topic")
      let graph = try await connectedRemote(fixture)
      let model = try XCTUnwrap(graph.git?.store.model(for: "tab-a"))
      try await waitUntil {
        model.repositoryModel?.currentSnapshot.branches.contains { $0.displayName == "topic" } == true
      }
      addTeardownBlock { await fixture.remote.resumeRefRead() }
      try await drop(fixture) { confirm in
        XCTAssertNotNil(dispatchGitPanelActionIfAsync(
          ActionRequest(
            id: "git.delete_branch",
            payload: [
              "repository_id": .string("/repo"), "full_ref_name": .string("refs/heads/topic"),
              "object_id": .string(String(repeating: "a", count: 40)),
            ]),
          context: graph.actionContext(), runtime: fixture.runtime,
          tracing: appActionTraceContext(
            runtime: fixture.runtime, recorder: AppLifecycleLogger.shared),
          confirmAction: confirm))
      }
      try await waitUntil { !alerts.isEmpty }
    }
    return alerts
  }

  func testAnOfflineWindowPresentsKeptGitRowsUntilTheServerRestarts() async throws {
    let fixture = try await makeLocalGitFixture()
    _ = try await connectedRemote(fixture)

    try fixture.applyListing(connected: false)

    guard case .unavailable = fixture.runtime.workspaceServices else {
      return XCTFail("An offline server must offer no services")
    }
    XCTAssertEqual(presentedFiles(fixture), ["owner.txt"])

    try fixture.applyListing(epoch: "restarted")

    XCTAssertNil(presentedFiles(fixture))
  }

  func testARevertConfirmationCapturedBeforeADropIsRefusedAfterTheReturn() async throws {
    let fixture = try await makeLocalGitFixture()
    let graph = try await connectedRemote(fixture)
    let git = try XCTUnwrap(graph.git)
    // What the Changes list holds while its Revert dialog is open.
    let shown = try XCTUnwrap(git.store.model(for: "tab-a")?.state.resolvedContext)
    let asked = try XCTUnwrap(GitSidebarRevertSelection.make(context: shown, path: "owner.txt"))

    try fixture.applyListing(connected: false)
    let reads = await fixture.remote.gitRequests
    try await reconnect(fixture)
    try await waitUntil {
      let model = git.store.model(for: "tab-a")
      guard model?.isRetargeting == false, model?.executionBundle != nil else { return false }
      return await fixture.remote.gitRequests > reads
    }
    XCTAssertEqual(ownerFiles(graph), ["owner.txt"])

    XCTAssertNotNil(git.store.sidebarDiffProvider.revert?(asked.context, asked.files))
  }

  private func presentedFiles(_ fixture: LocalGitFixture) -> [String]? {
    guard case .resolved(let context) = displayedGitPanelState(runtime: fixture.runtime) else {
      return nil
    }
    return context.snapshot?.workingTree.changedFiles.map(\.path)
  }

  private func connectedRemote(_ fixture: LocalGitFixture) async throws -> ForwardedWorkspaceGraph {
    let rows = ServerSessionSnapshot(rows: try SessionRestoreFixture.validTwoTabRows())
    await fixture.remote.session?.shareLayout(rows, revision: "remote")
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    try await waitUntil { self.ownerFiles(graph) == ["owner.txt"] }
    return graph
  }

  private func reconnect(_ fixture: LocalGitFixture) async throws {
    try fixture.applyListing()
    try await waitUntil { fixture.servers.workspaceSections.first?.status == .connected }
  }

  private func ownerFiles(_ graph: ForwardedWorkspaceGraph) -> [String]? {
    graph.git?.store.model(for: "tab-a")?.state.resolvedContext?.snapshot?.workingTree.changedFiles
      .map(\.path)
  }
}
