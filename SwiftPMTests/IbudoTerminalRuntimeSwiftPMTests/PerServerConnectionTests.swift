import AppKit
import Darwin
import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

struct PerServerConnectionTests {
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

    try await second.answerInfo()
    let attachFD = try await second.accept()
    defer { close(attachFD) }
    try await second.answerHello(attachFD)
    let stream = try await attach.value
    stream.send(["op": "attach", "terminalID": "shared-terminal"])
    stream.stop()
    let attachment = try await readFrame(attachFD)
    #expect(attachment?.op == "attach")
    #expect(attachment?.terminalID == "shared-terminal")
    #expect(try await readFrame(attachFD) == nil)
    #expect(await first.socket.acceptConnection(timeoutMilliseconds: 100) == -1)
    #expect(await second.socket.acceptConnection(timeoutMilliseconds: 100) == -1)
  }

  @Test func wrongPinStopsBeforeOpeningAViewer() async throws {
    let peer = try ForwardedPeer()
    let endpoint = ServerConnection.Forwarded(socketPath: peer.socket.path, pinnedServerID: "other")
    let attempt = Task { try await ServerConnection.forwarded(endpoint).openTerminalStream() }
    try await peer.answerInfo()
    await #expect(throws: ServerServiceError.staleIdentity) { try await attempt.value }
    #expect(await peer.socket.acceptConnection(timeoutMilliseconds: 100) == -1)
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
    let error: ServerServiceError = changeEpoch ? .staleIdentity : .unsupported
    await #expect(throws: error) { try await attempt.value }
    #expect(try await readFrame(fd) == nil)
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
    try await peer.answerInfo()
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
      serverConnection: .forwarded(peer.endpoint), terminalID: "terminal", cwd: nil, environment: [:])
    try await peer.answerInfo()
    let listFD = try await peer.accept()
    defer { close(listFD) }
    try await peer.answerHello(listFD)
    #expect(try await readFrame(listFD)?.op == "list")
    // No reply: the client closes the stream itself.
    #expect(try await readFrame(listFD) == nil)
    withExtendedLifetime(session) {}
  }

  @MainActor
  @Test func forwardedRuntimeRefusesViewerOwnedSSHProcessBeforeCreatingAGeneration() {
    let endpoint = ServerConnection.Forwarded(
      socketPath: "/nonexistent/ibudo-forward-test.sock", pinnedServerID: "server")
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .forwarded(endpoint), makeServerStatusView: { _, _, _ in NSView() })
    let request = SSHTerminalLaunchRequest(
      workspaceTabID: "tab", paneContentID: "pane", paneIndex: 0,
      launchIdentity: .testProfile(address: "example.com"),
      argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.com"]),
      generation: SSHProcessGeneration())
    #expect(adapter.prepareSSHTerminal(request) == .failed(TerminalRuntimeFailure(
      code: .terminalRuntimeUnavailable, paneContentID: "pane")))
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let result = registry.prepareSSHTerminal(SSHTerminalPreparationRequest(
      workspaceTabID: request.workspaceTabID, paneContentID: request.paneContentID,
      paneIndex: request.paneIndex, launchIdentity: request.launchIdentity, argv: request.argv))
    #expect(result.state == .failed)
    #expect(result.failureCode == .terminalRuntimeUnavailable)
    #expect(registry.sshProcessSnapshot(for: request.paneContentID) == nil)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["IBUDO_TEST_FORWARDED_SOCKET"] != nil))
  func probesForwardedFixture() async throws {
    let environment = ProcessInfo.processInfo.environment
    let socket = try #require(environment["IBUDO_TEST_FORWARDED_SOCKET"])
    let pin = try #require(environment["IBUDO_TEST_FORWARDED_PIN"])
    let handshake = try await ServerConnection.Forwarded(socketPath: socket, pinnedServerID: pin)
      .probe()
    #expect(handshake.cursor.identity.serverID == pin)
    #expect(handshake.info.directOwnerGUI == false)
    print(
      "Verified protocol 3, installation \(pin), epoch \(handshake.cursor.identity.epoch), "
        + "directOwnerGUI=\(String(describing: handshake.info.directOwnerGUI))")
  }
}

private struct ForwardedPeer {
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

  func accept() async throws -> Int32 {
    let fd = await socket.acceptConnection()
    try #require(fd >= 0)
    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    var enabled: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
    return fd
  }

  func answerInfo() async throws {
    let fd = try await accept()
    defer { close(fd) }
    let request = try #require(try await readFrame(fd))
    #expect(request.op == "service")
    let service = try #require(request.service)
    #expect(service.method == "server.info")
    try send([
      "type": "service",
      "service": [
        "version": 1, "id": service.id, "revision": 0,
        "identity": ["serverID": installation, "epoch": epoch],
        "result": [
          "hostname": installation, "home": "/fixture", "os": "darwin",
          "methods": ["server.info"], "directOwnerGUI": false,
        ] as [String: Any],
      ] as [String: Any],
    ], to: fd)
  }

  func answerHello(_ fd: Int32, epoch override: String? = nil, version: Int = 3) async throws {
    #expect(try await readFrame(fd)?.op == "hello")
    try send(["type": "hello", "protocolVersion": version, "serverID": override ?? epoch], to: fd)
  }
}

private struct Frame: Decodable, Sendable {
  struct Service: Decodable, Sendable {
    let id: String
    let method: String
  }

  let op: String
  let terminalID: String?
  let service: Service?
}

private func readFrame(_ fd: Int32) async throws -> Frame? {
  try await withCheckedThrowingContinuation { continuation in
    DispatchQueue.global().async {
      continuation.resume(with: Result {
        var line = Data()
        var byte: UInt8 = 0
        while line.count < 4096 {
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
