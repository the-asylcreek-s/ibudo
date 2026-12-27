import AppKit
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell
@testable import IbudoTerminalRuntime

private let connectionLost =
  "The connection was lost before the paste finished. Paste again when it is back."
private let terminalEnded = "The terminal ended before the paste finished. Paste again."

extension ForwardedPaneOwnershipTests {
  func testForwardedShellPastesFinishAfterASwitchAway() async throws {
    let fixture = try await pasteFixture()
    defer { fixture.tearDown() }
    let shell = try await fixture.shell()

    XCTAssertTrue(fixture.paste(shell))
    XCTAssertTrue(fixture.paste(shell))
    try await wait("first upload held") { await fixture.gate.count == 1 }
    fixture.switchAway(shell)
    XCTAssertFalse(fixture.paste(shell), "A new paste needs the displayed server")
    await fixture.gate.open()
    try await wait("second upload held") { await fixture.gate.count == 1 }
    await fixture.gate.open()

    let path = "'/tmp/owner paste/\(fixture.owner.stageID)/image.png'"
    try await wait("both paths typed") { fixture.input(shell) == path + path }
    XCTAssertEqual(fixture.input(shell), path + path)
    XCTAssertEqual(fixture.failures.messages, [])
  }

  func testForwardedShellPasteThatCannotArriveIsReportedOnce() async throws {
    enum Loss: CaseIterable { case suspend, reconnect, retire, transport, exit }
    for loss in Loss.allCases {
      let fixture = try await pasteFixture()
      defer { fixture.tearDown() }
      let shell = try await fixture.shell()
      XCTAssertTrue(fixture.paste(shell))
      XCTAssertTrue(fixture.paste(shell))
      try await wait("upload held: \(loss)") { await fixture.gate.count == 1 }
      fixture.graph.isDisplayed = false

      switch loss {
      case .suspend:
        fixture.graph.suspend()
        await fixture.gate.open()
      case .reconnect:
        // The shell and its attachment survive, so only the connection says the paste is stale.
        fixture.graph.suspend()
        try fixture.graph.resume(fixture.layout)
        await fixture.gate.open()
      case .retire:
        fixture.graph.suspend()
        fixture.graph.retire()
        await fixture.gate.open()
      case .transport:
        await fixture.gate.fail(ServerServiceError.disconnected)
      case .exit:
        let session = try XCTUnwrap(fixture.adapter.handles[shell]?.localServerSession)
        session.receive(Data(#"{"type":"exited","exitCode":0}"#.utf8))
        // The owner then closes the pane of an exited shell, before the upload has returned.
        let store = fixture.graph.workspaceStore.selectedTabStore
        guard case .closed = store.closePaneContent(shell, in: store.selectedTabID) else {
          return XCTFail("Could not close the exited pane")
        }
        fixture.graph.terminalRuntimeRegistry.detachFromLayout(shell)
        await fixture.gate.open()
      }

      try await wait("paste ended: \(loss)") {
        !fixture.graph.terminalRuntimeRegistry.isImagePasteLoading(for: shell)
      }
      XCTAssertEqual(
        fixture.failures.messages, [loss == .exit ? terminalEnded : connectionLost], "\(loss)")
      XCTAssertEqual(fixture.input(shell), "", "\(loss)")
    }
  }

  func testClosingAForwardedPaneOrQuittingDropsItsPasteSilently() async throws {
    for quitting in [false, true] {
      let fixture = try await pasteFixture()
      defer { fixture.tearDown() }
      let shell = try await fixture.shell()
      let store = fixture.graph.workspaceStore.selectedTabStore
      XCTAssertTrue(fixture.paste(shell))
      XCTAssertTrue(fixture.paste(shell))
      try await wait("upload held") { await fixture.gate.count == 1 }

      if quitting {
        await fixture.graph.finishSavingForAppTermination()
        fixture.graph.retire()
      } else {
        guard case .closed = store.closePaneContent(shell, in: store.selectedTabID) else {
          return XCTFail("Could not close the shell pane")
        }
        fixture.graph.terminalRuntimeRegistry.detachFromLayout(shell)
      }
      await fixture.gate.open()

      try await wait("paste ended") {
        !fixture.graph.terminalRuntimeRegistry.isImagePasteLoading(for: shell)
      }
      try await wait("upload discarded") { await fixture.owner.aborted }
      XCTAssertEqual(fixture.failures.messages, [], "quitting: \(quitting)")
      XCTAssertEqual(fixture.input(shell), "")
    }
  }

  func testHiddenForwardedSSHViewerStaysUntilItsPasteEnds() async throws {
    backUpGeneralPasteboard()
    let fixture = try await pasteFixture()
    defer { fixture.tearDown() }
    let pane = try await fixture.sshPane(in: self)
    let registry = fixture.graph.terminalRuntimeRegistry

    XCTAssertTrue(fixture.paste(pane))
    XCTAssertTrue(fixture.paste(pane))
    try await wait("first paste held") { await fixture.gate.count == 1 }
    let session = try XCTUnwrap(fixture.adapter.handles[pane]?.localServerSession)
    let terminalID = session.terminalID
    fixture.switchAway(pane)
    // Someone types at the owner's own window, which then sets the size.
    session.receive(Data(#"{"type":"status","sizeOwner":false,"cols":80,"rows":24}"#.utf8))
    XCTAssertTrue(registry.hasLiveEntry(pane))
    XCTAssertFalse(fixture.paste(pane), "A new paste needs the displayed server")
    await fixture.gate.open()
    try await wait("second paste held") { await fixture.gate.count == 1 }
    await fixture.gate.open()

    try await wait("viewer released") { !registry.hasLiveEntry(pane) }
    let path = "/tmp/ibudo-paste-11111111-2222-3333-4444-555555555555-0123456789/image.png"
    try await wait("both paths typed") { fixture.socket.input(for: terminalID) == path + path }
    XCTAssertEqual(fixture.socket.input(for: terminalID), path + path)
    XCTAssertEqual(fixture.socket.sizeClaims, 0, "A hidden paste must not resize the owner's window")
    XCTAssertEqual(fixture.failures.messages, [])
  }

  func testSuspendReleasesAHiddenSSHViewerAndReportsItsPaste() async throws {
    let fixture = try await pasteFixture()
    defer { fixture.tearDown() }
    let pane = try await fixture.sshPane(in: self)
    let registry = fixture.graph.terminalRuntimeRegistry
    XCTAssertTrue(fixture.paste(pane))
    XCTAssertTrue(fixture.paste(pane))
    try await wait("paste held") { await fixture.gate.count == 1 }
    fixture.graph.isDisplayed = false
    XCTAssertTrue(registry.hasLiveEntry(pane))

    fixture.graph.suspend()

    XCTAssertFalse(registry.hasLiveEntry(pane))
    await fixture.gate.open()
    try await wait("paste ended") { !registry.isImagePasteLoading(for: pane) }
    XCTAssertEqual(fixture.failures.messages, [connectionLost])
  }

  func testSuspendKeepsAShownSSHViewerAndEndsItsPasteOnce() async throws {
    let fixture = try await pasteFixture()
    defer { fixture.tearDown() }
    let pane = try await fixture.sshPane(in: self)
    let registry = fixture.graph.terminalRuntimeRegistry
    let terminalID = try XCTUnwrap(fixture.adapter.handles[pane]?.localServerSession).terminalID
    XCTAssertTrue(fixture.paste(pane))
    XCTAssertTrue(fixture.paste(pane))
    try await wait("paste held") { await fixture.gate.count == 1 }

    fixture.graph.suspend()
    XCTAssertTrue(registry.hasLiveEntry(pane))
    try fixture.graph.resume(fixture.layout)
    await fixture.gate.open()

    try await wait("paste ended") { !registry.isImagePasteLoading(for: pane) }
    XCTAssertEqual(fixture.failures.messages, [connectionLost])
    XCTAssertEqual(fixture.socket.input(for: terminalID), "")
    fixture.graph.suspend()
    fixture.graph.isDisplayed = false
    XCTAssertTrue(registry.hasLiveEntry(pane), "An offline Mac cannot send the screen again")
    try fixture.graph.resume(fixture.layout)
    XCTAssertFalse(registry.hasLiveEntry(pane), "A hidden graph releases its viewers")
  }

  func testDroppedSSHConnectionIsReportedOnceWhileHidden() async throws {
    let fixture = try await pasteFixture()
    defer { fixture.tearDown() }
    let pane = try await fixture.sshPane(in: self)
    let registry = fixture.graph.terminalRuntimeRegistry
    XCTAssertTrue(fixture.paste(pane))
    XCTAssertTrue(fixture.paste(pane))
    try await wait("paste held") { await fixture.gate.count == 1 }
    fixture.switchAway(pane)

    await fixture.owner.owner.publishSSH(state: "failed", milestones: [])

    try await wait("the drop is reported") { !fixture.failures.messages.isEmpty }
    XCTAssertEqual(fixture.failures.messages, [connectionLost])
    await fixture.gate.open()
    try await wait("viewer released") { !registry.hasLiveEntry(pane) }
    XCTAssertEqual(fixture.failures.messages, [connectionLost])
  }

  private func pasteFixture() async throws -> PasteFixture {
    let gate = PasteGate()
    let owner = PasteOwner(
      owner: OwnerPaneService(rows: try SessionRestoreFixture.validTwoTabRows(), readyHelper: true),
      gate: gate)
    let socket = try TerminalAttachFixture(owner: owner.identity, capturesInput: true)
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .forwarded(
        .init(
          socketPath: socket.path, pinnedServerID: owner.identity.serverID,
          expectedEpoch: owner.identity.epoch)),
      makeServerStatusView: { _, _, _ in NSView() })
    let client = ServerServiceClient(transport: owner)
    let handshake = try await client.handshake()
    let loaded = try await ServerSessionService.loadForwarded(
      client: client, handshake: handshake, expectedEpoch: owner.identity.epoch)
    let graph = try makeGraph((handshake, loaded.service, loaded.layout), adapter: adapter)
    let failures = PasteFailures()
    ForwardedWorkspaceGraph.pasteFailureForTesting = { failures.messages.append($0) }
    graph.isDisplayed = true
    return PasteFixture(
      graph: graph, layout: loaded.layout.value, adapter: adapter, socket: socket, owner: owner,
      gate: gate, failures: failures)
  }
}

@MainActor
private final class PasteFailures {
  var messages: [String] = []
}

/// A displayed forwarded graph whose terminals capture what is typed into them.
@MainActor
private final class PasteFixture {
  let graph: ForwardedWorkspaceGraph
  let layout: ServerSessionService.ReadResult
  let adapter: GhosttyTerminalRuntimeAdapter
  let socket: TerminalAttachFixture
  let owner: PasteOwner
  let gate: PasteGate
  let failures: PasteFailures
  private let board = NSPasteboard.withUniqueName()
  private var windows: [NSWindow] = []

  init(
    graph: ForwardedWorkspaceGraph, layout: ServerSessionService.ReadResult,
    adapter: GhosttyTerminalRuntimeAdapter,
    socket: TerminalAttachFixture, owner: PasteOwner, gate: PasteGate, failures: PasteFailures
  ) {
    self.graph = graph
    self.layout = layout
    self.adapter = adapter
    self.socket = socket
    self.owner = owner
    self.gate = gate
    self.failures = failures
    board.setData(Data([137, 80, 78, 71]), forType: .png)
  }

  func tearDown() {
    ForwardedWorkspaceGraph.pasteFailureForTesting = nil
    graph.retire()
    for window in windows { window.contentView = nil }
    board.releaseGlobally()
    Task { [gate] in await gate.fail(CancellationError()) }
  }

  func paste(_ pane: PaneContentID) -> Bool {
    adapter.forwardedPasteHandler?(pane, board) == true
  }

  func switchAway(_ pane: PaneContentID) {
    adapter.handles[pane]?.view.removeFromSuperview()
    graph.terminalRuntimeRegistry.setRenderingVisible(false, for: pane)
    graph.isDisplayed = false
  }

  func input(_ pane: PaneContentID) -> String {
    socket.input(for: pane.rawValue)
  }

  /// Gives the pane's view a window, which makes Ghostty create its surface.
  func show(_ pane: PaneContentID) async throws {
    for _ in 0..<200 where adapter.handles[pane] == nil {
      try await Task.sleep(for: .milliseconds(10))
    }
    let handle = try XCTUnwrap(adapter.handles[pane])
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.borderless], backing: .buffered, defer: true)
    window.contentView?.addSubview(handle.view)
    handle.view.frame = try XCTUnwrap(window.contentView?.bounds)
    windows.append(window)
    for _ in 0..<200 where handle.localServerSession?.acceptsInput != true {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(handle.localServerSession?.acceptsInput, true)
  }

  func shell() async throws -> PaneContentID {
    let pane = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first { $0.kind == .terminal }
    )
    try await show(pane.id)
    return pane.id
  }

  /// A managed SSH pane whose paste directory is held at the gate; its upload runs on the owner.
  func sshPane(in test: ForwardedPaneOwnershipTests) async throws -> PaneContentID {
    graph.standInSSHServer(owner.owner)
    let connected = try await graph.dispatchAsync(
      .init(
        id: "ssh.connect_profile",
        payload: ["profile_id": .string(OwnerPaneService.profileID.uuidString)]))
    test.XCTAssertSuccess(connected)
    let pane = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first {
        $0.kind == .sshTerminal
      })
    try await show(pane.id)
    for _ in 0..<200
    where graph.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: pane.id)?.state != .ready {
      try await Task.sleep(for: .milliseconds(10))
    }
    let service = graph.managedSSHService
    let gate = gate
    graph.terminalRuntimeRegistry.bindManagedSSHTransferRequest {
      resource, sessionID, method, payload, beforeSubmit in
      guard method.hasPrefix("ssh.paste.") else {
        return try await service.transferRequest(
          resource: resource, sessionID: sessionID, method: method, payload: payload,
          beforeSubmit: beforeSubmit)
      }
      if method == "ssh.paste.create" { try await gate.wait() }
      let id = "11111111-2222-3333-4444-555555555555"
      return try JSONSerialization.data(
        withJSONObject: ["id": id, "directory": "/tmp/ibudo-paste-\(id)-0123456789"])
    }
    return pane.id
  }
}

