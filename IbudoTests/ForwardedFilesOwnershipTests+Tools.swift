import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell

extension ForwardedFilesOwnershipTests {
  func testOwnerAppOpeningLaterReadsAndDispatchesTheViewersNeovimTools() async throws {
    let server = try hostToolOwner()
    let (_, graph) = try await makeRuntime(
      owner: server, methods: ["tools.read", "tools.action"])
    // The owner's terminal and its Neovim both sit in the searched folder, so the runtime's own
    // file search root (Neovim's cwd first) is that folder and cannot replace the one this test sets.
    let root = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    await server.publishTools(hostToolSnapshot(cwd: root.path))
    try await waitForFiles {
      graph.actionContext().lastTerminalLikePane?.resolvedTerminalContext?.remoteTools != nil
    }

    let rows = try Self.workspaceRows(reportedCWD: root.path)
    let info = try JSONDecoder().decode(ServerInfo.self, from: Data(
      #"{"hostname":"owner","home":"/repo","os":"darwin","methods":["tools.read","tools.action"],"directOwnerGUI":true,"serverOwnedStorage":true}"#.utf8))
    let handshake = ServerHandshake(info: info, cursor: .init(identity: server.identity, revision: 1))
    let client = try ServerServiceClient(transport: server).pinLocalOwner(handshake)
    let service = ServerSessionService(client: client, identity: server.identity)
    let owner = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture, configuration: nil, database: StorageTestFixture.migratedDatabase(),
      restorePlan: SessionRestorePlanner(defaultTerminalCWD: root.path)
        .plan(from: rows),
      serverSessionPersistence: ServerSessionPersistence(
        service: service, revision: "remote", owner: .local),
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    let palette = owner.commandPaletteController
    palette.open(context: owner.currentActionContextSnapshot())
    palette.updateQuery("tool-buffer")
    try await waitForFiles { palette.selectedRow?.title.contains("tool-buffer") == true }
    let remote = try XCTUnwrap(graph.actionContext().lastTerminalLikePane?
      .resolvedTerminalContext?.remoteTools)
    let local = try XCTUnwrap(owner.currentActionContextSnapshot().lastTerminalLikePane?
      .resolvedTerminalContext?.remoteTools)
    XCTAssertEqual(local.address, remote.address)
    XCTAssertEqual(local.registrations, remote.registrations)
    palette.close()

    let file = root.appendingPathComponent("LocalNeedle.swift")
    try "test".write(to: file, atomically: true, encoding: .utf8)
    let context = owner.currentActionContextSnapshot()
    let tabID = try XCTUnwrap(context.workspaceTab?.id)
    let searchRoot = try FileTreeRootContext(
      workspaceID: try XCTUnwrap(context.workspace?.id), workspaceTabID: tabID,
      rootPath: root.path, sourcePaneContentID: "files-terminal")
    await owner.fileSearchRuntimeStore.reconcileSelectedTab(
      context: context, fileTreePanelState: FileTreePanelState(rootContext: searchRoot),
      liveTabIDs: [tabID])
    let index = await waitForCommandPaletteFileSearchSnapshot(
      runtime: owner, tabID: tabID, expectedBasename: "LocalNeedle.swift")
    XCTAssertNotNil(index)
    palette.open(context: context, scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("LocalNeedle")
    await palette.waitForPendingSearchForTesting()
    let fileRow = try XCTUnwrap(palette.selectedRow)
    XCTAssertEqual(fileRow.kind, .file)
    XCTAssertEqual(fileRow.primaryAction.actionID, RemoteToolActions.openNvim)
    XCTAssertTrue(fileRow.secondaryActions.contains { $0.actionID == "file_preview.open" })
    palette.updateQuery("LocalNeedle.swift")
    XCTAssertEqual(palette.selectedRow?.id, fileRow.id)
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.selectedRow?.id, fileRow.id)
    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    let actions = await server.toolActions
    XCTAssertEqual(actions.map(\.method), [.openNvim])
    XCTAssertEqual(actions.map(\.absoluteRemotePath), [file.path])
    XCTAssertEqual(actions.map(\.openMode), [.currentWindow])
    palette.close()
  }

  func testFailedToolReadClearsTheRegistrationAndALaterReadRestoresIt() async throws {
    let server = try hostToolOwner()
    await server.publishTools(hostToolSnapshot())
    let (viewer, graph) = try await makeRuntime(
      owner: server, methods: ["tools.read", "tools.action"])
    try await waitForHostToolRow("tool-buffer", local: viewer, graph: graph)
    await server.setToolReadsDisconnected(true)
    await server.publishTools(hostToolSnapshot(incarnation: "after-failure"))
    try await waitForFiles {
      graph.actionContext().lastTerminalLikePane?.resolvedTerminalContext?.remoteTools == nil
    }
    let failures = await server.failedToolReads
    XCTAssertGreaterThanOrEqual(failures, 1)
    await server.setToolReadsDisconnected(false)
    try await waitForHostToolRow(
      "tool-buffer", local: viewer, graph: graph, incarnation: "after-failure")
  }

  func testAuthoritativeToolUnavailabilityClearsTheRegistration() async throws {
    let server = try hostToolOwner()
    await server.publishTools(hostToolSnapshot())
    let (viewer, graph) = try await makeRuntime(
      owner: server, methods: ["tools.read", "tools.action"])
    try await waitForHostToolRow("tool-buffer", local: viewer, graph: graph)
    await server.removeTools(for: "files-terminal")
    try await waitForFiles {
      graph.actionContext().lastTerminalLikePane?.resolvedTerminalContext?.remoteTools == nil
    }
  }

  func testForwardedFilesAndPaletteFollowOwnerToolDirectoryAndRemoval() async throws {
    let owner = try hostToolOwner()
    await owner.addFile("/nvim-root/needle-tool.txt")
    await owner.addFile("/repo/needle-shell.txt")
    let (local, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods.union(["tools.read", "tools.action"]))
    guard case .succeeded = graph.dispatch(.init(id: "workspace_tab.toggle_files_sidebar")) else {
      return XCTFail("Could not open Files")
    }
    try await waitForFiles { graph.files.tree.presentation().state.rootContext?.rootPath == "/repo" }
    await owner.publishTools(hostToolSnapshot(cwd: "/nvim-root"))
    try await waitForFiles { graph.files.tree.presentation().state.rootContext?.rootPath == "/nvim-root" }

    let palette = local.commandPaletteController
    palette.open(context: graph.actionContext(), scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("needle")
    try await waitForFiles { palette.flatRows.contains { $0.title == "needle-tool.txt" } }
    XCTAssertFalse(palette.flatRows.contains { $0.title == "needle-shell.txt" })
    await owner.removeTools(for: "files-terminal")
    try await waitForFiles { palette.flatRows.contains { $0.title == "needle-shell.txt" } }
    XCTAssertEqual(graph.files.tree.presentation().state.rootContext?.rootPath, "/repo")
    XCTAssertTrue(palette.flatRows.contains { $0.title == "needle-shell.txt" })
    XCTAssertFalse(palette.flatRows.contains { $0.title == "needle-tool.txt" })
  }

  func testForwardedPaletteOffersAndDispatchesHostTools() async throws {
    let owner = try hostToolOwner()
    await owner.publishTools(hostToolSnapshot())
    let (local, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods.union(["tools.read", "tools.action"]))
    let palette = local.commandPaletteController
    palette.open(context: graph.actionContext())
    palette.updateQuery("tool-target")
    try await waitForFiles { palette.selectedRow?.title.contains("tool-target") == true }
    await palette.waitForPendingSearchForTesting()
    let tmux = try XCTUnwrap(palette.selectedRow)
    XCTAssertEqual(tmux.primaryAction.actionID, RemoteToolActions.selectTmux)
    let requests = await owner.fileRequests
    XCTAssertFalse(requests.contains("files.index.open"), "The unscoped palette must not scan the owner.")
    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    let first = await owner.toolActions
    XCTAssertEqual(first.map(\.method), [.selectTmux])
    XCTAssertEqual(first.first?.targetID, "$2")

    try await waitForHostToolRow("tool-buffer", local: local, graph: graph)
    let buffer = try XCTUnwrap(palette.selectedRow)
    XCTAssertEqual(buffer.primaryAction.actionID, RemoteToolActions.openNvim)
    XCTAssertEqual(
      buffer.secondaryActions.compactMap { $0.payload?["open_mode"] },
      [.string("vertical_split"), .string("horizontal_split")])
    palette.openActionList()
    palette.updateActionListQuery("Vertical Split")
    palette.runActionListSelected()
    await palette.waitForPendingDispatchForTesting()
    let actions = await owner.toolActions
    XCTAssertEqual(actions.map(\.method), [.selectTmux, .openNvim])
    XCTAssertEqual(actions.last?.openMode, .verticalSplit)
    XCTAssertEqual(actions.last?.absoluteRemotePath, "/repo/tool-buffer.txt")
  }

  func testForwardedPaletteMakesNoToolCallsWithoutBothMethods() async throws {
    for method in ["tools.read", "tools.action"] {
      let owner = try hostToolOwner()
      await owner.publishTools(hostToolSnapshot())
      let (local, graph) = try await makeRuntime(owner: owner, methods: [method])
      XCTAssertFalse(graph.actionRegistry.contains(id: RemoteToolActions.openNvim))
      let palette = local.commandPaletteController
      palette.open(context: graph.actionContext())
      palette.updateQuery("tool-buffer")
      await palette.waitForPendingSearchForTesting()
      XCTAssertTrue(palette.flatRows.isEmpty)
      let requests = await owner.toolRequests
      XCTAssertEqual(requests, [])
      palette.close()
    }
    let owner = try hostToolOwner()
    await owner.publishTools(hostToolSnapshot())
    let (local, graph) = try await makeRuntime(
      owner: owner, methods: ["tools.read", "tools.action"])
    try await waitForHostToolRow("tool-buffer", local: local, graph: graph)
    let positiveControl = await owner.toolRequests
    XCTAssertTrue(positiveControl.contains("tools.read"))
  }

  func testForwardedHostToolRowCannotActAfterOwnerPaneOrEpochChanges() async throws {
    let owner = try hostToolOwner(secondPane: true)
    let replacementOwner = try hostToolOwner(
      secondPane: true, identity: .init(serverID: "owner", epoch: "new-epoch"))
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer"))
    await owner.publishTools(hostToolSnapshot())
    let methods: Set<String> = ["tools.read", "tools.action"]
    let (local, graph) = try await makeRuntime(
      viewer: viewer, owner: owner, methods: methods, reconnect: (replacementOwner, methods))
    try await waitForHostToolRow("tool-buffer", local: local, graph: graph)
    let row = try XCTUnwrap(local.commandPaletteController.selectedRow)
    let request = ActionRequest(
      id: try XCTUnwrap(row.primaryAction.actionID), payload: row.primaryAction.payload ?? [:])
    let tab = try XCTUnwrap(graph.workspaceStore.selectedTabStore.selectedTab?.id)
    _ = graph.claimFocus("other-terminal", in: tab, realizeFocus: false)
    guard case .unavailable = try await graph.dispatchAsync(request) else {
      return XCTFail("A row captured for a different pane could act")
    }
    _ = graph.claimFocus("files-terminal", in: tab, realizeFocus: false)
    try await waitForHostToolRow("tool-buffer", local: local, graph: graph)
    let current = try XCTUnwrap(local.commandPaletteController.selectedRow?.primaryAction)
    let captured = ActionRequest(
      id: try XCTUnwrap(current.actionID), payload: current.payload ?? [:])
    await owner.publishTools(hostToolSnapshot(incarnation: "replacement"))
    guard case .unavailable = try await graph.dispatchAsync(captured) else {
      return XCTFail("A row captured for a different PTY could act")
    }
    try await waitForHostToolRow(
      "tool-buffer", local: local, graph: graph, incarnation: "replacement")
    let replacement = try XCTUnwrap(local.commandPaletteController.selectedRow?.primaryAction)
    let latest = ActionRequest(
      id: try XCTUnwrap(replacement.actionID), payload: replacement.payload ?? [:])
    await owner.replaceToolReplyEpoch("replacement-epoch")
    guard case .unavailable = try await graph.dispatchAsync(latest) else {
      return XCTFail("A row captured for a different epoch could act")
    }
    local.remoteServers.activateLocal()
    guard case .unavailable = try await graph.dispatchAsync(latest) else {
      return XCTFail("An undisplayed owner graph could act")
    }
    local.commandPaletteController.close()
    let servers = local.remoteServers
    let saved = try XCTUnwrap(servers.snapshot?.servers.first)
    servers.apply(try makeListing(replacementOwner, id: saved.id), identity: viewer.identity)
    try await waitForFiles {
      servers.connectedGraph(for: replacementOwner.identity.serverID)?.handshake.cursor.identity
        == replacementOwner.identity
    }
    let newGraph = try XCTUnwrap(servers.connectedGraph(for: replacementOwner.identity.serverID))
    let activated = servers.dispatchSwitcherAction(
      .select(
        .init(
          serverID: newGraph.serverID,
          resourceID: newGraph.workspaceStore.selectedWorkspaceID.rawValue)),
      confirmation: .none)
    guard case .succeeded = activated else {
      return XCTFail("Could not activate the replacement owner")
    }
    await replacementOwner.publishTools(
      hostToolSnapshot(incarnation: "replacement", epoch: "new-epoch"))
    try await waitForHostToolRow("tool-buffer", local: local, graph: newGraph)
    guard case .unavailable = try await newGraph.dispatchAsync(latest) else {
      return XCTFail("A row from the old graph could act on the replacement owner")
    }
    let dispatched = await owner.toolActions
    let replacementActions = await replacementOwner.toolActions
    XCTAssertEqual(dispatched, [])
    XCTAssertEqual(replacementActions, [])
  }

  func testForwardedPaletteDispatchesNestedSSHToolsAndRejectsReplacedHelper() async throws {
    let (owner, sshOwner, resource) = try nestedToolOwner()
    let (local, graph) = try await makeRuntime(
      owner: owner, methods: CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods)
    let palette = local.commandPaletteController
    palette.open(context: graph.actionContext())
    palette.updateQuery("tool-target")
    await palette.waitForPendingSearchForTesting()
    XCTAssertTrue(palette.flatRows.isEmpty)

    await sshOwner.publishTools(hostToolSnapshot(
      incarnation: OwnerPaneService.helperID, epoch: resource.generation,
      paneID: resource.terminalID))
    try await waitForFiles { palette.selectedRow?.primaryAction.actionID == RemoteToolActions.selectTmux }
    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    let tmuxActions = await sshOwner.toolActions
    XCTAssertEqual(tmuxActions.map(\.targetID), ["$2"])

    try await waitForHostToolRow("tool-buffer", local: local, graph: graph)
    let captured = try XCTUnwrap(palette.selectedRow?.primaryAction)
    XCTAssertEqual(captured.actionID, RemoteToolActions.openNvim)
    let request = ActionRequest(id: RemoteToolActions.openNvim, payload: captured.payload ?? [:])
    await sshOwner.publishTools(hostToolSnapshot(
      incarnation: "replacement-helper", epoch: resource.generation, paneID: resource.terminalID))
    try await waitForFiles {
      palette.selectedRow?.primaryAction.payload?["pty_incarnation"] == .string("replacement-helper")
    }
    guard case .unavailable = try await graph.dispatchAsync(request) else {
      return XCTFail("A row captured for the previous helper could act")
    }
    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    let actions = await sshOwner.toolActions
    XCTAssertEqual(actions.map(\.method), [.selectTmux, .openNvim])
    XCTAssertEqual(actions.last?.absoluteRemotePath, "/repo/tool-buffer.txt")
    let hostRequests = await owner.toolRequests
    XCTAssertEqual(hostRequests, [])
  }

  func testForwardedPaletteKeepsOneRowForAnOpenFileWhileTheIndexLoads() async throws {
    let owner = try hostToolOwner()
    await owner.addFile("/repo/notes.txt")
    await owner.publishTools(hostToolSnapshot(buffers: ["/repo/tool-buffer.txt", "/repo/notes.txt"]))
    let (local, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods.union(["tools.read", "tools.action"]))
    try await waitForHostToolRow("tool-buffer", local: local, graph: graph)
    let palette = local.commandPaletteController
    openFilesScope(local, graph: graph)
    palette.updateQuery("not")
    let buffer = palette.flatRows.filter { $0.title == "notes.txt" }
    XCTAssertEqual(buffer.map(\.primaryAction.actionID), [RemoteToolActions.openNvim])
    XCTAssertFalse(buffer.contains { $0.secondaryActions.contains { $0.actionID == "file_preview.open" } })
    await palette.waitForPendingSearchForTesting()
    let notes = palette.flatRows.filter { $0.title == "notes.txt" }
    XCTAssertEqual(notes.map(\.kind), [.file])
    XCTAssertEqual(notes.map(\.primaryAction.actionID), [RemoteToolActions.openNvim])
    XCTAssertEqual(notes.map(\.id), buffer.map(\.id))
    XCTAssertTrue(notes.allSatisfy { $0.secondaryActions.contains { $0.actionID == "file_preview.open" } })
  }

  func testForwardedOwnerFileOffersNeovimActionsAndDispatchesToHost() async throws {
    let owner = try hostToolOwner()
    let snapshot = hostToolSnapshot()
    let path = "/repo/other.txt"
    XCTAssertFalse(snapshot.registrations.contains {
      $0.currentFile == path || $0.buffers.contains(path)
    })
    await owner.publishTools(snapshot)
    let (local, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods.union(["tools.read", "tools.action"]))
    try await waitForHostToolRow("tool-buffer", local: local, graph: graph)
    let palette = local.commandPaletteController
    openFilesScope(local, graph: graph)
    palette.updateQuery("other.txt")
    await palette.waitForPendingSearchForTesting()
    let row = try XCTUnwrap(palette.selectedRow)
    XCTAssertEqual(row.kind, .file)
    XCTAssertEqual(row.primaryAction.actionID, RemoteToolActions.openNvim)
    XCTAssertTrue(row.secondaryActions.contains { $0.actionID == "file_preview.open" })
    let actions = [row.primaryAction] + row.secondaryActions.filter {
      $0.actionID == RemoteToolActions.openNvim
    }
    XCTAssertEqual(actions.compactMap { $0.payload?["open_mode"] }, [
      .string("current_window"), .string("vertical_split"), .string("horizontal_split"),
    ])
    XCTAssertEqual(
      actions.compactMap { $0.payload?["remote_path"] }, Array(repeating: .string(path), count: 3))

    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    let sent = await owner.toolActions
    XCTAssertEqual(sent.map(\.absoluteRemotePath), [path])
    XCTAssertEqual(sent.map(\.openMode), [.currentWindow])

    var outsidePayload = try XCTUnwrap(actions.first?.payload)
    let outsidePath = "/outside/unopened.txt"
    outsidePayload["remote_path"] = .string(outsidePath)
    let outsideRequest = ActionRequest(id: RemoteToolActions.openNvim, payload: outsidePayload)
    let opened = try await graph.dispatchAsync(outsideRequest)
    XCTAssertEqual(opened, .succeeded(ActionDispatchReceipt(actionID: RemoteToolActions.openNvim)))

    await owner.refuseToolOpen(outsidePath)
    let result = try await graph.dispatchAsync(outsideRequest)
    guard case .failed(let failure) = result else {
      return XCTFail("Expected failed Neovim action, got \(result)")
    }
    XCTAssertEqual(failure.message, "Neovim did not confirm that it opened the file.")
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "tool_action_failed")
    let requests = await owner.toolRequests
    XCTAssertEqual(requests.filter { $0 == "tools.action" }.count, 3)
    let accepted = await owner.toolActions
    XCTAssertEqual(accepted.map(\.absoluteRemotePath), [path, outsidePath])
  }

  func testFocusingAnotherPaneDropsRetainedFileRowsCarryingTheOldPanesNeovim() async throws {
    let owner = try hostToolOwner(secondPane: true)
    await owner.publishTools(hostToolSnapshot())
    let (local, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods.union(["tools.read", "tools.action"]))
    try await waitForHostToolRow("tool-buffer", local: local, graph: graph)
    let palette = local.commandPaletteController
    openFilesScope(local, graph: graph)
    palette.updateQuery("other.tx")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.selectedRow?.primaryAction.actionID, RemoteToolActions.openNvim)

    let tab = try XCTUnwrap(graph.workspaceStore.selectedTabStore.selectedTab?.id)
    _ = graph.claimFocus("other-terminal", in: tab, realizeFocus: false)
    // Only the synchronous pass has run here, so these rows are the retained ones.
    palette.updateQuery("other.txt")
    XCTAssertFalse(palette.flatRows.contains { $0.primaryAction.actionID == RemoteToolActions.openNvim })
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.selectedRow?.kind, .file)
    XCTAssertNotEqual(palette.selectedRow?.primaryAction.actionID, RemoteToolActions.openNvim)
  }

