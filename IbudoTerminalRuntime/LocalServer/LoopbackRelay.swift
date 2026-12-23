import Darwin
import Foundation
import IbudoCore
import IbudoServices

/// A connected raw descriptor and whatever must stay alive to keep it open.
public struct RelayStream: @unchecked Sendable {
  public let descriptor: Int32
  public let owner: AnyObject

  public init(descriptor: Int32, owner: AnyObject) {
    self.descriptor = descriptor
    self.owner = owner
  }
}

public enum LoopbackRelayError: Error, Equatable {
  case closed
  case listenFailed(Int32)
}

/// Local TCP listeners on `127.0.0.1` that pipe each accepted connection through a relay stream.
/// Listeners are created on first use. SSH listeners can also be closed by pane.
public final class LoopbackRelay: @unchecked Sendable {
  static let maxConnectionsPerListener = 64

  /// A spare local port and the route that bound it: the owner (nil) or an SSH pane's host.
  private struct SparePort: Hashable {
    let local: UInt16
    let sshPaneID: String?
  }

  private final class Listener: @unchecked Sendable {
    let descriptor: Int32
    let wakeRead: Int32
    let wakeWrite: Int32
    let port: UInt16
    var target: RelayTarget
    let exited = DispatchSemaphore(value: 0)
    var connectionCount = 0
    /// Opened ahead of a page and not asked for since, so it closes when no page needs it.
    var isForward = false

    init(
      descriptor: Int32, wakeRead: Int32, wakeWrite: Int32, port: UInt16, target: RelayTarget
    ) {
      self.descriptor = descriptor
      self.wakeRead = wakeRead
      self.wakeWrite = wakeWrite
      self.port = port
      self.target = target
    }
  }

  private final class Connection: @unchecked Sendable {
    let client: Int32
    let listener: Listener
    var stream: RelayStream?
    var task: Task<Void, Never>?
    var runningPumps = 0
    var finished = false

    init(client: Int32, listener: Listener) {
      self.client = client
      self.listener = listener
    }
  }

  private let openStream: @Sendable (RelayTarget) async throws -> RelayStream
  private let lock = NSLock()
  private var listeners: [RelayTarget: Listener] = [:]
  /// What a local port stands for, when the URL alone no longer says it. Kept when an SSH pane
  /// closes: a later commit or reload must still map its URL back.
  private var ownerTargets: [SparePort: RelayTarget] = [:]
  private var connections: [ObjectIdentifier: Connection] = [:]
  /// New connections on a route (an SSH pane, or nil) wait for its task to end.
  private var holds: [String?: Task<Void, Never>] = [:]
  /// Ports that two servers share, by route, as the last scan found them. Only there does `::1` need
  /// a listener besides the one for `localhost` and `127.0.0.1`.
  private var splitPorts: [String?: Set<UInt16>] = [:]
  private var closed = false

  public init(openStream: @escaping @Sendable (RelayTarget) async throws -> RelayStream) {
    self.openStream = openStream
  }

  /// Learns from a finished scan of the route's host which ports two servers share.
  public func learnPorts(from snapshot: LocalPortSnapshot, sshPaneID: String?) {
    guard snapshot.status == .ready || snapshot.status == .empty else { return }
    let split = LocalPortURLPolicy.splitPorts(in: snapshot.listeners)
    lock.withLock { splitPorts[sshPaneID] = split }
  }

  /// The caller holds `lock`.
  private func isSplit(_ target: RelayTarget) -> Bool {
    splitPorts[target.sshPaneID]?.contains(target.port) == true
  }

  /// The address to dial for a listener. An SSH host resolves `localhost` itself, often to `::1`
  /// first, so it is not used where another server answers there. The caller holds `lock`.
  private func dialed(_ target: RelayTarget) -> RelayTarget {
    guard isSplit(target) else { return target.on(host: "localhost") }
    return target.host == "::1" ? target : target.on(host: "127.0.0.1")
  }

  /// The local port that reaches `asked`. It is the owner's port when this Mac leaves it free.
  public func localPort(for asked: RelayTarget) throws -> UInt16 {
    lock.lock()
    defer { lock.unlock() }
    guard !closed else { throw LoopbackRelayError.closed }
    let target = asked.host == "::1" ? asked : asked.on(host: "localhost")
    if let existing = listeners[target] ?? sharedListener(for: target) {
      existing.isForward = false
      // A forward opened for `[::1]` names no URL until someone asks for that address.
      if existing.target.host == "::1" {
        ownerTargets[SparePort(local: existing.port, sshPaneID: target.sshPaneID)] = target
      }
      return existing.port
    }
    let listener = try Self.makeListener(
      on: Self.bindPreferred(target.port) ?? Self.bind(port: 0), for: target)
    serve(listener)
    return listener.port
  }

