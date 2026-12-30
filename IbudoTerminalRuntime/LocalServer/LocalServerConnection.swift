import Darwin
import Foundation
import IbudoCore

/// Ordered writes and one outstanding read delivery bound client memory and keep socket I/O off AppKit.
final class LocalServerConnection: @unchecked Sendable {
  enum SendResult {
    case queued
    case unavailable
    case tooLarge
  }

  private static let maxQueuedBytes = 4 * 1024 * 1024
  // Tracked pastes leave headroom so status, resize and keystroke frames queued around them fit.
  private static let maxTrackedFrameBytes = maxQueuedBytes - 1024 * 1024
  private let descriptor: Int32
  private let writer = DispatchQueue(label: "ibudo.local-server.writer")
  private let lock = NSLock()
  private var stopped = false
  private var queuedBytes = 0
  private var partialFrameTime: ContinuousClock.Instant?

  /// When bytes of a frame last came without its end.
  var lastPartialFrame: ContinuousClock.Instant? { lock.withLock { partialFrameTime } }

  init(path: String, nonblockingConnect: Bool = false) throws {
    let descriptor = try NativeDescriptorInheritance.withCreationOrFork {
      let fd = socket(AF_UNIX, SOCK_STREAM, 0)
      guard fd >= 0 else { throw POSIXError(.EIO) }
      guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else {
        let code = POSIXErrorCode(rawValue: errno) ?? .EIO
        Darwin.close(fd)
        throw POSIXError(code)
      }
      return fd
    }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8CString)
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
      Darwin.close(descriptor)
      throw POSIXError(.ENAMETOOLONG)
    }
    withUnsafeMutableBytes(of: &address.sun_path) { destination in
      bytes.withUnsafeBytes { destination.copyBytes(from: $0) }
    }
    if nonblockingConnect, fcntl(descriptor, F_SETFL, O_NONBLOCK) != 0 {
      let code = POSIXErrorCode(rawValue: errno) ?? .EIO
      Darwin.close(descriptor)
      throw POSIXError(code)
    }
    let result = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard result == 0, !nonblockingConnect || fcntl(descriptor, F_SETFL, 0) == 0 else {
      let code = POSIXErrorCode(rawValue: errno) ?? .EIO
      Darwin.close(descriptor)
      throw POSIXError(code)
    }
    var enabled: Int32 = 1
    setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
    var timeout = timeval(tv_sec: 2, tv_usec: 0)
    setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    self.descriptor = descriptor
  }

  deinit {
    Darwin.close(descriptor)
  }

  /// The pending stream has no reader yet and hello is its only outstanding request.
  func readHello() async throws -> Data {
    try await readReply(to: ["op": "hello"])
  }

  /// For control connections with no background reader and one outstanding request.
  func readReply(to request: [String: String]) async throws -> Data {
    try Task.checkCancellation()
    send(request)
    return try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async { [self] in
        continuation.resume(with: Result { try readReplyFrame() })
      }
    }
  }

  /// Sends one request and reads exactly one reply line, a byte at a time, so a backend that
  /// speaks first stays in the socket for the caller. The connection must carry no other traffic.
  func readRelayReply(to request: [String: Any]) async throws -> Data {
    try Task.checkCancellation()
    send(request)
    return try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async { [self] in
        continuation.resume(with: Result { try readReplyLine() })
      }
    }
  }

  /// The descriptor for raw reads and writes after a relay reply. It stays open while this
  /// connection is alive. Raw payload is never queued on the framed writer.
  func rawDescriptorForRelay() -> Int32 {
    var noTimeout = timeval()
    setsockopt(
      descriptor, SOL_SOCKET, SO_SNDTIMEO, &noTimeout, socklen_t(MemoryLayout<timeval>.size))
    return descriptor
  }

  private func readReplyLine() throws -> Data {
    let deadline = ProcessInfo.processInfo.systemUptime + 2
    var line = Data()
    var byte: UInt8 = 0
    while true {
      let remaining = deadline - ProcessInfo.processInfo.systemUptime
      guard remaining > 0 else { throw ServerServiceError.timeout }
      var ready = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
      let result = poll(&ready, 1, Int32((remaining * 1000).rounded(.up)))
      if result < 0 && errno == EINTR { continue }
      guard result >= 0 else { throw ServerServiceError.transport(errno) }
      guard result > 0 else { throw ServerServiceError.timeout }
      let count = Darwin.read(descriptor, &byte, 1)
      if count < 0 && errno == EINTR { continue }
      guard count >= 0 else { throw ServerServiceError.transport(errno) }
      guard count > 0 else { throw ServerServiceError.disconnected }
      if byte == 10 { return line }
      guard line.count < 4096 else { throw ServerServiceError.tooLarge }
      line.append(byte)
    }
  }

  private func readReplyFrame() throws -> Data {
    let deadline = ProcessInfo.processInfo.systemUptime + 2
    var frame = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
      let remaining = deadline - ProcessInfo.processInfo.systemUptime
      guard remaining > 0 else { throw ServerServiceError.timeout }
      var ready = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
      let result = poll(&ready, 1, Int32((remaining * 1000).rounded(.up)))
      if result < 0 && errno == EINTR { continue }
      guard result >= 0 else { throw ServerServiceError.transport(errno) }
      guard result > 0 else { throw ServerServiceError.timeout }
      let count = Darwin.read(descriptor, &buffer, buffer.count)
      if count < 0 && errno == EINTR { continue }
      guard count >= 0 else { throw ServerServiceError.transport(errno) }
      guard count > 0 else { throw ServerServiceError.disconnected }
      guard frame.count + count <= buffer.count else { throw ServerServiceError.tooLarge }
      if let newline = buffer[..<count].firstIndex(of: 10) {
        guard newline == count - 1 else { throw ServerServiceError.invalidResponse }
        frame.append(contentsOf: buffer[..<newline])
        return frame
      }
      frame.append(contentsOf: buffer[..<count])
    }
  }

  func start(receive: @escaping @Sendable (Data) -> Void, ended: @escaping @Sendable () -> Void) {
    DispatchQueue.global(qos: .userInitiated).async { [self] in
      var buffer = [UInt8](repeating: 0, count: 65_536)
      var pending = Data()
      while true {
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        if count < 0 && errno == EINTR { continue }
        guard count > 0 else { break }
        // Bytes already in `pending` hold no newline, so only the new chunk is searched. Rescanning
        // a multi-megabyte snapshot on every read outlasts the server's write deadline.
        var searchStart = pending.count
        pending.append(contentsOf: buffer.prefix(count))
        // A snapshot can contain substantial history, but malformed framing cannot grow indefinitely.
        guard pending.count <= 64 * 1024 * 1024 else { break }
        // Lines are cut at a cursor and the consumed prefix is dropped once per chunk.
        var offset = 0
        while let newline = pending.withUnsafeBytes({ raw -> Int? in
          guard let base = raw.baseAddress, searchStart < raw.count else { return nil }
          return memchr(base + searchStart, 10, raw.count - searchStart).map { UnsafeRawPointer($0) - base }
        }) {
          let line = Data(pending[offset..<newline])
          offset = newline + 1
          searchStart = offset
          // Drain Objective-C autoreleases (e.g. JSONSerialization) on this long-lived reader loop.
          autoreleasepool { receive(line) }
        }
        if offset > 0 { pending.removeSubrange(0..<offset) }
        if !pending.isEmpty { lock.withLock { partialFrameTime = .now } }
      }
      stop()
      ended()
    }
  }

  @discardableResult
  func send(_ object: [String: Any], rejectOversizedFrame: Bool = false) -> SendResult {
    guard let data = try? JSONSerialization.data(withJSONObject: object) else {
      return .unavailable
    }
    return sendFrame(data, rejectOversizedFrame: rejectOversizedFrame)
  }

  /// Queues one pre-encoded JSON object, terminated here, on the same ordered writer.
  @discardableResult
  func sendFrame(_ line: Data, rejectOversizedFrame: Bool = false) -> SendResult {
    var data = line
    data.append(10)
    // The queue limit also matches the owner's input frame limit, including the delimiter.
    if rejectOversizedFrame, data.count > Self.maxTrackedFrameBytes { return .tooLarge }
    lock.lock()
    if rejectOversizedFrame, !stopped, queuedBytes + data.count > Self.maxQueuedBytes {
      lock.unlock()
      return .tooLarge
    }
    guard !stopped, queuedBytes + data.count <= Self.maxQueuedBytes else {
      lock.unlock()
      stop()
      return .unavailable
    }
    queuedBytes += data.count
    lock.unlock()
    let payload = data
    writer.async { [self] in
      payload.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var written = 0
        while written < raw.count {
          let count = Darwin.write(descriptor, base.advanced(by: written), raw.count - written)
          if count < 0 && errno == EINTR { continue }
          guard count > 0 else {
            shutdown(descriptor, SHUT_RDWR)
            break
          }
          written += count
        }
      }
      lock.lock()
      queuedBytes -= payload.count
      lock.unlock()
    }
    return .queued
  }

  /// Enqueue after writes so an intentional terminate is delivered before renderer disposal.
  func stop() {
    lock.lock()
    guard !stopped else {
      lock.unlock()
      return
    }
    stopped = true
    lock.unlock()
    writer.async { [self] in shutdown(descriptor, SHUT_RDWR) }
  }
}
