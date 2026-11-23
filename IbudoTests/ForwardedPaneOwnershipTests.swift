import AppKit
import Darwin
import Foundation
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest
import os

@testable import IbudoAppShell
@testable import IbudoTerminalRuntime

@MainActor
final class ForwardedPaneOwnershipTests: XCTestCase {
  private let ids = PaneContentIDGenerator.deterministic(prefix: "shared")
  private let trace = RuntimeTraceRecorder(lineSink: { _ in })

  func testForwardedClipboardAndDropDeliverTextButNeverViewerFiles() async throws {
    let owner = OwnerPaneService(rows: try SessionRestoreFixture.validTwoTabRows())
    let socket = try TerminalAttachFixture(owner: owner.identity, capturesInput: true)
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .forwarded(.init(
        socketPath: socket.path, pinnedServerID: owner.identity.serverID,
        expectedEpoch: owner.identity.epoch)),
      makeServerStatusView: { _, _, _ in NSView() })
    let graph = try makeGraph(await load(owner), adapter: adapter)
    defer { graph.retire() }
    graph.isDisplayed = true
    let ordinary = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first { $0.kind == .terminal })
    let connect = ActionRequest(id: "ssh.connect_profile", payload: [
      "profile_id": .string(OwnerPaneService.profileID.uuidString)
    ])
    XCTAssertSuccess(try await graph.dispatchAsync(connect))
    let managed = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first { $0.kind == .sshTerminal })

    let clipboard = AppKitTerminalPasteboard()
    let original = try XCTUnwrap(clipboard.snapshot())
    defer { XCTAssertTrue(clipboard.restore(original)) }
    let drag = ClipboardTestDrag()
    defer { drag.draggingPasteboard.releaseGlobally() }
    let path = URL(fileURLWithPath: "/viewer/Test File.txt")

    for pane in [ordinary, managed] {
      try await wait("terminal prepared for \(pane.kind)") { adapter.handles[pane.id] != nil }
      let handle = try XCTUnwrap(adapter.handles[pane.id])
      let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
        styleMask: [.borderless], backing: .buffered, defer: true)
      window.contentView?.addSubview(handle.view)
      handle.view.frame = try XCTUnwrap(window.contentView?.bounds)
      defer { handle.view.removeFromSuperview() }
      try await wait("ready for clipboard input in \(pane.kind)") {
        handle.localServerSession?.acceptsInput == true
      }

      NSPasteboard.general.clearContents()
      XCTAssertTrue(NSPasteboard.general.writeObjects([path as NSURL]))
      XCTAssertTrue(drag.draggingPasteboard.writeObjects([path as NSURL]))
      handle.view.paste(nil)
      _ = handle.view.performBindingAction("paste_from_clipboard")
      XCTAssertEqual(handle.view.draggingEntered(drag), [])
      XCTAssertFalse(handle.view.performDragOperation(drag))

      drag.draggingPasteboard.clearContents()
      XCTAssertTrue(drag.draggingPasteboard.setData(Data(), forType: .png))
      XCTAssertEqual(handle.view.draggingEntered(drag), [])
      drag.draggingPasteboard.clearContents()
      XCTAssertTrue(drag.draggingPasteboard.setString("drop-sentinel", forType: .string))
      // A copy that offers text and an image delivers the text.
      XCTAssertTrue(drag.draggingPasteboard.setData(Data([0]), forType: .png))
      XCTAssertEqual(handle.view.draggingEntered(drag), .copy)
      XCTAssertTrue(handle.view.performDragOperation(drag))

      XCTAssertTrue(clipboard.writeString("paste-sentinel"))
      XCTAssertTrue(NSPasteboard.general.setData(Data([0]), forType: .png))
      XCTAssertEqual(NSPasteboard.general.string(forType: .string), "paste-sentinel")
      handle.view.paste(nil)
      let terminalID = try XCTUnwrap(handle.localServerSession?.terminalID)
      try await wait("clipboard input in \(pane.kind)") {
        socket.input(for: terminalID).hasSuffix("paste-sentinel")
      }
      XCTAssertEqual(socket.input(for: terminalID), "drop-sentinelpaste-sentinel", "\(pane.kind)")
      drag.draggingPasteboard.clearContents()
    }
  }

  func testThisMacClipboardAndDropStillDeliverFinderPaths() async throws {
    let received = OSAllocatedUnfairLock(initialState: Data())
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: "/dev/null")
    let paneID = PaneContentID("local")
    _ = adapter.prepare(.init(
      workspaceTabID: "local-tab", paneContentID: paneID, paneIndex: 0, requestedCWD: "/"))
    let handle = try XCTUnwrap(adapter.handles[paneID])
    // Capture terminal input in memory before attaching the view, without launching a helper.
    handle.localServerSession?.retire()
    handle.localServerSession = nil
    let view = handle.view
    var configuration = view.configuration
    configuration.backend = .inMemory(.init(
      write: { bytes in received.withLock { $0.append(bytes) } }, resize: { _ in }))
    view.configuration = configuration
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.borderless], backing: .buffered, defer: true)
    window.contentView?.addSubview(view)
    view.frame = try XCTUnwrap(window.contentView?.bounds)
    defer { view.removeFromSuperview() }

    let clipboard = AppKitTerminalPasteboard()
    let original = try XCTUnwrap(clipboard.snapshot())
    defer { XCTAssertTrue(clipboard.restore(original)) }
    let drag = ClipboardTestDrag()
    defer { drag.draggingPasteboard.releaseGlobally() }
    let path = URL(fileURLWithPath: "/viewer/Test.txt")
    NSPasteboard.general.clearContents()
    XCTAssertTrue(NSPasteboard.general.writeObjects([path as NSURL]))
    XCTAssertTrue(drag.draggingPasteboard.writeObjects([path as NSURL]))
    view.paste(nil)
    XCTAssertEqual(view.draggingEntered(drag), .copy)
    XCTAssertTrue(view.performDragOperation(drag))
    try await wait("both This Mac paths") {
      received.withLock { String(decoding: $0, as: UTF8.self) } == path.path + path.path
    }
  }

  func testRetiredGraphIgnoresQueuedBrowserPreparationFailure() async throws {
    let owner = OwnerPaneService(rows: try SessionRestoreFixture.validTwoTabRows())
    let graph = try makeGraph(await load(owner))
    graph.isDisplayed = true
    XCTAssertSuccess(graph.dispatch(ActionRequest(id: "browser.open_url")))
    let tab = try XCTUnwrap(graph.workspaceStore.selectedTabStore.selectedTab)
    var pane = try XCTUnwrap(tab.paneContents.first { $0.kind == .browser })
    pane.browserContext = BrowserPaneContext(
      currentURL: URL(string: "https://example.invalid"), profileID: try BrowserProfileID("missing")
    )
    let render = graph.browserCoordinator.paneContentRenderer(
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      canDispatch: { _, _ in false }, attemptPendingFocus: { _ in nil })
    _ = render(
      PaneContentRenderRequest(
        workspaceTabID: tab.id, paneContentID: pane.id, displayIndex: pane.displayIndex,
        title: pane.effectiveTitle, kind: pane.kind, paneContent: pane, isKeyboardFocused: false))
    graph.retire()
    try await Task.sleep(for: .milliseconds(50))
    let kept = graph.workspaceStore.selectedTabStore.selectedTab?.paneContents
      .first { $0.id == pane.id }
    XCTAssertNil(kept?.browserContext?.lastError)
  }

  func testSwitcherDeletesWorkspaceAfterManagedSSHOwnerAcknowledgesClose() async throws {
    try await checkSwitcherManagedDeletion(goOffline: false)
  }

  func testSwitcherKeepsWorkspaceWhenOwnerGoesOfflineBeforeCloseAcknowledgment() async throws {
    try await checkSwitcherManagedDeletion(goOffline: true)
  }

  func testManagedWorkspaceDeletionRefusesPeerTabAfterAcknowledgedClose() async throws {
    try await checkSwitcherManagedDeletion(goOffline: false, peerAddsTab: true)
  }

  private func checkSwitcherManagedDeletion(goOffline: Bool, peerAddsTab: Bool = false) async throws {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let viewer = ViewerPaneService()
    let local = try makeLocal(rows, service: viewer)
    let owner = OwnerPaneService(
      rows: rows, pauseCloseReply: goOffline || peerAddsTab, liveLayout: peerAddsTab)
    let socket = try TerminalAttachFixture(owner: owner.identity)
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .forwarded(
        .init(
          socketPath: socket.path, pinnedServerID: owner.identity.serverID,
          expectedEpoch: owner.identity.epoch)),
      makeServerStatusView: { _, _, _ in NSView() })
    let loaded = try await load(owner)
    let servers = RemoteServersRuntime(client: .init(transport: viewer)) { _, _ in loaded }
    local.remoteServers = servers
    servers.configureWorkspaceLoading(
      viewStateRoot: makeViewStateRoot(), configuration: nil, trace: trace,
      adapter: { _ in adapter })
    let savedID = UUID().uuidString
    func listing(online: Bool) throws -> RemoteServersSnapshot {
      var row: [String: Any] = [
        "id": savedID, "profileID": OwnerPaneService.profileID.uuidString,
        "displayName": "Owner", "installationID": owner.identity.serverID,
        "status": online ? "connected" : "offline",
      ]
      if online { row["endpoint"] = ["socketPath": socket.path, "epoch": owner.identity.epoch] }
      return try JSONDecoder().decode(
        RemoteServersSnapshot.self,
        from:
          JSONSerialization.data(withJSONObject: [
            "local": ["hostname": "viewer", "protocolVersion": 3],
            "servers": [row],
          ]))
    }
    let viewerIdentity = ServerIdentity(serverID: "viewer", epoch: "viewer-epoch")
    servers.apply(try listing(online: true), identity: viewerIdentity)
    try await wait("connected graph") {
      servers.connectedGraph(for: owner.identity.serverID) != nil
    }
    XCTAssertSuccess(
      servers.dispatchSwitcherAction(
        .create(serverID: owner.identity.serverID), confirmation: .none))
    let graph = try XCTUnwrap(servers.activeGraph)
    defer { graph.retire() }
    _ = graph.selectedSurface()
    let workspaceID = graph.workspaceStore.selectedWorkspaceID
    let target = ServerResourceReference(
      serverID: owner.identity.serverID, resourceID: workspaceID.rawValue)
    XCTAssertSuccess(
      try await graph.dispatchAsync(
        ActionRequest(
          id: "ssh.connect_profile",
          payload: ["profile_id": .string(OwnerPaneService.profileID.uuidString)])))
    let pane = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents
        .first { $0.kind == .sshTerminal })
    try await attach(pane.id, adapter: adapter, socket: socket, count: 1)

    let action = WorkspaceSwitcherAction.delete(target, graphID: graph.id)
    let initial = servers.dispatchSwitcherAction(action, confirmation: .none)
    guard case .requiresConfirmation(let prompt) = initial else {
      return XCTFail("Expected workspace deletion confirmation, got \(initial)")
    }
    let beforeConfirmation = await owner.closed
    XCTAssertEqual(beforeConfirmation, 0)
    var failure: String?
    if peerAddsTab {
      graph.sessionPersistenceCoordinator.onLayoutRetryRefused = { failure = $0 }
    }
    XCTAssertSuccess(
      servers.dispatchSwitcherAction(
        action, confirmation: .confirmed(prompt.id), reportDeleteFailure: { failure = $0 }))
    if goOffline {
      try await wait("held close reply") { await owner.hasHeldCloseReply }
      servers.apply(try listing(online: false), identity: viewerIdentity)
      await owner.resumeCloseReply()
      try await wait("offline deletion feedback") { failure != nil }
      XCTAssertEqual(failure, ForwardedWorkspaceGraph.offlineAction.reason)
    } else if peerAddsTab {
      try await wait("held close reply") { await owner.hasHeldCloseReply }
      let saved = await owner.layout.submissions.last?.snapshot
      let committed = try XCTUnwrap(saved).storageRows
      let plan = try SessionRestorePlanner(defaultTerminalCWD: "/owner")
        .plan(from: committed, restoreOnStartup: .lastSession)
      let peer = WorkspaceStore(
        restoredWorkspaces: try XCTUnwrap(AppShellRestorer.restoredWorkspaceRecords(from: plan)),
        selectedWorkspaceID: workspaceID)
      guard case .created(let tab) = peer.selectedTabStore.createTab() else {
        return XCTFail("Could not add the peer's tab")
      }
      let peerRows = try SessionSnapshotProjection().snapshot(
        from: peer, selectedWindowID: "main-window", now: committed.updatedAt)
      await owner.layout.setReplies([
        .conflict, .layout("peer", .init(rows: peerRows), resetCounter: 0)
      ])
      await owner.resumeCloseReply()
      try await wait("changed target feedback") { failure != nil }
      XCTAssertEqual(failure, "The target gained a tab or pane. Confirm the close again.")
      XCTAssertNotNil(graph.workspaceStore.workspace(containingTabID: tab))
      let kept = graph.workspaceStore.workspace(containingPaneContentID: pane.id)?
        .tabStore.tabs.flatMap(\.paneContents).first { $0.id == pane.id }
      XCTAssertEqual(kept?.sshTerminalContext?.closePending, true)
    } else {
      try await wait("saved workspace deletion") {
        await owner.layout.submissions.last?.snapshot?.workspaces.contains {
          $0.id == workspaceID.rawValue
        } == false
      }
      XCTAssertNil(failure)
    }
    try await wait("managed viewer detached") { socket.detaches == 1 }
    let closes = await owner.closed
    let viewerRequests = await viewer.methods
    XCTAssertEqual(closes, 1)
    XCTAssertEqual(viewerRequests, [])
    XCTAssertEqual(graph.workspaceStore.workspaces.contains { $0.id == workspaceID }, goOffline || peerAddsTab)
    if peerAddsTab { return }
    let saved = await owner.layout.submissions.last?.snapshot
    XCTAssertEqual(saved?.workspaces.contains { $0.id == workspaceID.rawValue }, goOffline)
  }

  func testBrowserPaneUsesTheRemoteLayoutAfterSwitchingToThisMac() async throws {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let local = try makeLocal(rows)
    XCTAssertSuccess(
      local.actionDispatcher.dispatch(
        ActionRequest(id: "browser.open_url"), context: local.currentActionContext()))
    let localPanes = try XCTUnwrap(local.workspaceTabStore.selectedTab?.paneContents)
    let localBrowser = try XCTUnwrap(localPanes.first { $0.kind == .browser })

    let owner = OwnerPaneService(rows: rows)
    let loaded = try await load(owner)
    let factory = TestBrowserWebViewFactory()
    let graph = try makeGraph(loaded, browserFactory: factory)
    defer { graph.retire() }
    graph.isDisplayed = true
    _ = graph.selectedSurface()
    XCTAssertSuccess(graph.dispatch(ActionRequest(id: "browser.open_url")))
    let pane = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first { $0.kind == .browser })
    XCTAssertEqual(pane.id, localBrowser.id)
    try await wait("initial browser layout") {
      await owner.layout.submissions.last?.snapshot?.paneTabs.contains {
        $0.id == pane.id.rawValue && $0.kind == "browser"
      } == true
    }

    let navigation = ActionRequest(
      id: "browser.open_url",
      payload: [
        "pane_id": .string(pane.id.rawValue), "url": .string("https://example.invalid/first"),
      ])
    XCTAssertSuccess(graph.dispatch(navigation))
    let webView = try XCTUnwrap(factory.webViews.first)
    let callback = try XCTUnwrap(webView.metadataHandler)
    graph.isDisplayed = false
    local.remoteServers.activateLocal()
    callback(
      BrowserRuntimeMetadata(
        paneContentID: pane.id, profileID: .default,
        navigationGeneration: webView.navigationGeneration,
        url: URL(string: "https://example.invalid/late"), title: "Late owner page",
        isLoading: false,
        estimatedProgress: 1, canGoBack: true, canGoForward: false, committed: true))
    XCTAssertEqual(local.workspaceTabStore.selectedTab?.paneContents, localPanes)
    XCTAssertEqual(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first { $0.id == pane.id }?
        .browserContext?.currentURL?.absoluteString, "https://example.invalid/late")
    try await wait("browser navigation layout") {
      await owner.layout.submissions.last?.snapshot?.paneTabs.contains {
        $0.id == pane.id.rawValue && $0.payload.contains("example.invalid")
          && $0.payload.contains("late")
      } == true
    }
  }

  func testManagedSSHConnectResolvesTheProfileThroughTheRemoteOwner() async throws {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let localService = ViewerPaneService()
    let local = try makeLocal(rows, service: localService)
    XCTAssertSuccess(
      local.actionDispatcher.dispatch(
        ActionRequest(id: "browser.open_url"), context: local.currentActionContext()))
    let localPanes = try XCTUnwrap(local.workspaceTabStore.selectedTab?.paneContents)
    let duplicate = try XCTUnwrap(localPanes.first { $0.kind == .browser })

    let owner = OwnerPaneService(rows: rows)
    let socket = try TerminalAttachFixture(owner: owner.identity)
    let connection = ServerConnection.forwarded(
      .init(
        socketPath: socket.path, pinnedServerID: owner.identity.serverID,
        expectedEpoch: owner.identity.epoch))
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: connection, makeServerStatusView: { _, _, _ in NSView() })
    let loaded = try await load(owner)
    let root = makeViewStateRoot()
    let graph = try makeGraph(loaded, adapter: adapter, viewStateRoot: root)
    defer { graph.retire() }
    graph.isDisplayed = true
    _ = graph.selectedSurface()
    let profileRequest = ActionRequest(
      id: "ssh.connect_profile",
      payload: [
        "profile_id": .string(OwnerPaneService.profileID.uuidString)
      ])
    XCTAssertSuccess(try await graph.dispatchAsync(profileRequest))
    let pane = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents
        .first { $0.kind == .sshTerminal })
    XCTAssertEqual(pane.id, duplicate.id)

    try await attach(pane.id, adapter: adapter, socket: socket, count: 1)
    let submissions = await owner.layout.submissions
    let savedPayloads = submissions.compactMap { submission in
      submission.snapshot?.paneTabs.first { $0.id == pane.id.rawValue }?.payload
    }
    XCTAssertTrue(savedPayloads.contains { $0.contains("pendingServerConnection") })
    XCTAssertTrue(savedPayloads.contains { $0.contains("serverResource") })
    let remoteSnapshot = try XCTUnwrap(submissions.last?.snapshot)
    let remoteRevision = "layout-\(submissions.count - 1)"

    graph.isDisplayed = false
    try await wait("switch-away detach") { socket.detaches == 1 }
    let callsBeforeReturn = await owner.connectionReads
    try await Task.sleep(for: .milliseconds(550))
    let callsWhileHidden = await owner.connectionReads
    XCTAssertEqual(callsBeforeReturn, callsWhileHidden)
    XCTAssertEqual(socket.operations.filter { $0 == "terminate" }, [])

    graph.isDisplayed = true
    try await attach(pane.id, adapter: adapter, socket: socket, count: 2)
    graph.retire()
    try await wait("retirement detach") { socket.detaches == 2 }
    let closesAfterRetire = await owner.closed
    XCTAssertEqual(closesAfterRetire, 0)

    let restoredRows = try JSONDecoder().decode(
      ServerSessionService.ReadResult.self,
      from:
        JSONSerialization.data(withJSONObject: [
          "snapshot": JSONSerialization.jsonObject(with: JSONEncoder().encode(remoteSnapshot)),
          "sessionRevision": remoteRevision, "resetTerminals": [],
        ]))
    let restoredLayout = ServerServiceResult(value: restoredRows, cursor: loaded.layout.cursor)
    let restored = try makeGraph(
      (loaded.handshake, loaded.service, restoredLayout), adapter: adapter, viewStateRoot: root)
    defer { restored.retire() }
    let restoredPane = restored.workspaceStore.selectedTabStore.tabs
      .flatMap(\.paneContents).first { $0.id == pane.id }
    XCTAssertNotNil(restoredPane?.sshTerminalContext?.serverResource)
    restored.isDisplayed = true
    try await attach(pane.id, adapter: adapter, socket: socket, count: 3)
    restored.suspend()
    let offline = try await restored.dispatchAsync(profileRequest)
    XCTAssertEqual(offline, .unavailable(ForwardedWorkspaceGraph.offlineAction))
    XCTAssertEqual(
      restored.dispatch(ActionRequest(id: "browser.open_url")),
      .unavailable(ForwardedWorkspaceGraph.offlineAction))
    try await wait("offline detach") { socket.detaches == 3 }
    restored.retire()

    let closeRequest = ActionRequest(id: "pane.close", payload: [
      "workspace_tab_id": .string(restored.workspaceStore.selectedTabStore.selectedTabID.rawValue),
      "pane_id": .string(pane.id.rawValue),
    ])
    await owner.omitCloseAndConnect()
    let readOnly = try makeGraph(
      (try await ServerServiceClient(transport: owner).handshake(), loaded.service, restoredLayout),
      adapter: adapter, viewStateRoot: root)
    defer { readOnly.retire() }
    readOnly.isDisplayed = true
    _ = try XCTUnwrap(readOnly.selectedSurface())
    try await attach(pane.id, adapter: adapter, socket: socket, count: 4)
    let beforeClose = await owner.methods
    let refusedClose = try await readOnly.dispatchAsync(closeRequest)
    if case .failed(let failure) = refusedClose {
      XCTAssertEqual(failure.diagnostic.diagnosticCode, "managed_ssh_close_unsupported")
    } else {
      XCTFail("Expected unsupported owner close, received \(refusedClose)")
    }
    let afterClose = await owner.methods
    XCTAssertEqual(afterClose, beforeClose)
    XCTAssertNotNil(readOnly.workspaceStore.workspace(containingPaneContentID: pane.id))
    readOnly.retire()
    try await wait("read-only detach") { socket.detaches == 4 }

    await owner.advertiseClose()
    let reconnected = try makeGraph(
      (try await ServerServiceClient(transport: owner).handshake(), loaded.service, restoredLayout),
      adapter: adapter, viewStateRoot: root)
    defer { reconnected.retire() }
    reconnected.isDisplayed = true
    try await attach(pane.id, adapter: adapter, socket: socket, count: 5)
    let beforeConnect = await owner.methods
    let refusedConnect = try await reconnected.dispatchAsync(profileRequest)
    guard case .unavailable = refusedConnect else {
      return XCTFail("Expected connect to be unavailable, received \(refusedConnect)")
    }
    let afterConnect = await owner.methods
    XCTAssertEqual(afterConnect, beforeConnect)
    let surface = try XCTUnwrap(reconnected.selectedSurface())
    XCTAssertSuccess(surface.requestCloseFromBonsplitTabChrome(paneContentID: pane.id))
    try await wait("pane close") {
      reconnected.workspaceStore.workspace(containingPaneContentID: pane.id) == nil
    }
    try await wait("explicit close detach") { socket.detaches == 5 }
    let closes = await owner.closed
    let connects = await owner.connected
    let localCalls = await localService.methods
    XCTAssertEqual(closes, 1)
    XCTAssertEqual(connects, 1)
    XCTAssertTrue(localCalls.isEmpty)
    XCTAssertEqual(local.workspaceTabStore.selectedTab?.paneContents, localPanes)
    XCTAssertFalse(socket.operations.contains("terminate"))
  }

  func testPaletteConnectOpensManagedSSHOnlyOnTheProfileOwner() async throws {
    let processState = FilesFixtureProcessState()
    defer { processState.restore() }
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let viewer = ViewerPaneService()
    let local = try makeLocal(rows, service: viewer)
    let localPanes = local.workspaceTabStore.selectedTab?.paneContents
    let oldOwner = OwnerPaneService(
      rows: rows, listsProfiles: true, omittedMethods: ["ssh.connect", "ssh.profiles.update"])
    let owner = OwnerPaneService(rows: rows, listsProfiles: true, epoch: "updated-epoch")
    let socket = try TerminalAttachFixture(owner: owner.identity)
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .forwarded(
        .init(
          socketPath: socket.path, pinnedServerID: owner.identity.serverID,
          expectedEpoch: owner.identity.epoch)),
      makeServerStatusView: { _, _, _ in NSView() })
    let loaded = try await load(owner)
    let oldLayout = try await load(oldOwner)
    let servers = RemoteServersRuntime(client: .init(transport: viewer)) { _, epoch in
      epoch == oldOwner.identity.epoch ? oldLayout : loaded
    }
    local.remoteServers = servers
    servers.configureWorkspaceLoading(
      viewStateRoot: makeViewStateRoot(), configuration: nil, trace: trace,
      adapter: { _ in adapter })
    let savedID = UUID()
    let viewerIdentity = ServerIdentity(serverID: "viewer", epoch: "viewer-epoch")
    func listing(epoch: String) throws -> RemoteServersSnapshot {
      try JSONDecoder().decode(
      RemoteServersSnapshot.self,
      from: JSONSerialization.data(withJSONObject: [
        "local": ["hostname": "viewer", "protocolVersion": 3],
        "servers": [
          [
            "id": savedID.uuidString, "profileID": OwnerPaneService.profileID.uuidString,
            "displayName": "Owner", "installationID": owner.identity.serverID,
            "status": "connected",
            "endpoint": ["socketPath": socket.path, "epoch": epoch],
          ]
        ],
      ]))
    }
    servers.apply(try listing(epoch: oldOwner.identity.epoch), identity: viewerIdentity)
    try await wait("connected graph") {
      servers.connectedGraph(for: owner.identity.serverID) != nil
    }
    let oldGraph = try XCTUnwrap(servers.connectedGraph(for: owner.identity.serverID))
    defer { servers.activeGraph?.retire() }
    XCTAssertSuccess(
      servers.dispatchSwitcherAction(
        .select(
          .init(
            serverID: oldGraph.serverID,
            resourceID: oldGraph.workspaceStore.selectedWorkspaceID.rawValue)),
        confirmation: .none))
    await oldGraph.panels.profiles.waitForPendingLoadForTesting()
    if case .loaded(let oldProfiles) = oldGraph.panels.profiles.snapshot {
      XCTAssertTrue(oldProfiles.validProfiles.contains { $0.id == OwnerPaneService.profileID })
    } else {
      XCTFail("Profile listing depends on an unrelated profile mutation")
    }
    let before = await oldOwner.methods
    let request = ActionRequest(id: "ssh.connect_profile", payload: [
      "profile_id": .string(OwnerPaneService.profileID.uuidString),
    ])
    let palette = local.commandPaletteController
    defer { if palette.isOpen { palette.close() } }
    palette.open(context: oldGraph.actionContext())
    palette.updateQuery("Fixture owner")
    await palette.waitForPendingSearchForTesting()
    XCTAssertFalse(palette.flatRows.contains {
      $0.primaryAction.actionID == request.id && $0.primaryAction.enabled
    })
    palette.close()
    let result = try await local.actionDispatcher.dispatchAsync(
      request, context: oldGraph.actionContext())
    guard case .unavailable = result else {
      return XCTFail("Connect accepted without ssh.connect: \(result)")
    }
    let after = await oldOwner.methods
    XCTAssertEqual(after, before)
    let viewerBefore = await viewer.methods
    XCTAssertEqual(viewerBefore, [])

    servers.apply(try listing(epoch: owner.identity.epoch), identity: viewerIdentity)
    try await wait("updated owner") {
      servers.activeGraph?.handshake.cursor.identity == owner.identity
    }
    let graph = try XCTUnwrap(servers.activeGraph)
    await graph.panels.profiles.waitForPendingLoadForTesting()
    palette.open(context: graph.actionContext())
    palette.updateQuery("Fixture owner")
    await palette.waitForPendingSearchForTesting()
    let row = try XCTUnwrap(palette.selectedRow)
    XCTAssertEqual(row.primaryAction.actionID, "ssh.connect_profile")
    XCTAssertEqual(
      row.primaryAction.payload?["profile_id"], .string(OwnerPaneService.profileID.uuidString))
    XCTAssertTrue(row.primaryAction.enabled)
    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    try await wait("managed pane on owner") {
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.contains {
        $0.sshTerminalContext?.serverResource?.owner == owner.identity
      } == true
    }
    let profileReads = await owner.profileReads
    let connects = await owner.connected
    let viewerRequests = await viewer.methods
    XCTAssertGreaterThan(profileReads, 0)
    XCTAssertEqual(connects, 1)
    XCTAssertEqual(viewerRequests, [])
    XCTAssertEqual(local.workspaceTabStore.selectedTab?.paneContents, localPanes)
  }

  private func makeLocal(
    _ rows: SessionRowSnapshot, service: ViewerPaneService = ViewerPaneService()
  ) throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture, configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      sshService: ServerSSHService(client: .init(transport: service)),
      restorePlan: SessionRestorePlanner(defaultTerminalCWD: "/viewer").plan(
        from: rows, restoreOnStartup: .lastSession),
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() },
      paneContentIDGenerator: ids)
  }

  private func load(_ owner: OwnerPaneService) async throws -> RemoteServersRuntime.LayoutLoad {
    let client = ServerServiceClient(transport: owner)
    let handshake = try await client.handshake()
    let loaded = try await ServerSessionService.loadForwarded(
      client: client, handshake: handshake, expectedEpoch: owner.identity.epoch)
    return (handshake, loaded.service, loaded.layout)
  }

  private func makeGraph(
    _ loaded: RemoteServersRuntime.LayoutLoad,
    adapter: TerminalRuntimeAdapter = RecordingClosePolicyTerminalRuntimeAdapter(),
    browserFactory: any BrowserWebViewFactory = TestBrowserWebViewFactory(),
    viewStateRoot: URL? = nil
  ) throws -> ForwardedWorkspaceGraph {
    return try ForwardedWorkspaceGraph(
      handshake: loaded.handshake, service: loaded.service, layout: loaded.layout.value,
      viewStateRoot: viewStateRoot ?? makeViewStateRoot(),
      configuration: nil, trace: trace, adapter: adapter,
      onWriteFailure: { XCTFail("Layout write failed: \($0)") },
      onOffline: {}, onReconnect: {}, browserWebViewFactory: browserFactory,
      paneContentIDGenerator: ids)
  }

  private func makeViewStateRoot() -> URL {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    return root
  }

  private func attach(
    _ paneID: PaneContentID, adapter: GhosttyTerminalRuntimeAdapter,
    socket: TerminalAttachFixture, count: Int
  ) async throws {
    try await wait("preparation \(count)") { adapter.handles[paneID]?.localServerSession != nil }
    let session = try XCTUnwrap(adapter.handles[paneID]?.localServerSession)
    session.attachSurface()
    session.resizeRequested(
      .init(
        columns: 80, rows: 24, widthPixels: 640, heightPixels: 384,
        cellWidthPixels: 8, cellHeightPixels: 16))
    session.acknowledge(columns: 80, rows: 24)
    try await wait("attach \(count)") { socket.attaches.count == count }
    let frame = try XCTUnwrap(socket.attaches.last)
    XCTAssertEqual(frame["terminalID"] as? String, "ssh-\(OwnerPaneService.connectionID)")
    XCTAssertEqual(
      frame["managed"] as? [String: String],
      [
        "connectionID": OwnerPaneService.connectionID, "generation": OwnerPaneService.generation,
      ])
    for key in ["environment", "command", "cwd", "hostDefaults", "recreate"] {
      XCTAssertNil(frame[key])
    }
  }

  private func wait(
    _ description: String, _ predicate: () async -> Bool, file: StaticString = #filePath,
    line: UInt = #line
  ) async throws {
    for _ in 0..<200 {
      if await predicate() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Fixture did not observe \(description)", file: file, line: line)
  }

  private func XCTAssertSuccess(
    _ result: ActionDispatchResult, file: StaticString = #filePath, line: UInt = #line
  ) {
    guard case .succeeded = result else {
      return XCTFail("Action failed: \(result)", file: file, line: line)
    }
  }
}

