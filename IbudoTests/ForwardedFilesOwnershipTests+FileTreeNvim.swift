import Foundation
import Observation
@testable import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoTerminalRuntime

/// IBD-409: the Files tree offers "Open in Nvim" for the nvim the owning server reported.
@MainActor
private final class RedrawFlag {
  var fired = false

  func watch(_ read: () -> Void) {
    withObservationTracking(read) { [self] in MainActor.assumeIsolated { fired = true } }
  }
}

extension ForwardedFilesOwnershipTests {
  private func toolOwner() throws -> FilesOwnerFixture {
    FilesOwnerFixture(
      replies: [
        .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows())),
        .mutation("preview"),
      ], files: ["/repo/other.txt": "owner"])
  }

  private func waitForOwnerToolAction(_ owner: FilesOwnerFixture) async throws
    -> RemoteToolActionRequest
  {
    for _ in 0..<200 {
      if let action = await owner.toolActions.first { return action }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("The owner never received the Neovim action")
    throw CancellationError()
  }

  func testViewerFilesPanelOffersTheNvimOfItsFocusedTerminalAndOpensFiles() async throws {
    let owner = try toolOwner()
    let (local, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods.union(["tools.read", "tools.action"]))
    guard case .succeeded = graph.dispatch(.init(id: "workspace_tab.toggle_files_sidebar")) else {
      return XCTFail("Could not open Files")
    }
    try await waitForFiles { local.fileTreePanelPresentation().state.rootContext?.rootPath == "/repo" }
    XCTAssertNil(local.fileTreePanelPresentation().nvimOpenPayload)

    // The registration arrives after the panel is shown: the panel must redraw with the menu.
    let redraw = RedrawFlag()
    redraw.watch { _ = local.fileTreePanelPresentation() }
    await owner.publishTools(hostToolSnapshot())
    try await waitForFiles { redraw.fired }
    try await waitForFiles { local.fileTreePanelPresentation().nvimOpenPayload != nil }
    let presentation = local.fileTreePanelPresentation()
    XCTAssertEqual(presentation.nvimOpenPayload?["registration_id"], .string("fixture-editor"))
    XCTAssertEqual(presentation.nvimOpenPayload?["forwarded_pane_id"], .string("files-terminal"))

    var model = FileTreePanelModel(presentation: presentation)
    try await waitForFiles {
      model = FileTreePanelModel(presentation: local.fileTreePanelPresentation())
      return model.visibleRows.contains { $0.entry.absolutePath == "/repo/other.txt" }
    }
    let row = try XCTUnwrap(model.visibleRows.first { $0.entry.absolutePath == "/repo/other.txt" })
    let request = try XCTUnwrap(model.openInNvimRequest(for: row, mode: .verticalSplit))
    let result = try await graph.dispatchAsync(request)
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: RemoteToolActions.openNvim)))
    let action = try await waitForOwnerToolAction(owner)
    XCTAssertEqual(action.absoluteRemotePath, "/repo/other.txt")
    XCTAssertEqual(action.openMode, .verticalSplit)

    // A focused preview shows its own folder and never borrows the terminal's nvim.
    guard case .succeeded = graph.dispatch(.init(id: "file_preview.open", payload: [
      "path": .string("/repo/other.txt"), "root_path": .string("/repo"),
    ])) else { return XCTFail("Could not open the owner preview") }
    let preview = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview })
    try await waitForFiles {
      local.fileTreePanelPresentation().state.rootContext?.actingPaneContentID == preview.id
    }
    XCTAssertNil(local.fileTreePanelPresentation().nvimOpenPayload)

    _ = graph.claimFocus("files-terminal", in: graph.workspaceStore.selectedTabStore.selectedTabID)
    try await waitForFiles { local.fileTreePanelPresentation().nvimOpenPayload != nil }
  }

  /// Managed SSH panes report their nvim through the registry; the panel has no other observed
  /// value that changes when nvim starts or quits.
  func testOwnerFilesPanelRedrawsWhenAManagedSSHRemoteToolSnapshotChanges() async throws {
    let owner = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture, configuration: nil,
      database: StorageTestFixture.migratedDatabase(), defaultTerminalCWD: "/repo")
    let tabID = owner.workspaceTabStore.selectedTabID
    let paneID = try XCTUnwrap(
      owner.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)
    _ = owner.workspaceTabStore.showSidebarMode(.files, for: tabID)
    await owner.reconcileFileTreeRuntimes()

    let session = RemoteToolSessionAddress(
      remoteCapabilitySessionID: "ssh-session", paneContentID: paneID.rawValue,
      connectionGeneration: "generation")
    let snapshot = RemoteToolProviderSnapshot(
      address: session, revision: 1,
      registrations: [
        RemoteToolRegistration(
          address: .init(
            session: session, toolKind: .nvim, toolInstanceID: "editor", toolGeneration: 1),
          registrationID: "ssh-editor", registrationGeneration: 1, capabilityID: "editor",
          cwd: "/repo", capabilities: ["nvim.open"])
      ], receivedAt: Date())
    let transition = try XCTUnwrap(owner.terminalRuntimeRegistry.remoteToolTransitionHandler)

    let started = RedrawFlag()
    started.watch { _ = owner.fileTreePanelPresentation() }
    transition(paneID, snapshot)
    XCTAssertTrue(started.fired, "nvim starting in a managed SSH pane must redraw the Files panel")

    let quit = RedrawFlag()
    quit.watch { _ = owner.fileTreePanelPresentation() }
    transition(paneID, nil)
    XCTAssertTrue(quit.fired, "nvim quitting in a managed SSH pane must redraw the Files panel")
  }

  func testOwnerFilesPanelOffersTheNvimReportedByItsLocalServer() async throws {
    let server = try toolOwner()
    let info = try JSONDecoder().decode(ServerInfo.self, from: Data(
      #"{"hostname":"owner","home":"/repo","os":"darwin","methods":["tools.read","tools.action"],"directOwnerGUI":true,"serverOwnedStorage":true}"#.utf8))
    let handshake = ServerHandshake(info: info, cursor: .init(identity: server.identity, revision: 1))
    let client = try ServerServiceClient(transport: server).pinLocalOwner(handshake)
    let service = ServerSessionService(client: client, identity: server.identity)
    let owner = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture, configuration: nil, database: StorageTestFixture.migratedDatabase(),
      restorePlan: SessionRestorePlanner(defaultTerminalCWD: "/repo")
        .plan(from: try Self.workspaceRows(), restoreOnStartup: .lastSession),
      serverSessionPersistence: ServerSessionPersistence(
        service: service, revision: "remote", owner: .local(clientDatabase: nil)),
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    let tabID = owner.workspaceTabStore.selectedTabID
    _ = owner.workspaceTabStore.showSidebarMode(.files, for: tabID)
    await owner.reconcileFileTreeRuntimes()
    XCTAssertNotNil(owner.fileTreePanelPresentation().state.rootContext)
    XCTAssertNil(owner.fileTreePanelPresentation().nvimOpenPayload)

    let redraw = RedrawFlag()
    redraw.watch { _ = owner.fileTreePanelPresentation() }
    await server.publishTools(hostToolSnapshot())
    try await waitForFiles { redraw.fired }
    try await waitForFiles { owner.fileTreePanelPresentation().nvimOpenPayload != nil }
    let payload = try XCTUnwrap(owner.fileTreePanelPresentation().nvimOpenPayload)
    XCTAssertEqual(payload["registration_id"], .string("fixture-editor"))
    XCTAssertEqual(payload["forwarded_pane_id"], .string("files-terminal"))

    let request = ActionRequest(
      id: RemoteToolActions.openNvim,
      payload: payload.merging([
        "remote_path": .string("/repo/other.txt"), "open_mode": .string("horizontal_split"),
      ]) { _, new in new })
    let dispatched = dispatchFilesPanelNvimOpenIfAsync(
      request, context: owner.currentActionContextSnapshot(), runtime: owner,
      tracing: ActionDispatchTraceContext())
    XCTAssertEqual(dispatched, .succeeded(ActionDispatchReceipt(actionID: RemoteToolActions.openNvim)))
    let action = try await waitForOwnerToolAction(server)
    XCTAssertEqual(action.absoluteRemotePath, "/repo/other.txt")
    XCTAssertEqual(action.openMode, .horizontalSplit)
  }
}

final class FileTreeNvimOfferTests: XCTestCase {
  private func presentation() throws -> FileTreePanelPresentation {
    let root = try FileTreeRootContext(
      workspaceID: "workspace", workspaceTabID: "tab", rootPath: "/repo",
      sourcePaneContentID: "terminal")
    return FileTreePanelPresentation(
      state: FileTreePanelState(rootContext: root, directoryState: .idle),
      searchSnapshot: nil, isRefreshing: false, compactFailure: nil)
  }

  private func context(selected id: PaneContentID, kind: PaneKind) -> ActionContextSnapshot {
    ActionContextSnapshot(
      selectedPane: PaneActionContext(id: id, index: 1, kind: kind, title: "pane"))
  }

  func testOnlyTheFocusedTerminalOfTheTreeOffersItsNvim() throws {
    let payload: [String: ActionPayload] = ["registration_id": .string("reg")]
    var offered = try presentation()
    offered.offerNvimOpen(payload, context: context(selected: "terminal", kind: .terminal))
    XCTAssertEqual(offered.nvimOpenPayload, payload)

    var otherPane = try presentation()
    otherPane.offerNvimOpen(payload, context: context(selected: "other", kind: .terminal))
    XCTAssertNil(otherPane.nvimOpenPayload)

    var preview = try presentation()
    preview.offerNvimOpen(payload, context: context(selected: "terminal", kind: .filePreview))
    XCTAssertNil(preview.nvimOpenPayload)
  }
}
