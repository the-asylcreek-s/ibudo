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

  func testMacCopiesToHostWithoutAnyTerminalAttachment() async throws {
    let (x, destination) = try await makeHost("x")
    let (other, unrelated) = try await makeHost("other", supportsHostUpload: false)
    defer { x.retire(); other.retire() }
    let (coordinator, parent, model) = try await presentHosts([x, other])
    defer { parent.orderOut(nil) }
    let folder = try makeCopyFolder()
    let file = folder.appendingPathComponent("from-book.txt")
    let bytes = hostBytes
    XCTAssertEqual(
      model.endpoints.disabledReason(for: .server("other"), asSource: false),
      "Update Ibudo on this server to copy files.")
    try bytes.write(to: file)
    addTeardownBlock { try FileManager.default.removeItem(at: file) }
    model.source.navigate(folder.path)
    model.chooseDestination(.server("x"), initialFolder: "/owner/launch")
    try await copyFile(in: model, from: folder.path, to: "/owner/launch")
    XCTAssertEqual(model.results.first?.result?.outcome, .uploaded)
    let calls = await destination.calls
    let received = await destination.completed
    let unrelatedCalls = await unrelated.calls
    XCTAssertTrue(calls.contains("files.upload.beginHost"))
    XCTAssertFalse(calls.contains("files.upload.begin"))
    XCTAssertEqual(received, bytes)
    XCTAssertTrue(unrelatedCalls.isEmpty)
    await coordinator.shutdown()
  }

  func testCopiesServerFileToMac() async throws {
    let (x, source) = try await makeHost("x", bytes: hostBytes)
    defer { x.retire() }
    let (coordinator, parent, model) = try await presentHosts([x])
    defer { parent.orderOut(nil) }
    let folder = try makeCopyFolder()
    model.target.navigate(folder.path)
    model.chooseSource(.server("x"))
    try await copyFile(in: model, from: "/owner", to: folder.path)
    XCTAssertEqual(model.results.first?.result?.outcome, .uploaded)
    let file = folder.appendingPathComponent("from-book.txt")
    addTeardownBlock {
      if FileManager.default.fileExists(atPath: file.path) {
        try FileManager.default.removeItem(at: file)
      }
    }
    XCTAssertEqual(try Data(contentsOf: file), hostBytes)
    let reads = await source.readPaths
    XCTAssertFalse(reads.isEmpty)
    XCTAssertTrue(reads.allSatisfy { $0 == "/owner/from-book.txt" })
    await coordinator.shutdown()
  }

  func testCopiesServerFileToSelectedHostIncludingSameOwner() async throws {
    for destinationID in ["y", "x"] {
      let (x, source) = try await makeHost("x", bytes: hostBytes)
      let (y, other) = try await makeHost("y", bytes: Data(repeating: 7, count: hostBytes.count))
      defer { x.retire(); y.retire() }
      let (coordinator, parent, model) = try await presentHosts([x, y])
      defer { parent.orderOut(nil) }
      model.chooseDestination(.server(destinationID), initialFolder: "/owner")
      model.chooseSource(.server("x"))
      try await copyFile(in: model, from: "/owner", to: "/owner")
      XCTAssertEqual(model.results.first?.result?.path, "/owner/from-book (1).txt")
      let writer = destinationID == "x" ? source : other
      let received = await writer.completed
      let destinations = await writer.destinations
      let otherReads = await other.readPaths
      let sourceReads = await source.readPaths
      let sourceWrites = await source.destinations
      XCTAssertEqual(received, hostBytes)
      XCTAssertEqual(destinations, ["/owner"])
      XCTAssertTrue(otherReads.isEmpty)
      XCTAssertFalse(sourceReads.isEmpty)
      XCTAssertTrue(sourceReads.allSatisfy { $0 == "/owner/from-book.txt" })
      XCTAssertEqual(sourceWrites, destinationID == "x" ? ["/owner"] : [])
      await coordinator.shutdown()
    }
  }

  func testChangedSourceOrStaleOwnerReleasesHostUpload() async throws {
    for staleOwner in [nil, "x", "y"] as [String?] {
      let (x, source) = try await makeHost("x", bytes: hostBytes, holdSecondChunk: true)
      let (y, writer) = try await makeHost("y")
      defer { x.retire(); y.retire() }
      let (coordinator, parent, model) = try await presentHosts([x, y])
      defer { parent.orderOut(nil) }
      model.chooseDestination(.server("y"), initialFolder: "/owner")
      model.chooseSource(.server("x"))
      try await selectFile(in: model, from: "/owner", to: "/owner")
      model.upload()
      try await source.waitForPausedRead()
      if staleOwner == "x" { x.retire() }
      if staleOwner == "y" { y.suspend() }
      await source.releaseRead(changed: staleOwner == nil)
      try await waitUntil { !model.running }
      XCTAssertEqual(model.results.first?.error, staleOwner == nil ? .sourceChanged : .staleSession)
      let methods = await writer.calls.filter { $0.hasPrefix("files.upload.") }
      XCTAssertEqual(methods, ["files.upload.beginHost", "files.upload.append", "files.upload.release"])
      XCTAssertTrue(model.retryable.isEmpty)
      await coordinator.shutdown()
      try await waitUntil { coordinator.model == nil }
    }
  }

  private var hostBytes: Data { Data((0..<40_000).map { UInt8(truncatingIfNeeded: $0) }) }

  private func makeCopyFolder() throws -> URL {
    let folder = URL.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  private func presentHosts(_ graphs: [ForwardedWorkspaceGraph]) async throws
    -> (UploadPickerCoordinator, NSWindow, UploadPickerModel)
  {
    let coordinator = makeCoordinator()
    let parent = makeParent()
    let origin = UploadPickerOrigin(owner: .local, pane: nil, folder: "/")
    let servers = graphs.map { graph in
      graph.copyPickerServer(origin: origin, isCurrent: { graph.servicesAvailable })
    }
    XCTAssertTrue(servers.allSatisfy { $0.terminal == nil })
    await coordinator.present(
      context: ActionContextSnapshot(), parent: parent, origin: origin, servers: servers)
    let model = try XCTUnwrap(coordinator.model)
    try await waitUntil { model.target.children["/"] != nil }
    return (coordinator, parent, model)
  }

  private func selectFile(in model: UploadPickerModel, from source: String, to target: String) async throws {
    try await waitUntil {
      !model.resetting && model.source.children[source] != nil && model.target.children[target] != nil
    }
    let entry = try XCTUnwrap(model.source.children[source]?.first { !$0.isDirectory })
    model.select(entry, visible: [entry], command: false, shift: false)
    XCTAssertTrue(model.canUpload, model.pairDisabledReason ?? "")
  }

  private func copyFile(in model: UploadPickerModel, from source: String, to target: String) async throws {
    try await selectFile(in: model, from: source, to: target)
    model.upload()
    try await waitUntil { !model.running }
  }

  private func makeHost(
    _ id: String, bytes: Data? = nil, holdSecondChunk: Bool = false, supportsHostUpload: Bool = true
  ) async throws -> (ForwardedWorkspaceGraph, ForwardedPickerService) {
    let rows = SessionRowSnapshot(
      windows: [], workspaceTabs: [], paneTabs: [], layoutSnapshots: [], updatedAt: Date())
    let fixture = ForwardedPickerService(
      id: id, rows: rows, host: supportsHostUpload, bytes: bytes,
      holdSecondChunk: holdSecondChunk)
    let client = ServerServiceClient(transport: fixture)
    let handshake = try await client.handshake()
    let loaded = try await ServerSessionService.loadForwarded(
      client: client, handshake: handshake, expectedEpoch: fixture.identity.epoch)
    let graph = try ForwardedWorkspaceGraph(
      handshake: handshake, service: loaded.service, layout: loaded.layout.value,
      viewStateRoot: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString),
      configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      adapter: HeadlessTerminalRuntimeAdapter(),
      onWriteFailure: { XCTFail("\($0)") }, onOffline: {}, onReconnect: {})
    return (graph, fixture)
  }

  private func startCopy(in model: UploadPickerModel) async throws -> Data {
    let folder = try makeCopyFolder()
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
  private let host: Bool
  private let bytes: Data?
  private let holdSecondChunk: Bool
  private let revision = String(repeating: "a", count: 64)
  private var pausedRead: CheckedContinuation<Bool, Never>?
  private(set) var readPaths: [String] = []
  private var input = Data()
  private var size = 0
  private var lostAppend = false
  private var published = false
  private var pausedListing: CheckedContinuation<Void, Never>?
  private(set) var calls: [String] = []
  private(set) var destinations: [String] = []
  private(set) var completed = Data()
  private(set) var terminals: [String] = []

  init(
    id: String, rows: SessionRowSnapshot, host: Bool = false, bytes: Data? = nil,
    holdSecondChunk: Bool = false
  ) {
    self.host = host
    self.bytes = bytes
    self.holdSecondChunk = holdSecondChunk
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

  func waitForPausedRead() async throws {
    for _ in 0..<300 {
      if pausedRead != nil { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    _ = try XCTUnwrap(pausedRead)
  }

  func releaseRead(changed: Bool) {
    pausedRead?.resume(returning: changed)
    pausedRead = nil
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let call = try XCTUnwrap(envelope["service"] as? [String: Any])
    let method = try XCTUnwrap(call["method"] as? String)
    if method == "server.info" {
      var info = OwnerPaneService.info()
      info["hostname"] = identity.serverID
      var methods = ServerSessionService.methods.union(UploadPickerServer.browseMethods)
        .union(HostFileUpload.methods).union(["files.upload.destination"])
      if host { methods.formUnion(HostFileUpload.hostMethods.union(["files.read"])) }
      info["methods"] = Array(methods)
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
      var entries: [[String: Any]] = [["name": identity.serverID + "-child", "kind": "directory", "size": 0]]
      if let bytes {
        entries.append(["name": "from-book.txt", "kind": "file", "size": bytes.count])
      }
      response["result"] = [
        "entries": entries,
        "limited": false, "token": "", "pages": 0,
      ]
    case "files.read":
      let bytes = try XCTUnwrap(bytes)
      let path = try XCTUnwrap(arguments["path"] as? String)
      XCTAssertEqual(path, "/owner/from-book.txt")
      readPaths.append(path)
      let offset = try XCTUnwrap(arguments["offset"] as? Int)
      let limit = try XCTUnwrap(arguments["max_bytes"] as? Int)
      if readPaths.count > 1 { XCTAssertEqual(arguments["expected_revision"] as? String, revision) }
      let changed = holdSecondChunk && offset > 0
        ? await withCheckedContinuation { pausedRead = $0 } : false
      if changed {
        response["error"] = ["code": "file_changed", "message": "fixture changed"]
      } else {
        let end = min(bytes.count, offset + limit)
        response["result"] = [
          "kind": "file", "size": bytes.count, "offset": offset, "revision": revision,
          "data": bytes.subdata(in: offset..<end).base64EncodedString(), "hasMore": end < bytes.count,
        ]
      }
    case "files.upload.begin", "files.upload.beginHost":
      if host {
        XCTAssertEqual(method, "files.upload.beginHost")
        XCTAssertNil(arguments["terminalID"])
      } else {
        terminals.append(try XCTUnwrap(arguments["terminalID"] as? String))
      }
      XCTAssertEqual(arguments["name"] as? String, "from-book.txt")
      destinations.append(try XCTUnwrap(arguments["directory"] as? String))
      input = Data()
      size = try XCTUnwrap(arguments["size"] as? Int)
      var accepted = receipt()
      if host { accepted["destinationIdentity"] = ["device": 1, "inode": 2] }
      response["result"] = accepted
    case "files.upload.append":
      XCTAssertEqual(arguments["offset"] as? Int, input.count)
      input.append(try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(arguments["data"] as? String))))
      if !host && !lostAppend {
        lostAppend = true
        throw ServerServiceError.disconnected
      }
      response["result"] = receipt()
    case "files.upload.commit":
      if !host && destinations.count == 1 {
        response["error"] = ["code": "write_failed", "message": "fixture failure"]
      } else {
        published = true
        completed = input
        if !host { throw ServerServiceError.disconnected }
        let basename = bytes == nil ? "from-book.txt" : "from-book (1).txt"
        let path = try XCTUnwrap(destinations.last) + "/" + basename
        response["result"] = receipt("published").merging(["path": path]) { _, path in path }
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