  func testForwardedNvimFileActionsSurviveRemovingPreview() async throws {
    let path = "/repo/other.txt"
    let owner = FilesOwnerFixture(
      replies: [
        .layout(
          "remote", ServerSessionSnapshot(rows: try Self.workspaceRows(secondPane: true)),
          resetCounter: 0),
        .mutation("preview"), .mutation("removed"),
      ], files: [path: "owner"])
    await owner.publishTools(hostToolSnapshot())
    let (local, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods.union(["tools.read", "tools.action"]),
      liveLayout: true)
    defer { local.remoteServers.activateLocal() }
    let surface = try XCTUnwrap(graph.selectedSurface())
    try await waitForHostToolRow("tool-buffer", local: local, graph: graph)
    let payload = try XCTUnwrap(graph.tools.nvimFilePayload(in: graph.actionContext()))
    let palette = local.commandPaletteController
    openFilesScope(local, graph: graph)
    palette.updateQuery("other.txt")
    await palette.waitForPendingSearchForTesting()
    let row = try XCTUnwrap(palette.selectedRow)
    XCTAssertEqual(row.primaryAction.actionID, RemoteToolActions.openNvim)
    XCTAssertTrue(row.secondaryActions.contains { $0.actionID == "file_preview.open" })
    palette.openActionList()
    XCTAssertTrue(palette.isActionListOpen)
    palette.updateActionListQuery("Open Preview")
    palette.runActionListSelected()
    await palette.waitForPendingDispatchForTesting()

    let slot = try XCTUnwrap(surface.controller.focusedPaneId)
    let selected = try XCTUnwrap(surface.controller.selectedTab(inPane: slot))
    XCTAssertEqual(selected.kind, "filePreview")
    XCTAssertEqual(surface.controller.tabs(inPane: slot).count, 2)
    XCTAssertEqual(graph.tools.nvimFilePayload(in: graph.actionContext()), payload)
    // The chrome only asks the server to close; the server's batch removes the preview.
    graph.showCloseFailure = { _, _ in }
    let close = try XCTUnwrap(surface.controller.onTabCloseRequest)
    XCTAssertFalse(close(selected.id, slot))
    let previewID = try XCTUnwrap(surface.tabIDMap[selected.id])
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    guard case .closed = graph.workspaceStore.selectedTabStore.closePaneContent(previewID, in: tabID)
    else { return XCTFail("Could not remove the preview") }

    let context = graph.actionContext()
    XCTAssertEqual(context.selectedPane?.id, "files-terminal")
    XCTAssertEqual(context.lastTerminalLikePane?.id, "files-terminal")
    XCTAssertEqual(graph.tools.nvimFilePayload(in: context), payload)
    palette.open(context: context, scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("other.txt")
    await palette.waitForPendingSearchForTesting()
    XCTAssertTrue(palette.selectedRow?.secondaryActions.contains {
      $0.actionID == RemoteToolActions.openNvim
    } == true)
  }

  func testForwardedPaletteDoesNotSearchOwnerHomeFromNestedSSH() async throws {
    let (owner, sshOwner, resource) = try nestedToolOwner()
    await owner.addFile("/remote-home/other.txt")
    await sshOwner.publishTools(hostToolSnapshot(
      incarnation: OwnerPaneService.helperID, epoch: resource.generation,
      paneID: resource.terminalID, cwd: nil))
    let (local, graph) = try await makeRuntime(
      owner: owner, methods: CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods
        .union(Self.fileMethods).union(["tools.read", "tools.action"]))
    try await waitForHostToolRow("tool-buffer", local: local, graph: graph)
    XCTAssertNil(graph.files.tree.rootPath)
    let palette = local.commandPaletteController
    palette.updateQuery("tool-buff")
    XCTAssertEqual(palette.selectedRow?.primaryAction.actionID, RemoteToolActions.openNvim)
    openFilesScope(local, graph: graph)
    palette.updateQuery("other.txt")
    await palette.waitForPendingSearchForTesting()
    XCTAssertTrue(palette.flatRows.isEmpty)
    XCTAssertEqual(palette.renderModel.feedback, "File search is unavailable for this remote folder.")
    let requests = await owner.fileRequests
    XCTAssertFalse(requests.contains("files.index.open"))
  }

  func testForwardedFilesAndGitFollowSSHAndNeovimDirectories() async throws {
    let (owner, sshOwner, resource) = try nestedToolOwner(reportsCWD: true)
    let (_, graph) = try await makeRuntime(
      owner: owner, methods: CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods
        .union(Self.fileMethods).union(ForwardedGitRuntime.requiredMethods)
        .union(["ssh.git.capabilities"]))
    let toggle = graph.dispatch(ActionRequest(id: "workspace_tab.toggle_files_sidebar"))
    guard case .succeeded = toggle else { return XCTFail("Could not show Files") }
    try await waitForFiles { graph.files.tree.rootPath == "/srv/app" }
    await sshOwner.reportFileSearchCWD("/srv/next")
    try await waitForFiles { graph.files.tree.rootPath == "/srv/next" }
    await sshOwner.publishTools(hostToolSnapshot(
      incarnation: OwnerPaneService.helperID, epoch: resource.generation,
      paneID: resource.terminalID, cwd: "/nvim/project"))
    try await waitForFiles {
      graph.files.tree.presentation().state.rootContext?.rootPath == "/nvim/project"
        && !FileTreePanelModel(state: graph.files.tree.presentation().state).visibleRows.isEmpty
    }
    let git = try XCTUnwrap(graph.git)
    try await waitForFiles { git.store.model(for: "files-tab")?.target?.localCWD == "/nvim/project" }
    XCTAssertEqual(git.store.model(for: "files-tab")?.target?.cwdSource, .nvimPlugin)
    let state = graph.files.tree.presentation().state
    let panel = FileTreePanelModel(state: state)
    let row = try XCTUnwrap(panel.visibleRows.first)
    let open = graph.dispatch(panel.openPreviewRequest(for: row))
    guard case .succeeded = open else { return XCTFail("Could not open SSH Files row: \(open)") }
    let path = "/nvim/project/notes.txt"
    let preview = try await openedPreview(in: graph.workspaceStore.selectedTabStore)
      .filePreviewContext?.location.remote
    XCTAssertEqual(preview?.path, path)
    XCTAssertEqual(preview?.sourcePaneContentID, "nested-pane")
    for _ in 0..<200 {
      if await sshOwner.fileRequests.contains("fs.read:" + path) { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let helperRequests = await sshOwner.fileRequests
    XCTAssertTrue(helperRequests.contains("fs.list:/nvim/project"))
    XCTAssertTrue(helperRequests.contains("fs.read:" + path))
    let ownerRequests = await owner.fileRequests
    XCTAssertFalse(ownerRequests.contains("files.list"))
    XCTAssertFalse(ownerRequests.contains("files.read"))
  }

  func testForwardedPaletteSearchesManagedSSHWithOwnerActions() async throws {
    let (owner, sshOwner, resource) = try nestedToolOwner(reportsCWD: true)
    await sshOwner.publishTools(
      hostToolSnapshot(
        incarnation: OwnerPaneService.helperID, epoch: resource.generation,
        paneID: resource.terminalID, cwd: nil))
    let (local, graph) = try await makeRuntime(
      owner: owner,
      methods: CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods
        .union(Self.fileMethods))
    try await waitForHostToolRow("tool-buffer", local: local, graph: graph)
    let palette = local.commandPaletteController
    await sshOwner.holdFileSearch(root: "/srv/app")
    addTeardownBlock { await sshOwner.resumeFileSearch() }
    openFilesScope(local, graph: graph)
    palette.updateQuery("notes")
    XCTAssertEqual(palette.renderModel.emptyResultsMessage, "Searching…")
    for _ in 0..<200 {
      if await sshOwner.isFileSearchPaused { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let paused = await sshOwner.isFileSearchPaused
    XCTAssertTrue(paused)
    XCTAssertEqual(palette.renderModel.emptyResultsMessage, "Searching…")
    await sshOwner.reportFileSearchCWD("/srv/next")
    try await waitForFiles { palette.selectedRow?.subtitle == "/srv/next/notes.txt" }
    let path = "/nvim/project/notes.txt"
    await sshOwner.publishTools(
      hostToolSnapshot(
        incarnation: OwnerPaneService.helperID, epoch: resource.generation,
        paneID: resource.terminalID, buffers: [path], cwd: "/nvim/project", revision: 2))
    try await waitForFiles { palette.selectedRow?.subtitle == path }
    await sshOwner.resumeFileSearch()
    await palette.waitForPendingSearchForTesting()

    let row = try XCTUnwrap(palette.selectedRow)
    XCTAssertEqual(palette.flatRows.map(\.title), ["notes.txt"])
    XCTAssertEqual(palette.flatRows.map(\.subtitle), [path])
    XCTAssertEqual(row.primaryAction.payload?["open_mode"], .string("current_window"))
    XCTAssertEqual(
      row.secondaryActions.compactMap { $0.payload?["open_mode"] }, [.string("vertical_split")])
    XCTAssertEqual(row.secondaryActions.last?.title, "Open Preview")
    palette.openActionList()
    palette.updateActionListQuery("Vertical Split")
    palette.runActionListSelected()
    await palette.waitForPendingDispatchForTesting()
    let actions = await sshOwner.toolActions
    XCTAssertEqual(actions.map(\.absoluteRemotePath), [path])
    XCTAssertEqual(actions.map(\.openMode), [.verticalSplit])
    palette.open(context: graph.actionContext(), scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("notes")
    await palette.waitForPendingSearchForTesting()
    palette.openActionList()
    palette.updateActionListQuery("Open Preview")
    palette.runActionListSelected()
    let preview = try await openedPreview(in: graph.workspaceStore.selectedTabStore)
      .filePreviewContext?.location.remote
    XCTAssertEqual(preview?.path, path)
    XCTAssertEqual(preview?.rootPath, "/nvim/project")
    XCTAssertEqual(preview?.sourcePaneContentID, "nested-pane")
    var helperCalls = await sshOwner.fileRequests
    for _ in 0..<200 where !helperCalls.contains("fs.read:" + path) {
      try await Task.sleep(for: .milliseconds(10))
      helperCalls = await sshOwner.fileRequests
    }
    XCTAssertTrue(helperCalls.contains("fs.read:" + path))
    let fileRequests = await owner.fileRequests
    XCTAssertFalse(fileRequests.contains("files.index.open"))
  }

  func assertForwardedSSHPreview(
    _ graph: ForwardedWorkspaceGraph, paneID: PaneContentID, root: String
  ) async throws {
    try await waitForFiles {
      guard case .text(let content) = graph.files.previews.model(for: paneID)?.content else {
        return false
      }
      return content.text == "owner preview"
    }
    let model = try XCTUnwrap(graph.files.previews.model(for: paneID))
    let location = try XCTUnwrap(model.context.location.remote)
    let target = try XCTUnwrap(graph.files.previews.remoteRuntime?.commentTarget(for: location))
    XCTAssertEqual(target.path, root)
    XCTAssertEqual(target.paneContentID, location.sourcePaneContentID)
    XCTAssertEqual(target.remoteCapabilitySessionID, OwnerPaneService.helperID)
    XCTAssertNotNil(target.remoteConnectionGeneration)
    let treeTarget = try XCTUnwrap(ForwardedFilesTree.rootTarget(graph: graph, context: graph.actionContext()))
    XCTAssertEqual(treeTarget.rootPath, root)
    let listing = try await graph.files.readSSHTree(
      target: try XCTUnwrap(treeTarget.remoteContext),
      request: SSHRemoteFilesRequest(method: .list, root: root, path: root))
    guard case .list(let entries, _) = listing else { return XCTFail("Expected an SSH listing") }
    XCTAssertEqual(entries.map(\.name), ["notes.txt"])
  }

  func nestedToolOwner(
    reportsCWD: Bool = false, otherSplit: Bool = false, git: GitOwnerFixture? = nil,
    snippetTitle: String? = nil, previewRoot: String? = nil, initialOtherTab: Bool = false,
    previewInInitialTab: Bool = false,
    extraMutations: Int = 0, laterMutations: [String] = [], resourceOwner: ServerIdentity? = nil,
    listsProfiles: Bool = false
  ) throws -> (
    FilesOwnerFixture, OwnerPaneService, ServerSSHConnectionResource
  ) {
    let identity = ServerIdentity(serverID: "remote-owner", epoch: "remote-epoch")
    let resource = OwnerPaneService.persistedResource(owner: resourceOwner ?? identity)
    let tab: WorkspaceTabID = "files-tab"
    let pane: PaneContentID = "nested-pane"
    let profile = try SSHProfile(
      id: OwnerPaneService.profileID, profileRevision: 1, displayName: "Fixture owner",
      address: "fixture.invalid", createdAt: Date(), updatedAt: Date())
    let context = SSHTerminalPaneContext(
      launchIdentity: try SSHPaneLaunchIdentity(profile: profile), serverResource: resource)
    let previewID: PaneContentID = "ssh-preview"
    let initialTab: WorkspaceTabID = "initial-tab"
    let preview = try previewRoot.map { root in
      SessionRestoreFixture.panePayload(
        id: previewID, tabID: previewInInitialTab ? initialTab : tab, kind: .filePreview, terminalContext: nil,
        filePreviewContext: .init(location: .remote(try RemoteFileLocation(
          sourcePaneContentID: pane, launchIdentity: context.launchIdentity,
          rootPath: root, path: root + "/notes.txt"))))
    }
    let previewIDs = preview == nil ? [] : [previewID]
    let previewSlots = preview == nil ? [] : ["preview-slot"]
    let initialPane: PaneContentID = "initial-pane"
    let rows = try SessionRestoreFixture.rows(
      selectedTabID: initialOtherTab ? initialTab : tab,
      tabs: [SessionRestoreFixture.tabPayload(
        id: tab, focusedPaneID: otherSplit ? "other-terminal" : pane)]
        + (initialOtherTab ? [SessionRestoreFixture.tabPayload(id: initialTab, focusedPaneID: initialPane)] : []),
      panes: [
        SessionRestoreFixture.panePayload(
          id: pane, tabID: tab, kind: .sshTerminal, terminalContext: nil, sshTerminalContext: context),
      ] + (otherSplit ? [SessionRestoreFixture.panePayload(id: "other-terminal", tabID: tab)] : [])
        + [preview].compactMap { $0 }
        + (initialOtherTab ? [SessionRestoreFixture.panePayload(id: initialPane, tabID: initialTab)] : []),
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tab, paneIDs: (otherSplit ? ["other-terminal", pane] : [pane])
            + (previewInInitialTab ? [] : previewIDs),
          slotIDs: (otherSplit ? ["other-slot", "nested-slot"] : ["nested-slot"])
            + (previewInInitialTab ? [] : previewSlots)),
      ] + (initialOtherTab ? [SessionRestoreFixture.layoutPayload(
        tabID: initialTab, paneIDs: [initialPane] + (previewInInitialTab ? previewIDs : []),
        slotIDs: ["initial-slot"] + (previewInInitialTab ? previewSlots : []))] : []))
    let ssh = OwnerPaneService(
      rows: rows, listsProfiles: listsProfiles, readyHelper: true, reportsCWD: reportsCWD)
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: rows))]
        + (reportsCWD ? [.mutation("preview")] : [])
        + (0..<extraMutations).map { .mutation("extra-\($0)") }
        + laterMutations.map { .mutation($0) },
      identity: identity, files: ["/repo/other.txt": "owner"],
      snippetTitle: snippetTitle ?? (git == nil ? nil : "SSH fixture"), sshOwner: ssh, sshGit: git)
    return (owner, ssh, resource)
  }

