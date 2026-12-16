import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import XCTest

@testable import IbudoAppShell

/// `search.query` over local control on a viewer returns the rows the ⌘P palette shows for the
/// same tab and focus, read through the owner, and never the viewer's own files.
@MainActor
final class LocalControlEndpointCapture {
  var runtime: LocalControlEndpointRuntime?
}

extension ForwardedFilesOwnershipTests {
  private func localControlCapture() throws -> (LocalControlEndpointCapture, LocalControlEndpointFactory) {
    let directory = try LocalControlEndpointTestDirectory()
    let store = LocalControlDiscoveryStore(
      candidates: [directory.url],
      discoveryRecordURL: directory.url.appendingPathComponent("endpoint.json"),
      currentUserID: Int(getuid()))
    let make = RuntimeLaunchBootstrap.defaultLocalControlEndpointFactory(
      discoveryStore: store, profileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }))
    let capture = LocalControlEndpointCapture()
    addTeardownBlock { @MainActor in
      capture.runtime?.stop()
      try? FileManager.default.removeItem(at: directory.url)
    }
    return (capture, { a, b, c, d, e, f, g in
      let started = try make(a, b, c, d, e, f, g)
      capture.runtime = started as? LocalControlEndpointRuntime
      return started
    })
  }

  private func filesSearch(
    _ query: String, viewer: IbudoRuntime, graph: ForwardedWorkspaceGraph,
    capture: LocalControlEndpointCapture, tab: String? = nil, pane: String? = nil,
    filesScope: Bool = true
  ) async throws -> LocalControlResponse {
    let reads = try XCTUnwrap(capture.runtime?.reads)
    let identity = viewer.localControlRuntimeIdentity
    let endpoint = LocalControlEndpoint(
      identity: identity, workspaceStore: viewer.workspaceStore, bundleID: "com.ibudo.tests",
      pid: getpid(),
      bridge: LocalControlDispatchBridge(
        resolver: LocalControlTargetResolver(workspaceStore: viewer.workspaceStore, identity: identity),
        dispatcher: viewer.actionDispatcher),
      traceRecorder: LocalControlTraceRecorder(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }), identity: identity),
      reads: reads, remoteServers: { viewer.remoteServers })
    var address: [String: Any] = [
      "workspace": "workspace:\(graph.workspaceStore.selectedWorkspaceID.rawValue)",
      "workspace_tab": "tab:\(tab ?? graph.workspaceStore.selectedTabStore.selectedTabID.rawValue)",
      "app_boot_id": identity.appBootID, "context_generation": identity.contextGeneration,
    ]
    address["pane"] = pane.map { "pane:\($0)" }
    var payload: [String: Any] = ["query": query]
    if filesScope { payload["scope"] = "files" }
    let request = LocalControlEndpointTests.request(
      address: address, intent: ["kind": "search.query", "payload": payload])
    return try await JSONDecoder.localControl.decode(
      LocalControlResponse.self,
      from: endpoint.handleAsync(JSONSerialization.data(withJSONObject: request)))
  }

  private func subtitles(_ response: LocalControlResponse) -> [String] {
    (response.data?["results"]?.arrayValue ?? []).compactMap {
      if case .string(let value)? = $0.objectValue?["subtitle"] { value } else { nil }
    }
  }

  func testViewerLocalControlSearchesTheOwnerFilesPanelFolderWithOneRequest() async throws {
    let (capture, factory) = try localControlCapture()
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
      files: ["/repo/NeedleFile.swift": "owner", "/repo/other.txt": "owner"])
    let (viewer, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods, localControlEndpointFactory: factory)
    defer { viewer.remoteServers.activateLocal() }
    XCTAssertEqual(
      graph.dispatch(ActionRequest(id: "workspace_tab.toggle_files_sidebar")),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_files_sidebar")))
    try await waitForFiles { graph.files.tree.rootPath != nil }

    let response = try await filesSearch("needlefile", viewer: viewer, graph: graph, capture: capture)

    XCTAssertTrue(response.ok, String(describing: response.error))
    XCTAssertEqual(response.data?["results"]?.arrayValue?.compactMap { $0.objectValue?["title"] },
      [.string("NeedleFile.swift")])
    let scans = await owner.fileRequests.filter { $0 == "files.index.open" }
    XCTAssertEqual(scans.count, 1)
  }

  func testViewerLocalControlSearchesTheFocusedSSHTerminalFolderWithOneRequest() async throws {
    let (capture, factory) = try localControlCapture()
    let (owner, ssh, viewer, graph) = try await viewerWithFocusedSSHDiff(
      localControlEndpointFactory: factory)
    _ = graph.claimFocus("nested-pane", in: graph.workspaceStore.selectedTabStore.selectedTabID)
    XCTAssertEqual(graph.actionContext().selectedPane?.kind, .sshTerminal)

    let response = try await filesSearch("notes", viewer: viewer, graph: graph, capture: capture)

    XCTAssertTrue(response.ok, String(describing: response.error))
    XCTAssertEqual(subtitles(response), ["/srv/next/notes.txt"])
    let helperSearches = await indexOpens(ssh)
    XCTAssertEqual(helperSearches, ["open:/srv/next"])
    let ownerRequests = await owner.fileRequests
    XCTAssertFalse(ownerRequests.contains("files.index.open"), "a remote folder must not search the owner's disk")
  }

  func testViewerLocalControlSearchesTheFocusedSSHDiffRootWithOneRequest() async throws {
    let (capture, factory) = try localControlCapture()
    let (owner, ssh, viewer, graph) = try await viewerWithFocusedSSHDiff(
      localControlEndpointFactory: factory)
    XCTAssertEqual(graph.actionContext().selectedPane?.kind, .diff)

    let response = try await filesSearch("notes", viewer: viewer, graph: graph, capture: capture)

    XCTAssertTrue(response.ok, String(describing: response.error))
    XCTAssertEqual(subtitles(response), ["/repo/notes.txt"])
    let helperSearches = await indexOpens(ssh)
    XCTAssertEqual(helperSearches, ["open:/repo"])
    let ownerRequests = await owner.fileRequests
    XCTAssertFalse(ownerRequests.contains("files.index.open"), "a remote folder must not search the owner's disk")
  }

  private func assertRefused(
    _ response: LocalControlResponse, _ diagnosticCode: String, reason: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertFalse(response.ok, "A refusal must not look like an empty result", file: file, line: line)
    XCTAssertNil(response.data?["results"], file: file, line: line)
    XCTAssertEqual(response.error?.code, .actionUnavailable, file: file, line: line)
    XCTAssertEqual(response.error?.diagnosticCode, diagnosticCode, file: file, line: line)
    XCTAssertEqual(response.error?.detail, reason, file: file, line: line)
  }

  /// Where the palette shows the unavailable note, local control refuses with it and reads nothing.
  func testViewerLocalControlRefusesWhereThePaletteIsUnavailable() async throws {
    let (capture, factory) = try localControlCapture()
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true)
    let (viewer, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods, localControlEndpointFactory: factory)
    defer { viewer.remoteServers.activateLocal() }
    _ = graph.claimFocus("nested-pane", in: graph.workspaceStore.selectedTabStore.selectedTabID)
    let focused = graph.actionContext()
    XCTAssertEqual(focused.selectedPane?.kind, .sshTerminal)
    XCTAssertNil(graph.files.sshPaletteFolder(in: focused))

    let response = try await filesSearch("notes", viewer: viewer, graph: graph, capture: capture)

    assertRefused(
      response, "forwarded_search_remote_folder_unavailable",
      reason: "File search is unavailable for this remote folder.")
    let helperSearches = await indexOpens(ssh)
    XCTAssertEqual(helperSearches, [])
    let ownerRequests = await owner.fileRequests
    XCTAssertFalse(ownerRequests.contains("files.index.open"))
  }

  /// The open palette's Files scope belongs to the palette; an unscoped search does not inherit it.
  func testViewerLocalControlUnscopedSearchIgnoresThePaletteFilesScope() async throws {
    let (capture, factory) = try localControlCapture()
    let (owner, _, _) = try nestedToolOwner(reportsCWD: true)
    let (viewer, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods, localControlEndpointFactory: factory)
    defer { viewer.remoteServers.activateLocal() }
    _ = graph.claimFocus("nested-pane", in: graph.workspaceStore.selectedTabStore.selectedTabID)
    XCTAssertNil(graph.files.sshPaletteFolder(in: graph.actionContext()))
    let palette = viewer.commandPaletteController
    palette.open(context: graph.actionContext(), scope: PaletteScopes.scope(id: "files"))
    defer { palette.close() }

    let response = try await filesSearch(
      "notes", viewer: viewer, graph: graph, capture: capture, filesScope: false)

    XCTAssertTrue(response.ok, String(describing: response.error))
  }

  func testViewerLocalControlRefusesATabTheGraphIsNotDisplaying() async throws {
    let (capture, factory) = try localControlCapture()
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, initialOtherTab: true)
    let (viewer, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods, localControlEndpointFactory: factory)
    defer { viewer.remoteServers.activateLocal() }
    XCTAssertEqual(graph.workspaceStore.selectedTabStore.selectedTabID, "initial-tab")

    let response = try await filesSearch(
      "notes", viewer: viewer, graph: graph, capture: capture, tab: "files-tab")

    assertRefused(
      response, "forwarded_search_tab_not_displayed",
      reason: "Search is only available for the displayed tab of a remote workspace.")
    let helperSearches = await indexOpens(ssh)
    XCTAssertEqual(helperSearches, [])
    let ownerRequests = await owner.fileRequests
    XCTAssertFalse(ownerRequests.contains("files.index.open"))
  }

  func testViewerLocalControlRefusesAPaneThatIsNotTheFocusedOne() async throws {
    let (capture, factory) = try localControlCapture()
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, otherSplit: true)
    let (viewer, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods, localControlEndpointFactory: factory)
    defer { viewer.remoteServers.activateLocal() }
    XCTAssertEqual(graph.actionContext().selectedPane?.id, "other-terminal")

    let response = try await filesSearch(
      "notes", viewer: viewer, graph: graph, capture: capture, pane: "nested-pane")

    assertRefused(
      response, "forwarded_search_pane_not_focused",
      reason: "Search on a remote workspace follows the displayed tab's focused pane.")
    let helperSearches = await indexOpens(ssh)
    XCTAssertEqual(helperSearches, [])
    let ownerRequests = await owner.fileRequests
    XCTAssertFalse(ownerRequests.contains("files.index.open"))
  }

  /// A scan the owner failed is refused, not reported as "no matches", and the next query asks the
  /// owner again instead of reusing the failure.
  func testViewerLocalControlRefusesAFailedOwnerScanAndRetriesOnTheNextQuery() async throws {
    let (capture, factory) = try localControlCapture()
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
      files: ["/repo/NeedleFile.swift": "owner"], failFirstSearch: true)
    let (viewer, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods, localControlEndpointFactory: factory)
    defer { viewer.remoteServers.activateLocal() }
    XCTAssertEqual(
      graph.dispatch(ActionRequest(id: "workspace_tab.toggle_files_sidebar")),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_files_sidebar")))
    try await waitForFiles { graph.files.tree.rootPath != nil }

    let failed = try await filesSearch("needlefile", viewer: viewer, graph: graph, capture: capture)

    assertRefused(
      failed, "forwarded_search_index_failed", reason: "The owning server could not search this folder.")
    var scans = await owner.fileRequests.filter { $0 == "files.index.open" }
    XCTAssertEqual(scans.count, 1)

    let recovered = try await filesSearch("needlefile", viewer: viewer, graph: graph, capture: capture)

    XCTAssertTrue(recovered.ok, String(describing: recovered.error))
    XCTAssertEqual(
      recovered.data?["results"]?.arrayValue?.compactMap { $0.objectValue?["title"] },
      [.string("NeedleFile.swift")])
    scans = await owner.fileRequests.filter { $0 == "files.index.open" }
    XCTAssertEqual(scans.count, 2, "the failed scan must not be reused")
  }

  /// An SSH folder is read only for a typed query; an empty one is refused, not "no matches".
  func testViewerLocalControlRefusesAnEmptyFilesQueryOnAnSSHFolder() async throws {
    let (capture, factory) = try localControlCapture()
    let (owner, ssh, viewer, graph) = try await viewerWithFocusedSSHDiff(
      localControlEndpointFactory: factory)
    _ = graph.claimFocus("nested-pane", in: graph.workspaceStore.selectedTabStore.selectedTabID)
    XCTAssertEqual(graph.actionContext().selectedPane?.kind, .sshTerminal)

    let response = try await filesSearch("", viewer: viewer, graph: graph, capture: capture)

    assertRefused(
      response, "forwarded_search_query_required",
      reason: "Type a query to search files in a remote folder.")
    let helperSearches = await indexOpens(ssh)
    XCTAssertEqual(helperSearches, [])
    let ownerRequests = await owner.fileRequests
    XCTAssertFalse(ownerRequests.contains("files.index.open"))
  }

  /// An owner without file methods has nothing to read; that is a refusal too.
  func testViewerLocalControlRefusesFilesScopeWhenTheOwnerHasNoFileMethods() async throws {
    let (capture, factory) = try localControlCapture()
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
      files: ["/repo/NeedleFile.swift": "owner"])
    let (viewer, graph) = try await makeRuntime(
      owner: owner, methods: [], localControlEndpointFactory: factory)
    defer { viewer.remoteServers.activateLocal() }

    let response = try await filesSearch("needlefile", viewer: viewer, graph: graph, capture: capture)

    assertRefused(
      response, "workspace_files_unavailable", reason: "Files are unavailable on the owning server.")
    let ownerRequests = await owner.fileRequests
    XCTAssertFalse(ownerRequests.contains("files.index.open"))
  }

  /// With nothing slow to read, an unscoped search answers with the rows the palette shows first.
  func testViewerLocalControlUnscopedSearchReturnsThePaletteRows() async throws {
    let (capture, factory) = try localControlCapture()
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
      files: ["/repo/other.txt": "owner"])
    let (viewer, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods, localControlEndpointFactory: factory)
    defer { viewer.remoteServers.activateLocal() }
    let palette = viewer.commandPaletteController
    palette.open(context: graph.actionContext(focusedWindowID: "main-window"))
    palette.updateQuery("sidebar")
    await palette.waitForPendingSearchForTesting()
    let expected = Set(palette.flatRows.map(\.title))
    palette.close()
    XCTAssertFalse(expected.isEmpty)

    let response = try await filesSearch(
      "sidebar", viewer: viewer, graph: graph, capture: capture, filesScope: false)

    XCTAssertTrue(response.ok, String(describing: response.error))
    let titles = (response.data?["results"]?.arrayValue ?? []).compactMap {
      if case .string(let value)? = $0.objectValue?["title"] { value } else { nil }
    }
    XCTAssertEqual(Set(titles), expected)
    let ownerRequests = await owner.fileRequests
    XCTAssertFalse(ownerRequests.contains("files.index.open"), "an unscoped search never scans files")
  }
}
