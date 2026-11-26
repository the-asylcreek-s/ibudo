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
  func testServerOriginUsesItsLaunchFolderAndCanSwitchDestinations() async throws {
    let (graph, fixture, pane) = try await makeServer("x")
    defer { graph.retire() }
    let parent = makeParent()
    defer { parent.orderOut(nil) }
    let coordinator = makeCoordinator()
    graph.isDisplayed = true
    graph.prepareUploadPicker = { request, context in
      guard let origin = graph.uploadPickerOrigin(request, context: context) else { return nil }
      return {
        Task {
          await coordinator.present(
            context: context, parent: parent, origin: origin,
            servers: [graph.copyPickerServer(origin: origin, isCurrent: { graph.servicesAvailable })])
        }
      }
    }
    let stale = ActionRequest(id: "ssh.upload_files", payload: ["pane_id": .string("stale-pane")])
    if case .unavailable = graph.dispatch(stale) {} else { XCTFail("Accepted a stale pane") }
    XCTAssertNil(coordinator.model)
    guard case .succeeded = graph.dispatch(ActionRequest(id: "ssh.upload_files"))
    else { return XCTFail("Copy action unavailable") }
    try await waitUntil { coordinator.model?.target.children["/owner/launch"] != nil }
    let model = try XCTUnwrap(coordinator.model)
    XCTAssertEqual(model.source.endpoint, .local)
    XCTAssertEqual(model.target.endpoint, .server("x"))
    XCTAssertEqual(model.launchDestinationFolder, "/owner/launch")
    XCTAssertEqual(model.target.children["/owner/launch"]?.first?.path, "/owner/launch/x-child")
    model.chooseDestination(.local)
    XCTAssertEqual(model.target.endpoint, .local)
    XCTAssertFalse(model.canUpload)
    model.chooseDestination(.server("x"), initialFolder: "/owner/launch")
    try await waitUntil { model.target.children["/owner/launch"] != nil }

    let bytes = try await startCopy(in: model)
    graph.isDisplayed = false
    model.target.navigate("/another-folder")
    model.retryFailed()
    try await waitUntil { !model.running }
    XCTAssertEqual(model.results.first?.result?.path, "/owner/launch/from-book.txt")
    let destinations = await fixture.destinations
    let received = await fixture.completed
    let terminals = await fixture.terminals
    XCTAssertEqual(terminals, [pane.rawValue, pane.rawValue, pane.rawValue])
    XCTAssertEqual(destinations, ["/owner/launch", "/owner/launch"])
    XCTAssertEqual(received, bytes)
    let batch = model.batchID
    XCTAssertTrue(coordinator.reveal(pickerID: model.id, batchID: batch))
    await model.uploadMore()
    XCTAssertFalse(coordinator.reveal(pickerID: model.id, batchID: batch))
    XCTAssertTrue(coordinator.reveal(pickerID: model.id, batchID: model.batchID))
    await coordinator.shutdown()
    graph.prepareUploadPicker = { _, _ in nil }
  }

  func testMacAndOtherServerOriginsSendListingAndBytesToSelectedOwner() async throws {
    for fromServer in [false, true] {
      let (x, destination, xPane) = try await makeServer("x")
      let (y, invoking, yPane) = try await makeServer("y")
      defer { x.retire(); y.retire() }
      XCTAssertEqual(xPane, yPane)
      let parent = makeParent()
      defer { parent.orderOut(nil) }
      let coordinator = makeCoordinator()
      // Invoke from a pane without a location. X and Y expose the same paths and pane IDs.
      let origin = UploadPickerOrigin(owner: fromServer ? .server("y") : .local, pane: nil)
      await coordinator.present(
        context: ActionContextSnapshot(), parent: parent, origin: origin,
        servers: [x.copyPickerServer(origin: origin, isCurrent: { x.servicesAvailable }),
                  y.copyPickerServer(origin: origin, isCurrent: { y.servicesAvailable })])
      let model = try XCTUnwrap(coordinator.model)
      XCTAssertEqual(model.target.endpoint, origin.owner.filesystem)
      try await waitUntil { model.target.children[model.target.root] != nil }
      let priorCalls = await invoking.calls
      model.chooseDestination(.server("x"), initialFolder: "/owner/launch")
      try await waitUntil { model.target.children["/owner/launch"] != nil }
      XCTAssertEqual(model.target.children["/owner/launch"]?.first?.name, "x-child")
      let bytes = try await startCopy(in: model)
      model.retryFailed()
      try await waitUntil { !model.running }
      let received = await destination.completed
      let paths = await destination.destinations
      let calls = await invoking.calls
      XCTAssertEqual(received, bytes)
      XCTAssertEqual(paths, ["/owner/launch", "/owner/launch"])
      XCTAssertEqual(calls, priorCalls)
      XCTAssertFalse(calls.contains { $0.hasPrefix("files.upload.") })
      await coordinator.shutdown()
    }
  }

  func testRetiredServerCannotBrowseOrRetryThroughAnotherOwner() async throws {
    let (x, destination, _) = try await makeServer("x")
    let (y, other, _) = try await makeServer("y")
    defer { x.retire(); y.retire() }
    let origin = UploadPickerOrigin(owner: .local, pane: nil)
    let parent = makeParent()
    defer { parent.orderOut(nil) }
    let coordinator = makeCoordinator()
    await coordinator.present(
      context: ActionContextSnapshot(), parent: parent, origin: origin,
      servers: [x.copyPickerServer(origin: origin, isCurrent: { x.servicesAvailable }),
                y.copyPickerServer(origin: origin, isCurrent: { y.servicesAvailable })])
    let model = try XCTUnwrap(coordinator.model)
    model.chooseDestination(.server("x"), initialFolder: "/owner/launch")
    try await waitUntil { model.target.children["/owner/launch"] != nil }
    _ = try await startCopy(in: model)
    model.target.navigate("/paused")
    try await destination.waitForPausedListing()
    let priorCalls = await destination.calls
    x.suspend()
    await destination.releaseListing()
    try await waitUntil { model.target.errors["/paused"] != nil }
    XCTAssertNil(model.target.children["/paused"])
    model.target.navigate("/another-folder")
    try await waitUntil { model.target.errors["/another-folder"] != nil }
    XCTAssertNil(model.target.children["/another-folder"])
    model.retryFailed()
    try await waitUntil { !model.running }
    XCTAssertEqual(model.results.first?.error, .staleSession)
    XCTAssertTrue(model.retryable.isEmpty)
    let calls = await destination.calls
    let unrelatedCalls = await other.calls
    XCTAssertEqual(calls, priorCalls)
    XCTAssertTrue(unrelatedCalls.isEmpty)
    await coordinator.shutdown()
  }

  private func startCopy(in model: UploadPickerModel) async throws -> Data {
    let folder = URL.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let bytes = Data(repeating: 0xff, count: 40_000)
    let input = folder.appendingPathComponent("from-book.txt")
    try bytes.write(to: input)
    // Retain the file across retry.
    addTeardownBlock { try FileManager.default.removeItem(at: input) }
    model.source.navigate(folder.path)
    try await waitUntil { model.source.children[folder.path] != nil }
    let entry = try XCTUnwrap(model.source.children[folder.path]?.first)
    model.select(entry, visible: [entry], command: false, shift: false)
    XCTAssertTrue(model.canUpload)
    model.upload()
    try await waitUntil { !model.running }
    XCTAssertEqual(model.results.first?.error, .writeFailed)
    return bytes
  }

  private func waitUntil(_ predicate: () -> Bool) async throws {
    for _ in 0..<300 {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertTrue(predicate(), "Timed out waiting for picker state")
  }

  private func makeParent() -> NSWindow {
    _ = NSApplication.shared
    let parent = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
      styleMask: [.titled], backing: .buffered, defer: false)
    parent.isReleasedWhenClosed = false
    parent.makeKeyAndOrderFront(nil)
    return parent
  }

  private func makeCoordinator() -> UploadPickerCoordinator {
    UploadPickerCoordinator(
      registry: TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter()))
  }

  private func makeServer(_ id: String) async throws
    -> (ForwardedWorkspaceGraph, ForwardedPickerService, PaneContentID)
  {
    let fixture = ForwardedPickerService(id: id, rows: try SessionRestoreFixture.validTwoTabRows())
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
    let pane = try XCTUnwrap(graph.actionContext().selectedPane?.id)
    let session = try XCTUnwrap(adapter.handles[pane]?.localServerSession)
    session.receive(Data(#"{"type":"snapshot","data":"","pid":123}"#.utf8))
    return (graph, fixture, pane)
  }
}

private actor ForwardedPickerService: ServerServiceTransport {
  nonisolated let identity: ServerIdentity
  private let layout: SessionPersistenceTransport
  private let operation = UUID().uuidString
  private var input = Data()
  private var size = 0
  private var lostAppend = false
  private var published = false
  private var pausedListing: CheckedContinuation<Void, Never>?
  private(set) var calls: [String] = []
  private(set) var destinations: [String] = []
  private(set) var completed = Data()
  private(set) var terminals: [String] = []

  init(id: String, rows: SessionRowSnapshot) {
    let identity = ServerIdentity(serverID: id, epoch: "one")
    self.identity = identity
    layout = SessionPersistenceTransport(
      replies: [.layout("initial", ServerSessionSnapshot(rows: rows))], identity: identity)
  }

  func waitForPausedListing() async throws {
    for _ in 0..<300 {
      if pausedListing != nil { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    _ = try XCTUnwrap(pausedListing)
  }

  func releaseListing() {
    pausedListing?.resume()
    pausedListing = nil
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let call = try XCTUnwrap(envelope["service"] as? [String: Any])
    let method = try XCTUnwrap(call["method"] as? String)
    if method == "server.info" {
      var info = OwnerPaneService.info()
      info["hostname"] = identity.serverID
      info["methods"] = Array(ServerSessionService.methods.union(UploadPickerServer.browseMethods.union(HostFileUpload.methods).union(["files.upload.destination"])))
      return try serviceResponse(call, owner: identity, result: info)
    }
    if method.hasPrefix("session.") {
      return try await layout.exchange(request, timeout: timeout)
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
      if arguments["path"] as? String == "/paused" {
        await withCheckedContinuation { pausedListing = $0 }
      }
      response["result"] = [
        "entries": [["name": identity.serverID + "-child", "kind": "directory", "size": 0]],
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