  func hostToolOwner(
    secondPane: Bool = false, paused: Set<String> = [],
    identity: ServerIdentity = .init(serverID: "owner", epoch: "epoch")
  ) throws -> FilesOwnerFixture {
    let snapshot = ServerSessionSnapshot(rows: try Self.workspaceRows(secondPane: secondPane))
    return FilesOwnerFixture(
      replies: [.layout("remote", snapshot)], identity: identity,
      files: ["/repo/other.txt": "owner"], paused: paused)
  }

  func hostToolSnapshot(
    incarnation: String = "initial", epoch: String = "epoch", paneID: String = "files-terminal",
    buffers: [String] = ["/repo/tool-buffer.txt"], cwd: String? = "/repo", revision: UInt64 = 1
  ) -> RemoteToolSnapshotEvent {
    let session = RemoteToolSessionAddress(
      remoteCapabilitySessionID: incarnation, paneContentID: paneID,
      connectionGeneration: epoch)
    return RemoteToolSnapshotEvent(
      address: session, revision: revision,
      registrations: [
        RemoteToolRegistration(
          address: .init(
            session: session, toolKind: .tmux, toolInstanceID: "tmux", toolGeneration: 1),
          registrationID: "fixture-tmux", registrationGeneration: 1,
          capabilityID: "tmux-capability",
          tmux: .init(
            serverID: "51", sessionID: "$0", windowID: "@0", paneID: "%0",
            targets: [.init(kind: .session, id: "$2", name: "tool-target")]),
          capabilities: ["tmux.select"]),
        RemoteToolRegistration(
          address: .init(
            session: session, toolKind: .nvim, toolInstanceID: "editor", toolGeneration: 1),
          registrationID: "fixture-editor", registrationGeneration: 2,
          capabilityID: "editor-capability",
          cwd: cwd, capabilities: ["nvim.open"], currentFile: "/repo/tool-current.txt",
          buffers: buffers),
      ])
  }

