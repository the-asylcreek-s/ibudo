import AppKit
import Darwin
import Foundation
import GhosttyTerminal
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

#if GHOSTTY_HOST_CONFIGURATION
private let hasPatchedGhosttyKit = true
#else
private let hasPatchedGhosttyKit = false
#endif

let requiresPatchedGhosttyKit = ConditionTrait.enabled(
  if: hasPatchedGhosttyKit, "Requires the patched GhosttyKit host configuration export")

struct PerServerConnectionTests {
  @Test(arguments: [true, false])
  func detachedLocalTerminationChecksEpochOnTheCommandStream(sameEpoch: Bool) async throws {
    let peer = try ForwardedPeer()
    let identity = ServerIdentity(serverID: peer.installation, epoch: peer.epoch)
    let connection = ServerConnection.local(LocalServerService(socketPath: peer.socket.path))
    let attempt = Task {
      try await connection.terminateDetached("unsaved-pane", identity: identity)
    }
    try await peer.answerInfo()
    let fd = try await peer.accept()
    defer { close(fd) }
    try await peer.answerHello(fd, epoch: sameEpoch ? nil : "replacement")
    if sameEpoch {
      let command = try await readFrame(fd)
      #expect(command?.op == "terminate")
      #expect(command?.terminalID == "unsaved-pane")
      try send(["type": "missing", "terminalID": "unsaved-pane"], to: fd)
      try await attempt.value
    } else {
      await #expect(throws: ServerServiceError.staleIdentity) { try await attempt.value }
    }
    #expect(try await readFrame(fd) == nil)
  }

  @Test func aRedirectedEndpointChecksTheNewSocketForTheSameServer() async throws {
    let first = try ForwardedPeer()
    let moved = try ForwardedPeer()
    let other = try ForwardedPeer(installation: "another-mac")
    let endpoint = first.endpoint
    let copy = endpoint
    func probe(_ peer: ForwardedPeer) async throws -> ServerHandshake {
      let attempt = Task { try await copy.probe() }
      // Each new socket is asked for `server.info` again before its stream is trusted.
      try await peer.answerInfo()
      let fd = try await peer.accept()
      defer { close(fd) }
      try await peer.answerHello(fd)
      return try await attempt.value
    }
    _ = try await probe(first)
    endpoint.redirect(socketPath: moved.socket.path)
    _ = try await probe(moved)

    endpoint.redirect(socketPath: other.socket.path)
    let refused = Task { try await copy.probe() }
    try await other.answerInfo()
    await #expect(throws: ServerServiceError.staleIdentity) { try await refused.value }
  }

  @Test func probeAndAttachUseTheirOwnEndpoints() async throws {
    let first = try ForwardedPeer(installation: "first", epoch: "first-epoch")
    let second = try ForwardedPeer(installation: "second", epoch: "second-epoch")
    let probe = Task { try await first.endpoint.probe() }
    let attach = Task { try await ServerConnection.forwarded(second.endpoint).openTerminalStream() }

    try await first.answerInfo()
    let probeFD = try await first.accept()
    defer { close(probeFD) }
    try await first.answerHello(probeFD)
    let handshake = try await probe.value
    #expect(handshake.cursor.identity == ServerIdentity(serverID: "first", epoch: "first-epoch"))
    #expect(handshake.info.directOwnerGUI == false)
    #expect(try await readFrame(probeFD) == nil)

    try await second.answerInfo(inputAcknowledgements: true)
    let attachFD = try await second.accept()
    defer { close(attachFD) }
    try await second.answerHello(attachFD)
    let (stream, supportsInputAcknowledgements) = try await attach.value
    #expect(supportsInputAcknowledgements)
    stream.send(["op": "attach", "terminalID": "shared-terminal"])
    stream.stop()
    let attachment = try await readFrame(attachFD)
    #expect(attachment?.op == "attach")
    #expect(attachment?.terminalID == "shared-terminal")
    #expect(try await readFrame(attachFD) == nil)
    #expect(await first.socket.acceptConnection(timeoutMilliseconds: 100) == -1)
    #expect(await second.socket.acceptConnection(timeoutMilliseconds: 100) == -1)
  }

  @Test func laterOpensOfTheSameEpochSkipTheCapabilityRequest() async throws {
    let peer = try ForwardedPeer()
    let endpoint = peer.endpoint
    let probe = Task { try await endpoint.probe() }
    try await peer.answerInfo(inputAcknowledgements: true)
    let probeFD = try await peer.accept()
    defer { close(probeFD) }
    try await peer.answerHello(probeFD)
    let handshake = try await probe.value
    #expect(handshake.cursor.identity == ServerIdentity(serverID: "installation", epoch: "epoch"))

    // The attach verifies the stream's hello against the cached epoch and sends no `server.info`.
    let attach = Task { try await ServerConnection.forwarded(endpoint).openTerminalStream() }
    let attachFD = try await peer.accept()
    defer { close(attachFD) }
    try await peer.answerHello(attachFD)
    let (stream, supportsInputAcknowledgements) = try await attach.value
    #expect(supportsInputAcknowledgements)
    stream.stop()
    #expect(try await readFrame(attachFD) == nil)
    #expect(await peer.socket.acceptConnection(timeoutMilliseconds: 100) == -1)
  }

