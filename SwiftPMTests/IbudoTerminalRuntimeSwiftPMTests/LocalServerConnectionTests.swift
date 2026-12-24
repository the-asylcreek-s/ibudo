import Darwin
import Foundation
import IbudoCore
import IbudoServices
import Testing

@testable import IbudoTerminalRuntime

struct LocalServerConnectionTests {
  /// The server drops a viewer whose single event write takes longer than five seconds.
  @Test(.timeLimit(.minutes(1))) func largeSnapshotLineArrivesWithinServerWriteDeadline() async throws {
    let peer = try PrivateSocketPeer()
    let connection = try LocalServerConnection(path: peer.path)
    defer { connection.stop() }
    let accepted = accept(peer.listener, nil, nil)
    try #require(accepted >= 0)
    defer { Darwin.close(accepted) }

    let line = Data(repeating: UInt8(ascii: "a"), count: 6 * 1024 * 1024) + Data("\nbc\n".utf8)
    let received = AsyncStream<Int>.makeStream()
    connection.start(receive: { received.continuation.yield($0.count) }, ended: { received.continuation.finish() })
    Thread.detachNewThread {
      line.withUnsafeBytes { raw in
        var written = 0
        while written < raw.count {
          let count = Darwin.write(accepted, raw.baseAddress!.advanced(by: written), raw.count - written)
          guard count > 0 else { return }
          written += count
        }
      }
      // EOF ends the stream, so a framing regression fails instead of waiting forever.
      shutdown(accepted, SHUT_WR)
    }
    var iterator = received.stream.makeAsyncIterator()
    #expect(await iterator.next() == 6 * 1024 * 1024)
    #expect(await iterator.next() == 2)
  }

  @Test(.timeLimit(.minutes(1))) func linesAreCutInOrderAcrossAndWithinReads() async throws {
    let peer = try PrivateSocketPeer()
    let connection = try LocalServerConnection(path: peer.path)
    defer { connection.stop() }
    let accepted = accept(peer.listener, nil, nil)
    try #require(accepted >= 0)
    defer { Darwin.close(accepted) }

    let received = AsyncStream<String>.makeStream()
    connection.start(
      receive: { received.continuation.yield(String(decoding: $0, as: UTF8.self)) },
      ended: { received.continuation.finish() })
    func write(_ text: String) {
      let bytes = Array(text.utf8)
      _ = bytes.withUnsafeBytes { Darwin.write(accepted, $0.baseAddress, $0.count) }
    }
    // A line split across reads, several lines in one read, an empty line, and a tail with no newline yet.
    write("ab\ncd")
    write("ef\ngh\n\nij")
    write("kl\n")
    var many = ""
    for index in 0..<5_000 { many += "line\(index)\n" }
    write(many)
    shutdown(accepted, SHUT_WR)

    var lines: [String] = []
    for await line in received.stream { lines.append(line) }
    #expect(Array(lines.prefix(5)) == ["ab", "cdef", "gh", "", "ijkl"])
    #expect(lines.count == 5 + 5_000)
    #expect(lines.last == "line4999")
  }

  /// With no terminal pane open, the session stream is what brings a stopped server back.
  @Test(.timeLimit(.minutes(1))) func sessionStreamStartsAStoppedLocalServer() async throws {
    let directory = try #require(mkdtemp(strdup("/tmp/ibudo-XXXXXX")).map { String(cString: $0) })
    defer { try? FileManager.default.removeItem(atPath: directory) }
    let path = directory + "/server.sock"
    let server = StartedServer()
    let service = LocalServerService(
      socketPath: path,
      start: {
        server.launch(path: path)
        return ("fixture", false)
      })
    let stream = ServerConnection.local(service).sessionStream(
      identity: ServerIdentity(serverID: "installation", epoch: "epoch"))
    defer { stream.stop() }

    var peer = server.peer
    for _ in 0..<2_500 where peer == nil {
      try await Task.sleep(for: .milliseconds(2))
      peer = server.peer
    }
    let started = try #require(peer, "the stream never started the stopped server")
    let fd = await started.acceptConnection()
    try #require(fd >= 0)
    defer { Darwin.close(fd) }
    let request = try await readFrame(fd)
    #expect(request?.service?.method == ServerSessionStream.method)
    #expect(server.launches == 1)
  }

  @Test(.timeLimit(.minutes(1))) func probeRunningReturnsFalseWhenSocketMissing() async throws {
    let service = LocalServerService(socketPath: "/tmp/ibudo-missing-\(UUID().uuidString).sock")
    let running = try await service.probeRunning()
    #expect(!running)
  }

  @Test(.timeLimit(.minutes(1))) func probeRunningReportsCompatibleServer() async throws {
    let peer = try PrivateSocketPeer()
    let service = LocalServerService(socketPath: peer.path)
    let reported = AsyncStream<String>.makeStream()
    await MainActor.run {
      service.serverReady = { reported.continuation.yield($0) }
    }
    let reply = """
      {"type":"hello","protocolVersion":\(ServerProtocol.terminalRange.upperBound),"minimumProtocolVersion":\(ServerProtocol.terminalRange.lowerBound),"serverPID":42,"serverID":"srv-live"}\n
      """
    let responder = Task.detached {
      let fd = await peer.acceptConnection()
      guard fd >= 0 else { return }
      defer { Darwin.close(fd) }
      _ = try? await readFrame(fd)
      let bytes = Array(reply.utf8)
      _ = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
    }
    let running = try await service.probeRunning()
    await responder.value
    #expect(running)
    var iterator = reported.stream.makeAsyncIterator()
    #expect(await iterator.next() == "srv-live")
  }

  @Test(.timeLimit(.minutes(1))) func probeRunningThrowsForIncompatibleProtocol() async throws {
    let peer = try PrivateSocketPeer()
    let service = LocalServerService(socketPath: peer.path)
    let futureVersion = ServerProtocol.terminalRange.upperBound + 5
    let reply = """
      {"type":"hello","protocolVersion":\(futureVersion),"minimumProtocolVersion":\(futureVersion),"serverPID":42,"serverID":"srv-future"}\n
      """
    let responder = Task.detached {
      let fd = await peer.acceptConnection()
      guard fd >= 0 else { return }
      defer { Darwin.close(fd) }
      _ = try? await readFrame(fd)
      let bytes = Array(reply.utf8)
      _ = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
    }
    await #expect(throws: LocalServerService.IncompatibleServer.self) {
      _ = try await service.probeRunning()
    }
    await responder.value
  }
}

/// Binds its socket only when the service starts it, like a server that was stopped.
private final class StartedServer: @unchecked Sendable {
  private let lock = NSLock()
  private var started: PrivateSocketPeer?
  private var count = 0
  var peer: PrivateSocketPeer? { lock.withLock { started } }
  var launches: Int { lock.withLock { count } }

  func launch(path: String) {
    lock.withLock {
      count += 1
      started = try? PrivateSocketPeer(path: path)
    }
  }
}
