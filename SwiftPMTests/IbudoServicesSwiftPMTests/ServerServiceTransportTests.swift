import Darwin
import Foundation
import IbudoCore
import XCTest

@testable import IbudoServices

final class ServerServiceTransportTests: XCTestCase {
  private let pinned = ServerIdentity(serverID: "owner", epoch: "epoch")

  func testBoundClientSendsOneFramePerCall() async throws {
    let transport = RecordingPeer(identity: pinned)
    let client = ServerServiceClient(transport: transport, boundIdentity: pinned)
    let result = try await client.execute(
      method: "files.list", payload: ["path": "/fixture"], identity: pinned,
      returning: [String: String].self)
    XCTAssertEqual(result.value, ["ok": "yes"])
    let methods = await transport.methods
    XCTAssertEqual(methods, ["files.list"])
  }

  func testBoundClientRefusesWrongServerFromReplyAfterOneFrame() async throws {
    try await assertBoundClientRejects(
      peer: ServerIdentity(serverID: "other", epoch: pinned.epoch),
      caller: pinned, expectedMethods: ["files.list"])
  }

  func testBoundClientRefusesWrongEpochFromReplyAfterOneFrame() async throws {
    try await assertBoundClientRejects(
      peer: ServerIdentity(serverID: pinned.serverID, epoch: "other"),
      caller: pinned, expectedMethods: ["files.list"])
  }

  func testBoundClientRejectsCallerIdentityBeforeSendingAnyFrame() async throws {
    let caller = ServerIdentity(serverID: pinned.serverID, epoch: "old")
    try await assertBoundClientRejects(peer: pinned, caller: caller, expectedMethods: [])
    let transport = RecordingPeer(identity: pinned)
    let client = ServerServiceClient(transport: transport, boundIdentity: pinned)
    do {
      _ = try await client.waitForChanges(after: ServerChangeCursor(identity: caller, revision: 1))
      XCTFail("Accepted a cursor from an old epoch")
    } catch { XCTAssertEqual(error as? ServerServiceError, .staleIdentity) }
    let methods = await transport.methods
    XCTAssertTrue(methods.isEmpty)
  }

  private func assertBoundClientRejects(
    peer: ServerIdentity, caller: ServerIdentity, expectedMethods: [String]
  ) async throws {
    let transport = RecordingPeer(identity: peer)
    let client = ServerServiceClient(transport: transport, boundIdentity: pinned)
    do {
      _ = try await client.execute(
        method: "files.list", payload: ["path": "/fixture"], identity: caller,
        returning: [String: String].self)
      XCTFail("Accepted the wrong identity")
    } catch { XCTAssertEqual(error as? ServerServiceError, .staleIdentity) }
    let methods = await transport.methods
    XCTAssertEqual(methods, expectedMethods)
  }