private actor ViewerPaneService: ServerServiceTransport {
  private(set) var methods: [String] = []

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let call = try XCTUnwrap(jsonObject(request)["service"] as? [String: Any])
    methods.append(try XCTUnwrap(call["method"] as? String))
    throw ServerServiceError.unsupported
  }
}

private actor OwnerPaneService: ServerServiceTransport {
  static let profileID = UUID()
  static let connectionID = UUID().uuidString
  static let generation = UUID().uuidString
  let identity: ServerIdentity
  private(set) var methods: [String] = []
  let layout: SessionPersistenceTransport
  private(set) var connected = 0
  private(set) var closed = 0
  private(set) var connectionReads = 0
  private(set) var profileReads = 0
  private let listsProfiles: Bool
  private var omittedMethods: Set<String>

  private struct Operation {
    let method: String
    var input = Data()
    var output: Data?
  }
  private var operations: [String: Operation] = [:]
  private var connection: ServerSSHConnectionResource?
  private let pauseCloseReply: Bool
  private let liveLayout: Bool
  private var closeReply: CheckedContinuation<Void, Never>?
  var hasHeldCloseReply: Bool { closeReply != nil }

  init(
    rows: SessionRowSnapshot, pauseCloseReply: Bool = false, liveLayout: Bool = false,
    listsProfiles: Bool = false, omittedMethods: Set<String> = [], epoch: String = "remote-epoch"
  ) {
    identity = ServerIdentity(serverID: "remote-owner", epoch: epoch)
    self.listsProfiles = listsProfiles
    self.omittedMethods = omittedMethods
    self.pauseCloseReply = pauseCloseReply
    self.liveLayout = liveLayout
    let replies =
      [.layout("initial", ServerSessionSnapshot(rows: rows), resetCounter: liveLayout ? 0 : nil)]
      + (1...20).map { SessionPersistenceTransport.Reply.mutation("layout-\($0)") }
    layout = SessionPersistenceTransport(replies: replies, identity: identity)
  }

  func omitCloseAndConnect() { omittedMethods.formUnion(["ssh.close", "ssh.connect"]) }

  func advertiseClose() { omittedMethods.remove("ssh.close") }

  func resumeCloseReply() {
    closeReply?.resume()
    closeReply = nil
  }

  static func info(liveLayout: Bool = false) -> [String: Any] {
    [
      "hostname": "owner", "home": "/owner", "os": "darwin", "hostDefaults": true,
      "sessionLayoutCleanup": liveLayout,
      "methods": Array(
        ServerSessionService.methods.union([
          "ssh.profiles.read", "ssh.connections.read", "ssh.connections.operation",
          "ssh.exchange.begin", "ssh.exchange.append", "ssh.exchange.submit",
          "ssh.exchange.status", "ssh.exchange.page", "ssh.exchange.release",
          "ssh.tools.read", "ssh.connect", "ssh.close",
        ])),
    ]
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let call = try XCTUnwrap(jsonObject(request)["service"] as? [String: Any])
    let method = try XCTUnwrap(call["method"] as? String)
    methods.append(method)
    if method.hasPrefix("session.") || method == "changes.wait" {
      return try await layout.exchange(request, timeout: timeout)
    }

    let result: [String: Any]
    if method == "server.info" {
      var info = Self.info(liveLayout: liveLayout)
      var advertised = Set(info["methods"] as? [String] ?? [])
      if listsProfiles {
        advertised.formUnion(["ssh.profiles.list", "ssh.profiles.update"])
      }
      info["methods"] = Array(advertised.subtracting(omittedMethods))
      result = info
    } else {
      XCTAssertEqual(
        call["identity"] as? [String: String],
        ["serverID": identity.serverID, "epoch": identity.epoch])
      let payload = try XCTUnwrap(call["payload"] as? [String: Any])
      switch method {
      case "ssh.connections.read":
        connectionReads += 1
        XCTAssertEqual(payload["connectionID"] as? String, connection?.connectionID)
        XCTAssertEqual(payload["generation"] as? String, connection?.generation)
        result = try snapshot()
      case "ssh.exchange.begin":
        let id = UUID().uuidString
        let operation = Operation(method: try XCTUnwrap(payload["method"] as? String))
        operations[id] = operation
        result = receipt(id, operation)
      default:
        let id = try XCTUnwrap(payload["id"] as? String)
        var operation = try XCTUnwrap(operations[id])
        switch method {
        case "ssh.exchange.append":
          operation.input.append(
            try XCTUnwrap(
              Data(base64Encoded: try XCTUnwrap(payload["data"] as? String))))
          operations[id] = operation
          result = receipt(id, operation)
        case "ssh.exchange.submit":
          if operation.method == "ssh.connect" {
            let saved = await layout.submissions.last?.snapshot?.paneTabs
            XCTAssertTrue(
              saved?.contains {
                $0.payload.contains("pendingServerConnection") && $0.payload.contains(id)
              } == true)
          }
          operation.output = try submit(id, operation)
          operations[id] = operation
          result = receipt(id, operation)
        case "ssh.exchange.status":
          result = receipt(id, operation)
        case "ssh.exchange.page":
          let output = try XCTUnwrap(operation.output)
          if pauseCloseReply, operation.method == "ssh.close" {
            await withCheckedContinuation { closeReply = $0 }
          }
          result = [
            "id": id, "offset": 0, "size": output.count, "data": output.base64EncodedString(),
          ]
        case "ssh.exchange.release":
          operations[id] = nil
          result = receipt(id, operation)
        default:
          throw ServerServiceError.unsupported
        }
      }
    }
    return try serviceResponse(call, owner: identity, result: result)
  }

  private func submit(_ id: String, _ operation: Operation) throws -> Data {
    let input = try jsonObject(operation.input)
    switch operation.method {
    case "ssh.profiles.read", "ssh.profiles.list":
      let profile = try SSHProfile(
        id: Self.profileID, profileRevision: 1, displayName: "Fixture owner",
        address: "fixture.invalid", createdAt: Date(), updatedAt: Date())
      if operation.method == "ssh.profiles.list" {
        return try JSONEncoder().encode(SSHProfileReadResult.valid(profile)) + Data([10])
      }
      profileReads += 1
      XCTAssertEqual(input["id"] as? String, Self.profileID.uuidString)
      return try JSONSerialization.data(withJSONObject: [
        "profile": JSONSerialization.jsonObject(
          with: JSONEncoder().encode(
            SSHProfileReadResult.valid(profile)))
      ])
    case "ssh.connect":
      XCTAssertEqual(input["profileID"] as? String, Self.profileID.uuidString)
      XCTAssertEqual(input["expectedRevision"] as? Int, 1)
      XCTAssertNil(input["environment"])
      XCTAssertNil(input["executable"])
      connected += 1
      connection = ServerSSHConnectionResource(
        owner: identity, connectionID: Self.connectionID, generation: Self.generation,
        terminalID: "ssh-\(Self.connectionID)", profileID: Self.profileID.uuidString,
        profileRevision: 1,
        operationID: id)
    case "ssh.close":
      XCTAssertEqual(input["connectionID"] as? String, connection?.connectionID)
      XCTAssertEqual(input["generation"] as? String, connection?.generation)
      closed += 1
    default:
      throw ServerServiceError.unsupported
    }
    return try JSONSerialization.data(withJSONObject: snapshot())
  }

  private func snapshot() throws -> [String: Any] {
    [
      "resource": try JSONSerialization.jsonObject(
        with: JSONEncoder().encode(XCTUnwrap(connection))),
      "state": closed == 0 ? "connected" : "disconnected", "closed": closed != 0,
    ]
  }

  private func receipt(_ id: String, _ op: Operation) -> [String: Any] {
    [
      "id": id, "state": op.output == nil ? "staging" : "completed", "received": op.input.count,
      "size": op.output?.count ?? 0, "revision": 1,
    ]
  }
}

