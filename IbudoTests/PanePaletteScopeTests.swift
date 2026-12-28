import AppKit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell

extension ForwardedFilesOwnershipTests {
  /// An owner with a single-tab `base` and an `Infra` workspace whose second tab is renamed. The
  /// pane rows are stored in another order than the screen shows them.
  private func paneScopeOwner() throws -> FilesOwnerFixture {
    let solo: WorkspaceTabID = "solo-tab"
    let ssh: WorkspaceTabID = "ssh-tab"
    let web: WorkspaceTabID = "web-tab"
    var webTab = SessionRestoreFixture.tabPayload(
      id: web, generatedTitle: "Tab 2", focusedPaneID: "web-pane")
    webTab.titleOverride = "Docs"
    let diffPane = SessionPanePayloadV1(
      workspaceTabID: web.rawValue,
      paneContentID: "diff-pane",
      kind: PaneKind.diff.rawValue,
      generatedTitle: "Changes",
      lastProgramTitle: nil,
      terminalContext: nil,
      sanitizedEnvironmentOverrides: [:],
      browserContext: nil,
      filePreviewContext: nil,
      diffContext: DiffPaneContext(
        repoRoot: "/remote-home/projects/api", sourceWorkspaceID: "infra",
        sourceWorkspaceTabID: web, sourcePaneContentID: "web-pane"),
      capturedPanelContext: nil,
      createdAt: SessionRestoreFixture.now,
      updatedAt: SessionRestoreFixture.now)
    let rows = try SessionRestoreFixture.rows(
      selectedTabID: solo,
      workspaceRows: [
        SessionRestoreFixture.workspaceRow(
          id: "base", name: "base", isDefault: true, selectedTabID: solo),
        SessionRestoreFixture.workspaceRow(
          id: "infra", position: 2, name: "Infra", selectedTabID: ssh),
      ],
      tabs: [
        SessionRestoreFixture.tabPayload(id: solo, focusedPaneID: "solo-pane"),
        SessionRestoreFixture.tabPayload(id: ssh, focusedPaneID: "ssh-plain"),
        webTab,
      ],
      tabWorkspaceIDs: ["base", "infra", "infra"],
      panes: [
        SessionRestoreFixture.panePayload(
          id: "solo-pane", tabID: solo,
          terminalContext: SessionRestoreFixture.terminalContext(
            requestedCWD: "/remote-home", reportedCWD: "/remote-home/projects/api")),
        SessionRestoreFixture.panePayload(
          id: "ssh-renamed", tabID: ssh, kind: .sshTerminal, terminalContext: nil,
          sshTerminalContext: SessionRestoreFixture.sshTerminalContext(
            rawHost: "staging", requestedRemoteCWD: nil)),
        SessionRestoreFixture.panePayload(
          id: "ssh-plain", tabID: ssh, kind: .sshTerminal, terminalContext: nil,
          sshTerminalContext: SessionRestoreFixture.sshTerminalContext(programTitle: "vim main.go")),
        SessionRestoreFixture.panePayload(
          id: "web-pane", tabID: web, kind: .browser, terminalContext: nil,
          browserContext: BrowserPaneContext(
            currentURL: URL(string: "https://kaneo.example.com/board"))),
        SessionRestoreFixture.panePayload(
          id: "preview-pane", tabID: web, kind: .filePreview, terminalContext: nil,
          filePreviewContext: FilePreviewPaneContext(
            location: try LocalFileLocation(path: "/remote-home/notes/todo.md"))),
        diffPane,
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: solo, paneIDs: ["solo-pane"], slotIDs: ["solo-slot"]),
        SessionRestoreFixture.layoutPayload(
          tabID: ssh, paneIDs: ["ssh-plain", "ssh-renamed"],
          slotIDs: ["plain-slot", "renamed-slot"]),
        SessionRestoreFixture.layoutPayload(
          tabID: web, paneIDs: ["web-pane", "preview-pane", "diff-pane"],
          slotIDs: ["web-slot", "preview-slot", "diff-slot"]),
      ])
    let titled = try SessionRestoreFixture.settingPaneTitle(
      "deploys", paneID: "ssh-renamed", in: rows)
    return FilesOwnerFixture(replies: [.layout("remote", ServerSessionSnapshot(rows: titled))])
  }

  private func openPaneScope(_ viewer: IbudoRuntime) async -> CommandPaletteController {
    XCTAssertEqual(
      viewer.actionDispatcher.dispatch(
        ActionRequest(id: "palette.scope.panes"),
        context: viewer.activeActionContext(focusedWindowID: "main-window")),
      .succeeded(ActionDispatchReceipt(actionID: "palette.scope.panes")))
    let palette = viewer.commandPaletteController
    await palette.waitForPendingSearchForTesting()
    return palette
  }

  private func localPaneID(_ viewer: IbudoRuntime) throws -> PaneContentID {
    try XCTUnwrap(viewer.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
  }

  private func runRow(
    _ rowID: String, in palette: CommandPaletteController,
    file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let index = try XCTUnwrap(
      palette.flatRows.firstIndex { $0.id == rowID }, file: file, line: line)
    palette.runRow(at: index)
    await palette.waitForPendingDispatchForTesting()
    XCTAssertFalse(palette.isOpen, file: file, line: line)
  }

  private func assertViewerShowsItsOwn(
    _ paneID: PaneContentID, _ viewer: IbudoRuntime,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertNil(viewer.remoteServers.activeServerID, file: file, line: line)
    XCTAssertTrue(viewer.isPaneDisplayed(paneID), file: file, line: line)
    XCTAssertEqual(
      viewer.currentActionContext().keyboardOwnerPane?.id, paneID, file: file, line: line)
    XCTAssertEqual(viewer.terminalRuntimeRegistry.focusedPaneID, paneID, file: file, line: line)
  }

  func testPaneRowsDescribeEveryPaneAndSearchOnlyNames() async throws {
    let (viewer, graph) = try await makeRuntime(owner: try paneScopeOwner())
    viewer.remoteServers.activateLocal()
    let localPane = try localPaneID(viewer)
    let palette = await openPaneScope(viewer)

    XCTAssertEqual(
      palette.flatRows.map { "\($0.title) | \($0.subtitle ?? "") | \($0.typeLabel)" },
      [
        "~ | Current pane · base | Pane",
        "api | Owner › base · ~/projects/api | Pane",
        "prod | Owner › Infra › Tab 1 · /srv/app | Pane",
        "deploys | Owner › Infra › Tab 1 | Pane",
        "kaneo.example.com | Owner › Infra › Docs | Pane",
        "todo.md | Owner › Infra › Docs · ~/notes/todo.md | Pane",
        "api | Owner › Infra › Docs · ~/projects/api | Pane",
      ])
    XCTAssertEqual(
      palette.flatRows.map(\.category),
      ["Terminal", "Terminal", "SSH", "SSH", "Browser", "File Preview", "Diff"])
    XCTAssertEqual(
      palette.flatRows.map(CommandPaletteRowIcon.symbol),
      [
        PaneKind.terminal, .terminal, .sshTerminal, .sshTerminal, .browser, .filePreview, .diff,
      ].map(\.symbolName))

    func found(_ query: String) async -> [String] {
      palette.updateQuery(query)
      await palette.waitForPendingSearchForTesting()
      return palette.flatRows.map(\.id).sorted()
    }
    func remote(_ panes: String...) -> [String] {
      panes.map { "pane:\(graph.serverID):\($0)" }.sorted()
    }
    var matches = await found("Docs")
    XCTAssertEqual(matches, remote("web-pane", "preview-pane", "diff-pane"))
    matches = await found("Infra")
    XCTAssertEqual(
      matches, remote("ssh-plain", "ssh-renamed", "web-pane", "preview-pane", "diff-pane"))
    matches = await found("staging")
    XCTAssertEqual(matches, remote("ssh-renamed"))
    matches = await found("vim")
    XCTAssertEqual(matches, remote("ssh-plain"))
    matches = await found("This Mac")
    XCTAssertEqual(matches, ["pane:local:\(localPane.rawValue)"])
    matches = await found("Tab 1")
    XCTAssertEqual(matches, [])
    matches = await found("current")
    XCTAssertEqual(matches, [])
    palette.close()
  }

  func testPaneRowsFollowTheShownMacAndReturnCrossesBack() async throws {
    let (viewer, graph) = try await makeRuntime(owner: try paneScopeOwner())
    viewer.remoteServers.activateLocal()
    let defaultID = viewer.workspaceStore.selectedWorkspaceID
    // This Mac's second workspace holds a pane with the same ID as one of the owner's.
    guard
      case .created = viewer.workspaceStore.createWorkspace(
        name: "Feature", paneID: "solo-pane"),
      case .selected = viewer.selectWorkspace(defaultID)
    else { return XCTFail("Expected a second local workspace") }
    let localPane = "pane:local:\(try localPaneID(viewer).rawValue)"
    let twin = "pane:local:solo-pane"
    let remote = [
      "solo-pane", "ssh-plain", "ssh-renamed", "web-pane", "preview-pane", "diff-pane",
    ].map { "pane:\(graph.serverID):\($0)" }

    var palette = await openPaneScope(viewer)
    XCTAssertEqual(palette.flatRows.map(\.id), [localPane, twin] + remote)
    palette.close()

    guard case .succeeded = viewer.revealPane("solo-pane", server: graph.serverID) else {
      return XCTFail("Expected the owner's pane to be shown")
    }
    palette = await openPaneScope(viewer)
    XCTAssertEqual(
      palette.flatRows.map(\.id), [remote[0], localPane, twin] + remote.dropFirst())
    XCTAssertEqual(
      palette.flatRows.filter { $0.subtitle?.hasPrefix("Current pane") == true }.map(\.id),
      [remote[0]])

    try await runRow(twin, in: palette)

    assertViewerShowsItsOwn("solo-pane", viewer)
    XCTAssertNotEqual(viewer.workspaceStore.selectedWorkspaceID, defaultID)
  }

  func testRunningAPaneRowOnTheShownMacMovesTheKeyboardAndRecordsNoUsage() async throws {
    let (viewer, _) = try await makeRuntime(owner: try paneScopeOwner())
    viewer.remoteServers.activateLocal()
    let first = try localPaneID(viewer)
    assertSucceeded(
      try await viewer.dispatchThroughServer(
        ActionRequest(id: "pane.split_right"), context: viewer.currentActionContext()))
    try await waitForPaneArrival { (try? self.localPaneID(viewer)) != first }
    let palette = await openPaneScope(viewer)
    let rowID = "pane:local:\(first.rawValue)"
    let row = try XCTUnwrap(palette.flatRows.first { $0.id == rowID })

    try await runRow(rowID, in: palette)
    await viewer.waitForPendingCommandUsageWrites()

    assertViewerShowsItsOwn(first, viewer)
    XCTAssertNil(try viewer.commandUsageStore.usageEntry(actionID: row.usageID))
    XCTAssertNil(try viewer.commandUsageStore.usageEntry(actionID: "pane.reveal"))
  }

  func testSwitchingWorkspacesRecordsUsageWhicheverMacIsShownBeforeAndAfter() async throws {
    let (viewer, graph) = try await makeRuntime(owner: try paneScopeOwner())
    let local = viewer.workspaceStore.selectedWorkspaceID.rawValue
    let palette = viewer.commandPaletteController
    // Each step starts on the Mac the step before it ended on; the first starts on the owner's `base`.
    for rowID in [
      "workspace:\(graph.serverID):infra", "workspace:local:\(local)",
      "workspace:\(graph.serverID):base",
    ] {
      palette.open(context: viewer.activeActionContext(focusedWindowID: "main-window"))
      palette.updateQuery("Switch to")
      await palette.waitForPendingSearchForTesting()
      let row = try XCTUnwrap(palette.flatRows.first { $0.id == rowID }, rowID)

      try await runRow(rowID, in: palette)
      await viewer.waitForPendingCommandUsageWrites()

      XCTAssertEqual(
        try viewer.commandUsageStore.usageEntry(actionID: row.usageID)?.useCount, 1, rowID)
    }
  }

  func testAnOwnerPaneThatAttachesUnderAnOpenPaletteLeavesItTheKeyboard() async throws {
    let (viewer, graph) = try await makeRuntime(
      owner: try paneScopeOwner(), remoteAdapter: AttachmentFocusTerminalRuntimeAdapter())
    let pane: PaneContentID = "solo-pane"
    let registry = graph.terminalRuntimeRegistry
    let surface = try XCTUnwrap(graph.selectedSurface())
    let window = NSWindow()
    registry.bindMainWindow(window)
    graph.focusSelectedPane()

    let palette = await openPaneScope(viewer)
    window.contentView = TerminalHostContainerView(
      registry: registry, paneContentID: pane,
      isFocused: surface.isKeyboardFocusedPaneContentID(pane))
    XCTAssertFalse(registry.isFocusRealized(pane, in: window))

    palette.close()
    graph.focusSelectedPane()
    XCTAssertTrue(registry.isFocusRealized(pane, in: window))
  }

  /// While a slow action runs the palette is closed and the pane has the keyboard. A refusal opens
  /// the palette again, which takes the keyboard back.
  func testAPaletteReopenedByARefusedActionTakesTheKeyboardFromTheOwnerPane() async throws {
    let (viewer, graph) = try await makeRuntime(
      owner: try paneScopeOwner(), remoteAdapter: AttachmentFocusTerminalRuntimeAdapter())
    let channel = RecordingCommandChannel.install(on: graph.sessionWriter)
    channel.refusal = "pane_not_found"
    let pane: PaneContentID = "solo-pane"
    let surface = try XCTUnwrap(graph.selectedSurface())
    let palette = viewer.commandPaletteController
    palette.open(context: viewer.activeActionContext(focusedWindowID: "main-window"))
    palette.updateQuery("New Tab")
    await palette.waitForPendingSearchForTesting()

    palette.runRow(
      at: try XCTUnwrap(palette.flatRows.firstIndex { $0.actionID == "workspace_tab.create" }))
    XCTAssertFalse(palette.isOpen)
    graph.focusSelectedPane()
    XCTAssertTrue(surface.isKeyboardFocusedPaneContentID(pane))
    await palette.waitForPendingDispatchForTesting()

    XCTAssertTrue(palette.isOpen)
    XCTAssertFalse(surface.isKeyboardFocusedPaneContentID(pane))
  }

  func testReturnMovesTheKeyboardBetweenPanesOfTheShownOwnerTab() async throws {
    let (viewer, graph) = try await makeRuntime(owner: try paneScopeOwner())
    guard case .succeeded = viewer.revealPane("ssh-plain", server: graph.serverID) else {
      return XCTFail("Expected the owner's pane to be shown")
    }
    XCTAssertTrue(graph.paneHasKeyboardFocus("ssh-plain", in: "ssh-tab"))
    let palette = await openPaneScope(viewer)

    try await runRow("pane:\(graph.serverID):ssh-renamed", in: palette)

    XCTAssertTrue(graph.paneHasKeyboardFocus("ssh-renamed", in: "ssh-tab"))
  }

  func testPaneScopeStillFiltersWhenTheShownMacIsOffline() async throws {
    let owner = try paneScopeOwner()
    let (viewer, graph) = try await makeRuntime(owner: owner)
    let localPane = try localPaneID(viewer)
    viewer.remoteServers.apply(
      try JSONDecoder().decode(
        RemoteServersSnapshot.self,
        from: JSONSerialization.data(withJSONObject: [
          "local": ["hostname": "viewer", "protocolVersion": 3],
          "servers": [
            [
              "id": UUID().uuidString, "profileID": UUID().uuidString, "displayName": "Owner",
              "installationID": owner.identity.serverID, "status": "offline",
            ]
          ],
        ])),
      identity: .init(serverID: "viewer", epoch: "viewer-run"))
    XCTAssertEqual(viewer.remoteServers.activeServerID, graph.serverID)
    XCTAssertNil(viewer.remoteServers.activeGraph)

    let palette = await openPaneScope(viewer)
    XCTAssertEqual(palette.flatRows.map(\.id), ["pane:local:\(localPane.rawValue)"])
    palette.updateQuery("no such pane")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.renderModel.emptyResultsMessage, "No matching panes")
    palette.updateQuery("")
    await palette.waitForPendingSearchForTesting()

    try await runRow("pane:local:\(localPane.rawValue)", in: palette)

    assertViewerShowsItsOwn(localPane, viewer)
  }
}
