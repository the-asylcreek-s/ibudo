import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
@testable import IbudoTerminalRuntime
import XCTest

extension UploadPickerCoordinatorTests {
  func testForwardedPickerUsesCapturedOwnerAndFolderOnRetry() async throws {
    _ = NSApplication.shared
    let parent = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
      styleMask: [.titled], backing: .buffered, defer: false)
    parent.isReleasedWhenClosed = false
    parent.makeKeyAndOrderFront(nil)
    defer { parent.orderOut(nil) }
    let fixture = ForwardedPickerService(rows: try SessionRestoreFixture.validTwoTabRows())
    let client = ServerServiceClient(transport: fixture)
    let handshake = try await client.handshake()
    let loaded = try await ServerSessionService.loadForwarded(
      client: client, handshake: handshake, expectedEpoch: fixture.identity.epoch)
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .forwarded(.init(
        socketPath: "/dev/null", pinnedServerID: fixture.identity.serverID,
        expectedEpoch: fixture.identity.epoch)),
      makeServerStatusView: { _, _, _ in NSView() })
    let graph = try ForwardedWorkspaceGraph(
      handshake: handshake, service: loaded.service, layout: loaded.layout.value,
      viewStateRoot: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString),
      configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      adapter: adapter, onWriteFailure: { XCTFail("\($0)") }, onOffline: {}, onReconnect: {})
    defer { graph.retire() }
    graph.terminalRuntimeRegistry.bindMainWindow(parent)
    graph.isDisplayed = true
    let context = graph.actionContext()
    let pane = try XCTUnwrap(context.selectedPane?.id)
    let session = try XCTUnwrap(adapter.handles[pane]?.localServerSession)
    session.receive(Data(#"{"type":"snapshot","data":"","pid":123}"#.utf8))
    let mismatched = ActionRequest(
      id: "ssh.upload_files", payload: ["pane_id": .string("stale-pane")])
    if case .unavailable = graph.dispatch(mismatched, context: context) {
    } else {
      XCTFail("A mismatched pane was accepted")
    }
    XCTAssertNil(graph.forwardedUploadPicker)
    guard case .succeeded = graph.dispatch(ActionRequest(id: "ssh.upload_files"), context: context)
    else { return XCTFail("Forwarded copy action refused the attached pane") }
    let coordinator = try XCTUnwrap(graph.forwardedUploadPicker)
    for _ in 0..<300 where coordinator.model == nil {
      try await Task.sleep(for: .milliseconds(5))
    }
    let calls = await fixture.calls
    let model = try XCTUnwrap(coordinator.model, "Owner calls: \(calls)")
    XCTAssertEqual(model.source.endpoint, .local)
    XCTAssertEqual(model.target.endpoint, .forwarded(pane))
    XCTAssertEqual(model.label(model.target.endpoint), "mini")
    for _ in 0..<1000 where model.target.children["/owner/launch"] == nil { await Task.yield() }
    XCTAssertEqual(model.target.folder, "/owner/launch")
    XCTAssertEqual(model.launchDestinationFolder, "/owner/launch")
    XCTAssertEqual(model.target.children["/owner/launch"]?.first?.path, "/owner/launch/child")
    model.chooseDestination(.local)
    XCTAssertEqual(model.target.endpoint, .forwarded(pane))

    let folder = URL.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let input = folder.appendingPathComponent("from-book.txt")
    let bytes = Data(repeating: 0xff, count: 40_000)
    try bytes.write(to: input)
    model.source.navigate(folder.path)
    for _ in 0..<1000 where model.source.children[folder.path] == nil { await Task.yield() }
    let entry = try XCTUnwrap(model.source.children[folder.path]?.first)
    model.select(entry, visible: [entry], command: false, shift: false)
    model.upload()
    for _ in 0..<1000 where model.running { await Task.yield() }
    XCTAssertEqual(model.results.first?.error, .writeFailed)
    graph.isDisplayed = false
    model.target.navigate("/another-folder")
    model.retryFailed()
    for _ in 0..<1000 where model.running { await Task.yield() }
    XCTAssertEqual(model.results.first?.result?.path, "/owner/launch/from-book.txt")
    let destinations = await fixture.destinations
    let received = await fixture.completed
    let terminals = await fixture.terminals
    XCTAssertEqual(terminals, [pane.rawValue, pane.rawValue, pane.rawValue])
    XCTAssertEqual(destinations, ["/owner/launch", "/owner/launch"])
    XCTAssertEqual(received, bytes)
    await coordinator.shutdown()
  }

  func testStaleForwardedPickerTargetDoesNotPresentOrReadDestination() async {
    _ = NSApplication.shared
    let parent = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
      styleMask: [.titled], backing: .buffered, defer: false)
    parent.isReleasedWhenClosed = false
    let fixture = ForwardedPickerService()
    let coordinator = UploadPickerCoordinator(
      registry: TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter()))
    let target = makeForwardedTarget(
      client: .init(transport: fixture), identity: fixture.identity, isCurrent: { false })
    var finished = false
    await coordinator.presentForwarded(
      target, context: ActionContextSnapshot(), parent: parent, finishFocus: { finished = true })
    XCTAssertTrue(finished)
    XCTAssertNil(coordinator.model)
    let calls = await fixture.calls
    XCTAssertTrue(calls.isEmpty)
  }

  private func makeForwardedTarget(
    client: ServerServiceClient, identity: ServerIdentity,
    isCurrent: @escaping @MainActor @Sendable () -> Bool
  ) -> ForwardedUploadPickerTarget {
    ForwardedUploadPickerTarget(
      paneID: "origin", workspaceID: "remote-workspace", tabID: "remote-tab", label: "mini",
      upload: HostFileUpload(client: client, identity: identity, terminalID: "origin"),
      files: ServerFilesService(client: client), identity: identity, isCurrent: isCurrent)
  }
}

