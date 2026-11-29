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

  func testForwardedNotificationBadgesSurviveOwnerReconnectWithoutReplay() async throws {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let owner = OwnerPaneService(rows: rows, advertisesActivity: true)
    let graph = try makeGraph(await load(owner))
    defer { graph.retire() }
    graph.isDisplayed = true
    let tab = try XCTUnwrap(graph.workspaceStore.selectedTabStore.selectedTab)
    let selected = try XCTUnwrap(tab.focusState.selectedPaneContentID)
    let pane = try XCTUnwrap(tab.paneContents.first { $0.id != selected }).id
    let surface = try XCTUnwrap(graph.selectedSurface())
    let tabID = try XCTUnwrap(surface.tabID(for: pane))
    try await wait("activity baseline") { await owner.activityWaits >= 1 }
    XCTAssertEqual(surface.controller.tab(tabID)?.showsNotificationBadge, false)

    await owner.addNotification("first", terminal: pane.rawValue)
    try await wait("forwarded pane badge") { surface.controller.tab(tabID)?.showsNotificationBadge == true }
    XCTAssertEqual(graph.terminalRuntimeRegistry.debugSnapshot(for: pane)?.notificationMetadata.unreadCount, 1)
    graph.suspend()
    try await wait("suspended activity observer to cancel") { await owner.pendingActivityWaits == 0 }

    let replacementOwner = OwnerPaneService(
      rows: rows, epoch: "replacement-epoch", advertisesActivity: true)
    await replacementOwner.addNotification("first", terminal: pane.rawValue)
    await replacementOwner.addNotification("while-offline", terminal: pane.rawValue)
    let replacement = try makeGraph(await load(replacementOwner), replacing: graph)
    defer { replacement.retire() }
    replacement.isDisplayed = true
    let replacementSurface = try XCTUnwrap(replacement.selectedSurface())
    let replacementTab = try XCTUnwrap(replacementSurface.tabID(for: pane))
    try await wait("replacement activity refresh") { await replacementOwner.activityWaits >= 1 }
    XCTAssertEqual(replacementSurface.controller.tab(replacementTab)?.showsNotificationBadge, true)
    XCTAssertEqual(
      replacement.terminalRuntimeRegistry.debugSnapshot(for: pane)?.notificationMetadata.unreadCount, 2)
    XCTAssertEqual(graph.terminalRuntimeRegistry.debugSnapshot(for: pane)?.notificationMetadata.unreadCount, 1)
    _ = replacement.claimFocus(pane, in: tab.id)
    XCTAssertEqual(replacementSurface.controller.tab(replacementTab)?.showsNotificationBadge, false)
    XCTAssertEqual(
      replacement.terminalRuntimeRegistry.debugSnapshot(for: pane)?.notificationMetadata.unreadCount, 0)
    XCTAssertEqual(graph.terminalRuntimeRegistry.debugSnapshot(for: pane)?.notificationMetadata.unreadCount, 1)
    replacement.retire()
    try await wait("retired activity observer to cancel") { await replacementOwner.pendingActivityWaits == 0 }
  }

  func testLastPaneExitWithoutCWDRequestsForwardedServerHome() async throws {
    let rows = SessionRowSnapshot(
      windows: [], workspaceTabs: [], paneTabs: [], layoutSnapshots: [], updatedAt: Date())
    let owner = OwnerPaneService(rows: rows)
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let graph = try makeGraph(await load(owner), adapter: adapter)
    defer { graph.retire() }
    let store = graph.workspaceStore.selectedTabStore
    let tab = try XCTUnwrap(store.selectedTab)
    XCTAssertEqual(tab.paneContents.count, 1)
    var pane = try XCTUnwrap(tab.paneContents.first)
    // A terminal-like pane may have no local terminal context.
    pane.terminalContext = nil
    _ = store.replacePaneContent(pane.id, with: pane, in: tab.id)
    XCTAssertNil(store.terminalPaneLocation(for: pane.id)?.effectiveCWD)

    adapter.emitProcessExit(pane.id, status: .exited(code: 0))

    let replacement = try XCTUnwrap(store.selectedTab?.paneContents.first)
    XCTAssertNotEqual(replacement.id, pane.id)
    let request = try XCTUnwrap(adapter.prepareRequests.last)
    XCTAssertEqual(request.paneContentID, replacement.id)
    XCTAssertEqual(request.requestedCWD, graph.handshake.info.home)
  }

  func testTitleFilteringUsesForwardedServerHome() async throws {
    let owner = OwnerPaneService(rows: try SessionRestoreFixture.validTwoTabRows())
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let graph = try makeGraph(await load(owner), adapter: adapter)
    defer { graph.retire() }
    let store = graph.workspaceStore.selectedTabStore
    let tab = try XCTUnwrap(store.selectedTab)
    let serverPane = try XCTUnwrap(tab.paneContents.first).id
    let viewerPane = try XCTUnwrap(tab.paneContents.dropFirst().first).id
    let hostname = graph.handshake.info.hostname
    let serverHome = graph.handshake.info.home
    let viewerPath = NSHomeDirectory() + "/ibd-233"
    adapter.emitMetadata(serverPane, .workingDirectory("kitty-shell-cwd://\(hostname)\(serverHome)"))
    adapter.emitMetadata(viewerPane, .workingDirectory("kitty-shell-cwd://\(hostname)\(viewerPath)"))
    XCTAssertEqual(store.terminalPaneLocation(for: serverPane)?.reportedCWD, serverHome)
    XCTAssertEqual(store.terminalPaneLocation(for: viewerPane)?.reportedCWD, viewerPath)

    adapter.emitMetadata(serverPane, .title("~"))
    adapter.emitMetadata(viewerPane, .title("~/ibd-233"))

    try await wait("the viewer-relative title to be accepted") {
      store.terminalMetadataSnapshot(for: viewerPane)?.titleMetadata.programTitle == "~/ibd-233"
    }
    XCTAssertNil(store.terminalMetadataSnapshot(for: serverPane)?.titleMetadata.programTitle)
  }

  func testOfflinePaneTabCloseReportsFailureAndKeepsTab() async throws {
    let owner = OwnerPaneService(rows: try SessionRestoreFixture.validTwoTabRows())
    let graph = try makeGraph(await load(owner))
    defer { graph.retire() }
    graph.isDisplayed = true
    graph.suspend()

    let feedback = expectation(description: "offline pane tab close reports its failure")
    var messages: [String] = []
    let surface = try XCTUnwrap(graph.selectedSurface { message in
      messages.append(message)
      feedback.fulfill()
    })
    let tabs = surface.controller.allTabIds
    let tab = try XCTUnwrap(tabs.first)
    let pane = try XCTUnwrap(surface.paneID(for: tab))
    let requestClose = try XCTUnwrap(surface.controller.onTabCloseRequest)
    XCTAssertFalse(requestClose(tab, pane))

    await fulfillment(of: [feedback], timeout: 2)
    XCTAssertEqual(messages, [ForwardedWorkspaceGraph.offlineAction.reason])
    XCTAssertEqual(surface.controller.allTabIds, tabs)
  }

  func testKeymapSendKeyReachesTheForwardedTerminal() async throws {
    let owner = OwnerPaneService(rows: try SessionRestoreFixture.validTwoTabRows())
    let graph = try makeGraph(await load(owner))
    defer { graph.retire() }
    let pane = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first { $0.kind == .terminal })
    let target = PaneActionContext(id: pane.id, index: 0, kind: .terminal, title: "Terminal")
    let context = ActionContextSnapshot(
      keyboardOwnerPane: target, selectedPane: target, deliveryTargetPane: target)

    // A user keymap binding such as `"cmd-k": ["input.send_key", { "key": "alt-z" }]`.
    let result = graph.dispatch(
      ActionRequest(id: "input.send_key", payload: ["key": .string("alt-z")]), context: context)

    guard case .unavailable(let unavailable) = result else { return }
    XCTAssertNotEqual(
      unavailable.diagnosticCode, ForwardedWorkspaceGraph.unsupportedAction.diagnosticCode)
    XCTAssertTrue(unavailable.diagnosticCode.hasPrefix("terminal_key_"), unavailable.diagnosticCode)
  }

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

  func testManagedSSHPaneReportsOwnerProgressCountsAndReconnects() async throws {
    let owner = OwnerPaneService(
      rows: try SessionRestoreFixture.validTwoTabRows(), listsProfiles: true, reportsCWD: true)
    let socket = try TerminalAttachFixture(owner: owner.identity)
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .forwarded(
        .init(
          socketPath: socket.path, pinnedServerID: owner.identity.serverID,
          expectedEpoch: owner.identity.epoch)),
      makeServerStatusView: { _, _, _ in NSView() })
    let graph = try makeGraph(try await load(owner), adapter: adapter)
    defer { graph.retire() }
    graph.isDisplayed = true
    _ = graph.selectedSurface()
    XCTAssertSuccess(
      try await graph.dispatchAsync(
        ActionRequest(
          id: "ssh.connect_profile",
          payload: ["profile_id": .string(OwnerPaneService.profileID.uuidString)])))
    let sshPanes = {
      graph.workspaceStore.selectedTabStore.tabs.flatMap(\.paneContents)
        .filter { $0.kind == .sshTerminal }
    }
    let pane = try XCTUnwrap(sshPanes().first)
    try await attach(pane.id, adapter: adapter, socket: socket, count: 1)

    try await wait("owner directory makes the pane ready") {
      sshPanes().first?.sshTerminalContext?.startupProgress?.phase == .ready
    }
    let counts = SSHProfilePaneAggregation.countsByProfile(graph.panels.profiles.paneProjection)
    XCTAssertEqual(counts[OwnerPaneService.profileID]?.running, 1)
    try await wait("the owner's launch time reaches the viewer's profile list") {
      guard case .loaded(let profiles) = graph.panels.profiles.snapshot else { return false }
      return profiles.validProfiles.contains { $0.lastLaunchAttemptAt != nil }
    }

    let reconnected = await graph.terminalBootstrap.reconnectSSHPane(pane.id)
    XCTAssertTrue(reconnected)
    try await wait("replacement pane ready on the owner") {
      let panes = sshPanes()
      return panes.count == 1 && panes[0].id != pane.id
        && panes[0].sshTerminalContext?.startupProgress?.phase == .ready
    }
    let connects = await owner.connected
    let closedIDs = await owner.closedConnectionIDs
    XCTAssertEqual(connects, 2)
    XCTAssertEqual(closedIDs, [OwnerPaneService.connectionID])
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
    XCTAssertSuccess(local.actionDispatcher.dispatch(
      ActionRequest(id: "command_palette.open"),
      context: local.activeActionContext(focusedWindowID: "main-window")))
    XCTAssertNil(palette.openedContext?.workspaceTab)
    palette.updateQuery("Fixture owner")
    await palette.waitForPendingSearchForTesting()
    let row = try XCTUnwrap(palette.selectedRow)
    XCTAssertEqual(row.primaryAction.actionID, "ssh.connect_profile")
    XCTAssertEqual(
      row.primaryAction.payload?["profile_id"], .string(OwnerPaneService.profileID.uuidString))
    XCTAssertTrue(row.primaryAction.enabled)
    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    if let feedback = palette.feedback { return XCTFail(feedback) }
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

  func testManagedCopyCapturesAnUndisplayedWorkspaceAndRejectsAReplacedGraph() async throws {
    let identity = ServerIdentity(serverID: "remote-owner", epoch: "remote-epoch")
    let resource = OwnerPaneService.persistedResource(owner: identity)
    let hidden = WorkspaceID("hidden")
    let tabA = WorkspaceTabID("tab-a")
    let tabB = WorkspaceTabID("tab-b")
    let paneA = PaneContentID("pane-a")
    let paneB = PaneContentID("pane-b")
    let profile = try SSHProfile(
      id: OwnerPaneService.profileID, profileRevision: 1, displayName: "Fixture owner",
      address: "fixture.invalid", createdAt: Date(), updatedAt: Date())
    let context = SSHTerminalPaneContext(
      launchIdentity: try SSHPaneLaunchIdentity(profile: profile), serverResource: resource)
    let rows = try SessionRestoreFixture.rows(
      workspaceRows: [
        SessionRestoreFixture.workspaceRow(id: .init("base"), isDefault: true),
        SessionRestoreFixture.workspaceRow(id: hidden, position: 2, selectedTabID: tabB),
      ],
      tabs: [
        SessionRestoreFixture.tabPayload(id: tabA, focusedPaneID: paneA),
        SessionRestoreFixture.tabPayload(id: tabB, focusedPaneID: paneB),
      ],
      tabWorkspaceIDs: [.init("base"), hidden],
      panes: [
        SessionRestoreFixture.panePayload(id: paneA, tabID: tabA),
        SessionRestoreFixture.panePayload(
          id: paneB, tabID: tabB, kind: .sshTerminal, terminalContext: nil,
          sshTerminalContext: context),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(tabID: tabA, paneIDs: [paneA], slotIDs: ["shown"]),
        SessionRestoreFixture.layoutPayload(tabID: tabB, paneIDs: [paneB], slotIDs: ["hidden"]),
      ])
    let viewer = ViewerPaneService()
    let localServer = LocalServerService(
      socketPath: "/nonexistent-wb-test.sock", client: .init(transport: viewer))
    let local = try makeLocal(
      SessionRestoreFixture.validTwoTabRows(), service: viewer, localServer: localServer)
    XCTAssertNotNil(local.workspaceStore.workspace(containingPaneContentID: paneB))
    let owner = OwnerPaneService(rows: rows, readyHelper: true)
    let graph = try makeGraph(await load(owner))
    defer { graph.retire() }
    graph.isDisplayed = true
    XCTAssertNotEqual(graph.workspaceStore.selectedWorkspaceID, hidden)
    XCTAssertNil(graph.terminalRuntimeRegistry.managedSSHResource(for: paneB))
    let endpoints = try await graph.managedSSHCopyInventory.endpoints()
    XCTAssertEqual(endpoints.map(\.paneID), [paneB])
    XCTAssertEqual(endpoints.first?.owner, identity)
    XCTAssertEqual(endpoints.first?.label, "Fixture owner")
    XCTAssertEqual(endpoints.first?.state, .ready)
    let capture = try await graph.managedSSHCopyInventory.capture(paneB)
    let data = Data((0..<71_000).map { UInt8(truncatingIfNeeded: $0) })
    let root = makeViewStateRoot()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appending(path: "upload.bin")
    try data.write(to: file)
    let reader = SSHFileCopyReader.local(try SSHLocalUploadFile.capture(file))
    let first = try await capture.upload(reader, to: "/remote")
    XCTAssertEqual(first.path, "/remote/upload.bin")
    XCTAssertSuccess(
      graph.dispatch(
        ActionRequest(
          id: "workspace.select", payload: ["workspace_id": .string(hidden.rawValue)])))
    XCTAssertEqual(graph.workspaceStore.selectedWorkspaceID, hidden)
    let second = try await capture.upload(reader, to: "/remote")
    XCTAssertEqual(second.bytes, Int64(data.count))
    let uploaded = await owner.completedUploads
    XCTAssertEqual(uploaded, [data, data])
    let calls = [
      "ssh.upload.begin", "ssh.upload.append", "ssh.upload.append", "ssh.upload.append",
      "ssh.upload.commit", "ssh.upload.release",
    ]
    let uploads = await owner.uploads
    XCTAssertEqual(uploads, calls + calls)

    graph.retire()
    let replacement = OwnerPaneService(rows: rows, epoch: "new-epoch", readyHelper: true)
    let replacementGraph = try makeGraph(await load(replacement))
    defer { replacementGraph.retire() }
    XCTAssertEqual(replacementGraph.serverID, graph.serverID)
    let replacedEndpoints = try await replacementGraph.managedSSHCopyInventory.endpoints()
    XCTAssertFalse(replacedEndpoints.contains { $0.paneID == paneB && $0.state == .ready })
    let replacementBefore = await replacement.methods
    let retiredBefore = await owner.methods
    do {
      _ = try await capture.upload(reader, to: "/remote")
      XCTFail("Retired graph accepted a copy")
    } catch {
      XCTAssertEqual(error as? SSHFileUploadError, .staleSession)
    }
    let replacementAfter = await replacement.methods
    let retiredAfter = await owner.methods
    let viewerCalls = await viewer.methods
    XCTAssertEqual(replacementAfter, replacementBefore)
    XCTAssertEqual(retiredAfter, retiredBefore)
    XCTAssertEqual(viewerCalls.filter { $0 != "server.info" }, [])
  }

  private func makeLocal(
    _ rows: SessionRowSnapshot, service: ViewerPaneService = ViewerPaneService(),
    localServer: LocalServerService? = nil
  ) throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      localServer: localServer, filesServices: .localFixture, configuration: nil,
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
    viewStateRoot: URL? = nil, replacing previous: ForwardedWorkspaceGraph? = nil
  ) throws -> ForwardedWorkspaceGraph {
    return try ForwardedWorkspaceGraph(
      handshake: loaded.handshake, service: loaded.service, layout: loaded.layout.value,
      viewStateRoot: viewStateRoot ?? makeViewStateRoot(),
      configuration: nil, trace: trace, adapter: adapter,
      onWriteFailure: { XCTFail("Layout write failed: \($0)") },
      onReconnect: {}, browserWebViewFactory: browserFactory,
      paneContentIDGenerator: ids, replacing: previous)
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