  @Test func replacedServerRunClearsTheCachedCapabilities() async throws {
    let peer = try ForwardedPeer()
    let endpoint = peer.endpoint
    let first = Task { try await endpoint.probe() }
    try await peer.answerInfo()
    let firstFD = try await peer.accept()
    defer { close(firstFD) }
    try await peer.answerHello(firstFD)
    _ = try await first.value

    // The stream says another run answers now. The cache cannot vouch for it.
    let replaced = Task { try await endpoint.probe() }
    let replacedFD = try await peer.accept()
    defer { close(replacedFD) }
    try await peer.answerHello(replacedFD, epoch: "replacement")
    try await peer.answerInfo()
    await #expect(throws: ServerServiceError.staleIdentity) { try await replaced.value }

    // The failure dropped the cache, so the next open asks for capabilities again.
    let next = Task { try await endpoint.probe() }
    try await peer.answerInfo()
    let nextFD = try await peer.accept()
    defer { close(nextFD) }
    try await peer.answerHello(nextFD)
    _ = try await next.value
  }

  @Test func wrongPinStopsBeforeOpeningAViewer() async throws {
    let peer = try ForwardedPeer()
    let endpoint = ServerConnection.Forwarded(socketPath: peer.socket.path, pinnedServerID: "other")
    let attempt = Task { try await ServerConnection.forwarded(endpoint).openTerminalStream() }
    try await peer.answerInfo()
    await #expect(throws: ServerServiceError.staleIdentity) { try await attempt.value }
    #expect(await peer.socket.acceptConnection(timeoutMilliseconds: 100) == -1)
  }

  @Test func graphEpochMismatchStopsBeforeOpeningAViewer() async throws {
    let peer = try ForwardedPeer(epoch: "replacement")
    let endpoint = ServerConnection.Forwarded(
      socketPath: peer.socket.path, pinnedServerID: peer.installation, expectedEpoch: "original")
    let attempt = Task {
      let (stream, _) = try await ServerConnection.forwarded(endpoint).openTerminalStream()
      stream.send(["op": "attach", "terminalID": "shared-terminal"])
      stream.stop()
    }
    try await peer.answerInfo()
    let fd = await peer.socket.acceptConnection(timeoutMilliseconds: 100)
    if fd >= 0 {
      defer { close(fd) }
      try await peer.answerHello(fd)
      #expect(try await readFrame(fd) == nil)
    }
    await #expect(throws: ServerServiceError.staleIdentity) { try await attempt.value }
    #expect(fd == -1)
  }

  @Test(arguments: [true, false])
  func rejectsChangedEpochOrProtocol(changeEpoch: Bool) async throws {
    let peer = try ForwardedPeer()
    let attempt = Task { try await ServerConnection.forwarded(peer.endpoint).openTerminalStream() }
    try await peer.answerInfo()
    let fd = try await peer.accept()
    defer { close(fd) }
    try await peer.answerHello(
      fd, epoch: changeEpoch ? "replacement" : nil, version: changeEpoch ? 3 : 4)
    let error: ServerServiceError = changeEpoch ? .staleIdentity : .versionMismatch(.viewerLower)
    await #expect(throws: error) { try await attempt.value }
    #expect(try await readFrame(fd) == nil)
  }

  /// Each row is the remote's advertised (minimum, current) and whether our range [3, 3] accepts it.
  @Test(arguments: [
    (nil, 3, nil), (0, 3, nil), (3, 3, nil), (3, 4, nil), (1, 3, nil),
    (nil, 4, ServerWireVersionMismatch.viewerLower),
    (4, 5, .viewerLower), (nil, 2, .remoteLower), (1, 2, .remoteLower),
  ] as [(Int?, Int, ServerWireVersionMismatch?)])
  func terminalProtocolRangeDecidesCompatibility(
    minimum: Int?, current: Int, mismatch: ServerWireVersionMismatch?
  ) async throws {
    let peer = try ForwardedPeer()
    let attempt = Task { try await ServerConnection.forwarded(peer.endpoint).openTerminalStream() }
    try await peer.answerInfo()
    let fd = try await peer.accept()
    defer { close(fd) }
    try await peer.answerHello(fd, version: current, minimum: minimum)
    if let mismatch {
      await #expect(throws: ServerServiceError.versionMismatch(mismatch)) { try await attempt.value }
      #expect(try await readFrame(fd) == nil)
    } else {
      let (stream, _) = try await attempt.value
      stream.stop()
    }
  }

  @Test(arguments: [4, -1])
  func malformedTerminalProtocolRangeIsRefused(minimum: Int) async throws {
    let peer = try ForwardedPeer()
    let attempt = Task { try await ServerConnection.forwarded(peer.endpoint).openTerminalStream() }
    try await peer.answerInfo()
    let fd = try await peer.accept()
    defer { close(fd) }
    try await peer.answerHello(fd, version: 3, minimum: minimum)
    await #expect(throws: ServerServiceError.invalidResponse) { try await attempt.value }
    #expect(try await readFrame(fd) == nil)
  }

