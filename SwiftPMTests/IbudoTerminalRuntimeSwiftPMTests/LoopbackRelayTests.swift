import Darwin
import Foundation
import IbudoCore
import IbudoServices
import Testing

@testable import IbudoTerminalRuntime

/// Uses OS-chosen loopback ports only, so nothing here collides with a real service, a parallel
/// test, or another checkout's run.
@Suite(.serialized)
struct LoopbackRelayTests {
  private final class DescriptorOwner {
    let descriptor: Int32
    init(_ descriptor: Int32) { self.descriptor = descriptor }
    deinit { Darwin.close(descriptor) }
  }

  private struct Refused: Error {}

  /// Hands out one end of a socketpair and echoes whatever arrives on the other end.
  private static func echoStream(_ target: RelayTarget) throws -> RelayStream {
    var pair: [Int32] = [0, 0]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw Refused() }
    let server = pair[1]
    Thread {
      var buffer = [UInt8](repeating: 0, count: 4096)
      while true {
        let count = Darwin.read(server, &buffer, buffer.count)
        guard count > 0 else { break }
        _ = Darwin.write(server, buffer, count)
      }
      Darwin.close(server)
    }.start()
    return RelayStream(descriptor: pair[0], owner: DescriptorOwner(pair[0]))
  }

  private static func freePort() throws -> UInt16 {
    let probe = LoopbackRelay { _ in throw Refused() }
    defer { probe.close() }
    return try probe.localPort(for: .loopback(host: "localhost", port: 1))
  }

  private static func connect(to port: UInt16) throws -> Int32 {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)
    let result = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard result == 0 else {
      Darwin.close(descriptor)
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    return descriptor
  }

  /// The host's port behind a local port on a route, or nil when the URL stays as it is.
  private static func ownerPort(
    _ relay: LoopbackRelay, forLocal port: UInt16, sshPaneID: String?
  ) -> UInt16? {
    let url = URL(string: "http://localhost:\(port)")!
    let owner = relay.ownerURL(url, sshPaneID: sshPaneID)
    return owner == url ? nil : owner.port.flatMap(UInt16.init(exactly:))
  }

  private static func readAll(_ descriptor: Int32) -> Int {
    var buffer = [UInt8](repeating: 0, count: 4096)
    return Darwin.read(descriptor, &buffer, buffer.count)
  }

  /// Holds the target's port for the life of the process, so every relay asked for `target`
  /// listens on a spare port the OS chose.
  private static let occupied = LoopbackRelay { _ in throw Refused() }
  private static let target = RelayTarget.loopback(
    host: "localhost",
    port: (try? occupied.localPort(for: .loopback(host: "localhost", port: 1))) ?? 1)

  @Test func echoesBytesAndReusesTheListener() throws {
    let relay = LoopbackRelay(openStream: { try Self.echoStream($0) })
    defer { relay.close() }
    let port = try relay.localPort(for: Self.target)
    #expect(try relay.localPort(for: Self.target) == port)
    let client = try Self.connect(to: port)
    defer { Darwin.close(client) }
    #expect(Darwin.write(client, "hello", 5) == 5)
    var buffer = [UInt8](repeating: 0, count: 16)
    #expect(Darwin.read(client, &buffer, 16) == 5)
    #expect(String(decoding: buffer.prefix(5), as: UTF8.self) == "hello")
    // Half-close reaches the echo end, which then closes: the client sees EOF.
    shutdown(client, SHUT_WR)
    #expect(Darwin.read(client, &buffer, 16) == 0)
  }

  @Test func usesASparePortWhenTheOwnerPortIsTaken() throws {
    let occupied = LoopbackRelay { _ in throw Refused() }
    defer { occupied.close() }
    let takenPort = try occupied.localPort(for: .loopback(host: "localhost", port: 1))
    let relay = LoopbackRelay(openStream: { try Self.echoStream($0) })
    defer { relay.close() }
    let local = try relay.localPort(for: .loopback(host: "localhost", port: takenPort))
    #expect(local != takenPort)
    #expect(Self.ownerPort(relay, forLocal: local, sshPaneID: nil) == takenPort)
    #expect(Self.ownerPort(relay, forLocal: takenPort, sshPaneID: nil) == nil)
  }

  @Test func usesTheOwnerPortWhenFree() throws {
    let port = try Self.freePort()
    let relay = LoopbackRelay(openStream: { try Self.echoStream($0) })
    defer { relay.close() }
    #expect(try relay.localPort(for: .loopback(host: "localhost", port: port)) == port)
    #expect(Self.ownerPort(relay, forLocal: port, sshPaneID: nil) == nil)
  }

  @Test func failedOpenClosesTheClient() throws {
    let relay = LoopbackRelay { _ in throw Refused() }
    defer { relay.close() }
    let client = try Self.connect(to: try relay.localPort(for: Self.target))
    defer { Darwin.close(client) }
    #expect(Self.readAll(client) == 0)
  }

  @Test func closeStopsListeningAndEndsConnections() throws {
    let relay = LoopbackRelay(openStream: { try Self.echoStream($0) })
    let port = try relay.localPort(for: Self.target)
    let client = try Self.connect(to: port)
    defer { Darwin.close(client) }
    #expect(Darwin.write(client, "x", 1) == 1)
    #expect(Self.readAll(client) == 1)
    relay.close()
    #expect(Self.readAll(client) <= 0)
    #expect(throws: Error.self) { try Self.connect(to: port) }
    #expect(throws: LoopbackRelayError.closed) { try relay.localPort(for: Self.target) }
  }

  @Test func closingAnSSHPaneReleasesOnlyItsListeners() throws {
    let relay = LoopbackRelay(openStream: { try Self.echoStream($0) })
    defer { relay.close() }
    let target = RelayTarget.ssh(paneID: "removed", host: "localhost", port: Self.target.port)
    let activeTarget = RelayTarget.ssh(
      paneID: "removed", host: "localhost", port: try Self.freePort())
    let other = RelayTarget.ssh(paneID: "other", host: "localhost", port: Self.target.port)
    let released = try relay.localPort(for: target)
    let active = try relay.localPort(for: activeTarget)
    let remaining = try [relay.localPort(for: other), relay.localPort(for: Self.target)]
    let client = try Self.connect(to: active)
    defer { Darwin.close(client) }
    #expect(Darwin.write(client, "x", 1) == 1)
    #expect(Self.readAll(client) == 1)
    #expect(Self.ownerPort(relay, forLocal: released, sshPaneID: "removed") == target.port)

    relay.closeSSHPane("removed")

    #expect(Self.readAll(client) == 0)
    // A browser pane can outlive its SSH pane and still has to report the host's port.
    #expect(Self.ownerPort(relay, forLocal: released, sshPaneID: "removed") == target.port)
    let rebound = LoopbackRelay { _ in throw Refused() }
    defer { rebound.close() }
    #expect(try rebound.localPort(for: .loopback(host: "localhost", port: released)) == released)
    for port in remaining {
      let survivor = try Self.connect(to: port)
      Darwin.close(survivor)
    }
    let reopened = try relay.localPort(for: target)
    #expect(reopened != released)
    #expect(Self.ownerPort(relay, forLocal: reopened, sshPaneID: "removed") == target.port)
  }

  @Test func connectionsBeyondTheCapAreClosed() async throws {
    let relay = LoopbackRelay(openStream: { try Self.echoStream($0) })
    defer { relay.close() }
    let port = try relay.localPort(for: Self.target)
    var held: [Int32] = []
    defer { for client in held { Darwin.close(client) } }
    for _ in 0..<LoopbackRelay.maxConnectionsPerListener {
      let client = try Self.connect(to: port)
      held.append(client)
      #expect(Darwin.write(client, "x", 1) == 1)
      #expect(Self.readAll(client) == 1)
    }
    let extra = try Self.connect(to: port)
    defer { Darwin.close(extra) }
    #expect(Self.readAll(extra) <= 0)
  }

  private static func readHTTPResponse(_ descriptor: Int32) -> String {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
      let count = Darwin.read(descriptor, &buffer, buffer.count)
      guard count > 0 else { break }
      data.append(contentsOf: buffer[0..<count])
    }
    return String(decoding: data, as: UTF8.self)
  }

  @Test func refusedOpenReturns502WithFixedMessageAndNoRequestLeak() throws {
    let target = RelayTarget.ssh(paneID: "ssh-1", host: "localhost", port: 3000)
    let relay = LoopbackRelay { _ in
      throw ServerServiceError.remote(
        code: "relay_forward_failed", message: "secret-stderr-must-not-appear")
    }
    defer { relay.close() }
    let port = try relay.localPort(for: target)
    let client = try Self.connect(to: port)
    defer { Darwin.close(client) }
    let request = "GET /secret-path?token=xyz HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer topsecret\r\n\r\n"
    _ = request.withCString { Darwin.write(client, $0, request.utf8.count) }
    let response = Self.readHTTPResponse(client)
    #expect(response.hasPrefix("HTTP/1.1 502 Bad Gateway\r\n"))
    #expect(
      response.contains("The SSH relay to port 3000 could not start."))
    #expect(!response.contains("secret-path"))
    #expect(!response.contains("topsecret"))
    #expect(!response.contains("secret-stderr"))
  }

  @Test func disconnectedSSHReturns502NoConnectionMessage() throws {
    let target = RelayTarget.ssh(paneID: "ssh-1", host: "localhost", port: 4000)
    let relay = LoopbackRelay { _ in
      throw ServerServiceError.remote(code: "relay_no_connection", message: "")
    }
    defer { relay.close() }
    let port = try relay.localPort(for: target)
    let client = try Self.connect(to: port)
    defer { Darwin.close(client) }
    let request = "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
    _ = request.withCString { Darwin.write(client, $0, request.utf8.count) }
    let response = Self.readHTTPResponse(client)
    #expect(response.hasPrefix("HTTP/1.1 502 Bad Gateway\r\n"))
    #expect(response.contains("This pane's SSH connection is not connected."))
  }

  @Test func samePortOnOwnerAndSSHHostUseSeparateListeners() throws {
    let port = try Self.freePort()
    let relay = LoopbackRelay(openStream: { try Self.echoStream($0) })
    defer { relay.close() }
    let ownerLocal = try relay.localPort(for: .loopback(host: "localhost", port: port))
    let sshLocal = try relay.localPort(for: .ssh(paneID: "ssh-1", host: "localhost", port: port))
    #expect(ownerLocal == port)
    #expect(sshLocal != port)
    #expect(Self.ownerPort(relay, forLocal: sshLocal, sshPaneID: "ssh-1") == port)
    // Another host's spare port is an ordinary port on this route.
    #expect(Self.ownerPort(relay, forLocal: sshLocal, sshPaneID: "ssh-2") == nil)
    #expect(Self.ownerPort(relay, forLocal: sshLocal, sshPaneID: nil) == nil)
  }

  private final class HostRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    var hosts: [String] { lock.withLock { recorded } }

    func record(_ target: RelayTarget) {
      guard case .loopback(let host, _) = target else { return }
      lock.withLock { recorded.append(host) }
    }
  }

  private static func url(_ text: String) throws -> URL {
    try #require(URL(string: text))
  }

  @Test func loopbackAddressesEachOpenTheirOwnHost() throws {
    let port = try Self.freePort()
    let recorder = HostRecorder()
    let relay = LoopbackRelay { target in
      recorder.record(target)
      return try Self.echoStream(target)
    }
    defer { relay.close() }
    let locals = try ["http://127.0.0.1:\(port)", "http://[::1]:\(port)"].map {
      try relay.localPort(for: try #require(RelayTarget(url: Self.url($0))))
    }
    #expect(Set(locals).count == 2)
    for local in locals {
      let client = try Self.connect(to: local)
      defer { Darwin.close(client) }
      #expect(Darwin.write(client, "x", 1) == 1)
      #expect(Self.readAll(client) == 1)
    }
    #expect(recorder.hosts == ["127.0.0.1", "::1"])
  }

  @Test func localhostSharesAnExactRelayButNotTheReverse() throws {
    let relay = LoopbackRelay(openStream: { try Self.echoStream($0) })
    defer { relay.close() }
    let shared = try Self.freePort()
    let exact = try relay.localPort(for: .loopback(host: "127.0.0.1", port: shared))
    #expect(try relay.localPort(for: .loopback(host: "localhost", port: shared)) == exact)
    // Another route's relay is not shared.
    #expect(
      try relay.localPort(for: .ssh(paneID: "ssh-1", host: "localhost", port: shared)) != exact)

    let named = try Self.freePort()
    let wide = try relay.localPort(for: .loopback(host: "localhost", port: named))
    #expect(try relay.localPort(for: .loopback(host: "127.0.0.1", port: named)) != wide)
  }

  @Test func ipv6RelaysMapBackToTheirAddress() throws {
    let relay = LoopbackRelay { _ in throw Refused() }
    defer { relay.close() }
    let own = try Self.freePort()
    #expect(try relay.localPort(for: .loopback(host: "::1", port: own)) == own)
    #expect(
      try relay.ownerURL(Self.url("http://localhost:\(own)/a?b"), sshPaneID: nil)
        == Self.url("http://[::1]:\(own)/a?b"))
    let spare = try relay.localPort(for: .loopback(host: "::1", port: Self.target.port))
    #expect(
      try relay.ownerURL(Self.url("http://localhost:\(spare)/a"), sshPaneID: nil)
        == Self.url("http://[::1]:\(Self.target.port)/a"))
  }
}