private actor ForwardedPickerService: ServerServiceTransport {
  nonisolated let identity: ServerIdentity
  private let owner: OwnerPaneService?
  private let operation = UUID().uuidString
  private var input = Data()
  private var size = 0
  private var lostAppend = false
  private var published = false
  private(set) var calls: [String] = []
  private(set) var destinations: [String] = []
  private(set) var completed = Data()
  private(set) var terminals: [String] = []

  init(rows: SessionRowSnapshot? = nil) {
    owner = rows.map { OwnerPaneService(rows: $0) }
    identity = owner?.identity ?? ServerIdentity(serverID: "mini", epoch: "one")
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let call = try XCTUnwrap(envelope["service"] as? [String: Any])
    let method = try XCTUnwrap(call["method"] as? String)
    if method == "server.info" {
      var info = OwnerPaneService.info()
      info["hostname"] = "mini"
      info["methods"] = Array(ServerSessionService.methods.union(ForwardedUploadPickerTarget.methods))
      return try serviceResponse(call, owner: identity, result: info)
    }
    if method.hasPrefix("session."), let owner {
      return try await owner.exchange(request, timeout: timeout)
    }
    let owner = try XCTUnwrap(call["identity"] as? [String: String])
    let arguments = try XCTUnwrap(call["payload"] as? [String: Any])
    XCTAssertEqual(owner, ["serverID": identity.serverID, "epoch": identity.epoch])
    calls.append(method)
    var response: [String: Any] = [
      "version": 1, "id": try XCTUnwrap(call["id"]),
      "identity": owner, "revision": 0,
    ]
    func receipt(_ state: String = "staging") -> [String: Any] {
      ["id": operation, "state": state, "size": size, "received": input.count]
    }
    switch method {
    case "files.upload.destination":
      terminals.append(try XCTUnwrap(arguments["terminalID"] as? String))
      response["result"] = ["home": "/owner", "directory": "/owner/launch", "source": "launch"]
    case "files.list":
      response["result"] = [
        "entries": [["name": "child", "kind": "directory", "size": 0]],
        "limited": false, "token": "", "pages": 0,
      ]
    case "files.upload.begin":
      terminals.append(try XCTUnwrap(arguments["terminalID"] as? String))
      XCTAssertEqual(arguments["name"] as? String, "from-book.txt")
      destinations.append(try XCTUnwrap(arguments["directory"] as? String))
      input = Data()
      size = try XCTUnwrap(arguments["size"] as? Int)
      response["result"] = receipt()
    case "files.upload.append":
      XCTAssertEqual(arguments["offset"] as? Int, input.count)
      input.append(try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(arguments["data"] as? String))))
      if !lostAppend {
        lostAppend = true
        throw ServerServiceError.disconnected
      }
      response["result"] = receipt()
    case "files.upload.commit":
      if destinations.count == 1 {
        response["error"] = ["code": "write_failed", "message": "fixture failure"]
      } else {
        published = true
        completed = input
        throw ServerServiceError.disconnected
      }
    case "files.upload.status":
      var value = receipt(published ? "published" : "staging")
      if published { value["path"] = "/owner/launch/from-book.txt" }
      response["result"] = value
    case "files.upload.release":
      response["result"] = receipt()
    default:
      throw ServerServiceError.unsupported
    }
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": response])
  }
}