private func jsonObject(_ data: Data) throws -> [String: Any] {
  try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func serviceResponse(
  _ call: [String: Any], owner: ServerIdentity, result: [String: Any]
) throws -> Data {
  try JSONSerialization.data(withJSONObject: [
    "type": "service",
    "service": [
      "id": XCTUnwrap(call["id"] as? String), "version": 1, "revision": 1,
      "identity": ["serverID": owner.serverID, "epoch": owner.epoch], "result": result,
    ] as [String: Any],
  ])
}

/// The production stream must send hello before attach. The fixture never starts a terminal or SSH.
private final class TerminalAttachFixture: Sendable {
  private struct Cues {
    var attachFrames: [Data] = []
    var operations: [String] = []
    var input: [String: Data] = [:]
    var detaches = 0
  }
  private let cues = OSAllocatedUnfairLock(initialState: Cues())
  private let listener: DispatchSourceRead
  let path: String
  let owner: ServerIdentity
  let capturesInput: Bool
  var attaches: [[String: Any]] {
    cues.withLock { $0.attachFrames }.compactMap { try? jsonObject($0) }
  }
  var operations: [String] { cues.withLock { $0.operations } }
  var detaches: Int { cues.withLock { $0.detaches } }

  func input(for terminalID: String) -> String {
    cues.withLock { String(decoding: $0.input[terminalID] ?? Data(), as: UTF8.self) }
  }

  init(owner: ServerIdentity, capturesInput: Bool = false) throws {
    self.capturesInput = capturesInput
    let path = "/tmp/ibudo-pane-\(UUID().uuidString).sock"
    self.path = path
    self.owner = owner
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let length = socklen_t(address.sun_len)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8) + [0]) }
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, length)
      }
    }
    guard bound == 0, Darwin.listen(fd, 16) == 0 else {
      Darwin.close(fd)
      throw POSIXError(.EIO)
    }
    listener = DispatchSource.makeReadSource(fileDescriptor: fd)
    listener.setEventHandler { [weak self] in
      let connection = Darwin.accept(fd, nil, nil)
      guard connection >= 0 else { return }
      DispatchQueue.global().async {
        defer { Darwin.close(connection) }
        try? self?.serve(connection)
      }
    }
    listener.setCancelHandler { [path] in
      Darwin.close(fd)
      Darwin.unlink(path)
    }
    listener.activate()
  }

  deinit { listener.cancel() }

  private func serve(_ fd: Int32) throws {
    var timeout = timeval(tv_sec: 3, tv_usec: 0)
    var noSignal: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
    var verified = false
    var attached = false
    var terminalID: String?
    defer { if attached { cues.withLock { $0.detaches += 1 } } }
    while let line = readLine(fd) {
      let frame = try jsonObject(line)
      if let call = frame["service"] as? [String: Any] {
        XCTAssertEqual(call["method"] as? String, "server.info")
        try send(serviceResponse(call, owner: owner, result: OwnerPaneService.info()), to: fd)
        return
      }
      let op = try XCTUnwrap(frame["op"] as? String)
      cues.withLock { $0.operations.append(op) }
      switch op {
      case "hello":
        verified = true
        try send(
          JSONSerialization.data(withJSONObject: [
            "type": "hello", "serverID": owner.epoch, "protocolVersion": 3,
          ]), to: fd)
      case "list":
        try send(Data(#"{"type":"list"}"#.utf8), to: fd)
        return
      case "attach":
        XCTAssertTrue(verified)
        attached = true
        cues.withLock { $0.attachFrames.append(line) }
        terminalID = frame["terminalID"] as? String
        if capturesInput { try send(Data(#"{"type":"snapshot","data":""}"#.utf8), to: fd) }
      case "input":
        if let terminalID, let payload = frame["data"] as? String, let bytes = Data(base64Encoded: payload) {
          cues.withLock { $0.input[terminalID, default: Data()].append(bytes) }
        }
      default: break
      }
    }
  }

  private func readLine(_ fd: Int32) -> Data? {
    var line = Data()
    var byte: UInt8 = 0
    while Darwin.read(fd, &byte, 1) == 1 {
      if byte == 10 { return line }
      line.append(byte)
    }
    return nil
  }

  private func send(_ line: Data, to fd: Int32) throws {
    let frame = line + Data([10])
    let written = frame.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
    guard written == frame.count else { throw POSIXError(.EIO) }
  }
}

@MainActor
private final class ClipboardTestDrag: NSObject, NSDraggingInfo {
  let draggingPasteboard = NSPasteboard.withUniqueName()
  var draggingDestinationWindow: NSWindow? { nil }
  var draggingSourceOperationMask: NSDragOperation { .copy }
  var draggingLocation: NSPoint { .zero }
  var draggedImageLocation: NSPoint { .zero }
  nonisolated var draggedImage: NSImage? { nil }
  var draggingSource: Any? { nil }
  var draggingSequenceNumber: Int { 0 }
  var draggingFormation: NSDraggingFormation = .none
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 0
  var springLoadingHighlight: NSSpringLoadingHighlight { .none }

  func slideDraggedImage(to screenPoint: NSPoint) {}
  func resetSpringLoading() {}
  func enumerateDraggingItems(
    options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
    searchOptions: [NSPasteboard.ReadingOptionKey: Any],
    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
}