  /// The caller holds `lock`.
  private func serve(_ listener: Listener) {
    let target = listener.target
    listeners[target] = listener
    let spare = SparePort(local: listener.port, sshPaneID: target.sshPaneID)
    let asked = target.host == "::1" && !listener.isForward
    ownerTargets[spare] = listener.port != target.port || asked ? target : nil
    let thread = Thread { [self] in acceptLoop(listener) }
    thread.name = "ibudo.loopback-relay.accept"
    thread.start()
  }

  /// Forwards `targets` for one route, each on its own port number only, and closes the route's
  /// other forwards. Returns the ports this Mac cannot give.
  public func setForwards(_ targets: [RelayTarget], sshPaneID: String?) -> [UInt16] {
    let targets = lock.withLock {
      targets.map { $0.host == "::1" && isSplit($0) ? $0 : $0.on(host: "localhost") }
    }
    let wanted = Set(targets)
    stopListeners(
      lock.withLock { removeForwards { $0.sshPaneID == sshPaneID && !wanted.contains($0) } })
    lock.lock()
    defer { lock.unlock() }
    guard !closed else { return [] }
    var taken: Set<UInt16> = []
    for target in targets {
      let served = listeners.contains {
        $0.key.sshPaneID == sshPaneID && $0.key.port == target.port && $0.value.port == target.port
      }
      if served { continue }
      // A target already on a spare port keeps it: a URL out there names that port.
      guard listeners[target] == nil, let descriptor = Self.bindPreferred(target.port),
        let listener = try? Self.makeListener(on: descriptor, for: target)
      else {
        taken.insert(target.port)
        continue
      }
      listener.isForward = true
      serve(listener)
    }
    return taken.sorted()
  }

  /// Closes the forwards of every route not in `routes`. Returns whether there were any.
  @discardableResult
  public func dropForwards(keeping routes: Set<String?>) -> Bool {
    let dropped = lock.withLock { removeForwards { !routes.contains($0.sshPaneID) } }
    stopListeners(dropped)
    return !dropped.isEmpty
  }

  /// Each port a route reaches on its own number.
  public func reachedPorts() -> [(sshPaneID: String?, port: UInt16)] {
    lock.withLock {
      listeners.compactMap { target, listener in
        listener.port == target.port ? (target.sshPaneID, target.port) : nil
      }
    }
  }

  /// New connections on the route wait until the caller cancels the returned task, or `limit`
  /// passes. Closing the relay or the route's SSH pane ends the wait too.
  public func holdConnections(
    sshPaneID: String?, limit: Duration = .seconds(2)
  ) -> Task<Void, Never> {
    let hold = Task<Void, Never> { try? await Task.sleep(for: limit) }
    lock.withLock {
      if closed { hold.cancel() } else { holds[sshPaneID] = hold }
    }
    return hold
  }

  /// The listener on the port's own number that the other spelling opened, when one server answers
  /// both. `localhost` also takes over a forward to `::1`. The caller holds `lock`.
  private func sharedListener(for target: RelayTarget) -> Listener? {
    let other = target.on(host: target.host == "::1" ? "localhost" : "::1")
    guard let listener = listeners[other], listener.port == target.port,
      !isSplit(target) || (listener.isForward && other.host == "::1")
    else { return nil }
    if other.host == "::1" {
      listeners[other] = nil
      listeners[target] = listener
      listener.target = target
      ownerTargets[SparePort(local: listener.port, sshPaneID: target.sshPaneID)] = nil
    }
    return listener
  }