/// Holds each caller until the test lets it through.
private actor PasteGate {
  private var waiting: [CheckedContinuation<Void, any Error>] = []
  var count: Int { waiting.count }

  func wait() async throws {
    try await withCheckedThrowingContinuation { waiting.append($0) }
  }

  func open() {
    let held = waiting
    waiting = []
    for caller in held { caller.resume() }
  }

  func fail(_ error: any Error) {
    let held = waiting
    waiting = []
    for caller in held { caller.resume(throwing: error) }
  }
}

/// The owner's paste and upload calls for an ordinary terminal; everything else is the pane owner's.
private actor PasteOwner: ServerServiceTransport {
  nonisolated let owner: OwnerPaneService
  nonisolated var identity: ServerIdentity { owner.identity }
  nonisolated let stageID = UUID().uuidString
  private let gate: PasteGate
  private var id = ""
  private var name = ""
  private var size = 0
  private var received = 0
  private(set) var aborted = false

  init(owner: OwnerPaneService, gate: PasteGate) {
    self.owner = owner
    self.gate = gate
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let frame = try jsonObject(request)
    guard let call = frame["service"] as? [String: Any],
      let method = call["method"] as? String,
      method == "server.info" || method.hasPrefix("files.paste.")
        || method.hasPrefix("files.upload.")
    else { return try await owner.exchange(request, timeout: timeout) }
    if method == "server.info" {
      let reply = try jsonObject(await owner.exchange(request, timeout: timeout))
      var info = try XCTUnwrap((reply["service"] as? [String: Any])?["result"] as? [String: Any])
      info["methods"] = Array(
        Set(info["methods"] as? [String] ?? []).union(HostFileUpload.pasteMethods))
      return try serviceResponse(call, owner: identity, result: info)
    }
    let fields = try XCTUnwrap(call["payload"] as? [String: Any])
    let directory = "/tmp/owner paste/" + stageID
    var result: [String: Any] = [:]
    switch method {
    case "files.paste.begin":
      result = ["id": stageID, "directory": directory, "state": "staging"]
    case "files.upload.begin":
      id = UUID().uuidString
      name = try XCTUnwrap(fields["name"] as? String)
      size = try XCTUnwrap(fields["size"] as? Int)
      received = 0
    case "files.upload.append":
      received += try XCTUnwrap(Data(base64Encoded: XCTUnwrap(fields["data"] as? String))).count
    case "files.upload.commit":
      result = ["state": "published", "path": directory + "/" + name]
    case "files.upload.release": break
    case "files.paste.finish":
      if fields["disposition"] as? String == "keep" {
        try await gate.wait()
        result = ["id": stageID, "state": "sealed"]
      } else {
        aborted = true
        result = ["id": stageID, "state": "aborted"]
      }
    default: throw ServerServiceError.unsupported
    }
    if method.hasPrefix("files.upload.") {
      let receipt: [String: Any] = [
        "id": id, "state": "staging", "size": size, "received": received,
      ]
      result.merge(receipt) { first, _ in first }
    }
    return try serviceResponse(call, owner: identity, result: result)
  }
}