  /// Index files are searched only in the Files scope; reopen the palette there.
  private func openFilesScope(_ local: IbudoRuntime, graph: ForwardedWorkspaceGraph) {
    let palette = local.commandPaletteController
    palette.close()
    palette.open(context: graph.actionContext(), scope: PaletteScopes.scope(id: "files"))
  }

  private func waitForHostToolRow(
    _ query: String, local: IbudoRuntime, graph: ForwardedWorkspaceGraph, incarnation: String? = nil
  ) async throws {
    let palette = local.commandPaletteController
    if !palette.isOpen { palette.open(context: graph.actionContext()) }
    palette.updateQuery(query)
    await palette.waitForPendingSearchForTesting()
    try await waitForFiles {
      guard let row = palette.selectedRow, row.title.contains(query) else { return false }
      return incarnation.map { row.primaryAction.payload?["pty_incarnation"] == .string($0) }
        ?? true
    }
    await palette.waitForPendingSearchForTesting()
  }

  func testForwardedFileTreeActionsRequireARootEvenWithFilesPanelActive() async throws {
    // The owner's terminal starts in the searched folder, so the runtime's own file search root
    // is that folder and cannot replace the one this test sets.
    let root = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let rows = try Self.workspaceRows(reportedCWD: root.path)
    let owner = FilesOwnerFixture(replies: [.layout("remote", ServerSessionSnapshot(rows: rows))])
    // Without owner file methods the tree has no root to target.
    let (_, graph) = try await makeRuntime(owner: owner, methods: [])
    XCTAssertNil(graph.files.tree.rootPath)
    var context = graph.actionContext()
    context.activePanelMode = .files
    let handlers = graph.files.tree.actions()
    let unavailable = ActionAvailability.unavailable(
      ActionUnavailable(
        reason: "No Files panel root is available.", diagnosticCode: "missing_file_tree_root"))

    XCTAssertEqual(handlers.refreshAvailability(ActionRequest(id: "file_tree.refresh"), context), unavailable)
    XCTAssertEqual(
      handlers.toggleDotfilesAvailability(ActionRequest(id: "file_tree.toggle_dotfiles"), context),
      unavailable)
    XCTAssertEqual(
      handlers.toggleNoiseAvailability(ActionRequest(id: "file_tree.toggle_noise"), context), unavailable)
  }

