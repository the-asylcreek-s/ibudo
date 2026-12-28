import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import XCTest
import os

@testable import IbudoAppShell
@testable import IbudoTerminalRuntime

extension ForwardedFilesOwnershipTests {
  func testFirstRemotePaletteOpenOffersCloseForFocusedTerminal() async throws {
    let owner = FilesOwnerFixture(replies: [
      .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows(secondPane: true))),
    ])
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let (viewer, graph) = try await makeRuntime(owner: owner, remoteAdapter: adapter)
    _ = try XCTUnwrap(graph.selectedSurface())
    viewer.focusActiveWorkspace(in: nil)
    XCTAssertEqual(adapter.focusedPaneContentIDs.last, "files-terminal")
    XCTAssertEqual(graph.actionContext().keyboardOwnerPane?.id, "files-terminal")
    XCTAssertEqual(
      viewer.actionDispatcher.availability(
        ActionRequest(id: "pane.close"), context: graph.actionContext()),
      .available)

    let palette = await openForwardedPalette(viewer, query: "Close Pane")
    XCTAssertEqual(palette.selectedRow?.actionID, "pane.close")
    XCTAssertEqual(palette.selectedRow?.shortcut, ShortcutDisplay(strokes: [["⌘", "w"]]))
  }

  func testRemoteTerminalShortcutsFocusAndRouteCloseToOwnerPane() async throws {
    let owner = FilesOwnerFixture(replies: [
      .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows(secondPane: true)))
    ])
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let (viewer, graph) = try await makeRuntime(owner: owner, remoteAdapter: adapter)
    _ = try XCTUnwrap(graph.selectedSurface())
    viewer.focusActiveWorkspace(in: nil)
    let currentActionContext = AppShellRouteContextProvider.currentActionContext
    AppShellRouteContextProvider.currentActionContext = {
      viewer.activeActionContext(focusedWindowID: "main-window")
    }
    defer { AppShellRouteContextProvider.currentActionContext = currentActionContext }
    let runtime = viewer.commandRoutingRuntime

    func dispatch(
      _ characters: String, keyCode: UInt16, flags: NSEvent.ModifierFlags,
      actionID: ActionID, paneID: PaneContentID
    ) throws {
      let event = try XCTUnwrap(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
        characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: keyCode))
      let key = try XCTUnwrap(ShortcutEventAdapter.keyEvent(from: event))
      let route = AppShellRouteContextProvider.routeContext(for: event)
      XCTAssertTrue(route.terminalFocused)
      XCTAssertEqual(route.actionContext.keyboardOwnerPane?.id, paneID)
      XCTAssertEqual(
        CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
          event: event, keyEvent: key, runtime: runtime, routeContext: route),
        .dispatch(ActionRequest(id: actionID), route.actionContext))
    }

    try dispatch("\u{F703}", keyCode: 124, flags: [.command, .option],
      actionID: "pane.focus_right", paneID: "files-terminal")
    XCTAssertEqual(adapter.focusedPaneContentIDs.last, "other-terminal")
    // The route names the close; the server removes the row, so nothing changes here.
    try dispatch("w", keyCode: 13, flags: [.command],
      actionID: "pane.close", paneID: "other-terminal")
  }

  func testRemotePalettePastesSnippetIntoOwnerTerminal() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
      snippetTitle: "Owner snippet")
    let adapter = PalettePasteAdapter(pasteboard: pasteboard)
    let (viewer, graph) = try await makeRuntime(
      owner: owner,
      methods: ForwardedWorkspacePanels.snippetsMethods.union(
        ForwardedWorkspacePanels.snippetReadMethods),
      remoteAdapter: adapter)
    _ = try XCTUnwrap(graph.selectedSurface())
    graph.focusSelectedPane()
    try await waitForFiles { viewer.snippets.map(\.title) == ["Owner snippet"] }
    let palette = await openForwardedPalette(viewer, query: "Owner snippet")
    let refusals = PaletteRefusals(palette)
    let row = try XCTUnwrap(palette.selectedRow)
    XCTAssertEqual(row.kind, .snippet)
    XCTAssertEqual(row.primaryAction.actionID, "snippet.paste")
    XCTAssertEqual(row.secondaryActions.filter(\.enabled).compactMap(\.actionID), ["snippet.copy"])
    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    guard refusals.last == nil else { return XCTFail(refusals.last ?? "") }
    XCTAssertFalse(palette.isOpen)
    XCTAssertEqual(adapter.pastes.map(\.pane), ["files-terminal"])
    XCTAssertEqual(adapter.pastes.map(\.text), ["body"])
  }

  func testForwardedTypingReusesTheCachedNonFileRows() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
      snippetTitle: "Owner snippet")
    let (viewer, graph) = try await makeRuntime(owner: owner, methods: Self.snippetEditMethods)
    try await waitForFiles { graph.panels.snippets.snippets.map(\.title) == ["Owner snippet"] }
    try await assertTypingReusesCachedRows(viewer, graph)
  }

  func testForwardedSSHTypingReusesTheCachedNonFileRows() async throws {
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, snippetTitle: "Owner snippet")
    await ssh.reportFileSearchCWD("/repo")
    let (viewer, graph) = try await makeRuntime(
      owner: owner,
      methods: Self.snippetEditMethods.union(Self.fileMethods)
        .union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods))
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    try await waitForFiles {
      graph.liveSSHContext(paneID: "nested-pane", tabID: tabID)?.remoteCWD?.path == "/repo"
        && graph.panels.snippets.snippets.map(\.title) == ["Owner snippet"]
    }
    _ = graph.claimFocus("nested-pane", in: tabID)
    XCTAssertEqual(graph.actionContext().selectedPane?.kind, .sshTerminal)
    try await assertTypingReusesCachedRows(viewer, graph)
  }

  func testForwardedSnippetRenameRefreshesTheOpenPalette() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
      snippetTitle: "Owner snippet")
    let (viewer, graph) = try await makeRuntime(owner: owner, methods: Self.snippetEditMethods)
    try await waitForFiles { graph.panels.snippets.snippets.map(\.title) == ["Owner snippet"] }
    let palette = await openForwardedPalette(viewer, query: "Own")
    XCTAssertEqual(paletteTitles(palette, .snippet), ["Owner snippet"])

    let rename = ActionRequest(
      id: "snippet.update",
      payload: [
        "snippet_id": .string("same-snippet"), "title": .string("Owner renamed"),
        "body": .string("body"),
      ])
    guard case .succeeded = try await graph.dispatchAsync(rename, context: graph.actionContext())
    else { return XCTFail("Could not rename the owner snippet") }
    try await waitForFiles { graph.panels.snippets.snippets.map(\.title) == ["Owner renamed"] }
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(paletteTitles(palette, .snippet), ["Owner renamed"])
  }

  func testForwardedSSHPaneDiagnosticsCarryItsSSHContext() async throws {
    let (owner, _, _) = try nestedToolOwner(reportsCWD: true)
    let (viewer, graph) = try await makeRuntime(
      owner: owner, methods: CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods)
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    _ = graph.claimFocus("nested-pane", in: tabID)
    let diagnostics = viewer.makeActivityDiagnosticsOwner()

    let report = await diagnostics.read().context
    XCTAssertEqual(report.terminal?.paneKind, .sshTerminal)
    XCTAssertEqual(report.terminal?.sshCapabilityState, .notStarted)
  }

  func testForwardedComposerDraftChangeRefreshesTheOpenPalette() async throws {
    let (viewer, graph) = try await makeRuntime(methods: ServerComposerService.methods)
    let palette = await openForwardedPalette(viewer, query: "Composer")
    func offersCopy() -> Bool {
      palette.results.sections.flatMap(\.rows).contains { $0.actionID == "composer.copy" }
    }
    XCTAssertFalse(offersCopy())

    let store = graph.workspaceStore.selectedTabStore
    store.updateComposerDraftBody("owner draft", for: store.selectedTabID)
    for _ in 0..<5 { await Task.yield() }
    await palette.waitForPendingSearchForTesting()
    XCTAssertTrue(offersCopy())
    store.clearComposerDraft(for: store.selectedTabID)
    for _ in 0..<5 { await Task.yield() }
    await palette.waitForPendingSearchForTesting()
    XCTAssertFalse(offersCopy())
  }

  /// The Files scope shows no snippets; refreshing it would only repeat its file search.
  func testForwardedSnippetRenameLeavesTheFilesScopeAlone() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
      snippetTitle: "Owner snippet")
    let (viewer, graph) = try await makeRuntime(owner: owner, methods: Self.snippetEditMethods)
    try await waitForFiles { graph.panels.snippets.snippets.map(\.title) == ["Owner snippet"] }
    XCTAssertEqual(
      viewer.actionDispatcher.dispatch(
        ActionRequest(id: "palette.scope.files"),
        context: viewer.activeActionContext(focusedWindowID: "main-window")),
      .succeeded(ActionDispatchReceipt(actionID: "palette.scope.files")))
    let palette = viewer.commandPaletteController
    XCTAssertEqual(palette.activeScope?.id, "files")
    await palette.waitForPendingSearchForTesting()
    let revision = palette.searchRowsRevision

    let rename = ActionRequest(
      id: "snippet.update",
      payload: [
        "snippet_id": .string("same-snippet"), "title": .string("Owner renamed"),
        "body": .string("body"),
      ])
    guard case .succeeded = try await graph.dispatchAsync(rename, context: graph.actionContext())
    else { return XCTFail("Could not rename the owner snippet") }
    try await waitForFiles { graph.panels.snippets.snippets.map(\.title) == ["Owner renamed"] }
    XCTAssertEqual(palette.searchRowsRevision, revision)
  }

  /// Every loaded graph is bound to the one palette; a hidden graph's ticks must not re-search it.
  func testAHiddenForwardedGraphLeavesTheLocalPaletteAlone() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))])
    let (viewer, graph) = try await makeRuntime(owner: owner)
    viewer.remoteServers.activateLocal()
    XCTAssertFalse(graph.isDisplayed)
    let palette = viewer.commandPaletteController
    palette.open(context: viewer.activeActionContext(focusedWindowID: "main-window"))
    defer { palette.close() }
    await palette.waitForPendingSearchForTesting()
    let revision = palette.searchRowsRevision

    graph.toolsDidChange()
    graph.composerDidChange()
    graph.githubDidChange()
    await palette.waitForPendingSearchForTesting()

    XCTAssertEqual(palette.searchRowsRevision, revision)
  }

  func testForwardedSSHProfileRenameRefreshesTheOpenPalette() async throws {
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, listsProfiles: true)
    await ssh.reportFileSearchCWD("/repo")
    let (viewer, graph) = try await makeRuntime(
      owner: owner,
      methods: ForwardedWorkspacePanels.profileListMethods
        .union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods))
    try await waitForFiles { graph.panels.profiles.validProfiles.count == 1 }
    let palette = await openForwardedPalette(viewer, query: "owner")
    XCTAssertEqual(paletteTitles(palette, .ssh), ["Connect to #Fixture owner"])

    await ssh.renameProfile("Renamed owner")
    graph.panels.refreshProfiles()
    try await waitForFiles { graph.panels.profiles.validProfiles.map(\.displayName) == ["Renamed owner"] }
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(paletteTitles(palette, .ssh), ["Connect to #Renamed owner"])
  }

  func testForwardedSSHCapabilityChangeRefreshesTheOpenPalette() async throws {
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true)
    await ssh.reportFileSearchCWD("/repo")
    let (viewer, graph) = try await makeRuntime(
      owner: owner,
      methods: Self.fileMethods.union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods))
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    try await waitForFiles {
      graph.liveSSHContext(paneID: "nested-pane", tabID: tabID)?.remoteCWD?.path == "/repo"
    }
    _ = graph.claimFocus("nested-pane", in: tabID)
    _ = await openForwardedPalette(viewer, query: "x")
    var refreshes = 0
    let bound = graph.files.onSSHSearchContextChanged
    graph.files.onSSHSearchContextChanged = {
      refreshes += 1
      bound?()
    }
    let registry = graph.terminalRuntimeRegistry
    let snapshot = try XCTUnwrap(registry.sshRemoteCapabilitySnapshot(for: "nested-pane"))
    registry.sshRemoteCapabilityTransitionHandler?("nested-pane", snapshot)
    XCTAssertEqual(refreshes, 1)
  }

  private func paletteTitles(
    _ palette: CommandPaletteController, _ kind: RootSearchResultKind
  ) -> [String] {
    palette.flatRows.filter { $0.kind == kind }.map(\.title)
  }

  private static let snippetEditMethods = ForwardedWorkspacePanels.snippetsMethods
    .union(ForwardedWorkspacePanels.snippetReadMethods).union(["snippets.update"])

  /// Typing is not a source refresh: a source that changes without a callback shows once the palette refreshes.
  private func assertTypingReusesCachedRows(
    _ viewer: IbudoRuntime, _ graph: ForwardedWorkspaceGraph
  ) async throws {
    func snippetTitles(_ palette: CommandPaletteController) -> [String] {
      palette.flatRows.filter { $0.kind == .snippet }.map(\.title)
    }
    let palette = await openForwardedPalette(viewer, query: "Own")
    XCTAssertEqual(snippetTitles(palette), ["Owner snippet"])
    graph.panels.snippets.didChange = nil

    let rename = ActionRequest(
      id: "snippet.update",
      payload: [
        "snippet_id": .string("same-snippet"), "title": .string("Owner renamed"),
        "body": .string("body"),
      ])
    guard case .succeeded = try await graph.dispatchAsync(rename, context: graph.actionContext())
    else { return XCTFail("Could not rename the owner snippet") }
    try await waitForFiles { graph.panels.snippets.snippets.map(\.title) == ["Owner renamed"] }

    palette.updateQuery("Owne")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(snippetTitles(palette), ["Owner snippet"])
    palette.refreshResultsIfOpen()
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(snippetTitles(palette), ["Owner renamed"])
  }

  func testRemotePaletteCopiesAndEditsOwnerSnippets() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
      snippetTitle: "Owner snippet")
    let (viewer, graph) = try await makeRuntime(
      owner: owner,
      methods: ForwardedWorkspacePanels.snippetsMethods
        .union(ForwardedWorkspacePanels.snippetReadMethods)
        .union(["snippets.update"]))
    try await waitForFiles { viewer.snippets.map(\.title) == ["Owner snippet"] }

    for (title, id) in [("Copy", ActionID("snippet.copy")), ("Edit", "snippet.edit")] {
      let palette = await openForwardedPalette(viewer, query: "Owner snippet")
      let refusals = PaletteRefusals(palette)
      XCTAssertTrue(
        palette.selectedRow?.secondaryActions.contains { $0.actionID == id && $0.enabled } == true)
      palette.openActionList()
      palette.updateActionListQuery(title)
      palette.runActionListSelected()
      await palette.waitForPendingDispatchForTesting()
      if let feedback = refusals.last { return XCTFail(feedback) }
      XCTAssertFalse(palette.isOpen)
    }
    XCTAssertEqual(pasteboard.string(forType: .string), "body")
    XCTAssertEqual(
      graph.panels.snippetEditor.editor,
      .editing("same-snippet", title: "Owner snippet", body: "body"))
  }

  func testRemotePaletteRefreshesAndCopiesFromSelectedPreview() async throws {
    let path = "/repo/owner.txt"
    let owner = FilesOwnerFixture(
      replies: [
        .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows())),
        .mutation("preview"),
      ],
      files: [path: "owner bytes"])
    let (viewer, graph) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    _ = try XCTUnwrap(graph.selectedSurface())
    XCTAssertEqual(
      graph.dispatch(ActionRequest(id: "file_preview.open", payload: ["path": .string(path)])),
      .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    try await waitForFiles { graph.actionContext().selectedPane?.kind == .filePreview }
    let pane = try XCTUnwrap(graph.actionContext().selectedPane)
    try await waitForFiles {
      guard case .text = graph.files.previews.model(for: pane.id)?.content else { return false }
      return true
    }
    let model = try XCTUnwrap(graph.files.previews.model(for: pane.id))
    model.updateSelection(FilePreviewSelection(range: 0..<5))

    for (id, copied) in [
      (ActionID("file_preview.copy_path"), path),
      ("file_preview.copy_selection", "owner"),
      ("file_preview.toggle_wrap", nil),
      ("file_preview.refresh", nil),
    ] {
      if id == "file_preview.refresh" { await owner.addFile(path) }
      let palette = await openForwardedPalette(viewer, query: "")
      let refusals = PaletteRefusals(palette)
      let index = try XCTUnwrap(palette.flatRows.firstIndex { $0.actionID == id }, id.rawValue)
      let row = palette.flatRows[index]
      XCTAssertEqual(row.primaryAction.payload ?? [:], [:])
      palette.runRow(at: index, renderedRowID: row.id)
      await palette.waitForPendingDispatchForTesting()
      if let feedback = refusals.last {
        XCTFail("\(id): \(feedback)")
        palette.close()
        continue
      }
      XCTAssertFalse(palette.isOpen)
      if let copied {
        XCTAssertEqual(pasteboard.string(forType: .string), copied)
      } else if id == "file_preview.toggle_wrap" {
        XCTAssertTrue(model.wrapsTextLines)
      } else {
        try await waitForFiles {
          guard case .text(let content) = model.content else { return false }
          return content.text == "owner"
        }
      }
    }

    graph.suspend()
    XCTAssertEqual(
      graph.dispatch(ActionRequest(id: "file_preview.toggle_wrap")),
      .succeeded(ActionDispatchReceipt(actionID: "file_preview.toggle_wrap")))
    XCTAssertFalse(model.wrapsTextLines)
  }

  func testForwardedPaneTabClickUpdatesVisibleSelectionAndSurvivesReconnect() async throws {
    let path = "/repo/owner.txt"
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"))
    let owner = FilesOwnerFixture(
      replies: [
        .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()), resetCounter: 0),
        .mutation("preview"),
      ],
      files: [path: "owner bytes"])
    let reconnected = FilesOwnerFixture(
      replies: [], identity: .init(serverID: owner.identity.serverID, epoch: "reconnected"),
      files: [path: "owner bytes"])
    let (local, graph) = try await makeRuntime(
      viewer: viewer, owner: owner, methods: Self.fileMethods,
      reconnect: (reconnected, Self.fileMethods), liveLayout: true)
    let surface = try XCTUnwrap(graph.selectedSurface())
    XCTAssertEqual(
      graph.dispatch(ActionRequest(id: "file_preview.open", payload: ["path": .string(path)])),
      .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    let preview = try await openedPreview(in: graph.workspaceStore.selectedTabStore)
    // The opener selects the preview once its command is answered, which can be after the pane is here.
    try await waitForPaneArrival { graph.actionContext().selectedPane?.id == preview.id }
    let slot = try XCTUnwrap(surface.controller.focusedPaneId)
    let tabs = surface.controller.tabs(inPane: slot)
    XCTAssertEqual(tabs.count, 2)
    let terminalTab = try XCTUnwrap(tabs.first { $0.kind == "terminal" }?.id)
    let previewTab = try XCTUnwrap(tabs.first { $0.kind == "filePreview" }?.id)
    XCTAssertEqual(surface.controller.selectedTab(inPane: slot)?.id, previewTab)

    let select = try XCTUnwrap(surface.controller.onTabSelectRequest)
    let terminalID = PaneContentID("files-terminal")
    for (target, paneID) in [
      (terminalTab, terminalID), (previewTab, preview.id), (terminalTab, terminalID),
      // Ends on the preview: a restore without the viewer's own selection picks the terminal.
      (previewTab, preview.id),
    ] {
      XCTAssertFalse(select(target, slot))
      XCTAssertEqual(graph.actionContext().selectedPane?.id, paneID)
      XCTAssertEqual(graph.workspaceStore.selectedTabStore.selectedTab?
        .layoutState.slotRecords.first?.selectedContentID, paneID)
      XCTAssertEqual(surface.controller.selectedTab(inPane: slot)?.id, target, paneID.rawValue)
    }

    // What the owner holds once its server has made the preview: both panes, in the slot as drawn.
    let live = try XCTUnwrap(graph.workspaceStore.selectedTabStore.selectedTab)
    let saved = ServerSessionSnapshot(
      rows: try SessionRestoreFixture.rows(
        selectedTabID: tabID,
        tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: terminalID)],
        panes: [
          SessionRestoreFixture.panePayload(
            id: terminalID, tabID: tabID,
            terminalContext: SessionRestoreFixture.terminalContext(
              requestedCWD: "/earlier-directory", reportedCWD: "/repo")),
          SessionRestoreFixture.panePayload(
            id: preview.id, tabID: tabID, kind: .filePreview, terminalContext: nil,
            filePreviewContext: preview.filePreviewContext),
        ],
        layouts: [
          SessionLayoutPayloadV1(
            version: 1, workspaceTabID: tabID.rawValue, layoutState: live.layoutState)
        ]))
    XCTAssertEqual(Set(saved.paneTabs.map(\.id)), [terminalID.rawValue, preview.id.rawValue])
    // The owner's rows name the terminal, so a restore on the preview can only come from the viewer.
    await reconnected.session.enqueueReply(.layout("preview", saved, resetCounter: 0))

    let runtime = local.remoteServers
    let server = try XCTUnwrap(runtime.snapshot?.servers.first)
    runtime.apply(try makeListing(reconnected, id: server.id), identity: viewer.identity)
    try await waitForFiles { runtime.activeGraph?.handshake.cursor.identity == reconnected.identity }
    let restored = try XCTUnwrap(runtime.activeGraph)
    XCTAssertEqual(restored.actionContext().selectedPane?.id, preview.id)
    let restoredSurface = try XCTUnwrap(restored.selectedSurface())
    let restoredSlot = try XCTUnwrap(restoredSurface.controller.focusedPaneId)
    XCTAssertEqual(
      restoredSurface.controller.selectedTab(inPane: restoredSlot)?.kind, "filePreview")
  }

  func testRemotePaletteRefreshesAndFiltersTheOwnerFilesPanel() async throws {
    let owner = FilesOwnerFixture(
      replies: [
        .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows())),
        .mutation("files"),
      ],
      files: ["/repo/owner.txt": "owner bytes"])
    let (viewer, graph) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    XCTAssertEqual(
      graph.dispatch(ActionRequest(id: "workspace_tab.toggle_files_sidebar")),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_files_sidebar")))
    try await waitForFiles {
      graph.files.tree.presentation().state.rootContext?.rootPath == "/repo"
    }
    let filters = graph.files.tree.presentation().state.filters
    for id: ActionID in [
      "file_tree.toggle_dotfiles", "file_tree.toggle_noise", "file_tree.refresh",
    ] {
      let palette = await openForwardedPalette(viewer, query: "")
      let refusals = PaletteRefusals(palette)
      let index = try XCTUnwrap(palette.flatRows.firstIndex { $0.actionID == id }, id.rawValue)
      palette.runRow(at: index, renderedRowID: palette.flatRows[index].id)
      await palette.waitForPendingDispatchForTesting()
      if let feedback = refusals.last {
        XCTFail("\(id): \(feedback)")
        palette.close()
        continue
      }
      XCTAssertFalse(palette.isOpen)
    }
    let updated = graph.files.tree.presentation().state.filters
    XCTAssertNotEqual(updated.showHiddenDotfiles, filters.showHiddenDotfiles)
    XCTAssertNotEqual(updated.showStaticNoise, filters.showStaticNoise)
  }

  func testRemotePaletteOpensScopesThroughTheirKeyBindingActions() async throws {
    let owner = FilesOwnerFixture(
      replies: [
        .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows())),
        .mutation("files"),
      ],
      files: ["/repo/owner.txt": "owner bytes"])
    let (viewer, graph) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    XCTAssertEqual(
      graph.dispatch(ActionRequest(id: "workspace_tab.toggle_files_sidebar")),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_files_sidebar")))
    try await waitForFiles {
      graph.files.tree.presentation().state.rootContext?.rootPath == "/repo"
    }
    let palette = viewer.commandPaletteController

    func open(_ id: ActionID, query: String) async {
      let context = viewer.activeActionContext(focusedWindowID: "main-window")
      XCTAssertEqual(
        viewer.actionDispatcher.dispatch(ActionRequest(id: id), context: context),
        .succeeded(ActionDispatchReceipt(actionID: id)))
      XCTAssertTrue(palette.isOpen)
      XCTAssertEqual(palette.openedContext, ActionContextSnapshot(focusedWindowID: "main-window"))
      palette.updateQuery(query)
      await palette.waitForPendingSearchForTesting()
    }

    await open("palette.scope.files", query: "owner")
    XCTAssertEqual(palette.activeScope?.id, "files")
    XCTAssertEqual(palette.flatRows.map(\.kind), [.file])
    palette.escape()
    XCTAssertFalse(palette.isOpen)

    await open("palette.scope.commands", query: "settings")
    XCTAssertEqual(palette.activeScope?.id, "commands")
    XCTAssertFalse(palette.flatRows.isEmpty)
    XCTAssertTrue(palette.flatRows.allSatisfy { $0.kind == .action })
    palette.escape()

    await open("palette.scope.branches", query: "")
    XCTAssertEqual(palette.renderModel.emptyResultsMessage, "Not in a git repository")
    palette.close()
  }

  func testRemotePaletteOpensSnippetAndWorkspaceScopesWithOwnerData() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
      snippetTitle: "Owner snippet")
    let (viewer, _) = try await makeRuntime(
      owner: owner,
      methods: ForwardedWorkspacePanels.snippetsMethods.union(
        ForwardedWorkspacePanels.snippetReadMethods))
    try await waitForFiles { viewer.snippets.map(\.title) == ["Owner snippet"] }
    let palette = viewer.commandPaletteController

    func open(_ id: ActionID) async {
      XCTAssertEqual(
        viewer.actionDispatcher.dispatch(
          ActionRequest(id: id), context: viewer.activeActionContext(focusedWindowID: "main-window")),
        .succeeded(ActionDispatchReceipt(actionID: id)))
      XCTAssertTrue(palette.isOpen)
      await palette.waitForPendingSearchForTesting()
    }

    await open("palette.scope.snippets")
    XCTAssertEqual(palette.activeScope?.id, "snippets")
    XCTAssertEqual(palette.flatRows.map(\.title), ["Owner snippet"])
    palette.escape()
    XCTAssertFalse(palette.isOpen)

    await open("palette.scope.workspaces")
    XCTAssertEqual(palette.activeScope?.id, "workspaces")
    XCTAssertFalse(palette.flatRows.isEmpty)
    XCTAssertTrue(palette.flatRows.allSatisfy { PaletteScopes.isWorkspaceRow($0) })
    palette.close()
  }

  func testRemotePaletteRefusesQueuedPasteAfterTabChanges() async throws {
    let owner = FilesOwnerFixture(
      replies: [
        .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows())),
        .mutation("tab"),
      ],
      snippetTitle: "Owner snippet")
    let adapter = PalettePasteAdapter(pasteboard: pasteboard)
    let (viewer, graph) = try await makeRuntime(
      owner: owner,
      methods: ForwardedWorkspacePanels.snippetsMethods.union(
        ForwardedWorkspacePanels.snippetReadMethods),
      remoteAdapter: adapter)
    let firstTab = try XCTUnwrap(graph.actionContext().workspaceTab?.id)
    let server = graph.standInPaneCreateServer()
    assertSucceeded(try await graph.dispatchAsync(ActionRequest(id: "workspace_tab.create")))
    withExtendedLifetime(server) {}
    let secondTab = try XCTUnwrap(graph.actionContext().workspaceTab?.id)
    XCTAssertNotEqual(firstTab, secondTab)
    func selectTab(_ id: WorkspaceTabID) {
      XCTAssertEqual(
        graph.dispatch(
          ActionRequest(
            id: "workspace_tab.select", payload: ["workspace_tab_id": .string(id.rawValue)])),
        .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select")))
    }
    selectTab(firstTab)
    try await waitForFiles { viewer.snippets.map(\.title) == ["Owner snippet"] }
    let palette = await openForwardedPalette(viewer, query: "Owner snippet")
    XCTAssertEqual(palette.selectedRow?.primaryAction.actionID, "snippet.paste")
    let requestsBefore = await owner.snippetRequests
    palette.runSelected()
    selectTab(secondTab)
    await palette.waitForPendingDispatchForTesting()
    XCTAssertEqual(graph.actionContext().workspaceTab?.id, secondTab)
    XCTAssertTrue(adapter.pastes.isEmpty)
    let requestsAfter = await owner.snippetRequests
    XCTAssertEqual(requestsAfter, requestsBefore)
  }

  func testRemotePaletteTargetsSelectedTerminalPane() async throws {
    let owner = FilesOwnerFixture(replies: [
      .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows(secondPane: true))),
      .mutation("maximize"), .mutation("restore"), .mutation("split-right"),
      .mutation("split-down"),
    ])
    let (viewer, graph) = try await makeRuntime(owner: owner)
    _ = try XCTUnwrap(graph.selectedSurface())
    let tab = try XCTUnwrap(graph.actionContext().workspaceTab?.id)
    let store = graph.workspaceStore.selectedTabStore
    let paneCommands = graph.sessionWriter.sessionCommands
    let channel = RecordingCommandChannel.install(on: graph.sessionWriter)
    channel.refusal = "pane_not_found"
    for id: ActionID in [
      "pane.clear_title", "pane.toggle_maximize", "pane.toggle_maximize",
      "pane.focus_right", "pane.focus_left", "pane.split_right", "pane.split_down",
    ] {
      if id == "pane.split_right" { graph.sessionWriter.sessionCommands = paneCommands }
      // Make each directional command available even if its predecessor fails.
      let pane: PaneContentID = id == "pane.focus_left" ? "other-terminal" : "files-terminal"
      XCTAssertEqual(
        graph.claimFocus(pane, in: tab), .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
      let palette = await openForwardedPalette(viewer, query: "")
      let refusals = PaletteRefusals(palette)
      let index = try XCTUnwrap(palette.flatRows.firstIndex { $0.actionID == id }, id.rawValue)
      palette.runRow(at: index, renderedRowID: palette.flatRows[index].id)
      await palette.waitForPendingDispatchForTesting()
      if id == "pane.clear_title" {
        XCTAssertTrue(palette.isOpen)
        XCTAssertEqual(refusals.last, "The server refused the change: pane_not_found.")
        palette.close()
        continue
      }
      if let feedback = refusals.last {
        XCTFail("\(id.rawValue): \(feedback)")
        palette.close()
        continue
      }
      XCTAssertFalse(palette.isOpen)
    }
    XCTAssertEqual(graph.actionContext().workspaceTab?.id, tab)
    XCTAssertEqual(store.selectedTab?.paneContents.count, 4)
    XCTAssertEqual(channel.sent.filter { $0.operation == "pane.clear_title" }, [
      .init(operation: "pane.clear_title", arguments: ["paneID": "files-terminal"]),
    ])
  }

  func testRemotePaletteClosesThePaneFocusedWhenItOpened() async throws {
    let owner = FilesOwnerFixture(replies: [
      .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows(secondPane: true)))
    ])
    let (viewer, graph) = try await makeRuntime(owner: owner)
    _ = try XCTUnwrap(graph.selectedSurface())
    let tab = try XCTUnwrap(graph.actionContext().workspaceTab?.id)
    let channel = RecordingCommandChannel.install(on: graph.sessionWriter)
    XCTAssertEqual(
      graph.claimFocus("files-terminal", in: tab),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    let palette = await openForwardedPalette(viewer, query: "Close Pane")
    XCTAssertEqual(
      graph.claimFocus("other-terminal", in: tab),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))

    let index = try XCTUnwrap(palette.flatRows.firstIndex { $0.actionID == "pane.close" })
    palette.runRow(at: index, renderedRowID: palette.flatRows[index].id)
    await palette.waitForPendingDispatchForTesting()

    let closes = channel.sent.filter { $0.operation == "pane.close" }
    XCTAssertEqual(closes.map { $0.arguments["paneID"] }, ["files-terminal"])
  }

  func testRemotePaletteSplitsThePaneFocusedWhenItOpened() async throws {
    let channel = try await runRemotePaneActionAfterFocusMoves("pane.split_right")
    let creates = channel.sent.filter { $0.operation == "pane.create" }
    XCTAssertEqual(creates.map { $0.arguments["sourcePaneID"] }, ["files-terminal"])
  }

  func testRemotePaletteClearsTheTitleOfThePaneFocusedWhenItOpened() async throws {
    let channel = try await runRemotePaneActionAfterFocusMoves("pane.clear_title")
    XCTAssertEqual(
      channel.sent.filter { $0.operation == "pane.clear_title" }.map { $0.arguments["paneID"] },
      ["files-terminal"])
  }

  func testRemotePaletteMovesThePaneFocusedWhenItOpened() async throws {
    let channel = try await runRemotePaneActionAfterFocusMoves("pane.move_right")
    let moves = channel.sent.filter { $0.operation.hasPrefix("pane.") }
    XCTAssertEqual(moves.map { $0.arguments["paneID"] }, ["files-terminal"], "\(moves)")
  }

  func testRemotePaletteMaximizesThePaneFocusedWhenItOpened() async throws {
    let owner = FilesOwnerFixture(replies: [
      .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows(secondPane: true))),
      .mutation("maximize"),
    ])
    let (viewer, graph) = try await makeRuntime(owner: owner)
    _ = try XCTUnwrap(graph.selectedSurface())
    let tab = try XCTUnwrap(graph.actionContext().workspaceTab?.id)
    XCTAssertEqual(
      graph.claimFocus("files-terminal", in: tab),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    let palette = await openForwardedPalette(viewer, query: "")
    XCTAssertEqual(
      graph.claimFocus("other-terminal", in: tab),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))

    let index = try XCTUnwrap(palette.flatRows.firstIndex { $0.actionID == "pane.toggle_maximize" })
    palette.runRow(at: index, renderedRowID: palette.flatRows[index].id)
    await palette.waitForPendingDispatchForTesting()

    XCTAssertEqual(
      graph.workspaceStore.selectedTabStore.selectedTab?.maximizedPaneContentID, "files-terminal")
  }

  /// Opens the palette with `files-terminal` focused, moves the owner's focus to `other-terminal`,
  /// then runs `id` and returns what the viewer sent to the owner.
  private func runRemotePaneActionAfterFocusMoves(_ id: ActionID) async throws -> RecordingCommandChannel {
    let owner = FilesOwnerFixture(replies: [
      .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows(secondPane: true))),
      .mutation("split-right"),
    ])
    let (viewer, graph) = try await makeRuntime(owner: owner)
    _ = try XCTUnwrap(graph.selectedSurface())
    let tab = try XCTUnwrap(graph.actionContext().workspaceTab?.id)
    let channel = RecordingCommandChannel.install(on: graph.sessionWriter)
    channel.refusal = "pane_not_found"
    XCTAssertEqual(
      graph.claimFocus("files-terminal", in: tab),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    let palette = await openForwardedPalette(viewer, query: "")
    XCTAssertEqual(
      graph.claimFocus("other-terminal", in: tab),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))

    let index = try XCTUnwrap(palette.flatRows.firstIndex { $0.actionID == id }, id.rawValue)
    palette.runRow(at: index, renderedRowID: palette.flatRows[index].id)
    await palette.waitForPendingDispatchForTesting()
    return channel
  }

  func testRemotePaletteCopiesSelectedBrowserURL() async throws {
    let owner = FilesOwnerFixture(replies: [
      .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows())),
      .mutation("browser"),
    ])
    let (viewer, graph) = try await makeRuntime(owner: owner)
    let store = graph.workspaceStore.selectedTabStore
    let url = try XCTUnwrap(URL(string: "about:blank"))
    guard
      case .created(let pane) = store.createBrowserPane(
        context: BrowserPaneContext(currentURL: url, profileID: .default))
    else { return XCTFail("Could not seed the forwarded browser pane") }
    XCTAssertEqual(
      graph.claimFocus(pane, in: store.selectedTabID, realizeFocus: false),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))

    let palette = await openForwardedPalette(viewer, query: "")
    let refusals = PaletteRefusals(palette)
    let index = try XCTUnwrap(palette.flatRows.firstIndex { $0.actionID == "browser.copy_url" })
    palette.runRow(at: index, renderedRowID: palette.flatRows[index].id)
    if let feedback = refusals.last { return XCTFail(feedback) }
    XCTAssertFalse(palette.isOpen)
    XCTAssertEqual(pasteboard.string(forType: .string), url.absoluteString)
  }

  func testRemotePaletteKeepsViewerSettingsDispatchWindowOnly() async throws {
    let lines = OSAllocatedUnfairLock(initialState: [String]())
    let trace = RuntimeTraceRecorder(lineSink: { line in lines.withLock { $0.append(line) } })
    let (viewer, graph) = try await makeRuntime(runtimeTraceRecorder: trace)
    XCTAssertNotNil(graph.actionContext().commandDeliveryTargetPane)
    XCTAssertNil(viewer.settingsConfiguration)
    let palette = await openForwardedPalette(viewer, query: "Open Settings")
    XCTAssertEqual(palette.selectedRow?.actionID, "settings.open")
    palette.runSelected()
    XCTAssertFalse(palette.isOpen)
    let dispatch = try XCTUnwrap(
      lines.withLock { values in
        values.first {
          $0.contains("\"name\":\"action.dispatch\"")
            && $0.contains("\"action.id\":\"settings.open\"")
        }
      })
    XCTAssertTrue(dispatch.contains("\"context.window_id\":\"main-window\""))
    XCTAssertFalse(dispatch.contains("\"context.workspace_tab_id\""))
    XCTAssertFalse(dispatch.contains("\"context.pane_id\""))
  }

  func testLocalPaletteKeepsItsOwnTabAndPaneForDispatch() async throws {
    let lines = OSAllocatedUnfairLock(initialState: [String]())
    let trace = RuntimeTraceRecorder(lineSink: { line in lines.withLock { $0.append(line) } })
    let (viewer, _) = try await makeRuntime(runtimeTraceRecorder: trace)
    viewer.remoteServers.activateLocal()
    XCTAssertNil(viewer.settingsConfiguration)
    let context = viewer.activeActionContext(focusedWindowID: "main-window")
    XCTAssertNotNil(context.workspaceTab)
    XCTAssertNotNil(context.commandDeliveryTargetPane)
    XCTAssertEqual(
      viewer.actionDispatcher.dispatch(ActionRequest(id: "command_palette.open"), context: context),
      .succeeded(ActionDispatchReceipt(actionID: "command_palette.open")))
    let palette = viewer.commandPaletteController
    palette.updateQuery("Open Settings")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.selectedRow?.actionID, "settings.open")
    palette.runSelected()
    XCTAssertFalse(palette.isOpen)
    let dispatch = try XCTUnwrap(
      lines.withLock { values in
        values.first {
          $0.contains("\"name\":\"action.dispatch\"")
            && $0.contains("\"action.id\":\"settings.open\"")
        }
      })
    XCTAssertTrue(dispatch.contains("\"context.workspace_tab_id\""))
    XCTAssertTrue(dispatch.contains("\"context.pane_id\""))
  }

  /// `browser.open_url` without a pane from the palette must reach the async handler: it waits for
  /// the server's pane, so a refusal reaches the user. The sync handler could only log it.
  func testRemotePaletteOpensABrowserPaneThroughTheOwnersServer() async throws {
    let owner = FilesOwnerFixture(replies: [
      .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows())),
      .mutation("first"), .mutation("second"),
    ])
    let (viewer, graph) = try await makeRuntime(owner: owner)
    let server = graph.standInPaneCreateServer()
    let store = graph.workspaceStore.selectedTabStore
    let source = try XCTUnwrap(store.selectedTab?.focusState.selectedPaneContentID)
    // Local control and routed keys decide the same way the palette does.
    XCTAssertTrue(
      ActionDispatcher(registry: graph.actionRegistry)
        .requiresAsyncDispatch(ActionRequest(id: "browser.open_url")))

    server.refusal = "invalid_profile"
    let refused = await openForwardedPalette(viewer, query: "New Browser Pane in Current Slot")
    let refusedReasons = PaletteRefusals(refused)
    try runBrowserRow(in: refused)
    await refused.waitForPendingDispatchForTesting()
    XCTAssertNotNil(refusedReasons.last)
    XCTAssertTrue(refused.isOpen)
    refused.close()

    server.refusal = nil
    let palette = await openForwardedPalette(viewer, query: "New Browser Pane in Current Slot")
    let refusals = PaletteRefusals(palette)
    try runBrowserRow(in: palette)
    await palette.waitForPendingDispatchForTesting()

    XCTAssertNil(refusals.last)
    XCTAssertEqual(server.browserReceived.map(\.sourcePaneID), [source.rawValue, source.rawValue])
    let pane = try XCTUnwrap(store.selectedTab?.paneContents.first { $0.kind == .browser })
    XCTAssertEqual(store.selectedTab?.focusState.selectedPaneContentID, pane.id)
  }

  func testLocalPaletteOpensABrowserPaneThroughTheServer() async throws {
    let (viewer, _) = try await makeRuntime()
    viewer.remoteServers.activateLocal()
    let server = viewer.paneCreateServer
    let source = try XCTUnwrap(
      viewer.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)

    server.refusal = "invalid_profile"
    let refused = await openLocalPalette(viewer, query: "New Browser Pane in Current Slot")
    var notified: [String] = []
    try await GestureFailurePresenter.$override.withValue(
      GestureFailurePresenter { _, message in notified.append(message) }
    ) {
      try runBrowserRow(in: refused)
      await refused.waitForPendingDispatchForTesting()
    }
    XCTAssertEqual(notified.count, 1)
    XCTAssertTrue(refused.isOpen)
    XCTAssertEqual(refused.query, "New Browser Pane in Current Slot")
    XCTAssertNil(refused.feedback)
    refused.close()

    server.refusal = nil
    let palette = await openLocalPalette(viewer, query: "New Browser Pane in Current Slot")
    let refusals = PaletteRefusals(palette)
    try runBrowserRow(in: palette)
    await palette.waitForPendingDispatchForTesting()

    XCTAssertNil(refusals.last)
    XCTAssertEqual(server.browserReceived.map(\.sourcePaneID), [source.rawValue, source.rawValue])
    let pane = try XCTUnwrap(viewer.browserPanes().first)
    XCTAssertEqual(viewer.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, pane.id)
  }

  private func openLocalPalette(
    _ viewer: IbudoRuntime, query: String
  ) async -> CommandPaletteController {
    XCTAssertEqual(
      viewer.actionDispatcher.dispatch(
        ActionRequest(id: "command_palette.open"),
        context: viewer.activeActionContext(focusedWindowID: "main-window")),
      .succeeded(ActionDispatchReceipt(actionID: "command_palette.open")))
    let palette = viewer.commandPaletteController
    palette.updateQuery(query)
    await palette.waitForPendingSearchForTesting()
    return palette
  }

  private func runBrowserRow(in palette: CommandPaletteController) throws {
    let index = try XCTUnwrap(palette.flatRows.firstIndex { $0.actionID == "browser.open_url" })
    palette.runRow(at: index, renderedRowID: palette.flatRows[index].id)
  }

  func openForwardedPalette(
    _ viewer: IbudoRuntime, query: String
  ) async -> CommandPaletteController {
    XCTAssertEqual(
      viewer.actionDispatcher.dispatch(
        ActionRequest(id: "command_palette.open"),
        context: viewer.activeActionContext(focusedWindowID: "main-window")),
      .succeeded(ActionDispatchReceipt(actionID: "command_palette.open")))
    let palette = viewer.commandPaletteController
    XCTAssertTrue(palette.isOpen)
    XCTAssertEqual(palette.openedContext, ActionContextSnapshot(focusedWindowID: "main-window"))
    palette.updateQuery(query)
    await palette.waitForPendingSearchForTesting()
    return palette
  }
}

@MainActor
private final class PalettePasteAdapter: TerminalRuntimeAdapter,
  TerminalClipboardPasteDeliveringAdapter
{
  private let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
  private let pasteboard: NSPasteboard
  private(set) var pastes: [(pane: PaneContentID, text: String)] = []

  init(pasteboard: NSPasteboard) { self.pasteboard = pasteboard }

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    adapter.prepare(request)
  }
  func hostView(for pane: PaneContentID) -> NSView { adapter.hostView(for: pane) }
  func focus(_ pane: PaneContentID) {}
  func blur(_ pane: PaneContentID) {}
  func resize(_ pane: PaneContentID, to size: CGSize, scale: CGFloat) {}
  func close(_ pane: PaneContentID, reason: TerminalCloseReason) -> TerminalClosePolicyResult {
    .closed(pane)
  }
  func destroy(_ pane: PaneContentID) {}
  func debugSnapshot(for pane: PaneContentID) -> TerminalRuntimeDebugSnapshot? { nil }
  func pasteFromClipboard(to pane: PaneContentID) -> Bool {
    guard let text = pasteboard.string(forType: .string) else { return false }
    pastes.append((pane, text))
    return true
  }
}