  private actor RecordingPeer: ServerServiceTransport {
    let identity: ServerIdentity
    private(set) var methods: [String] = []

    init(identity: ServerIdentity) { self.identity = identity }

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
      let message = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
      let frame = try XCTUnwrap(message["service"] as? [String: Any])
      let method = try XCTUnwrap(frame["method"] as? String)
      methods.append(method)
      // Like the Go server: always answer with its own identity and refuse a mismatched request.
      var service: [String: Any] = [
        "id": try XCTUnwrap(frame["id"]), "version": 1, "revision": 1,
        "identity": ["serverID": identity.serverID, "epoch": identity.epoch],
      ]
      let requested = frame["identity"] as? [String: String]
      if let requested, requested != ["serverID": identity.serverID, "epoch": identity.epoch] {
        service["error"] = [
          "code": "stale_identity", "message": "stale identity", "phase": "before_execution",
        ]
      } else if method == "server.info" {
        service["result"] = [
          "hostname": "peer", "home": "/fixture", "os": "darwin", "methods": ["files.list"],
        ]
      } else {
        service["result"] = ["ok": "yes"]
      }
      return try JSONSerialization.data(withJSONObject: ["type": "service", "service": service])
    }
  }

  private final class Peer: @unchecked Sendable {
    let path: String
    let fd: Int32
    let finished = DispatchSemaphore(value: 0)

    init(reply: @escaping @Sendable (Int32) -> Void) throws {
      path = "/tmp/ibudo-service-" + UUID().uuidString
      fd = socket(AF_UNIX, SOCK_STREAM, 0)
      var address = sockaddr_un()
      address.sun_family = sa_family_t(AF_UNIX)
      address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
      withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8) + [0]) }
      let bound = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
      guard bound == 0, listen(fd, 1) == 0 else { throw ServerServiceError.transport(errno) }
      DispatchQueue.global().async { [self] in
        let client = accept(fd, nil, nil)
        if client >= 0 {
          var noSignal: Int32 = 1
          _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, 4)
          var bytes = [UInt8](repeating: 0, count: 4096)
          _ = read(client, &bytes, bytes.count)
          reply(client)
          close(client)
        }
        finished.signal()
      }
    }

    deinit {
      close(fd)
      unlink(path)
    }
    func wait() { _ = finished.wait(timeout: .now() + 2) }
  }

  func testPartialFraming() async throws {
    let peer = try Peer { fd in
      for part in ["{\"type\":", "\"ok\"}", "\n"] {
        _ = part.withCString { write(fd, $0, strlen($0)) }
        usleep(5_000)
      }
    }
    defer { peer.wait() }
    let data = try await UnixServerServiceTransport(socketPath: peer.path).exchange(
      Data("{}".utf8), timeout: 1)
    XCTAssertEqual(String(decoding: data, as: UTF8.self), "{\"type\":\"ok\"}")
  }

  func testLegacyAttachFirstIsUnsupportedPromptly() async throws {
    let peer = try Peer { fd in
      let reply = "{\"type\":\"error\",\"message\":\"attach first\"}\n"
      _ = reply.withCString { write(fd, $0, strlen($0)) }
      var byte: UInt8 = 0
      _ = read(fd, &byte, 1)
    }
    defer { peer.wait() }
    do {
      _ = try await ServerServiceClient(
        transport: UnixServerServiceTransport(socketPath: peer.path)
      ).handshake()
      XCTFail("accepted terminal-only server")
    } catch { XCTAssertEqual(error as? ServerServiceError, .unsupported) }
  }

  func testTimeoutClosesSocket() async throws {
    let peer = try Peer { fd in
      var byte: UInt8 = 0
      _ = read(fd, &byte, 1)
    }
    defer { peer.wait() }
    do {
      _ = try await UnixServerServiceTransport(socketPath: peer.path).exchange(
        Data("{}".utf8), timeout: 0.05)
      XCTFail("did not time out")
    } catch { XCTAssertEqual(error as? ServerServiceError, .timeout) }
  }

  func testCancellationClosesSocket() async throws {
    let peer = try Peer { fd in
      var byte: UInt8 = 0
      _ = read(fd, &byte, 1)
    }
    defer { peer.wait() }
    let task = Task {
      try await UnixServerServiceTransport(socketPath: peer.path).exchange(
        Data("{}".utf8), timeout: 30)
    }
    try await Task.sleep(for: .milliseconds(50))
    task.cancel()
    do {
      _ = try await task.value
      XCTFail("did not cancel")
    } catch { XCTAssertTrue(error is CancellationError) }
  }

  func testCancellationWakesABlockedReadWithoutWaitingForTheTimeout() async throws {
    let peer = try Peer { fd in
      var byte: UInt8 = 0
      _ = read(fd, &byte, 1)
    }
    defer { peer.wait() }
    let task = Task {
      try await UnixServerServiceTransport(socketPath: peer.path).exchange(
        Data("{}".utf8), timeout: 30)
    }
    try await Task.sleep(for: .milliseconds(100))
    let cancelledAt = ContinuousClock.now
    task.cancel()
    do {
      _ = try await task.value
      XCTFail("did not cancel")
    } catch { XCTAssertTrue(error is CancellationError) }
    XCTAssertLessThan(ContinuousClock.now - cancelledAt, .seconds(1))
  }

  func testAlreadyCancelledTaskNeverConnects() async throws {
    let task = Task {
      while !Task.isCancelled { await Task.yield() }
      return try await UnixServerServiceTransport(socketPath: "/nonexistent/ibudo.sock").exchange(
        Data("{}".utf8), timeout: 1)
    }
    task.cancel()
    do {
      _ = try await task.value
      XCTFail("did not cancel")
    } catch { XCTAssertTrue(error is CancellationError) }
  }

  func testCancellingWhileCompletingLeaksNoDescriptors() async throws {
    let before = openDescriptorCount()
    for round in 0..<200 {
      let task = Task {
        try await UnixServerServiceTransport(socketPath: "/nonexistent/ibudo.sock").exchange(
          Data("{}".utf8), timeout: 1)
      }
      if round % 2 == 0 { await Task.yield() }
      task.cancel()
      do {
        _ = try await task.value
        XCTFail("connected to a missing socket")
      } catch {
        // The race ends in either cancellation or the failed connect. Both release the wake pipe.
        XCTAssertTrue(error is CancellationError || error is ServerServiceError, "\(error)")
      }
    }
    for _ in 0..<10 {
      let peer = try Peer { fd in
        var byte: UInt8 = 0
        _ = read(fd, &byte, 1)
      }
      let task = Task {
        try await UnixServerServiceTransport(socketPath: peer.path).exchange(
          Data("{}".utf8), timeout: 30)
      }
      try await Task.sleep(for: .milliseconds(10))
      task.cancel()
      _ = try? await task.value
      peer.wait()
    }
    // Leaked wake pipes would add two descriptors per exchange.
    XCTAssertLessThan(openDescriptorCount() - before, 8)
  }

  private func openDescriptorCount() -> Int {
    (0..<4096).filter { fcntl(Int32($0), F_GETFD) != -1 }.count
  }

  func testOversizedResponse() async throws {
    let peer = try Peer { fd in
      let bytes = [UInt8](repeating: 65, count: 8192)
      for _ in 0..<300 {
        if bytes.withUnsafeBytes({ write(fd, $0.baseAddress, $0.count) }) <= 0 { break }
      }
    }
    defer { peer.wait() }
    do {
      _ = try await UnixServerServiceTransport(socketPath: peer.path).exchange(
        Data("{}".utf8), timeout: 10)
      XCTFail("accepted oversized response")
    } catch { XCTAssertEqual(error as? ServerServiceError, .tooLarge) }
  }
}
