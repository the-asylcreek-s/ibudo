import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class ForwardedFilesOwnershipTests: XCTestCase {
  private static var fileMethods: Set<String> {
    ["files.list", "files.page", "files.search", "files.watch", "files.stat", "files.read"]
  }

  func testRemoteOnlyFilePreviewUsesTheOwner() async throws {
    let rows = try Self.workspaceRows()
    let owner = FilesOwnerFixture(
      replies: [
        .layout("remote", ServerSessionSnapshot(rows: rows)), .mutation("preview"),
      ], files: ["/repo/owner-only.txt": "owner bytes"])
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"))
    let (local, remote) = try await makeRuntime(
      viewer: viewer, owner: owner, methods: Self.fileMethods)
    let shown = local.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_files_sidebar"), context: remote.actionContext())
    guard case .succeeded = shown else { return XCTFail("Files refused: \(shown)") }
    try await waitForFiles {
      FileTreePanelModel(presentation: local.fileTreePanelPresentation()).visibleRows
        .contains { $0.entry.absolutePath == "/repo/owner-only.txt" }
    }
    let result = local.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.open", payload: ["path": .string("/repo/owner-only.txt")]),
      context: remote.actionContext())
    guard case .succeeded = result else { return XCTFail("Owner preview refused: \(result)") }
    let tab = try XCTUnwrap(remote.workspaceStore.selectedTabStore.selectedTab)
    XCTAssertEqual(
      tab.paneContents.compactMap { $0.filePreviewContext?.location.path },
      ["/repo/owner-only.txt"])
    let readAndWatch = try await owner.waitForRequests(["files.read", "files.watch"])
    XCTAssertTrue(readAndWatch)
    local.remoteServers.activateLocal()
    let cancelled = try await owner.waitForWatchCancellation()
    XCTAssertTrue(cancelled)
    let viewerRequests = await viewer.fileRequests.count
    XCTAssertEqual(viewerRequests, 0)
  }

  func testRemoteFilesIgnoreTheViewerDecoy() async throws {
    let rows = try Self.workspaceRows()
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: rows)), .mutation("files")],
      files: ["/repo/decoy.txt": "owner contents"])
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"),
      files: ["/repo/decoy.txt": "viewer"])
    let (local, remote) = try await makeRuntime(
      viewer: viewer, owner: owner, methods: Self.fileMethods)
    let result = local.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_files_sidebar"), context: remote.actionContext())
    guard case .succeeded = result else { return XCTFail("Files refused: \(result)") }
    try await waitForFiles {
      FileTreePanelModel(presentation: local.fileTreePanelPresentation()).visibleRows.count == 1
    }
    let row = try XCTUnwrap(
      FileTreePanelModel(presentation: local.fileTreePanelPresentation()).visibleRows.first)
    XCTAssertEqual(row.entry.byteSize, "owner contents".utf8.count)
    XCTAssertEqual(local.fileTreePanelPresentation().state.rootContext?.rootPath, "/repo")
    _ = try XCTUnwrap(remote.selectedSurface())
    let model = FileTreePanelModel(presentation: local.fileTreePanelPresentation())
    let opened = local.actionDispatcher.dispatch(
      model.openPreviewRequest(for: row), context: remote.actionContext())
    guard case .succeeded = opened else { return XCTFail("Preview refused: \(opened)") }
    try await waitForFiles {
      remote.workspaceStore.selectedTabStore.selectedTab?.paneContents
        .contains { $0.kind == .filePreview } == true
    }
    let pane = try XCTUnwrap(
      remote.workspaceStore.selectedTabStore.selectedTab?.paneContents
        .first { $0.kind == .filePreview })
    try await waitForFiles {
      guard case .text = remote.files.previews.model(for: pane.id)?.content else { return false }
      return true
    }
    guard case .text(let content) = remote.files.previews.model(for: pane.id)?.content else {
      return XCTFail("Preview did not display owner bytes")
    }
    XCTAssertEqual(content.text, "owner contents")
    let viewerRequests = await viewer.fileRequests
    XCTAssertTrue(viewerRequests.isEmpty)
  }

  func testRemotePaletteFindsAndOpensTheOwnerFile() async throws {
    let rows = try Self.workspaceRows()
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: rows)), .mutation("preview")],
      files: ["/repo/owner-needle.txt": "owner"])
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"))
    let (local, remote) = try await makeRuntime(
      viewer: viewer, owner: owner, methods: Self.fileMethods)
    let palette = local.commandPaletteController
    palette.open(context: remote.actionContext())
    palette.updateQuery("owner-needle")
    await palette.waitForPendingSearchForTesting()
    let row = try XCTUnwrap(palette.flatRows.first { $0.kind == .file })
    XCTAssertEqual(row.primaryAction.payload?["path"], .string("/repo/owner-needle.txt"))
    XCTAssertEqual(
      Set(row.secondaryActions.compactMap(\.actionID)),
      ["file_tree.copy_path", "file_tree.copy_relative_path"])
    palette.runSelected()
    XCTAssertEqual(
      remote.workspaceStore.selectedTabStore.selectedTab?.paneContents
        .compactMap { $0.filePreviewContext?.location.path }, ["/repo/owner-needle.txt"])
    let viewerRequests = await viewer.fileRequests.count
    XCTAssertEqual(viewerRequests, 0)
  }

  func testOldOwnerCannotOpenFilesOrPreviews() async throws {
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"))
    let (local, remote) = try await makeRuntime(
      viewer: viewer)
    let result = local.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_files_sidebar"), context: remote.actionContext())
    guard case .succeeded = result else {
      return XCTFail("Cannot show unavailable panel: \(result)")
    }
    XCTAssertEqual(
      local.fileTreePanelPresentation().state.directoryState,
      .unavailable(.remoteUnavailable))
    let preview = local.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.open", payload: ["path": .string("/repo/decoy.txt")]),
      context: remote.actionContext())
    XCTAssertEqual(preview, .unavailable(ForwardedFilesRuntime.unavailable))
    let viewerRequests = await viewer.fileRequests.count
    XCTAssertEqual(viewerRequests, 0)
  }

  func testRemotePreviewExternalActionsRefuseAtDispatch() async throws {
    let rows = try Self.workspaceRows()
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: rows)), .mutation("preview")],
      files: ["/repo/decoy.txt": "owner"])
    let (local, remote) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods)
    let opened = local.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.open", payload: ["path": .string("/repo/decoy.txt")]),
      context: remote.actionContext())
    guard case .succeeded = opened else { return XCTFail("Preview refused: \(opened)") }
    let pane = try XCTUnwrap(
      remote.workspaceStore.selectedTabStore.selectedTab?.paneContents
        .first { $0.kind == .filePreview })
    for id: ActionID in ["file_preview.reveal_in_finder", "file_preview.open_externally"] {
      XCTAssertEqual(
        local.actionDispatcher.dispatch(
          ActionRequest(id: id, payload: ["pane_id": .string(pane.id.rawValue)]),
          context: remote.actionContext()), .unavailable(ForwardedWorkspaceGraph.unsupportedAction))
    }
    let withViewerPaths = FilePreviewExternalActions(
      modelLookup: remote.files.previews.model(for:), allowsViewerPaths: false,
      revealInFinder: { _ in
        XCTFail("Attempted a viewer reveal")
        return false
      },
      openExternally: { _ in
        XCTFail("Attempted a viewer open")
        return false
      })
    try await waitForFiles { remote.files.previews.model(for: pane.id) != nil }
    let target = FilePreviewPaneActionTarget(
      actionID: "file_preview.open_externally",
      paneID: pane.id.rawValue)
    guard case .unavailable = withViewerPaths.open(target),
      case .unavailable = withViewerPaths.reveal(target)
    else { return XCTFail("Preview external handler allowed a viewer path") }
  }
  func testSwitchDropsDelayedListingAndPalettePage() async throws {
    let rows = try Self.workspaceRows()
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: rows)), .mutation("files")],
      files: ["/repo/late-owner.txt": "owner"], paused: ["files.list", "files.page"])
    let (local, graph) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    let shown = local.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_files_sidebar"), context: graph.actionContext())
    guard case .succeeded = shown else { return XCTFail("Files refused: \(shown)") }
    let listingStarted = try await owner.waitForRequests(["files.list"])
    XCTAssertTrue(listingStarted)
    let identity = try XCTUnwrap(local.fileTreePanelPresentation().searchSnapshot?.identity)
    local.updateFileTreePanelSearchQuery(
      FileSearchQuery(rawText: "late-owner"), expectedIdentity: identity)
    let palette = local.commandPaletteController
    palette.open(context: graph.actionContext())
    palette.updateQuery("late-owner")
    let searchStarted = try await owner.waitForRequests(["files.page"])
    XCTAssertTrue(searchStarted)
    let ownerScans = await owner.fileRequests.filter { $0 == "files.search" }
    XCTAssertEqual(ownerScans.count, 1)
    local.remoteServers.activateLocal()
    await owner.resumeRequests()
    await palette.waitForPendingSearchForTesting()
    XCTAssertFalse(palette.flatRows.contains { $0.kind == .file })
    XCTAssertNil(graph.files.tree.presentation().searchSnapshot)
    XCTAssertNil(graph.files.tree.presentation().state.rootContext)
    XCTAssertTrue(
      FileTreePanelModel(presentation: local.fileTreePanelPresentation()).visibleRows.isEmpty)
  }

  func testPaletteConfirmationCannotSurviveLeavingAndReturningToTheOwner() async throws {
    let rows = try Self.workspaceRows()
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: rows)), .mutation("preview")],
      files: ["/repo/confirm.txt": "owner"])
    let (local, graph) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    let realPalette = local.commandPaletteController
    realPalette.open(context: graph.actionContext())
    realPalette.updateQuery("confirm.txt")
    await realPalette.waitForPendingSearchForTesting()
    let row = try XCTUnwrap(realPalette.flatRows.first { $0.kind == .file })
    realPalette.close()

    let prompt = ActionConfirmationPrompt(
      title: "Open file?", message: "Open file?", destructive: false)
    var shown = false
    var accepted = false
    let palette = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Files", rows: [row])] },
      dispatchWithConfirmation: { request, context, confirmation in
        guard confirmation == .confirmed(prompt.id) else { return .requiresConfirmation(prompt) }
        accepted = true
        return local.actionDispatcher.dispatch(
          request, context: context, confirmation: confirmation)
      },
      confirmAction: { _, _, _ in
        shown = true
        local.remoteServers.activateLocal()
        let result = local.remoteServers.dispatchSwitcherAction(
          .select(
            .init(
              serverID: graph.serverID,
              resourceID: graph.workspaceStore.selectedWorkspaceID.rawValue)),
          confirmation: .none)
        XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace.select")))
        return true
      }, recordUsage: { _ in })
    palette.trackWorkspaceIdentity { local.paletteWorkspaceIdentity }
    palette.open(context: graph.actionContext())
    palette.runSelected()
    XCTAssertTrue(shown)
    XCTAssertFalse(accepted)
    XCTAssertFalse(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents
        .contains { $0.kind == .filePreview } ?? false)
  }

  private static func workspaceRows() throws -> SessionRowSnapshot {
    let tab: WorkspaceTabID = "files-tab"
    let pane: PaneContentID = "files-terminal"
    return try SessionRestoreFixture.rows(
      selectedTabID: tab,
      tabs: [SessionRestoreFixture.tabPayload(id: tab, focusedPaneID: pane)],
      panes: [
        SessionRestoreFixture.panePayload(
          id: pane, tabID: tab,
          terminalContext: SessionRestoreFixture.terminalContext(
            requestedCWD: "/earlier-directory", reportedCWD: "/repo"))
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tab, paneIDs: [pane], slotIDs: ["files-slot"])
      ])
  }

  private func makeRuntime(
    viewer: FilesOwnerFixture = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run")),
    owner: FilesOwnerFixture? = nil, methods: Set<String> = []
  ) async throws -> (IbudoRuntime, ForwardedWorkspaceGraph) {
    let snapshot = ServerSessionSnapshot(rows: try Self.workspaceRows())
    let owner = owner ?? FilesOwnerFixture(replies: [.layout("remote", snapshot)])
    let localClient = ServerServiceClient(transport: viewer)
    let local = try RuntimeLaunchBootstrap.runtime(
      filesServices: .server(ServerFilesService(client: localClient)),
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      sshService: ServerSSHService(client: localClient),
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    let runtime = RemoteServersRuntime(client: localClient) { _, epoch in
      let info = try JSONDecoder().decode(
        ServerInfo.self,
        from: JSONSerialization.data(withJSONObject: [
          "hostname": "owner", "home": "/remote-home", "os": "darwin",
          "methods": Array(ServerSessionService.methods.union(methods)), "hostDefaults": true,
        ]))
      let handshake = ServerHandshake(
        info: info, cursor: ServerChangeCursor(identity: owner.identity, revision: 1))
      let loaded = try await ServerSessionService.loadForwarded(
        client: .init(transport: owner), handshake: handshake, expectedEpoch: epoch)
      return (handshake, loaded.service, loaded.layout)
    }
    local.remoteServers = runtime
    let viewStateRoot = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    addTeardownBlock { try? FileManager.default.removeItem(at: viewStateRoot) }
    runtime.configureWorkspaceLoading(
      viewStateRoot: viewStateRoot, configuration: nil,
      trace: RuntimeTraceRecorder(lineSink: { _ in }),
      adapter: { _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    let listing = try JSONDecoder().decode(
      RemoteServersSnapshot.self,
      from: JSONSerialization.data(withJSONObject: [
        "local": ["hostname": "viewer", "protocolVersion": 3],
        "servers": [
          [
            "id": UUID().uuidString, "profileID": UUID().uuidString,
            "displayName": "Owner", "installationID": owner.identity.serverID,
            "status": "connected",
            "endpoint": ["socketPath": "/fixture/owner.sock", "epoch": owner.identity.epoch],
          ]
        ],
      ]))
    runtime.apply(listing, identity: viewer.identity)
    try await waitForFiles { runtime.connectedGraph(for: owner.identity.serverID) != nil }
    let graph = try XCTUnwrap(runtime.connectedGraph(for: owner.identity.serverID))
    let selection = runtime.dispatchSwitcherAction(
      .select(
        .init(
          serverID: graph.serverID, resourceID: graph.workspaceStore.selectedWorkspaceID.rawValue)),
      confirmation: .none)
    guard case .succeeded = selection else { throw ServerServiceError.disconnected }
    return (local, graph)
  }

  private func waitForFiles(_ predicate: () -> Bool) async throws {
    for _ in 0..<200 {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Expected owner data to arrive")
  }
}

private actor FilesOwnerFixture: ServerServiceTransport {
  let identity: ServerIdentity
  private let session: SessionPersistenceTransport
  private let files: [String: String]
  private var paused: Set<String>
  private var pending: [CheckedContinuation<Void, Never>] = []
  private(set) var fileRequests: [String] = []
  private var watchCancelled = false

  init(
    replies: [SessionPersistenceTransport.Reply],
    identity: ServerIdentity = ServerIdentity(serverID: "owner", epoch: "epoch"),
    files: [String: String] = [:], paused: Set<String> = []
  ) {
    self.identity = identity
    self.session = SessionPersistenceTransport(replies: replies, identity: identity)
    self.files = files
    self.paused = paused
  }

  func waitForRequests(_ methods: Set<String>) async throws -> Bool {
    for _ in 0..<200 {
      if methods.isSubset(of: fileRequests) { return true }
      try await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  func waitForWatchCancellation() async throws -> Bool {
    for _ in 0..<200 {
      if watchCancelled { return true }
      try await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  func resumeRequests() {
    paused.removeAll()
    let requests = pending
    pending.removeAll()
    for request in requests { request.resume() }
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let call = try XCTUnwrap(envelope["service"] as? [String: Any])
    let method = try XCTUnwrap(call["method"] as? String)
    guard method.hasPrefix("files.") else {
      return try await session.exchange(request, timeout: timeout)
    }
    let owner = try XCTUnwrap(call["identity"] as? [String: String])
    XCTAssertEqual(owner, ["serverID": identity.serverID, "epoch": identity.epoch])
    fileRequests.append(method)
    if paused.contains(method) { await withCheckedContinuation { pending.append($0) } }
    let payload = try XCTUnwrap(call["payload"] as? [String: Any])
    let root = try XCTUnwrap(payload["root"] as? String)
    let result: Any
    switch method {
    case "files.list":
      let path = try XCTUnwrap(payload["path"] as? String)
      let entries: [[String: Any]] = files.sorted { $0.key < $1.key }.compactMap { file, body in
        guard (file as NSString).deletingLastPathComponent == path else { return nil }
        return [
          "name": (file as NSString).lastPathComponent, "kind": "file", "size": body.utf8.count,
        ]
      }
      result = ["entries": entries, "limited": false, "token": "", "pages": 0]
    case "files.search":
      result = [
        "token": "search", "pages": 1,
        "summary": [
          "skipped": 0, "limited": 0, "depth": 1, "elapsed": 1, "reasons": [],
        ],
      ]
    case "files.page":
      result = files.sorted { $0.key < $1.key }.compactMap { file, body -> [String: Any]? in
        guard file.hasPrefix(root + "/") else { return nil }
        return ["path": file, "kind": "file", "size": body.utf8.count]
      }
    case "files.watch":
      do { try await Task.sleep(for: .seconds(30)) } catch {
        watchCancelled = true
        throw error
      }
      throw ServerServiceError.disconnected
    case "files.stat", "files.read":
      let path = try XCTUnwrap(payload["path"] as? String)
      let data = Data(try XCTUnwrap(files[path]).utf8)
      if method == "files.read" {
        result = [
          "kind": "file", "size": data.count, "offset": 0, "data": data.base64EncodedString(),
          "revision": "fixture", "hasMore": false,
        ]
      } else {
        result = ["kind": "file", "size": data.count]
      }
    default: throw ServerServiceError.unsupported
    }
    return try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "id": try XCTUnwrap(call["id"] as? String), "version": 1, "revision": 1,
        "result": result, "identity": owner,
      ],
    ])
  }
}