  @Test(arguments: [true, false], [true, false])
  func versionMismatchClosesStreamsBeforeAttachOrLayoutRead(
    terminalMismatch: Bool, viewerLower: Bool
  ) async throws {
    let peer = try ForwardedPeer()
    let mismatch: ServerWireVersionMismatch = viewerLower ? .viewerLower : .remoteLower
    let terminalVersion = terminalMismatch ? (viewerLower ? 4 : 2) : 3
    // In the terminal cases, make the host mismatch point in the opposite direction.
    let hostVersion = terminalMismatch == viewerLower ? 0 : 2
    for checkLayout in [false, true] {
      let attempt = Task {
        if checkLayout {
          _ = try await peer.endpoint.loadSession(expectedEpoch: peer.epoch)
        } else {
          let (stream, _) = try await ServerConnection.forwarded(peer.endpoint).openTerminalStream()
          stream.send(["op": "attach", "terminalID": "terminal"])
          stream.stop()
        }
      }
      try await peer.answerInfo(version: hostVersion)
      let fd = try await peer.accept()
      defer { close(fd) }
      try await peer.answerHello(fd, version: terminalVersion)
      await #expect(throws: ServerServiceError.versionMismatch(mismatch)) { try await attempt.value }
      #expect(try await readFrame(fd) == nil)
      #expect(await peer.socket.acceptConnection(timeoutMilliseconds: 100) == -1)
    }
  }

  @Test(arguments: [true, false])
  func closesPendingStreamOnCancellationOrTimeout(cancel: Bool) async throws {
    let peer = try ForwardedPeer()
    let attempt = Task { try await ServerConnection.forwarded(peer.endpoint).openTerminalStream() }
    try await peer.answerInfo()
    let fd = try await peer.accept()
    defer { close(fd) }
    #expect(try await readFrame(fd)?.op == "hello")
    if cancel {
      attempt.cancel()
      await #expect(throws: CancellationError.self) { try await attempt.value }
    } else {
      await #expect(throws: ServerServiceError.timeout) { try await attempt.value }
    }
    #expect(try await readFrame(fd) == nil)
  }

