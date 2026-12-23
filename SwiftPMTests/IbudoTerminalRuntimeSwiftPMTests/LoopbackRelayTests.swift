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

  /// A scan that found two servers sharing each port, one per loopback address.
  private static func split(_ ports: UInt16...) -> LocalPortSnapshot {
    LocalPortSnapshot(
      status: .ready,
      listeners: ports.flatMap { port in
        ["127.0.0.1", "::1"].enumerated().map { pid, address in
          LocalPortListener(
            port: Int(port), pid: pid + 1, endpoints: [LocalPortEndpoint(address: address)])
        }
      })
  }

  @Test(arguments: [
    ["127.0.0.1", "localhost", "[::1]"], ["localhost", "127.0.0.1", "[::1]"],
    ["[::1]", "127.0.0.1", "localhost"],
  ])
  func oneServerKeepsItsPortForEverySpelling(hosts: [String]) throws {
    let relay = LoopbackRelay { _ in throw Refused() }
    defer { relay.close() }
    let (opened, forwarded) = (try Self.freePort(), try Self.freePort())
    #expect(
      relay.setForwards([.loopback(host: "::1", port: forwarded)], sshPaneID: nil) == [])
    for host in hosts {
      for port in [opened, forwarded] {
        let target = try #require(RelayTarget(url: Self.url("http://\(host):\(port)")))
        #expect(try relay.localPort(for: target) == port)
      }
    }
  }

  private final class ScannedRelay {
    let recorder = HostRecorder()
    let relay: LoopbackRelay
    init() {
      let recorder = recorder
      relay = LoopbackRelay { target in
        recorder.record(target)
        return try LoopbackRelayTests.echoStream(target)
      }
    }
    deinit { relay.close() }

    func local(_ host: String, _ port: UInt16) throws -> UInt16 {
      try relay.localPort(for: .loopback(host: host, port: port))
    }
    /// The host a new connection to `local` dials.
    func dialed(from local: UInt16) throws -> String? {
      let client = try LoopbackRelayTests.connect(to: local)
      defer { Darwin.close(client) }
      #expect(Darwin.write(client, "x", 1) == 1)
      #expect(LoopbackRelayTests.readAll(client) == 1)
      return recorder.hosts.last
    }
    func oneServer() { relay.learnPorts(from: LocalPortSnapshot(status: .empty), sshPaneID: nil) }
    func twoServers(_ port: UInt16) { relay.learnPorts(from: split(port), sshPaneID: nil) }
  }

  @Test(arguments: ["127.0.0.1", "localhost", "::1"], [false, true])
  func anOpenPageKeepsItsPortAndServerWhenScansChange(host: String, forwarded: Bool) throws {
    let scanned = ScannedRelay()
    let port = try Self.freePort()
    if forwarded {
      #expect(
        scanned.relay.setForwards([.loopback(host: host, port: port)], sshPaneID: nil) == [])
    }
    #expect(try scanned.local(host, port) == port)
    #expect(try scanned.dialed(from: port) == "localhost")
    // A link in the page can spell it another way.
    for other in ["localhost", "127.0.0.1", "::1"] {
      #expect(try scanned.local(other, port) == port)
    }
    for _ in 1...2 {
      scanned.twoServers(port)
      for spelling in [host, "localhost", "127.0.0.1", "::1"] {
        #expect(try scanned.local(spelling, port) == port)
      }
      #expect(try scanned.dialed(from: port) == host)
      scanned.oneServer()
      #expect(try scanned.local(host, port) == port)
      #expect(try scanned.dialed(from: port) == "localhost")
    }
  }

  @Test func aSpellingFirstOpenedWhileTwoServersRunReachesItsOwn() throws {
    let scanned = ScannedRelay()
    let port = try Self.freePort()
    scanned.twoServers(port)
    let locals = try ["::1", "localhost", "127.0.0.1"].map { try scanned.local($0, port) }
    #expect(locals[0] == port)
    #expect(Set(locals).count == 3)
    #expect(
      try locals.map { try scanned.dialed(from: $0) } == ["::1", "localhost", "127.0.0.1"])
    // The other server quits: every page stays where it is.
    scanned.oneServer()
    #expect(try ["::1", "localhost", "127.0.0.1"].map { try scanned.local($0, port) } == locals)
  }

  @Test func aPageThatTakesOverAForwardLeavesLocalhostToTheHost() throws {
    let scanned = ScannedRelay()
    let port = try Self.freePort()
    #expect(scanned.relay.setForwards([.loopback(host: "::1", port: port)], sshPaneID: nil) == [])
    #expect(try scanned.local("::1", port) == port)
    #expect(
      scanned.relay.ownerURL(try Self.url("http://localhost:\(port)/"), sshPaneID: nil)
        == (try Self.url("http://[::1]:\(port)/")))
    scanned.twoServers(port)
    let localhost = try scanned.local("localhost", port)
    #expect(localhost != port)
    #expect(try scanned.dialed(from: localhost) == "localhost")
  }

  @Test func aListenerSharedByAllSpellingsClosesOnce() throws {
    let relay = LoopbackRelay { _ in throw Refused() }
    let port = try Self.freePort()
    for host in ["127.0.0.1", "localhost", "::1"] {
      #expect(
        try relay.localPort(for: .ssh(paneID: "ssh-1", host: host, port: port)) == port)
    }
    relay.closeSSHPane("ssh-1")
    #expect(!Self.isListening(port))
    for host in ["127.0.0.1", "localhost"] {
      #expect(try relay.localPort(for: .loopback(host: host, port: port)) == port)
    }
    relay.close()
    #expect(!Self.isListening(port))
  }

  @Test func aConnectionThatWaitedForTheScanDialsTheServerItFound() async throws {
    let (dialed, continuation) = AsyncStream.makeStream(of: RelayTarget.self)
    let relay = LoopbackRelay { target in
      continuation.yield(target)
      return try Self.echoStream(target)
    }
    defer { relay.close() }
    let port = try Self.freePort()
    let hold = relay.holdConnections(sshPaneID: nil, limit: .seconds(30))
    let client = try Self.connect(
      to: try relay.localPort(for: .loopback(host: "127.0.0.1", port: port)))
    defer { Darwin.close(client) }
    relay.learnPorts(from: Self.split(port), sshPaneID: nil)
    hold.cancel()
    var targets = dialed.makeAsyncIterator()
    #expect(await targets.next() == .loopback(host: "127.0.0.1", port: port))
  }

  @Test func loopbackAddressesEachOpenTheirOwnHost() throws {
    let port = try Self.freePort()
    let recorder = HostRecorder()
    let relay = LoopbackRelay { target in
      recorder.record(target)
      return try Self.echoStream(target)
    }
    defer { relay.close() }
    relay.learnPorts(from: Self.split(port), sshPaneID: nil)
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

  @Test func ipv6RelaysMapBackToTheirAddress() throws {
    let relay = LoopbackRelay { _ in throw Refused() }
    defer { relay.close() }
    let own = try Self.freePort()
    relay.learnPorts(from: Self.split(own, Self.target.port), sshPaneID: nil)
    #expect(try relay.localPort(for: .loopback(host: "::1", port: own)) == own)
    #expect(
      try relay.ownerURL(Self.url("http://localhost:\(own)/a?b"), sshPaneID: nil)
        == Self.url("http://[::1]:\(own)/a?b"))
    let spare = try relay.localPort(for: .loopback(host: "::1", port: Self.target.port))
    #expect(
      try relay.ownerURL(Self.url("http://localhost:\(spare)/a"), sshPaneID: nil)
        == Self.url("http://[::1]:\(Self.target.port)/a"))
  }

  private static func forward(_ port: UInt16) -> RelayTarget {
    .loopback(host: "localhost", port: port)
  }

  private static func isListening(_ port: UInt16) -> Bool {
    guard let client = try? connect(to: port) else { return false }
    Darwin.close(client)
    return true
  }

  /// Whether the echo answers within `milliseconds`.
  private static func answers(_ client: Int32, within milliseconds: Int32) -> Bool {
    var ready = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
    return poll(&ready, 1, milliseconds) > 0
  }

  @Test func forwardsTakeNoSparePort() throws {
    let other = LoopbackRelay { _ in throw Refused() }
    defer { other.close() }
    let port = try Self.freePort()
    #expect(try other.localPort(for: Self.forward(port)) == port)
    let relay = LoopbackRelay { _ in throw Refused() }
    defer { relay.close() }
    #expect(relay.setForwards([Self.forward(port)], sshPaneID: nil) == [port])
    // A target someone already reached on a spare port stays there.
    let spare = try relay.localPort(for: Self.forward(port))
    #expect(spare != port)
    other.close()
    #expect(relay.setForwards([Self.forward(port)], sshPaneID: nil) == [port])
  }

  @Test func aPortServedOnItsOwnNumberIsNotTaken() throws {
    let relay = LoopbackRelay { _ in throw Refused() }
    defer { relay.close() }
    let port = try Self.freePort()
    _ = try relay.localPort(for: Self.forward(port))
    #expect(relay.setForwards([.loopback(host: "::1", port: port)], sshPaneID: nil) == [])
    #expect(relay.reachedPorts().map(\.port) == [port])
  }

  @Test func aForwardedIPv6PortKeepsALocalhostURL() throws {
    let relay = LoopbackRelay { _ in throw Refused() }
    defer { relay.close() }
    let port = try Self.freePort()
    relay.learnPorts(from: Self.split(port), sshPaneID: nil)
    let ipv6 = RelayTarget.loopback(host: "::1", port: port)
    let url = try Self.url("http://localhost:\(port)/")
    #expect(relay.setForwards([ipv6], sshPaneID: nil) == [])
    #expect(try relay.localPort(for: Self.forward(port)) == port)
    #expect(relay.ownerURL(url, sshPaneID: nil) == url)
    // Asking for the address itself maps back to it.
    let exact = try relay.localPort(for: ipv6)
    #expect(exact != port)
    #expect(
      relay.ownerURL(try Self.url("http://localhost:\(exact)/"), sshPaneID: nil)
        == (try Self.url("http://[::1]:\(port)/")))
  }

  @Test func staleForwardsCloseAndAskedForListenersStay() throws {
    let relay = LoopbackRelay(openStream: { try Self.echoStream($0) })
    defer { relay.close() }
    let stale = try Self.freePort()
    let asked = try Self.freePort()
    let owned = RelayTarget.ssh(paneID: "ssh-1", host: "::1", port: try Self.freePort())
    #expect(relay.setForwards([Self.forward(stale), Self.forward(asked)], sshPaneID: nil) == [])
    #expect(relay.setForwards([owned], sshPaneID: "ssh-1") == [])
    #expect(try relay.localPort(for: Self.forward(asked)) == asked)
    let client = try Self.connect(to: stale)
    defer { Darwin.close(client) }
    #expect(Darwin.write(client, "x", 1) == 1)
    #expect(Self.readAll(client) == 1)

    #expect(relay.setForwards([], sshPaneID: nil) == [])
    #expect(Self.readAll(client) <= 0)
    #expect(!Self.isListening(stale))
    #expect(Self.isListening(asked))
    #expect(Self.isListening(owned.port))
    let ipv6 = try Self.url("http://localhost:\(owned.port)/")
    #expect(relay.ownerURL(ipv6, sshPaneID: "ssh-1") == ipv6)

    relay.dropForwards(keeping: [nil])
    #expect(!Self.isListening(owned.port))
    #expect(Self.isListening(asked))
  }

  @Test func aPortClosedAMomentAgoIsFree() throws {
    let port = try Self.freePort()
    for _ in 0..<2 {
      let relay = LoopbackRelay(openStream: { try Self.echoStream($0) })
      #expect(relay.setForwards([Self.forward(port)], sshPaneID: nil) == [])
      let client = try Self.connect(to: port)
      #expect(Darwin.write(client, "x", 1) == 1)
      #expect(Self.readAll(client) == 1)
      // This end closes first, which leaves the port in TIME_WAIT.
      relay.close()
      #expect(Self.readAll(client) <= 0)
      Darwin.close(client)
    }
    let ordinary = LoopbackRelay { _ in throw Refused() }
    defer { ordinary.close() }
    #expect(try ordinary.localPort(for: Self.forward(port)) == port)
  }

  @Test func heldConnectionsWaitForTheirRoute() throws {
    let relay = LoopbackRelay(openStream: { try Self.echoStream($0) })
    defer { relay.close() }
    let port = try relay.localPort(for: Self.target)
    let ssh = try relay.localPort(for: .ssh(paneID: "ssh-1", host: "localhost", port: 3000))
    let hold = relay.holdConnections(sshPaneID: nil, limit: .seconds(30))
    let held = try Self.connect(to: port)
    defer { Darwin.close(held) }
    #expect(Darwin.write(held, "x", 1) == 1)
    let other = try Self.connect(to: ssh)
    defer { Darwin.close(other) }
    #expect(Darwin.write(other, "x", 1) == 1)
    #expect(Self.readAll(other) == 1)
    #expect(!Self.answers(held, within: 100))
    hold.cancel()
    #expect(Self.readAll(held) == 1)
  }

  @Test func aHoldEndsAtItsLimit() throws {
    let relay = LoopbackRelay(openStream: { try Self.echoStream($0) })
    defer { relay.close() }
    let port = try relay.localPort(for: Self.target)
    _ = relay.holdConnections(sshPaneID: nil, limit: .milliseconds(100))
    let client = try Self.connect(to: port)
    defer { Darwin.close(client) }
    #expect(Darwin.write(client, "x", 1) == 1)
    #expect(Self.readAll(client) == 1)
  }

  @Test func closingARelayOrItsSSHPaneEndsItsHolds() async {
    let relay = LoopbackRelay { _ in throw Refused() }
    let pane = relay.holdConnections(sshPaneID: "ssh-1", limit: .seconds(30))
    let owner = relay.holdConnections(sshPaneID: nil, limit: .seconds(30))
    relay.closeSSHPane("ssh-1")
    #expect(pane.isCancelled)
    #expect(!owner.isCancelled)
    relay.close()
    #expect(owner.isCancelled)
    #expect(relay.holdConnections(sshPaneID: nil, limit: .seconds(30)).isCancelled)
    await pane.value
    await owner.value
  }
}