  /// The URL as the route's host knows it: a local port and `localhost` go back to the target's.
  public func ownerURL(_ url: URL, sshPaneID: String?) -> URL {
    guard let local = RelayTarget(url: url)?.port else { return url }
    let spare = SparePort(local: local, sshPaneID: sshPaneID)
    guard let target = lock.withLock({ ownerTargets[spare] }),
      var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return url }
    if target.port != local { components.port = Int(target.port) }
    if target.host == "::1", components.host?.lowercased() == "localhost" {
      components.host = "[::1]"
    }
    return components.url ?? url
  }

  public func close() {
    lock.lock()
    guard !closed else {
      lock.unlock()
      return
    }
    closed = true
    let listening = Array(listeners.values)
    listeners.removeAll()
    ownerTargets.removeAll()
    for hold in holds.values { hold.cancel() }
    holds.removeAll()
    lock.unlock()
    stopListeners(listening)
  }

  public func closeSSHPane(_ paneID: String) {
    let listening = lock.withLock {
      holds.removeValue(forKey: paneID)?.cancel()
      splitPorts[paneID] = nil
      let matching = listeners.filter { target, _ in target.sshPaneID == paneID }
      for target in matching.keys { listeners.removeValue(forKey: target) }
      return Array(matching.values)
    }
    stopListeners(listening)
  }

  /// The caller holds `lock`.
  private func removeForwards(where matches: (RelayTarget) -> Bool) -> [Listener] {
    let matching = listeners.filter { target, listener in listener.isForward && matches(target) }
    for target in matching.keys { listeners.removeValue(forKey: target) }
    return Array(matching.values)
  }

  private func stopListeners(_ listening: [Listener]) {
    guard !listening.isEmpty else { return }
    for listener in listening {
      var byte: UInt8 = 0
      _ = Darwin.write(listener.wakeWrite, &byte, 1)
      listener.exited.wait()
    }
    let stopped = Set(listening.map(ObjectIdentifier.init))
    lock.withLock {
      // `finish` removes the connection under the same lock before closing its descriptor.
      for connection in connections.values where stopped.contains(ObjectIdentifier(connection.listener)) {
        connection.task?.cancel()
        shutdown(connection.client, SHUT_RDWR)
        if let stream = connection.stream { shutdown(stream.descriptor, SHUT_RDWR) }
      }
    }
  }

  // MARK: Listener

  /// Takes over `descriptor`, and closes it on failure.
  private static func makeListener(
    on descriptor: Int32, for target: RelayTarget
  ) throws -> Listener {
    var cleanup = true
    defer { if cleanup { Darwin.close(descriptor) } }
    guard listen(descriptor, 128) == 0 else { throw LoopbackRelayError.listenFailed(errno) }
    guard fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else {
      throw LoopbackRelayError.listenFailed(errno)
    }
    var address = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let named = withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
    }
    guard named == 0 else { throw LoopbackRelayError.listenFailed(errno) }
    var wake: [Int32] = [0, 0]
    try NativeDescriptorInheritance.withCreationOrFork {
      guard pipe(&wake) == 0 else { throw LoopbackRelayError.listenFailed(errno) }
      for end in wake { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
    }
    cleanup = false
    return Listener(
      descriptor: descriptor, wakeRead: wake[0], wakeWrite: wake[1],
      port: UInt16(bigEndian: address.sin_port), target: target)
  }

  private static func makeSocket(family: Int32) throws -> Int32 {
    try NativeDescriptorInheritance.withCreationOrFork {
      let descriptor = socket(family, SOCK_STREAM, 0)
      guard descriptor >= 0 else { throw LoopbackRelayError.listenFailed(errno) }
      guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0 else {
        let code = errno
        Darwin.close(descriptor)
        throw LoopbackRelayError.listenFailed(code)
      }
      var enabled: Int32 = 1
      setsockopt(
        descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
      return descriptor
    }
  }

  /// `port` on `127.0.0.1`, or nil when this Mac uses it. SO_REUSEADDR takes a port closed a
  /// moment ago (TIME_WAIT), and on Darwin also succeeds beside a wildcard listener, so the wildcard
  /// is checked first. Neither check may `listen`: on a wildcard that raises the firewall prompt.
  private static func bindPreferred(_ port: UInt16) -> Int32? {
    guard isIPv6LoopbackFree(port),
      let wildcard = try? bind(port: port, to: INADDR_ANY, reusing: true)
    else { return nil }
    Darwin.close(wildcard)
    return try? bind(port: port, reusing: true)
  }

  private static func bind(
    port: UInt16, to host: in_addr_t = INADDR_LOOPBACK, reusing: Bool = false
  ) throws -> Int32 {
    let descriptor = try makeSocket(family: AF_INET)
    var enabled: Int32 = reusing ? 1 : 0
    setsockopt(
      descriptor, SOL_SOCKET, SO_REUSEADDR, &enabled, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr = in_addr(s_addr: host.bigEndian)
    let result = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard result == 0 else {
      let code = errno
      Darwin.close(descriptor)
      throw LoopbackRelayError.listenFailed(code)
    }
    return descriptor
  }

  /// A viewer-local service on `::1` would take `localhost` away from the relay.
  private static func isIPv6LoopbackFree(_ port: UInt16) -> Bool {
    guard let descriptor = try? makeSocket(family: AF_INET6) else { return true }
    defer { Darwin.close(descriptor) }
    var only: Int32 = 1
    setsockopt(descriptor, IPPROTO_IPV6, IPV6_V6ONLY, &only, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in6()
    address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
    address.sin6_family = sa_family_t(AF_INET6)
    address.sin6_port = port.bigEndian
    address.sin6_addr = in6addr_loopback
    let result = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
      }
    }
    return result == 0 || errno != EADDRINUSE
  }

  // MARK: Accept

  private func acceptLoop(_ listener: Listener) {
    defer {
      Darwin.close(listener.descriptor)
      Darwin.close(listener.wakeRead)
      Darwin.close(listener.wakeWrite)
      listener.exited.signal()
    }
    while true {
      var polled = [
        pollfd(fd: listener.descriptor, events: Int16(POLLIN), revents: 0),
        pollfd(fd: listener.wakeRead, events: Int16(POLLIN), revents: 0),
      ]
      let ready = poll(&polled, 2, -1)
      if ready < 0 && errno == EINTR { continue }
      let failed = Int16(POLLERR | POLLHUP | POLLNVAL)
      guard ready > 0, polled[1].revents == 0, polled[0].revents & failed == 0 else { return }
      guard let client = Self.accept(listener.descriptor) else { continue }
      handle(client, listener: listener)
    }
  }

  private static func accept(_ listener: Int32) -> Int32? {
    NativeDescriptorInheritance.withCreationOrFork {
      let descriptor = Darwin.accept(listener, nil, nil)
      guard descriptor >= 0 else { return nil }
      // Darwin hands the listener's O_NONBLOCK to the accepted socket.
      guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0, fcntl(descriptor, F_SETFL, 0) == 0 else {
        Darwin.close(descriptor)
        return nil
      }
      var enabled: Int32 = 1
      setsockopt(
        descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
      setsockopt(
        descriptor, IPPROTO_TCP, TCP_NODELAY, &enabled, socklen_t(MemoryLayout<Int32>.size))
      return descriptor
    }
  }

  private func handle(_ client: Int32, listener: Listener) {
    let connection = Connection(client: client, listener: listener)
    let id = ObjectIdentifier(connection)
    lock.lock()
    let target = listener.target
    guard listeners[target] === listener, listener.connectionCount < Self.maxConnectionsPerListener
    else {
      lock.unlock()
      Darwin.close(client)
      return
    }
    listener.connectionCount += 1
    connections[id] = connection
    let hold = holds[target.sshPaneID]
    lock.unlock()
    let open = openStream
    let task = Task { [self] in
      let stream: RelayStream
      do {
        await hold?.value
        // Its listener may have closed while it waited.
        try Task.checkCancellation()
        // The scan it waited for can tell two servers apart.
        stream = try await open(lock.withLock { dialed(listener.target) })
      } catch ServerServiceError.remote(let code, _) {
        let message = Self.failureMessage(code: code, port: target.port)
        let thread = Thread { [self] in
          Self.writeBadGateway(to: client, body: message)
          finish(connection)
        }
        thread.name = "ibudo.loopback-relay.bad-gateway"
        thread.start()
        return
      } catch {
        finish(connection)
        return
      }
      guard attach(stream, to: connection) else {
        shutdown(stream.descriptor, SHUT_RDWR)
        finish(connection)
        return
      }
      startPump(from: client, to: stream.descriptor, connection)
      startPump(from: stream.descriptor, to: client, connection)
    }
    lock.withLock { connection.task = task }
  }

  private func attach(_ stream: RelayStream, to connection: Connection) -> Bool {
    lock.withLock {
      let listener = connection.listener
      guard listeners[listener.target] === listener else { return false }
      connection.stream = stream
      connection.runningPumps = 2
      return true
    }
  }

  // MARK: Pump

  private func startPump(from source: Int32, to destination: Int32, _ connection: Connection) {
    let thread = Thread { [self] in
      Self.pump(from: source, to: destination)
      lock.lock()
      connection.runningPumps -= 1
      let last = connection.runningPumps == 0
      lock.unlock()
      if last { finish(connection) }
    }
    thread.name = "ibudo.loopback-relay.pump"
    thread.start()
  }

  /// Copies until EOF, then half-closes the destination. A failure closes both ends.
  private static func pump(from source: Int32, to destination: Int32) {
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while true {
      let count = Darwin.read(source, &buffer, buffer.count)
      if count < 0 && errno == EINTR { continue }
      guard count > 0 else {
        if count < 0 { shutdown(source, SHUT_RDWR) }
        shutdown(destination, count < 0 ? SHUT_RDWR : SHUT_WR)
        return
      }
      var written = 0
      while written < count {
        let result = buffer.withUnsafeBytes {
          Darwin.write(destination, $0.baseAddress!.advanced(by: written), count - written)
        }
        if result < 0 && errno == EINTR { continue }
        guard result > 0 else {
          shutdown(source, SHUT_RDWR)
          shutdown(destination, SHUT_RDWR)
          return
        }
        written += result
      }
    }
  }

  private static func failureMessage(code: String, port: UInt16) -> String {
    switch code {
    case "relay_forward_failed":
      return "The SSH relay to port \(port) could not start."
    case "relay_no_connection":
      return "This pane's SSH connection is not connected."
    case "relay_busy":
      return "Too many relay connections are open on this SSH pane."
    case "relay_unreachable":
      return "The relay target did not accept the connection on port \(port)."
    default:
      return "The relay could not connect to port \(port)."
    }
  }

  /// Reads a bounded HTTP request head (at most 8 KiB, 1 s) before answering 502 so the client
  /// does not see RST while still writing its request. Never echoes the request path or headers.
  private static func writeBadGateway(to client: Int32, body: String) {
    drainRequestHead(client, maxBytes: 8192, timeoutSeconds: 1.0)
    let payload = body + "\n"
    let response =
      "HTTP/1.1 502 Bad Gateway\r\n"
      + "Content-Type: text/plain; charset=utf-8\r\n"
      + "Content-Length: \(payload.utf8.count)\r\n"
      + "Connection: close\r\n"
      + "\r\n"
      + payload
    let bytes = Array(response.utf8)
    var written = 0
    while written < bytes.count {
      let result = bytes.withUnsafeBytes {
        Darwin.write(client, $0.baseAddress!.advanced(by: written), bytes.count - written)
      }
      if result < 0 && errno == EINTR { continue }
      guard result > 0 else { break }
      written += result
    }
    shutdown(client, SHUT_WR)
  }

  private static func drainRequestHead(
    _ client: Int32, maxBytes: Int, timeoutSeconds: TimeInterval
  ) {
    let deadline = ProcessInfo.processInfo.systemUptime + timeoutSeconds
    var buffer = [UInt8](repeating: 0, count: 1024)
    var total = 0
    var tail: [UInt8] = []
    let crlfcrlf: [UInt8] = [13, 10, 13, 10]
    while total < maxBytes {
      let remaining = deadline - ProcessInfo.processInfo.systemUptime
      guard remaining > 0 else { return }
      var ready = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
      let polled = poll(&ready, 1, Int32((remaining * 1000).rounded(.up)))
      if polled < 0 && errno == EINTR { continue }
      guard polled > 0, (ready.revents & Int16(POLLIN)) != 0 else { return }
      let toRead = min(buffer.count, maxBytes - total)
      let count = Darwin.read(client, &buffer, toRead)
      if count < 0 && errno == EINTR { continue }
      guard count > 0 else { return }
      total += count
      tail.append(contentsOf: buffer[0..<count])
      if tail.contains(crlfcrlf) { return }
      if tail.count > 3 { tail = Array(tail.suffix(3)) }
    }
  }

  /// Runs once, after the last pump ended or when no pump ever started.
  private func finish(_ connection: Connection) {
    lock.lock()
    guard !connection.finished else {
      lock.unlock()
      return
    }
    connection.finished = true
    let id = ObjectIdentifier(connection)
    connection.listener.connectionCount -= 1
    connections[id] = nil
    let stream = connection.stream
    connection.stream = nil
    lock.unlock()
    Darwin.close(connection.client)
    withExtendedLifetime(stream) {}
  }
}