  @MainActor
  @Test(requiresPatchedGhosttyKit, .timeLimit(.minutes(1)), arguments: [true, false])
  func silentForwardedPeerGoesOfflineWithoutContactingLocal(afterSnapshot: Bool) async throws {
    let peer = try ForwardedPeer()
    let local = try PrivateSocketPeer()
    let paneID = PaneContentID("shared-terminal")
    let localSession = LocalServerTerminalSession(
      serverConnection: .local(LocalServerService(socketPath: local.path)),
      terminalID: paneID.rawValue,
      cwd: nil, environment: [:])
    let localFD = await local.acceptConnection()
    try #require(localFD >= 0)
    defer { close(localFD) }
    #expect(try await readFrame(localFD)?.op == "list")
    try send(
      ["type": "list", "terminals": [["terminalID": paneID.rawValue, "pid": 41]]], to: localFD)
    #expect(try await readFrame(localFD) == nil)

    var reconnectAction: (() -> Void)?
    var reconnectRequests: [PaneContentID] = []
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .forwarded(peer.endpoint),
      makeServerStatusView: { _, title, action in
        if title == "Reconnect" { reconnectAction = action }
        return NSView()
      })
    adapter.forwardedReconnectHandler = { reconnectRequests.append($0) }
    var offlineScreens: Set<PaneContentID> = []
    adapter.offlineScreensHandler = { offlineScreens = $0 }
    // A marked remote path does not have to exist in the viewer's filesystem.
    let remoteCWD = afterSnapshot ? "/fixture/remote-only" : nil
    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab", paneContentID: paneID, paneIndex: 0,
        requestedCWD: "/", environment: ["IBUDO_SOCKET_PATH": "/viewer.sock"],
        remoteCWD: remoteCWD))
    let session = try #require(adapter.handles[paneID]?.localServerSession)
    session.forwardedReplyTimeout = .milliseconds(500)
    session.retryDelayUnit = .milliseconds(50)
    defer {
      session.retire()
      localSession.retire()
    }
    try await peer.finishDetachedList()

    attachSurface(adapter, paneID: paneID, session: session)
    let fd = try await peer.accept(timeoutSeconds: 25)
    defer { close(fd) }
    try await peer.answerHello(fd)
    let attach = try #require(try await readFrame(fd))
    #expect(attach.op == "attach")
    #expect(attach.terminalID == paneID.rawValue)
    #expect(attach.hostDefaults == true)
    #expect(attach.catchUp == true)
    #expect(attach.cwd == remoteCWD)
    #expect(attach.environment == nil)
    #expect(attach.command == nil)
    #expect(!session.acceptsInput)

    if afterSnapshot {
      try send(["type": "snapshot", "data": "", "pid": 42], to: fd)
      #expect(try await readFrame(fd)?.op == "status")
      #expect(session.acceptsInput)
      // The peer still emits output while ignoring the outstanding status poll.
      try send(["type": "output", "data": "eA=="], to: fd)
    }
    #expect(try await readFrame(fd) == nil)
    #expect(adapter.forwardedTerminalStatus(for: paneID) == .offline)
    #expect(!session.acceptsInput)
    // Only a terminal without a screen needs a notice in its place.
    #expect(offlineScreens == (afterSnapshot ? [paneID] : []))
    #expect((reconnectAction == nil) == afterSnapshot)
    reconnectAction?()
    #expect(reconnectRequests == (afterSnapshot ? [] : [paneID]))
    #expect(await local.acceptConnection(timeoutMilliseconds: 100) == -1)

    // The background retry attaches the same terminal on a new stream.
    let retryFD = try await peer.accept(timeoutSeconds: 25)
    defer { close(retryFD) }
    try await peer.answerHello(retryFD)
    #expect(try await readFrame(retryFD)?.terminalID == paneID.rawValue)
    #expect(!session.acceptsInput)
    try send(["type": "snapshot", "data": "", "pid": 42], to: retryFD)
    #expect(try await readFrame(retryFD)?.op == "status")
    #expect(session.acceptsInput)
    #expect(adapter.forwardedTerminalStatus(for: paneID) == nil)
    #expect(offlineScreens.isEmpty)
  }

  @MainActor
  @Test(requiresPatchedGhosttyKit, .timeLimit(.minutes(1)), arguments: [true, false])
  func sharedTerminalOnlyResizesWhenItOwnsTheGrid(legacy: Bool) async throws {
    let peer = try ForwardedPeer()
    let controller = TerminalController()
    let session = LocalServerTerminalSession(
      serverConnection: .forwarded(peer.endpoint), terminalID: "shared",
      cwd: nil, environment: [:])
    session.controller = controller
    defer {
      session.retire()
      withExtendedLifetime(controller) {}
    }
    try await peer.finishDetachedList()
    let initial = TerminalGridMetrics(
      columns: 80, rows: 24, widthPixels: 800, heightPixels: 480,
      cellWidthPixels: 10, cellHeightPixels: 20)
    session.attachSurface()
    session.resizeRequested(initial)
    session.acknowledge(columns: 80, rows: 24)
    let fd = try await peer.accept()
    defer { close(fd) }
    try await peer.answerHello(fd)
    try #require(try await readFrame(fd)?.op == "attach")
    let ownerField = legacy ? "" : #","sizeOwner":false"#
    session.receive(Data(("{\"type\":\"snapshot\",\"data\":\"\",\"cols\":80,\"rows\":24" + ownerField + "}").utf8))
    let pane = TerminalGridMetrics(
      columns: 60, rows: 20, widthPixels: 600, heightPixels: 400,
      cellWidthPixels: 10, cellHeightPixels: 20)
    session.resizeRequested(pane)
    session.acknowledge(columns: 60, rows: 20)
    session.memory.sendInput(Data("emulator".utf8))
    var frames = try await readUntilTerminalInput(fd)
    #expect(frames.map(\.op) == (legacy ? ["resize", "input"] : ["input"]))
    #expect(frames.first?.claim == nil)
    if !legacy {
      let promotion = Data(#"{"type":"status","sizeOwner":true,"cols":80,"rows":24}"#.utf8)
      session.receive(promotion)
      session.receive(promotion)
      session.memory.sendInput(Data("next".utf8))
      frames = try await readUntilTerminalInput(fd)
      #expect(frames.map(\.op) == ["resize", "input"])
      #expect(frames.first?.cols == 60)
      #expect(frames.first?.rows == 20)

      #expect(frames.first?.claim == nil)

      session.receive(Data(#"{"type":"status","sizeOwner":false,"cols":80,"rows":24}"#.utf8))
      session.claimSizeForUserInput()
      session.memory.sendInput(Data("user".utf8))
      frames = try await readUntilTerminalInput(fd)
      #expect(frames.map(\.op) == ["resize", "input"])
      #expect(frames.first?.claim == true)
      #expect(frames.first?.cols == 60)
      #expect(frames.first?.rows == 20)

      let dragged = TerminalGridMetrics(
        columns: 55, rows: 18, widthPixels: 550, heightPixels: 360,
        cellWidthPixels: 10, cellHeightPixels: 20)
      session.resizeRequested(dragged, claimOwnership: true)
      session.memory.sendInput(Data("after drag".utf8))
      frames = try await readUntilTerminalInput(fd)
      #expect(frames.map(\.op) == ["resize", "input"])
      #expect(frames.first?.claim == true)
      #expect(frames.first?.cols == 55)
      #expect(frames.first?.rows == 18)

      session.acknowledge(columns: 55, rows: 18)
      let owner = Data(#"{"type":"status","sizeOwner":true,"cols":55,"rows":18}"#.utf8)
      session.receive(owner)
      var repair: Frame?
      for _ in 0..<4 {
        let frame = try #require(try await readFrame(fd))
        if frame.resizeSnapshotID != nil {
          repair = frame
          break
        }
        if frame.op == "status" { session.receive(owner) }
      }
      #expect(repair?.op == "status")
      #expect(repair?.cols == 55)
      #expect(repair?.rows == 18)
    }
  }

  @MainActor
  @Test(requiresPatchedGhosttyKit, arguments: [true, false])
  func ownerRepairsOnlyTheLatestAcknowledgedGrid(local: Bool) async throws {
    let peer = try ForwardedPeer()
    let controller = TerminalController(
      configSource: .generated("scrollback-limit = 123456\nscrollback-limit-lines = 2000"),
      theme: TerminalTheme())
    let connection: ServerConnection = local
      ? .local(LocalServerService(socketPath: peer.socket.path, start: { ("fixture", false) }))
      : .forwarded(peer.endpoint)
    let session = LocalServerTerminalSession(
      serverConnection: connection, terminalID: "shared",
      cwd: nil, environment: [:])
    session.controller = controller
    defer {
      session.retire()
      withExtendedLifetime(controller) {}
    }
    if local {
      let listFD = try await peer.accept()
      defer { close(listFD) }
      try #require(try await readFrame(listFD)?.op == "list")
      try send(["type": "list"], to: listFD)
      #expect(try await readFrame(listFD) == nil)
    } else {
      try await peer.finishDetachedList()
    }
    func resize(_ columns: UInt16) {
      session.resizeRequested(
        TerminalGridMetrics(
          columns: columns, rows: 24, widthPixels: 0, heightPixels: 0,
          cellWidthPixels: 10, cellHeightPixels: 20))
      session.acknowledge(columns: Int(columns), rows: 24)
    }
    session.attachSurface()
    resize(80)
    let fd = try await peer.accept()
    defer { close(fd) }
    if !local { try await peer.answerHello(fd) }
    let attach = try #require(try await readFrame(fd))
    #expect(attach.op == "attach")
    #expect(attach.scrollbackLimit == (local ? 123_456 : nil))
    #expect(attach.scrollbackLimitLines == (local ? 2_000 : nil))
    session.receive(Data(#"{"type":"snapshot","sizeOwner":true,"cols":80,"rows":24,"data":""}"#.utf8))

    resize(60)
    resize(50)

    var resizedColumns: [Int] = []
    var resizeID: String?
    for _ in 0..<10 {
      let frame = try #require(try await readFrame(fd))
      if frame.op == "resize", let cols = frame.cols { resizedColumns.append(cols) }
      if let id = frame.resizeSnapshotID {
        #expect(frame.op == "status")
        #expect(frame.cols == 50 && frame.rows == 24)
        resizeID = id
        break
      }
      if frame.op == "status" {
        session.receive(Data(#"{"type":"status","sizeOwner":true,"cols":50,"rows":24}"#.utf8))
      }
    }
    #expect(resizedColumns == [60, 50])
    let id = try #require(resizeID)
    var directories: [String] = []
    session.onForwardedWorkingDirectory = { directories.append($0) }
    func deliverSnapshot(_ id: String, columns: Int, directory: String) throws {
      let payload = Data("\u{1b}]7;file://host/\(directory)\u{07}".utf8).base64EncodedString()
      session.receive(try JSONSerialization.data(withJSONObject: [
        "type": "snapshot", "sizeOwner": true, "cols": columns, "rows": 24,
        "resizeSnapshotID": id, "data": payload,
      ]))
    }
    try deliverSnapshot("stale", columns: 50, directory: "stale")
    try deliverSnapshot(id, columns: 60, directory: "old-grid")
    try deliverSnapshot(id, columns: 50, directory: "current")
    try deliverSnapshot(id, columns: 50, directory: "duplicate")
    #expect(directories == ["file://host/current"])
  }

  /// The server pushes status when something changes. An attached session sends no status request
  /// while the stream is healthy: the old poll asked every 250 ms, from every pane.
  @MainActor
  @Test(requiresPatchedGhosttyKit, .timeLimit(.minutes(1)), arguments: [true, false])
  func busyFlipsArriveAsPushedFramesWithoutPolling(local: Bool) async throws {
    let peer = try ForwardedPeer()
    let controller = TerminalController()
    let connection: ServerConnection =
      local
      ? .local(LocalServerService(socketPath: peer.socket.path, start: { ("fixture", false) }))
      : .forwarded(peer.endpoint)
    let session = LocalServerTerminalSession(
      serverConnection: connection, terminalID: "shared", cwd: nil, environment: [:])
    session.controller = controller
    defer {
      session.retire()
      withExtendedLifetime(controller) {}
    }
    if local {
      let listFD = try await peer.accept()
      defer { close(listFD) }
      try #require(try await readFrame(listFD)?.op == "list")
      try send(["type": "list"], to: listFD)
      #expect(try await readFrame(listFD) == nil)
    } else {
      try await peer.finishDetachedList()
    }
    session.attachSurface()
    session.resizeRequested(
      TerminalGridMetrics(
        columns: 80, rows: 24, widthPixels: 0, heightPixels: 0, cellWidthPixels: 0,
        cellHeightPixels: 0))
    session.acknowledge(columns: 80, rows: 24)
    let fd = try await peer.accept()
    defer { close(fd) }
    if !local { try await peer.answerHello(fd) }
    #expect(try await readFrame(fd)?.op == "attach")

    func waitUntil(_ condition: @MainActor () -> Bool) async throws {
      for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
      #expect(condition())
    }
    let status: [String: Any] = ["sizeOwner": true, "cols": 80, "rows": 24, "pid": 42]
    try send(status.merging(["type": "snapshot", "data": "", "busy": false]) { $1 }, to: fd)
    try await waitUntil { session.acceptsInput && !session.busy }
    // Longer than two ticks of the old poll.
    #expect(await !hasIncomingFrame(fd, within: 600))

    try send(status.merging(["type": "status", "busy": true]) { $1 }, to: fd)
    try await waitUntil { session.busy }
    // Output carries busy too, and the session follows it.
    try send(["type": "output", "data": "eA==", "busy": false, "pid": 42], to: fd)
    try await waitUntil { !session.busy }
    try send(["type": "output", "data": "eA==", "busy": true, "pid": 42], to: fd)
    try await waitUntil { session.busy }
    #expect(await !hasIncomingFrame(fd, within: 50))
  }

  @MainActor
  @Test func serverWithoutHostDefaultsRefusesAttach() async throws {
    let peer = try ForwardedPeer()
    let paneID = PaneContentID("terminal")
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .forwarded(peer.endpoint), makeServerStatusView: { _, _, _ in NSView() })
    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab", paneContentID: paneID, paneIndex: 0, requestedCWD: "/"))
    let session = try #require(adapter.handles[paneID]?.localServerSession)
    defer { session.retire() }
    // Both streams read the same capability answer, so the server lacks host defaults from the start.
    try await peer.answerInfo(hostDefaults: nil)
    let listFD = try await peer.accept()
    defer { close(listFD) }
    try await peer.answerHello(listFD)
    #expect(try await readFrame(listFD)?.op == "list")
    try send(["type": "list"], to: listFD)
    #expect(try await readFrame(listFD) == nil)

    attachSurface(adapter, paneID: paneID, session: session)
    let fd = try await peer.accept()
    defer { close(fd) }
    try await peer.answerHello(fd)
    #expect(try await readFrame(fd) == nil)
    // The viewer stream is closed without attach, and the app gets a distinct update status.
    for _ in 0..<100 where adapter.forwardedTerminalStatus(for: paneID) == nil {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(adapter.forwardedTerminalStatus(for: paneID) == .updateRequired)
    #expect(!session.acceptsInput)
  }

  @MainActor
  @Test(requiresPatchedGhosttyKit)
  func lostForwardedShellAutomaticallyRestartsWithSavedDirectory() async throws {
    let peer = try ForwardedPeer()
    let paneID = PaneContentID("terminal")
    var startNewShell: (() -> Void)?
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .forwarded(peer.endpoint),
      makeServerStatusView: { _, title, action in
        if title == "Start New Shell" { startNewShell = action }
        return NSView()
      })
    let originalDirectory = "/original"
    let currentDirectory = "/moved"
    adapter.forwardedShellCWDProvider = { id in id == paneID ? currentDirectory : nil }
    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab", paneContentID: paneID, paneIndex: 0,
        requestedCWD: originalDirectory, remoteCWD: originalDirectory))
    let session = try #require(adapter.handles[paneID]?.localServerSession)
    defer { session.retire() }
    try await peer.finishDetachedList()

    attachSurface(adapter, paneID: paneID, session: session)
    let fd = try await peer.accept()
    defer { close(fd) }
    try await peer.answerHello(fd)
    #expect(try await readFrame(fd)?.cwd == originalDirectory)
    try send(["type": "lost"], to: fd)
    #expect(try await readFrame(fd) == nil)

    #expect(startNewShell == nil)
    let replacementFD = try await peer.accept()
    defer { close(replacementFD) }
    try await peer.answerHello(replacementFD)
    let replacement = try #require(try await readFrame(replacementFD))
    #expect(replacement.cwd == currentDirectory)
    #expect(replacement.recreate == true)
    #expect(replacement.hostDefaults == true)
    try send(["type": "snapshot", "data": "", "pid": 42], to: replacementFD)
    // The server pushes status itself, so nothing answers the snapshot; wait for the viewer to take it.
    for _ in 0..<500 where !session.acceptsInput { try await Task.sleep(for: .milliseconds(5)) }
    #expect(session.acceptsInput)
  }

  @MainActor
  @Test(requiresPatchedGhosttyKit)
  func failedForwardedLaunchCanBeRetried() async throws {
    let peer = try ForwardedPeer()
    let paneID = PaneContentID("terminal")
    var retry: (() -> Void)?
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .forwarded(peer.endpoint),
      makeServerStatusView: { _, title, action in
        if title == "Retry" { retry = action }
        return NSView()
      })
    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab", paneContentID: paneID, paneIndex: 0, requestedCWD: "/"))
    let session = try #require(adapter.handles[paneID]?.localServerSession)
    defer { session.retire() }
    try await peer.finishDetachedList()

    attachSurface(adapter, paneID: paneID, session: session)
    let fd = try await peer.accept()
    defer { close(fd) }
    try await peer.answerHello(fd)
    #expect(try await readFrame(fd)?.op == "attach")
    try send(["type": "error", "message": "command not found"], to: fd)
    #expect(try await readFrame(fd) == nil)
    #expect(adapter.forwardedTerminalStatus(for: paneID) == .launchFailed("command not found"))

    let retryAction = try #require(retry)
    retryAction()
    let retryFD = try await peer.accept()
    defer { close(retryFD) }
    try await peer.answerHello(retryFD)
    #expect(try await readFrame(retryFD)?.op == "attach")
  }

  @MainActor
  private func attachSurface(
    _ adapter: GhosttyTerminalRuntimeAdapter, paneID: PaneContentID,
    session: LocalServerTerminalSession
  ) {
    adapter.terminalDidAttachSurface(paneID)
    session.resizeRequested(
      TerminalGridMetrics(
        columns: 80, rows: 24, widthPixels: 0, heightPixels: 0,
        cellWidthPixels: 0, cellHeightPixels: 0))
    session.acknowledge(columns: 80, rows: 24)
  }

  @MainActor
  @Test(arguments: [true, false])
  func detachedListAndCloseVerifyTheirStreams(matches: Bool) async throws {
    let peer = try ForwardedPeer()
    let session = LocalServerTerminalSession(
      serverConnection: .forwarded(peer.endpoint), terminalID: "terminal", cwd: nil, environment: [:])
    let epoch = matches ? nil : "replacement"
    try await peer.answerInfo()
    let listFD = try await peer.accept()
    defer { close(listFD) }
    try await peer.answerHello(listFD, epoch: epoch)
    #expect(try await readFrame(listFD)?.op == (matches ? "list" : nil))
    if matches { try send(["type": "list"], to: listFD) }

    session.terminate()
    session.retire()
    // A matching run keeps its cached capabilities. A replaced one drops them.
    if !matches { try await peer.answerInfo() }
    let closeFD = try await peer.accept()
    defer { close(closeFD) }
    try await peer.answerHello(closeFD, epoch: epoch)
    let termination = try await readFrame(closeFD)
    #expect(termination?.op == (matches ? "terminate" : nil))
    #expect(termination?.terminalID == (matches ? "terminal" : nil))
    if matches { #expect(try await readFrame(closeFD) == nil) }
  }

  @MainActor
  @Test func detachedListGivesUpOnASilentPeer() async throws {
    let peer = try ForwardedPeer()
    let session = LocalServerTerminalSession(
      serverConnection: .forwarded(peer.endpoint), terminalID: "terminal", cwd: nil, environment: [:],
      detachedListTimeout: 0.15)
    try await peer.answerInfo()
    let listFD = try await peer.accept()
    defer { close(listFD) }
    try await peer.answerHello(listFD)
    #expect(try await readFrame(listFD)?.op == "list")
    // No reply: the client closes the stream itself.
    #expect(try await readFrame(listFD) == nil)
    withExtendedLifetime(session) {}
  }

  /// Restore prepares every pane at once. They share one `list` and one stream.
  @MainActor
  @Test(arguments: [true, false])
  func oneListServesEveryRestoredSession(local: Bool) async throws {
    let peer = try ForwardedPeer()
    let sessions = makeSessions(count: 5, local: local, peer: peer)
    defer { sessions.forEach { $0.retire() } }
    try await serveOneList(peer, local: local, entries: listEntries)
    #expect(await waitUntil { !sessions[1].busy && !sessions[3].busy && !sessions[4].busy })
    #expect(sessions.map(\.busy) == [true, false, true, false, false])
    #expect(sessions.map(\.hasStarted) == [true, true, true, false, false])
    // Every session already asked in the same turn, so another stream would be waiting by now.
    #expect(await peer.socket.acceptConnection(timeoutMilliseconds: 50) < 0)
  }

  @MainActor
  @Test(arguments: [true, false])
  func retiredSessionLeavesTheSharedListToTheOthers(local: Bool) async throws {
    let peer = try ForwardedPeer()
    let sessions = makeSessions(count: 3, local: local, peer: peer)
    defer { sessions.forEach { $0.retire() } }
    sessions[1].retire()
    try await serveOneList(peer, local: local, entries: listEntries)
    // The retired session's entry is running and idle, but it never takes the reply.
    #expect(await waitUntil { sessions[0].hasStarted && sessions[2].hasStarted })
    #expect(sessions.map(\.hasStarted) == [true, false, true])
    #expect(sessions[1].busy)
  }

  private var listEntries: [[String: Any]] {
    [
      ["terminalID": "terminal-0", "pid": 10, "busy": true],
      ["terminalID": "terminal-1", "pid": 11, "busy": false],
      ["terminalID": "terminal-2", "pid": 12],
      ["terminalID": "terminal-3", "pid": 13, "exited": true],
    ]
  }

  @MainActor
  private func makeSessions(count: Int, local: Bool, peer: ForwardedPeer)
    -> [LocalServerTerminalSession]
  {
    let connection: ServerConnection =
      local
      ? .local(LocalServerService(socketPath: peer.socket.path, start: { ("fixture", false) }))
      : .forwarded(peer.endpoint)
    return (0..<count).map {
      LocalServerTerminalSession(
        serverConnection: connection, terminalID: "terminal-\($0)", cwd: nil, environment: [:])
    }
  }

  /// Accepts one stream, expects exactly one `list` on it, and answers it.
  private func serveOneList(_ peer: ForwardedPeer, local: Bool, entries: [[String: Any]])
    async throws
  {
    if !local { try await peer.answerInfo() }
    let fd = try await peer.accept()
    defer { close(fd) }
    if !local { try await peer.answerHello(fd) }
    #expect(try await readFrame(fd)?.op == "list")
    try send(["type": "list", "terminals": entries], to: fd)
    #expect(try await readFrame(fd) == nil)
  }
}

struct ForwardedPeer {
  let socket: PrivateSocketPeer
  let installation: String
  let epoch: String
  var endpoint: ServerConnection.Forwarded {
    ServerConnection.Forwarded(socketPath: socket.path, pinnedServerID: installation)
  }

  init(installation: String = "installation", epoch: String = "epoch") throws {
    socket = try PrivateSocketPeer()
    self.installation = installation
    self.epoch = epoch
  }

  func accept(timeoutSeconds: Int = 5) async throws -> Int32 {
    let fd = await socket.acceptConnection()
    try #require(fd >= 0)
    var timeout = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    var enabled: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
    return fd
  }

  func finishDetachedList() async throws {
    try await answerInfo()
    let fd = try await accept()
    defer { close(fd) }
    try await answerHello(fd)
    #expect(try await readFrame(fd)?.op == "list")
    try send(["type": "list"], to: fd)
    #expect(try await readFrame(fd) == nil)
  }

  func answerInfo(
    hostDefaults: Bool? = true, version: Int = 1, inputAcknowledgements: Bool? = nil
  ) async throws {
    let fd = try await accept()
    defer { close(fd) }
    let request = try #require(try await readFrame(fd))
    #expect(request.op == "service")
    let service = try #require(request.service)
    #expect(service.method == "server.info")
    var info: [String: Any] = [
      "hostname": installation, "home": "/fixture", "os": "darwin",
      "methods": ["server.info"], "directOwnerGUI": false,
    ]
    info["hostDefaults"] = hostDefaults
    info["inputAcknowledgements"] = inputAcknowledgements
    try send(
      [
        "type": "service",
        "service": [
          "version": version, "id": service.id, "revision": 0,
          "identity": ["serverID": installation, "epoch": epoch],
          "result": info,
        ] as [String: Any],
      ], to: fd)
  }

  func answerHello(
    _ fd: Int32, epoch override: String? = nil, version: Int = 3, minimum: Int? = nil
  ) async throws {
    #expect(try await readFrame(fd)?.op == "hello")
    var hello: [String: Any] = [
      "type": "hello", "protocolVersion": version, "serverID": override ?? epoch,
    ]
    hello["minimumProtocolVersion"] = minimum
    try send(hello, to: fd)
  }
}

struct Frame: Decodable, Sendable {
  struct Appearance: Decodable, Equatable, Sendable {
    let colors: [String: String]
    let cursorStyle: String
  }

  struct Service: Decodable, Sendable {
    let id: String
    let method: String
  }

  let op: String
  let terminalID: String?
  let service: Service?
  let hostDefaults: Bool?
  let catchUp: Bool?
  let recreate: Bool?
  let cwd: String?
  let environment: [String: String]?
  let command: [String: String]?
  let scrollbackLimit: UInt?
  let scrollbackLimitLines: UInt?
  let cols: Int?
  let rows: Int?
  let claim: Bool?
  let resizeSnapshotID: String?
  let outputSequence: UInt64?
  let appearance: Appearance?
}

func readUntilTerminalInput(_ fd: Int32) async throws -> [Frame] {
  var frames: [Frame] = []
  while let frame = try await readFrame(fd) {
    if frame.op == "status" { continue }
    frames.append(frame)
    if frame.op == "input" { break }
  }
  return frames
}

func readFrame(_ fd: Int32) async throws -> Frame? {
  try await withCheckedThrowingContinuation { continuation in
    DispatchQueue.global().async {
      continuation.resume(with: Result {
        var line = Data()
        var byte: UInt8 = 0
        while line.count < 16 * 1024 {
          let count = Darwin.read(fd, &byte, 1)
          if count < 0 && errno == EINTR { continue }
          if count < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
          if count == 0 { return nil }
          if byte == 10 { return try JSONDecoder().decode(Frame.self, from: line) }
          line.append(byte)
        }
        throw ServerServiceError.tooLarge
      })
    }
  }
}

private func send(_ object: [String: Any], to fd: Int32) throws {
  let frame = try JSONSerialization.data(withJSONObject: object) + Data([10])
  let count = frame.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
  try #require(count == frame.count)
}

/// Waits off the main actor, so other tests' main-actor work is not held up.
private func hasIncomingFrame(_ fd: Int32, within milliseconds: Int32) async -> Bool {
  await withCheckedContinuation { continuation in
    DispatchQueue.global().async {
      var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      continuation.resume(returning: poll(&ready, 1, milliseconds) > 0)
    }
  }
}
