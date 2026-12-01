import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@MainActor
extension ForwardedFilesOwnershipTests {
  func testToolOpenClaimWritesPreviewToForwardedTab() async throws {
    let rows = try Self.workspaceRows(secondPane: true)
    let path = "/repo/tool-open.txt"
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: rows)), .mutation("preview")],
      files: [path: "owner bytes"])
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"))
    let (local, graph) = try await makeRuntime(
      viewer: viewer, owner: owner, methods: Self.fileMethods.union(ServerToolOpenService.methods))
    _ = try XCTUnwrap(graph.selectedSurface())
    await owner.publishToolOpen(
      tabID: "files-tab", paneID: "other-terminal", path: path, root: "/repo")
    let observer = Task { await graph.observeToolOpens(tabID: "files-tab", isShowing: { true }) }
    defer { observer.cancel() }
    let reply = try await openReply(from: owner)
    XCTAssertEqual(reply, ["id": "request", "claimToken": "claim"])
    let tab = try XCTUnwrap(graph.workspaceStore.selectedTabStore.selectedTab)
    let preview = try XCTUnwrap(tab.paneContents.first { $0.kind == .filePreview })
    XCTAssertEqual(
      tab.layoutState.slotRecords.first { $0.contentIDs.contains("other-terminal") }?.contentIDs,
      ["other-terminal", preview.id])
    XCTAssertEqual(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.compactMap {
        $0.filePreviewContext?.location.path
      }, [path])
    let loadedContents = try await owner.waitForRequests(["files.read"])
    XCTAssertTrue(loadedContents)
    let writes = await owner.session.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(writes.count, 1)
    let viewerRequests = await viewer.toolRequests
    XCTAssertTrue(viewerRequests.isEmpty)
    XCTAssertTrue(
      local.workspaceStore.selectedTabStore.selectedTab?.paneContents.allSatisfy {
        $0.kind != .filePreview
      } == true)
  }

  func testToolOpenClaimDeliveredAfterDeadlineDoesNotOpenPreview() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))])
    let (_, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods.union(ServerToolOpenService.methods))
    await owner.publishToolOpen(
      tabID: "files-tab", paneID: "files-terminal", path: "/repo/expired.txt", root: "/repo",
      deadline: Date().addingTimeInterval(-1))
    let observer = Task { await graph.observeToolOpens(tabID: "files-tab", isShowing: { true }) }
    defer { observer.cancel() }
    let reply = try await openReply(from: owner)
    XCTAssertEqual(reply["failure"], "the Ibudo open claim expired")
    XCTAssertFalse(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.contains {
        $0.kind == .filePreview
      } ?? true)
    let writes = await owner.session.submissions.filter { $0.method == "replace" }
    XCTAssertTrue(writes.isEmpty)
  }

  func testToolOpenClaimRefusesStaleSourcePane() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))])
    let (_, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods.union(ServerToolOpenService.methods))
    await owner.publishToolOpen(
      tabID: "files-tab", paneID: "missing", path: "/repo/stale.txt", root: "/repo")
    let observer = Task { await graph.observeToolOpens(tabID: "files-tab", isShowing: { true }) }
    defer { observer.cancel() }
    let reply = try await openReply(from: owner)
    XCTAssertEqual(reply["failure"], "the Neovim source pane is no longer available")
    XCTAssertFalse(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.contains {
        $0.kind == .filePreview
      } ?? true)
    let writes = await owner.session.submissions.filter { $0.method == "replace" }
    XCTAssertTrue(writes.isEmpty)
  }

  func testToolOpenClaimWritesPreviewToLocalTab() async throws {
    let rows = try Self.workspaceRows(secondPane: true)
    let path = "/repo/local-tool-open.txt"
    // Preview loading can persist metadata after the acknowledged layout edit.
    let owner = FilesOwnerFixture(replies: [.mutation("preview"), .mutation("preview-metadata")])
    let service = ServerSessionService(client: .init(transport: owner), identity: owner.identity)
    let writer = ServerSessionPersistence(
      service: service, revision: "old", owner: .local(clientDatabase: nil))
    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
      from: rows, restoreOnStartup: .lastSession)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture, configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      restorePlan: plan, serverSessionPersistence: writer,
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    await owner.publishToolOpen(
      tabID: "files-tab", paneID: "other-terminal", path: path, root: "/repo")
    let observer = Task {
      await runtime.observeToolOpens(
        in: .init(graphID: runtime.localGraphID, tabID: "files-tab"), isShowing: { true })
    }
    defer { observer.cancel() }
    let reply = try await openReply(from: owner)
    XCTAssertEqual(reply, ["id": "request", "claimToken": "claim"])
    let tab = try XCTUnwrap(runtime.workspaceStore.selectedTabStore.selectedTab)
    let preview = try XCTUnwrap(tab.paneContents.first { $0.kind == .filePreview })
    XCTAssertEqual(
      tab.layoutState.slotRecords.first { $0.contentIDs.contains("other-terminal") }?.contentIDs,
      ["other-terminal", preview.id])
    XCTAssertEqual(
      runtime.workspaceStore.selectedTabStore.selectedTab?.paneContents.compactMap {
        $0.filePreviewContext?.location.path
      }, [path])
    let layoutWrites = await owner.session.submissions.filter {
      $0.method == "replace" && $0.revision == "old"
    }
    XCTAssertEqual(layoutWrites.count, 1)
  }

  func testToolOpenReplaysAfterPeerLayoutCommitBeforeReplying() async throws {
    let initial = ServerSessionSnapshot(rows: try Self.workspaceRows())
    let peer = ServerSessionSnapshot(rows: try Self.workspaceRows(secondPane: true))
    let path = "/repo/after-peer-edit.txt"
    let owner = FilesOwnerFixture(
      replies: [
        .layout("initial", initial, resetCounter: 0), .conflict,
        .layout("peer", peer, resetCounter: 0), .mutation("preview"),
      ],
      files: [path: "owner bytes"])
    let (_, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods.union(ServerToolOpenService.methods), liveLayout: true)
    _ = try XCTUnwrap(graph.selectedSurface())
    let initialFocusRevision = graph.focusRevision
    await owner.publishToolOpen(tabID: "files-tab", paneID: "files-terminal", path: path, root: "/repo")
    await owner.session.pauseNextSubmit(for: "replace")
    let observer = Task { await graph.observeToolOpens(tabID: "files-tab", isShowing: { true }) }
    defer { observer.cancel() }

    for _ in 0..<200 {
      if await owner.session.submissions.contains(where: { $0.method == "replace" }) { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let earlyReply = await owner.toolOpenReply
    XCTAssertNil(earlyReply)
    XCTAssertEqual(graph.focusRevision, initialFocusRevision)
    await owner.session.resumeFirstSubmit()

    let reply = try await openReply(from: owner)
    XCTAssertEqual(reply, ["id": "request", "claimToken": "claim"])
    let panes = try XCTUnwrap(graph.workspaceStore.selectedTabStore.selectedTab).paneContents
    XCTAssertTrue(panes.contains { $0.id == "other-terminal" })
    let preview = try XCTUnwrap(panes.first { $0.kind == .filePreview })
    XCTAssertEqual(preview.filePreviewContext?.location.path, path)
    XCTAssertEqual(graph.actionContext().keyboardOwnerPane?.id, preview.id)
    XCTAssertEqual(graph.focusRevision, initialFocusRevision + 1)
    let writes = await owner.session.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(writes.map(\.revision), ["initial", "peer"])
    let committed = try XCTUnwrap(writes.last?.snapshot)
    XCTAssertTrue(committed.paneTabs.contains { $0.id == "other-terminal" })
    XCTAssertEqual(committed.paneTabs.filter { $0.kind == "filePreview" }.count, 1)
  }

  func openReply(from owner: FilesOwnerFixture) async throws -> [String: String] {
    for _ in 0..<200 {
      if let result = await owner.toolOpenReply { return result }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw ServerServiceError.timeout
  }
}
