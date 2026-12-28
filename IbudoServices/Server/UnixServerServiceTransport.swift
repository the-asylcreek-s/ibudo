import Darwin
import Foundation
import IbudoCore
import os

/// Nonblocking socket I/O runs off the cooperative executor, with one total deadline.
public struct UnixServerServiceTransport: ServerServiceTransport {
  static let uploadRequestLimit = 2 * 1024 * 1024
  public static let responseLimit = 2 * 1024 * 1024 + 4096
  /// The longest deadline one exchange may ask for; a longer one fails at once with `timeout`.
  public static let maxTimeout: TimeInterval = 30
  private let path: OSAllocatedUnfairLock<String>
  public var socketPath: String { path.withLock { $0 } }

  public init(socketPath: String) {
    path = OSAllocatedUnfairLock(initialState: socketPath)
  }

  /// Copies share the path, so every client built on this transport follows a moved tunnel.
  public func redirect(socketPath: String) {
    path.withLock { $0 = socketPath }
  }

  public func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    try Task.checkCancellation()
    let cancellation = try Cancellation()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
          // The worker owns the wake pipe from here and always releases it.
          defer { cancellation.close() }
          continuation.resume(
            with: Result {
              try perform(request, timeout: timeout, cancellation: cancellation)
            })
        }
      }
    } onCancel: {
      cancellation.cancel()
    }
  }

  private func perform(_ request: Data, timeout: TimeInterval, cancellation: Cancellation) throws
    -> Data
  {
    guard request.count <= Self.uploadRequestLimit else { throw ServerServiceError.tooLarge }
    guard timeout.isFinite, timeout > 0, timeout <= Self.maxTimeout else { throw ServerServiceError.timeout }
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    let fd = try NativeDescriptorInheritance.withCreationOrFork {
      let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
      guard descriptor >= 0 else { throw ServerServiceError.transport(errno) }
      guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0 else {
        let code = errno
        Darwin.close(descriptor)
        throw ServerServiceError.transport(code)
      }
      return descriptor
    }
    defer { Darwin.close(fd) }
    guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw ServerServiceError.transport(errno) }
    var noSignal: Int32 = 1
    guard
      setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)) == 0
    else { throw ServerServiceError.transport(errno) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let path = Array(socketPath.utf8)
    guard !path.contains(0), path.count < MemoryLayout.size(ofValue: address.sun_path) else {
      throw ServerServiceError.invalidResponse
    }
    withUnsafeMutableBytes(of: &address.sun_path) { bytes in
      bytes.copyBytes(from: path + [0])
    }
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    if connected != 0 {
      guard errno == EINPROGRESS else { throw ServerServiceError.transport(errno) }
      try wait(fd, events: Int16(POLLOUT), deadline: deadline, cancellation: cancellation)
      var error: Int32 = 0
      var size = socklen_t(MemoryLayout<Int32>.size)
      guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) == 0 else {
        throw ServerServiceError.transport(errno)
      }
      guard error == 0 else { throw ServerServiceError.transport(error) }
    }
    let frame = request + Data([10])
    var offset = 0
    while offset < frame.count {
      try wait(fd, events: Int16(POLLOUT), deadline: deadline, cancellation: cancellation)
      let count = frame.withUnsafeBytes {
        Darwin.write(fd, $0.baseAddress!.advanced(by: offset), frame.count - offset)
      }
      if count < 0 {
        if errno == EAGAIN || errno == EINTR { continue }
        throw ServerServiceError.transport(errno)
      }
      guard count > 0 else { throw ServerServiceError.disconnected }
      offset += count
    }
    var response = Data()
    var buffer = [UInt8](repeating: 0, count: 8192)
    while true {
      try wait(fd, events: Int16(POLLIN), deadline: deadline, cancellation: cancellation)
      let count = Darwin.read(fd, &buffer, buffer.count)
      if count < 0 {
        if errno == EAGAIN || errno == EINTR { continue }
        throw ServerServiceError.transport(errno)
      }
      guard count > 0 else { throw ServerServiceError.disconnected }
      if let newline = buffer[..<count].firstIndex(of: 10) {
        guard response.count + newline <= Self.responseLimit else {
          throw ServerServiceError.tooLarge
        }
        response.append(contentsOf: buffer[..<newline])
        return response
      }
      guard response.count + count <= Self.responseLimit else { throw ServerServiceError.tooLarge }
      response.append(contentsOf: buffer[..<count])
    }
  }

  private func wait(_ fd: Int32, events: Int16, deadline: TimeInterval, cancellation: Cancellation)
    throws
  {
    while true {
      try cancellation.check()
      let remaining = deadline - ProcessInfo.processInfo.systemUptime
      guard remaining > 0 else { throw ServerServiceError.timeout }
      var descriptors = [
        pollfd(fd: fd, events: events, revents: 0),
        pollfd(fd: cancellation.wakeDescriptor, events: Int16(POLLIN), revents: 0),
      ]
      let result = poll(&descriptors, 2, Int32(min(remaining * 1000 + 1, 30_001)))
      if result < 0 {
        if errno == EINTR { continue }
        throw ServerServiceError.transport(errno)
      }
      if descriptors[1].revents != 0 { throw CancellationError() }
      if result > 0 { return }
    }
  }

  /// `cancel()` wakes a blocked `poll` through a pipe. The worker thread closes both ends once
  /// it is done, and the lock keeps a late `cancel()` from writing to a closed descriptor.
  private final class Cancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var isClosed = false
    private let readDescriptor: Int32
    private let writeDescriptor: Int32

    init() throws {
      var pair: [Int32] = [-1, -1]
      try NativeDescriptorInheritance.withCreationOrFork {
        guard Darwin.pipe(&pair) == 0 else { throw ServerServiceError.transport(errno) }
        for descriptor in pair {
          guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0,
            fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0
          else {
            let code = errno
            Darwin.close(pair[0])
            Darwin.close(pair[1])
            throw ServerServiceError.transport(code)
          }
        }
      }
      readDescriptor = pair[0]
      writeDescriptor = pair[1]
    }

    /// Only valid on the worker thread, which is the only one that closes it.
    var wakeDescriptor: Int32 { readDescriptor }

    func cancel() {
      lock.lock()
      defer { lock.unlock() }
      cancelled = true
      guard !isClosed else { return }
      var byte: UInt8 = 1
      // A full pipe already holds a wake-up, so a failed write needs no handling.
      _ = Darwin.write(writeDescriptor, &byte, 1)
    }

    func check() throws {
      lock.lock()
      let value = cancelled
      lock.unlock()
      if value { throw CancellationError() }
    }

    func close() {
      lock.lock()
      defer { lock.unlock() }
      guard !isClosed else { return }
      isClosed = true
      Darwin.close(readDescriptor)
      Darwin.close(writeDescriptor)
    }
  }
}
