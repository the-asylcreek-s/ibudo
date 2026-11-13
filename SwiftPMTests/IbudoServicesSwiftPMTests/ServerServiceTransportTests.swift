import Darwin
import Foundation
import IbudoCore
import XCTest

@testable import IbudoServices

final class ServerServiceTransportTests: XCTestCase {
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
        Data("{}".utf8), timeout: 1)
      XCTFail("accepted oversized response")
    } catch { XCTAssertEqual(error as? ServerServiceError, .tooLarge) }
  }
}
