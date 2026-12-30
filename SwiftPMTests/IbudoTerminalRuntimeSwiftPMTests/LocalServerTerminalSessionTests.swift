import AppKit
import Foundation
import IbudoCore
import Testing

@testable import GhosttyTerminal
@testable import IbudoTerminalRuntime

@MainActor
struct LocalServerTerminalSessionTests {
  @Test(requiresPatchedGhosttyKit, .timeLimit(.minutes(1)))
  func dragEndClaimsTheGridWhenSessionStillBelievesItOwnsSize() async throws {
    let peer = try ForwardedPeer()
    let controller = TerminalController()
    let session = LocalServerTerminalSession(
      serverConnection: .forwarded(peer.endpoint), terminalID: "shared", cwd: nil, environment: [:])
    session.controller = controller
    defer {
      session.retire()
      withExtendedLifetime(controller) {}
    }
    try await peer.finishDetachedList()
    session.attachSurface()
    session.resizeRequested(
      TerminalGridMetrics(
        columns: 80, rows: 24, widthPixels: 800, heightPixels: 480,
        cellWidthPixels: 10, cellHeightPixels: 20))
    session.acknowledge(columns: 80, rows: 24)
    let fd = try await peer.accept()
    defer { close(fd) }
    try await peer.answerHello(fd)
    try #require(try await readFrame(fd)?.op == "attach")
    session.receive(
      Data(#"{"type":"snapshot","sizeOwner":true,"cols":80,"rows":24,"data":""}"#.utf8))

    let dragged = TerminalGridMetrics(
      columns: 60, rows: 20, widthPixels: 600, heightPixels: 400,
      cellWidthPixels: 10, cellHeightPixels: 20)
    session.resizeRequested(dragged)
    session.acknowledge(columns: 60, rows: 20)
    session.memory.sendInput(Data("during drag".utf8))
    let duringDrag = try await readUntilTerminalInput(fd)
    #expect(duringDrag.map(\.op) == ["resize", "input"])
    #expect(duringDrag.first?.claim == nil)

    // The server could have transferred ownership before the next status reaches this viewer.
    session.resizeRequested(dragged, claimOwnership: true)
    session.memory.sendInput(Data("after drag".utf8))
    let afterDrag = try await readUntilTerminalInput(fd)
    #expect(afterDrag.map(\.op) == ["resize", "input"])
    #expect(afterDrag.first?.claim == true)
    #expect(afterDrag.first?.cols == 60 && afterDrag.first?.rows == 20)
  }

  @Test(requiresPatchedGhosttyKit, .timeLimit(.minutes(1)))
  func resizeReportsTheOutputSequenceOnlyWhenTheSurfaceHadParsedEverything() async throws {
    let peer = try ForwardedPeer()
    let controller = TerminalController()
    let session = LocalServerTerminalSession(
      serverConnection: .forwarded(peer.endpoint), terminalID: "shared", cwd: nil, environment: [:])
    session.controller = controller
    defer {
      session.retire()
      withExtendedLifetime(controller) {}
    }
    try await peer.finishDetachedList()
    session.attachSurface()
    session.resizeRequested(
      TerminalGridMetrics(
        columns: 80, rows: 24, widthPixels: 800, heightPixels: 480,
        cellWidthPixels: 10, cellHeightPixels: 20))
    session.acknowledge(columns: 80, rows: 24)
    let fd = try await peer.accept()
    defer { close(fd) }
    try await peer.answerHello(fd)
    try #require(try await readFrame(fd)?.op == "attach")
    session.receive(
      Data(#"{"type":"snapshot","sizeOwner":true,"cols":80,"rows":24,"sequence":4,"data":""}"#.utf8))

    func resizeFrame(
      to columns: Int, claim: Bool = false, cellWidth: UInt32 = 10
    ) async throws -> Frame? {
      if claim || cellWidth != 10 {
        session.resizeRequested(
          TerminalGridMetrics(
            columns: UInt16(columns), rows: 20, widthPixels: UInt32(columns) * cellWidth,
            heightPixels: 400, cellWidthPixels: cellWidth, cellHeightPixels: 20),
          claimOwnership: claim)
      } else {
        session.acknowledge(columns: columns, rows: 20)
      }
      session.memory.sendInput(Data("x".utf8))
      return try await readUntilTerminalInput(fd).first
    }

    #expect(try await resizeFrame(to: 70)?.outputSequence == 4)
    session.receive(Data(#"{"type":"output","sequence":9,"data":""}"#.utf8))
    #expect(try await resizeFrame(to: 60)?.outputSequence == 9)
    // A cell size change re-sends the grid the surface already applies.
    #expect(try await resizeFrame(to: 60, cellWidth: 11)?.outputSequence == 9)
    // An owner claiming the grid it already applies has nothing to reflow after the server.
    let appliedClaim = try await resizeFrame(to: 60, claim: true, cellWidth: 11)
    #expect(appliedClaim?.claim == true && appliedClaim?.outputSequence == 9)
    // The surface may reflow after the server for any other grid, so the server must repair it.
    let claim = try await resizeFrame(to: 55, claim: true, cellWidth: 11)
    #expect(claim?.claim == true && claim?.outputSequence == nil)
    // No surface is attached, so these bytes stay queued as an unparsed backlog.
    session.receive(Data(#"{"type":"output","sequence":12,"data":"eA=="}"#.utf8))
    #expect(try await resizeFrame(to: 50)?.outputSequence == nil)
  }

  @Test(requiresPatchedGhosttyKit, .timeLimit(.minutes(1)))
  func resizeReportsTheSequenceParsedWhenTheSurfaceResizedNotWhenTheMainActorRuns() async throws {
    let peer = try ForwardedPeer()
    let controller = TerminalController()
    let session = LocalServerTerminalSession(
      serverConnection: .forwarded(peer.endpoint), terminalID: "shared", cwd: nil, environment: [:])
    session.controller = controller
    defer {
      session.retire()
      withExtendedLifetime(controller) {}
    }
    try await peer.finishDetachedList()
    session.attachSurface()
    session.resizeRequested(
      TerminalGridMetrics(
        columns: 80, rows: 24, widthPixels: 800, heightPixels: 480,
        cellWidthPixels: 10, cellHeightPixels: 20))
    session.acknowledge(columns: 80, rows: 24)
    let fd = try await peer.accept()
    defer { close(fd) }
    try await peer.answerHello(fd)
    try #require(try await readFrame(fd)?.op == "attach")
    session.receive(
      Data(#"{"type":"snapshot","sizeOwner":true,"cols":80,"rows":24,"sequence":4,"data":""}"#.utf8))

    // The surface resizes, then output 9 arrives before the main actor handles the callback.
    session.memory.updateViewport(
      TerminalGridMetrics(
        columns: 70, rows: 24, widthPixels: 700, heightPixels: 480,
        cellWidthPixels: 10, cellHeightPixels: 20))
    session.receive(Data(#"{"type":"output","sequence":9,"data":""}"#.utf8))
    session.memory.sendInput(Data("x".utf8))
    let frames = try await readUntilTerminalInput(fd)
    #expect(frames.first?.op == "resize" && frames.first?.cols == 70)
    #expect(frames.first?.outputSequence == 4)
  }

  @Test(requiresPatchedGhosttyKit, .timeLimit(.minutes(1)))
  func attachCarriesTheViewersAppearanceAndReloadsSendItAgain() async throws {
    let peer = try ForwardedPeer()
    let controller = TerminalController(
      configSource: .generated("background = #102030\ncursor-style = bar\n"), theme: TerminalTheme())
    let session = LocalServerTerminalSession(
      serverConnection: .forwarded(peer.endpoint), terminalID: "shared", cwd: nil, environment: [:])
    session.controller = controller
    defer {
      session.retire()
      withExtendedLifetime(controller) {}
    }
    try await peer.finishDetachedList()
    session.attachSurface()
    session.resizeRequested(
      TerminalGridMetrics(
        columns: 80, rows: 24, widthPixels: 800, heightPixels: 480,
        cellWidthPixels: 10, cellHeightPixels: 20))
    session.acknowledge(columns: 80, rows: 24)
    let fd = try await peer.accept()
    defer { close(fd) }
    try await peer.answerHello(fd)
    let attach = try #require(try await readFrame(fd))
    #expect(attach.op == "attach")
    #expect(attach.appearance?.colors["background"] == "#102030")
    #expect(attach.appearance?.cursorStyle == "bar")

    session.sendAppearance()
    var update = try #require(try await readFrame(fd))
    while update.op == "status" { update = try #require(try await readFrame(fd)) }
    #expect(update.op == "appearance")
    #expect(update.appearance == attach.appearance)
  }

  @Test func resizeSnapshotReplaysOnlyOnTheCurrentFollowerGrid() throws {
    let session = LocalServerTerminalSession(
      serverConnection: .local(LocalServerService(socketPath: unreachableLocalServerSocketPath)),
      terminalID: "shared", cwd: nil, environment: [:])
    defer { session.retire() }
    session.receive(Data(#"{"type":"snapshot","sizeOwner":false,"cols":80,"rows":24,"data":""}"#.utf8))
    session.receive(Data(#"{"type":"status","sizeOwner":false,"cols":60,"rows":20}"#.utf8))
    var directories: [String] = []
    session.onForwardedWorkingDirectory = { directories.append($0) }
    func deliverSnapshot(columns: Int, rows: Int, sizeOwner: Bool, directory: String) throws {
      let payload = Data("\u{1b}]7;file://host/\(directory)\u{07}".utf8).base64EncodedString()
      session.receive(try JSONSerialization.data(withJSONObject: [
        "type": "snapshot", "sizeOwner": sizeOwner, "cols": columns, "rows": rows,
        "resizeSnapshotID": "owner-resize", "data": payload,
      ]))
    }

    try deliverSnapshot(columns: 80, rows: 20, sizeOwner: false, directory: "old-columns")
    try deliverSnapshot(columns: 60, rows: 24, sizeOwner: false, directory: "old-rows")
    try deliverSnapshot(columns: 60, rows: 20, sizeOwner: true, directory: "owner")
    // A repair must drop incomplete escape bytes like a lagging-viewer resync.
    let partial = Data("\u{1b}]7;file://host/incomplete".utf8).base64EncodedString()
    session.receive(Data(#"{"type":"output","data":"\#(partial)"}"#.utf8))
    try deliverSnapshot(columns: 60, rows: 20, sizeOwner: false, directory: "current")
    #expect(directories == ["file://host/current"])
    #expect(session.presentationGrid == .init(columns: 60, rows: 20))
    #expect(session.acceptsInput)
  }

  @Test func snapshotWaitsForTheSurfaceToAcknowledgeTheExpectedGrid() {
    let session = LocalServerTerminalSession(
      serverConnection: .local(LocalServerService(socketPath: unreachableLocalServerSocketPath)),
      terminalID: "shared", cwd: nil, environment: [:])
    defer { session.retire() }
    session.attachSurface()
    session.acknowledge(columns: 80, rows: 24)
    var applied: [LocalServerTerminalSession.Grid] = []
    session.onPresentationGridChanged = { [weak session] in
      if let grid = session?.presentationGrid { applied.append(grid) }
    }
    var delivered = false
    session.receive(
      Data(#"{"type":"snapshot","sizeOwner":false,"cols":60,"rows":20,"data":"eA=="}"#.utf8)
    ) { delivered = true }
    #expect(applied == [.init(columns: 60, rows: 20)])
    #expect(!session.acceptsInput && !delivered)
    session.acknowledge(columns: 70, rows: 20)
    #expect(!session.acceptsInput && !delivered)
    session.acknowledge(columns: 60, rows: 20)
    #expect(session.acceptsInput && delivered)
    delivered = false
    session.receive(Data(#"{"type":"output","data":"eQ=="}"#.utf8)) { delivered = true }
    #expect(delivered)
  }

  @Test func snapshotIsDeliveredWithoutAResizeAcknowledgement() async throws {
    let session = LocalServerTerminalSession(
      serverConnection: .local(LocalServerService(socketPath: unreachableLocalServerSocketPath)),
      terminalID: "shared", cwd: nil, environment: [:])
    defer { session.retire() }
    session.attachSurface()
    session.acknowledge(columns: 80, rows: 24)
    session.onPresentationGridChanged = {}
    var deliveries = 0
    session.receive(
      Data(#"{"type":"snapshot","sizeOwner":false,"cols":60,"rows":20,"data":"eA=="}"#.utf8)
    ) { deliveries += 1 }
    #expect(!session.acceptsInput && deliveries == 0)
    try await waitUntil { session.acceptsInput && deliveries == 1 }
    session.receive(Data(#"{"type":"output","data":"eQ=="}"#.utf8)) { deliveries += 1 }
    #expect(deliveries == 2)
    session.acknowledge(columns: 60, rows: 20)
    #expect(deliveries == 2)
  }

  @Test(requiresPatchedGhosttyKit, .timeLimit(.minutes(1)))
  func followerKeepsItsGridThroughAForwardedDropAndReattaches() async throws {
    let peer = try ForwardedPeer()
    let controller = TerminalController()
    let session = LocalServerTerminalSession(
      serverConnection: .forwarded(peer.endpoint), terminalID: "shared", cwd: nil, environment: [:])
    session.controller = controller
    session.retryDelayUnit = .milliseconds(10)
    defer {
      session.retire()
      withExtendedLifetime(controller) {}
    }
    try await peer.finishDetachedList()
    let pane = TerminalGridMetrics(
      columns: 80, rows: 24, widthPixels: 0, heightPixels: 0,
      cellWidthPixels: 0, cellHeightPixels: 0)
    session.attachSurface()
    session.resizeRequested(pane)
    session.acknowledge(columns: 80, rows: 24)
    let fd = try await peer.accept()
    try await peer.answerHello(fd)
    #expect(try await readFrame(fd)?.op == "attach")
    session.receive(
      Data(#"{"type":"snapshot","sizeOwner":false,"cols":60,"rows":20,"data":""}"#.utf8))

    // The surface never reports the owner's grid: Ghostty can skip it.
    close(fd)
    try await waitUntil { session.forwardedStatus == .offline }

    // The surface keeps the owner's grid, so nothing on it reflows.
    #expect(session.presentationGrid == .init(columns: 60, rows: 20))
    let retryFD = try await peer.accept()
    defer { close(retryFD) }
    try await peer.answerHello(retryFD)
    #expect(try await readFrame(retryFD)?.op == "attach")

    session.detachSurface()
    #expect(session.presentationGrid == nil)
  }

  @Test(requiresPatchedGhosttyKit, .timeLimit(.minutes(1)))
  func droppedForwardedTerminalKeepsItsScreenAndReportsIt() async throws {
    let peer = try ForwardedPeer()
    var cards = 0
    var offline: [Set<PaneContentID>] = []
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .forwarded(peer.endpoint),
      makeServerStatusView: { _, _, _ in
        cards += 1
        return NSView()
      })
    adapter.offlineScreensHandler = { offline.append($0) }
    let paneID = PaneContentID("pane-dropped")
    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1", paneContentID: paneID, paneIndex: 0, requestedCWD: "/"))
    let session = try #require(adapter.handles[paneID]?.localServerSession)
    session.retryDelayUnit = .seconds(60)
    defer { session.retire() }
    try await peer.finishDetachedList()
    let pane = TerminalGridMetrics(
      columns: 80, rows: 24, widthPixels: 0, heightPixels: 0,
      cellWidthPixels: 0, cellHeightPixels: 0)
    adapter.terminalDidAttachSurface(paneID)
    session.resizeRequested(pane)
    session.acknowledge(columns: 80, rows: 24)
    let fd = try await peer.accept()
    try await peer.answerHello(fd)
    #expect(try await readFrame(fd)?.op == "attach")
    session.receive(Data(#"{"type":"snapshot","data":""}"#.utf8))

    close(fd)
    try await waitUntil { session.forwardedStatus == .offline }
    #expect(offline == [[paneID]] && cards == 0)
    #expect(!adapter.hostView(for: paneID).isHidden)
    var answer: Bool?
    let delegate = try #require(adapter.handles[paneID]?.delegate)
    delegate.capturePasteConfirmation = { _ in Issue.record("Asked to confirm an offline paste") }
    delegate.terminalDidRequestClipboardConfirmation(
      TerminalClipboardConfirmationRequest(contents: "a\nb", kind: .paste) { answer = $0 })
    #expect(answer == false)

    // A freed surface has no screen left to show.
    adapter.terminalDidDetachSurface(paneID)
    #expect(offline == [[paneID], []] && cards == 1)
    #expect(adapter.hostView(for: paneID).isHidden)
  }

  @Test func recreateUsesThePanesCurrentDirectory() throws {
    let current = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-recreate-cwd-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: current, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: current) }
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .local(LocalServerService(socketPath: unreachableLocalServerSocketPath)),
      makeServerStatusView: { _, _, _ in NSView() })
    let paneID = PaneContentID("pane-local-server-cwd")
    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1", paneContentID: paneID, paneIndex: 0, requestedCWD: "/"))
    let session = try #require(adapter.handles[paneID]?.localServerSession)
    #expect(session.cwd == "/")

    adapter.terminalDidChangeWorkingDirectory(paneID, path: current)
    #expect(session.cwd == current)

    // The pane's reported directory ignores paths that no longer exist, so the session must too.
    adapter.terminalDidChangeWorkingDirectory(paneID, path: current + "/missing")
    #expect(session.cwd == current)
  }

  @Test func terminalStreamLossDoesNotOfferManagedSSHReconnect() throws {
    var offered: (title: String?, action: (() -> Void)?)?
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .local(LocalServerService(socketPath: unreachableLocalServerSocketPath)),
      makeServerStatusView: { _, title, action in
        offered = (title, action)
        return NSView()
      })
    let paneID = PaneContentID("pane-managed-lost")
    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1", paneContentID: paneID, paneIndex: 0, requestedCWD: "/"))
    let session = try #require(adapter.handles[paneID]?.localServerSession)

    session.onManagedConnectionLost?()
    #expect(offered?.title == nil)
    #expect(offered?.action == nil)
  }

  @Test(.timeLimit(.minutes(1))) func oversizedSnapshotStopsReconnectingUntilRetry() async throws {
    var offered: (title: String?, action: (() -> Void)?)?
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .local(LocalServerService(socketPath: unreachableLocalServerSocketPath)),
      makeServerStatusView: { message, title, action in
        if message.hasPrefix("Scrollback is too large") { offered = (title, action) }
        return NSView()
      })
    let paneID = PaneContentID("pane-snapshot-too-large")
    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1", paneContentID: paneID, paneIndex: 0, requestedCWD: "/"))
    let session = try #require(adapter.handles[paneID]?.localServerSession)
    var status: String?
    let showStatus = session.onConnectionStatus
    session.onConnectionStatus = {
      status = $0
      showStatus?($0)
    }
    let grid = TerminalGridMetrics(
      columns: 80, rows: 24, widthPixels: 0, heightPixels: 0,
      cellWidthPixels: 0, cellHeightPixels: 0)
    let unavailable = "Local server unavailable"
    session.attachSurface()
    session.resizeRequested(grid)
    session.acknowledge(columns: 80, rows: 24)
    try await waitUntil { status?.hasPrefix(unavailable) == true }

    status = nil
    session.receive(Data(#"{"type":"error","code":"snapshot_too_large"}"#.utf8))
    #expect(offered?.title == "Retry")
    // Neither a resize nor showing the pane again starts another attach.
    session.resizeRequested(grid)
    try await Task.sleep(for: .milliseconds(200))
    #expect(status == nil)
    session.detachSurface()
    session.attachSurface()
    session.resizeRequested(grid)
    try await Task.sleep(for: .milliseconds(200))
    #expect(status == nil)

    offered?.action?()
    try await waitUntil { status?.hasPrefix(unavailable) == true }
  }

  /// The surface's callbacks and the session share state; neither may keep the other alive.
  @Test func releasedSessionFreesItsTerminalMemory() async throws {
    weak var weakSession: LocalServerTerminalSession?
    weak var weakMemory: InMemoryTerminalSession?
    do {
      let session = LocalServerTerminalSession(
        serverConnection: .local(LocalServerService(socketPath: unreachableLocalServerSocketPath)),
        terminalID: "released", cwd: nil, environment: [:])
      weakSession = session
      weakMemory = session.memory
      session.retire()
    }
    for _ in 0..<200 where weakSession != nil || weakMemory != nil {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(weakSession == nil)
    #expect(weakMemory == nil)
  }

  /// A released pane is detached; closing it must confirm a running job until the server says otherwise.
  @Test(.timeLimit(.minutes(1))) func detachedSessionConfirmsCloseUntilProbeReportsIdle()
    async throws
  {
    let peer = try PrivateSocketPeer()
    let idle = #"{"type":"list","terminals":[{"terminalID":"t1","pid":42,"busy":false}]}"#
    let launchProbe = Task.detached { serveOneProbe(peer, reply: idle) }
    let session = LocalServerTerminalSession(
      serverConnection: .local(LocalServerService(socketPath: peer.path)),
      terminalID: "t1", cwd: nil, environment: [:])
    await launchProbe.value
    try await waitUntil { session.hasStarted && !session.busy }

    session.detachSurface()
    #expect(session.hasStarted && session.busy)
    // A probe that fails keeps the conservative state.
    await Task.detached { serveOneProbe(peer, reply: nil) }.value
    try await Task.sleep(for: .milliseconds(200))
    #expect(session.hasStarted && session.busy)

    session.detachSurface()
    await Task.detached { serveOneProbe(peer, reply: idle) }.value
    try await waitUntil { !session.busy }

    // A server with no terminals omits the list; the pane's job is gone.
    session.detachSurface()
    #expect(session.busy)
    await Task.detached { serveOneProbe(peer, reply: #"{"type":"list","serverPID":1}"#) }.value
    try await waitUntil { !session.busy }
  }

  @Test(requiresPatchedGhosttyKit, .timeLimit(.minutes(1)))
  func screenIsReadOnTheTerminalsStream() async throws {
    let peer = try ForwardedPeer()
    let controller = TerminalController()
    let session = LocalServerTerminalSession(
      serverConnection: .forwarded(peer.endpoint), terminalID: "shared", cwd: nil, environment: [:])
    session.controller = controller
    defer {
      session.retire()
      withExtendedLifetime(controller) {}
    }
    try await peer.finishDetachedList()
    session.attachSurface()
    session.resizeRequested(
      TerminalGridMetrics(
        columns: 80, rows: 24, widthPixels: 0, heightPixels: 0,
        cellWidthPixels: 0, cellHeightPixels: 0))
    session.acknowledge(columns: 80, rows: 24)
    let fd = try await peer.accept()
    defer { close(fd) }
    try await peer.answerHello(fd)
    try #require(try await readFrame(fd)?.op == "attach")
    session.receive(
      Data(#"{"type":"snapshot","sizeOwner":true,"cols":80,"rows":24,"data":""}"#.utf8))

    var screens: [TerminalScreen] = []
    session.requestScreen { screens.append($0) }
    #expect(try await readFrame(fd)?.op == "context")
    session.receive(
      Data(
        #"{"type":"context","context":{"text":"$ make\nok","screen":"primary","atPrompt":true}}"#
          .utf8))
    #expect(
      screens == [TerminalScreen(text: "$ make\nok", isAlternate: false, isAtPrompt: true)])
    #expect(session.acceptsInput)
  }

  @Test(requiresPatchedGhosttyKit, .timeLimit(.minutes(1)))
  func aHistoryStillArrivingOutlastsTheReplyLimit() async throws {
    let peer = try ForwardedPeer()
    let controller = TerminalController()
    let session = LocalServerTerminalSession(
      serverConnection: .forwarded(peer.endpoint), terminalID: "slow-history",
      cwd: nil, environment: [:])
    session.controller = controller
    session.forwardedReplyTimeout = .milliseconds(500)
    defer {
      session.retire()
      withExtendedLifetime(controller) {}
    }
    try await peer.finishDetachedList()
    session.attachSurface()
    session.resizeRequested(
      TerminalGridMetrics(
        columns: 80, rows: 24, widthPixels: 800, heightPixels: 480,
        cellWidthPixels: 10, cellHeightPixels: 20))
    session.acknowledge(columns: 80, rows: 24)
    let fd = try await peer.accept()
    defer { close(fd) }
    try await peer.answerHello(fd)
    try #require(try await readFrame(fd)?.op == "attach")

    func write(_ text: String) throws {
      try #require(Darwin.write(fd, text, text.utf8.count) == text.utf8.count)
    }
    try write(#"{"type":"snapshot","pid":42,"data":""#)
    for _ in 0..<16 {
      try await Task.sleep(for: .milliseconds(50))
      try write("eHh4")
    }
    #expect(!session.acceptsInput)
    try write("\"}\n")
    #expect(try await readFrame(fd)?.op == "status")
    #expect(session.acceptsInput)
  }

  private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<200 where !condition() {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(condition())
  }
}

/// Accepts one `list` probe and answers it with `reply`, or closes without answering when it is nil.
private func serveOneProbe(_ peer: PrivateSocketPeer, reply: String?) {
  let client = accept(peer.listener, nil, nil)
  guard client >= 0 else { return }
  defer { close(client) }
  var request = [UInt8](repeating: 0, count: 4096)
  _ = read(client, &request, request.count)
  guard let reply else { return }
  let line = Array((reply + "\n").utf8)
  _ = write(client, line, line.count)
}
