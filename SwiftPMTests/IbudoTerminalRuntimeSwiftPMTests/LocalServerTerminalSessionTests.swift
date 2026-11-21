import AppKit
import Foundation
import GhosttyTerminal
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct LocalServerTerminalSessionTests {
  @Test func recreateUsesThePanesCurrentDirectory() throws {
    let current = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-recreate-cwd-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: current, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: current) }
    let adapter = GhosttyTerminalRuntimeAdapter(
      localServer: (unreachableLocalServerSocketPath, { _, _, _ in NSView() }))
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

  @Test func lostManagedConnectionOffersReconnectForItsPane() throws {
    var offered: (title: String?, action: (() -> Void)?)?
    let adapter = GhosttyTerminalRuntimeAdapter(
      localServer: (
        unreachableLocalServerSocketPath,
        { _, title, action in
          offered = (title, action)
          return NSView()
        }
      ))
    var reconnected: [PaneContentID] = []
    adapter.managedSSHReconnectHandler = { reconnected.append($0) }
    let paneID = PaneContentID("pane-managed-lost")
    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1", paneContentID: paneID, paneIndex: 0, requestedCWD: "/"))
    let session = try #require(adapter.handles[paneID]?.localServerSession)

    session.onManagedConnectionLost?()
    #expect(offered?.title == "Reconnect")
    offered?.action?()
    #expect(reconnected == [paneID])
  }

  @Test(.timeLimit(.minutes(1))) func oversizedSnapshotStopsReconnectingUntilThePaneIsShownAgain()
    async throws
  {
    let session = LocalServerTerminalSession(
      socketPath: unreachableLocalServerSocketPath, terminalID: "t1", cwd: nil, environment: [:],
      managedResource: .init(connectionID: "ssh", generation: "1"))
    var status: String?
    var managedConnectionLost = false
    session.onConnectionStatus = { status = $0 }
    session.onManagedConnectionLost = { managedConnectionLost = true }
    let grid = TerminalGridMetrics(
      columns: 80, rows: 24, widthPixels: 0, heightPixels: 0, cellWidthPixels: 0,
      cellHeightPixels: 0)
    let unavailable = "Local server unavailable"
    session.attachSurface()
    session.resizeRequested(grid)
    session.acknowledge(columns: 80, rows: 24)
    try await waitUntil { status?.hasPrefix(unavailable) == true }

    session.receive(Data(#"{"type":"error","code":"snapshot_too_large"}"#.utf8))
    let failure =
      "Scrollback is too large to restore. Lower scrollback-limit and start a new terminal."
    #expect(status == failure)
    #expect(!managedConnectionLost)
    // A resize while the pane stays visible must not start another attach.
    session.resizeRequested(grid)
    try await Task.sleep(for: .milliseconds(200))
    #expect(status == failure)

    session.detachSurface()
    status = nil
    session.attachSurface()
    session.resizeRequested(grid)
    try await waitUntil { status?.hasPrefix(unavailable) == true }
  }

  /// A released pane is detached; closing it must confirm a running job until the server says otherwise.
  @Test(.timeLimit(.minutes(1))) func detachedSessionConfirmsCloseUntilProbeReportsIdle()
    async throws
  {
    let peer = try PrivateSocketPeer()
    let idle = #"{"type":"list","terminals":[{"terminalID":"t1","pid":42,"busy":false}]}"#
    let launchProbe = Task.detached { serveOneProbe(peer, reply: idle) }
    let session = LocalServerTerminalSession(
      socketPath: peer.path, terminalID: "t1", cwd: nil, environment: [:])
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
