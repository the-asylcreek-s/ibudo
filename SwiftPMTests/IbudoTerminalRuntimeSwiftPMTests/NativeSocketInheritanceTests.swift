import Darwin
import Foundation
import GhosttyTerminal
import IbudoCore
import IbudoServices
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct NativeSocketInheritanceTests {
  @Test(arguments: [false, true])
  func connectedPrivateSocketCannotBeUsedByForkedTerminal(service: Bool) async throws {
    let peer = try PrivateSocketPeer()
    let request: Task<Data, Error>?
    let viewer: LocalServerConnection?
    if service {
      request = Task.detached {
        try await UnixServerServiceTransport(socketPath: peer.path).exchange(
          Data("{}".utf8), timeout: 5)
      }
      viewer = nil
    } else {
      request = nil
      viewer = try LocalServerConnection(path: peer.path)
    }
    defer {
      request?.cancel()
      viewer?.stop()
    }
    let accepted = await peer.acceptConnection()
    try #require(accepted >= 0)
    defer { Darwin.close(accepted) }
    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    setsockopt(accepted, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    let privateFD = try #require(connectedSocket(to: peer.path))
    #expect(fcntl(privateFD, F_GETFD) & FD_CLOEXEC != 0)
    let output = PrivateSocketOutput()
    let bridge = BoundedSSHTerminalOutputBridge(deliver: {
      output.append($0)
      return true
    })
    let script = """
      import socket, sys
      try:
          endpoint = socket.socket(fileno=int(sys.argv[1]))
          inherited = endpoint.getpeername() == sys.argv[2]
      except OSError:
          inherited = False
      print('PRIVATE_INHERITED' if inherited else 'PRIVATE_CLOSED', flush=True)
      """
    let launch = SSHTerminalLaunchRequest(
      workspaceTabID: "inheritance-tab", paneContentID: "inheritance-pane", paneIndex: 0,
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.invalid"),
      argv: SSHInvocation(
        executable: "/usr/bin/python3", arguments: ["-c", script, String(privateFD), peer.path]),
      generation: SSHProcessGeneration())
    let terminal = try FoundationSSHTerminalSessionFactory().startSession(
      for: launch, terminalSession: InMemoryTerminalSession(write: { _ in }, resize: { _ in }),
      outputBridge: bridge, onExec: {}, onExit: { _ in })
    defer { terminal.close() }
    for _ in 0..<300 where !output.text.contains("PRIVATE_") {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(output.text.contains("PRIVATE_CLOSED"))
    #expect(!output.text.contains("PRIVATE_INHERITED"))
    // The parent's private connection still works after the child has executed.
    if let viewer { viewer.send(["proof": "parent"]) }
    var bytes = [UInt8](repeating: 0, count: 512)
    #expect(read(accepted, &bytes, bytes.count) > 0)
    if let request {
      let reply = Data("{\"type\":\"ok\"}\n".utf8)
      _ = reply.withUnsafeBytes { Darwin.write(accepted, $0.baseAddress, $0.count) }
      #expect(try await request.value == Data("{\"type\":\"ok\"}".utf8))
    }
  }

  private func connectedSocket(to path: String) -> Int32? {
    let descriptors = (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd")) ?? []
    for entry in descriptors {
      guard let descriptor = Int32(entry) else { continue }
      var address = sockaddr_un()
      var count = socklen_t(MemoryLayout<sockaddr_un>.size)
      let result = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(descriptor, $0, &count) }
      }
      guard result == 0, address.sun_family == sa_family_t(AF_UNIX) else { continue }
      let peer = withUnsafeBytes(of: address.sun_path) {
        String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
      }
      if peer == path { return descriptor }
    }
    return nil
  }
}

private final class PrivateSocketOutput: @unchecked Sendable {
  private let lock = NSLock()
  private var bytes = Data()
  var text: String { lock.withLock { String(decoding: bytes, as: UTF8.self) } }
  func append(_ data: Data) { lock.withLock { bytes.append(data) } }
}

final class PrivateSocketPeer: Sendable {
  let path: String
  let listener: Int32
  init(path: String = "/tmp/ibudo-private-" + UUID().uuidString) throws {
    self.path = path
    listener = socket(AF_UNIX, SOCK_STREAM, 0)
    try #require(listener >= 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8) + [0]) }
    let result = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    try #require(result == 0 && listen(listener, 1) == 0)
  }
  /// Waits on a GCD thread with a timeout, so a @MainActor caller can't block the main actor
  /// while the client it waits for still needs the cooperative pool to connect.
  func acceptConnection(timeoutMilliseconds: Int32 = 5_000) async -> Int32 {
    await withCheckedContinuation { continuation in
      DispatchQueue.global().async { [listener] in
        var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        let accepted = poll(&ready, 1, timeoutMilliseconds) == 1 ? accept(listener, nil, nil) : -1
        continuation.resume(returning: accepted)
      }
    }
  }
  deinit {
    Darwin.close(listener)
    unlink(path)
  }
}