  func testForwardedToolsReadOnceThenOnlyOnAToolsChange() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))])
    // The server's wait timeout reports an unchanged revision; it is not a reason to read again.
    let timeouts = 3
    await owner.timeOutToolsWaits(timeouts)
    let (local, graph) = try await makeRuntime(
      owner: owner,
      methods: ["tools.read", "tools.action", "changes.wait"],
      changeDomains: ["tools"])

    // The first read is done once its `changes.wait` is pending, after the timed-out waits.
    for _ in 0..<400 {
      if await owner.toolsWaitCount > timeouts { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    let initialWaits = await owner.toolsWaitCount
    XCTAssertGreaterThan(initialWaits, timeouts, "Expected ForwardedToolsRuntime to wait again after each timeout")
    let waitedTerminals = Set(await owner.toolsWaitTerminalIDs)
    XCTAssertEqual(waitedTerminals, ["files-terminal"], "The wait is scoped to the bound pane")
    func toolReads() async -> Int { await owner.toolRequests.filter { $0 == "tools.read" }.count }
    let readsWhileIdle = await toolReads()
    XCTAssertEqual(readsWhileIdle, 1)
    try await Task.sleep(for: .milliseconds(50))
    let readsAfterIdle = await toolReads()
    XCTAssertEqual(readsAfterIdle, 1, "A snapshot stays valid, so nothing re-reads without a change")

    await owner.publishTools(hostToolSnapshot(incarnation: "wake-1", epoch: "epoch"))
    try await waitForHostToolRow("tool-buffer", local: local, graph: graph, incarnation: "wake-1")
    let readsAfterChange = await toolReads()
    XCTAssertEqual(readsAfterChange, 2)
    let waitsAfterWake = await owner.toolsWaitCount
    XCTAssertGreaterThanOrEqual(waitsAfterWake, initialWaits + 1)
  }
}
