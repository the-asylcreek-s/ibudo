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
    return (capture, { a, b, c, d, e, f, g, h in
      let started = try make(a, b, c, d, e, f, g, h)
      capture.runtime = started as? LocalControlEndpointRuntime
      return started
    })
  }

  private func filesSearch(
    _ query: String, viewer: IbudoRuntime, graph: ForwardedWorkspaceGraph,
    capture: LocalControlEndpointCapture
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
    let address: [String: Any] = [
      "workspace": "workspace:\(graph.workspaceStore.selectedWorkspaceID.rawValue)",
      "workspace_tab": "tab:\(graph.workspaceStore.selectedTabStore.selectedTabID.rawValue)",
      "app_boot_id": identity.appBootID, "context_generation": identity.contextGeneration,
    ]
    let request = LocalControlEndpointTests.request(
      address: address,
      intent: ["kind": "search.query", "payload": ["query": query, "scope": "files"]])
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
    let scans = await owner.fileRequests.filter { $0 == "files.search" }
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
    let helperSearches = await ssh.fileRequests.filter { $0.hasPrefix("fs.search:") }
    XCTAssertEqual(helperSearches, ["fs.search:/srv/next"])
    let ownerRequests = await owner.fileRequests
    XCTAssertFalse(ownerRequests.contains("files.search"), "a remote folder must not search the owner's disk")
  }

  func testViewerLocalControlSearchesTheFocusedSSHDiffRootWithOneRequest() async throws {
    let (capture, factory) = try localControlCapture()
    let (owner, ssh, viewer, graph) = try await viewerWithFocusedSSHDiff(
      localControlEndpointFactory: factory)
    XCTAssertEqual(graph.actionContext().selectedPane?.kind, .diff)

    let response = try await filesSearch("notes", viewer: viewer, graph: graph, capture: capture)

    XCTAssertTrue(response.ok, String(describing: response.error))
    XCTAssertEqual(subtitles(response), ["/repo/notes.txt"])
    let helperSearches = await ssh.fileRequests.filter { $0.hasPrefix("fs.search:") }
    XCTAssertEqual(helperSearches, ["fs.search:/repo"])
    let ownerRequests = await owner.fileRequests
    XCTAssertFalse(ownerRequests.contains("files.search"), "a remote folder must not search the owner's disk")
  }

  /// Where the palette shows the unavailable note, local control returns no rows and reads nothing.
  func testViewerLocalControlReturnsNoRowsWhereThePaletteIsUnavailable() async throws {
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

    XCTAssertTrue(response.ok, String(describing: response.error))
    XCTAssertEqual(subtitles(response), [])
    let helperSearches = await ssh.fileRequests.filter { $0.hasPrefix("fs.search:") }
    XCTAssertEqual(helperSearches, [])
    let ownerRequests = await owner.fileRequests
    XCTAssertFalse(ownerRequests.contains("files.search"))
  }
}
