import Darwin
import Foundation
import IbudoCore

/// A private one-request socket, retained across native user presence authentication.
/// It is never shared with the generic server transport or inherited by children.
public final class SSHProtectedOwnerConnection: @unchecked Sendable {
  private let descriptor: Int32
  private let lock = NSLock()
  private var consumed = false

  public init(socketPath: String, resource: Data, expectedServerBundle: URL) throws {
    descriptor = try NativeDescriptorInheritance.withCreationOrFork {
      let fd = socket(AF_UNIX, SOCK_STREAM, 0)
      guard fd >= 0 else { throw POSIXError(.EIO) }
      guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else {
        Darwin.close(fd)
        throw POSIXError(.EIO)
      }
      return fd
    }
    do {
      var address = sockaddr_un()
      address.sun_family = sa_family_t(AF_UNIX)
      let path = Array(socketPath.utf8CString)
      guard path.count <= MemoryLayout.size(ofValue: address.sun_path), resource.count <= 4096
      else {
        throw POSIXError(.EINVAL)
      }
      withUnsafeMutableBytes(of: &address.sun_path) { destination in
        path.withUnsafeBytes { destination.copyBytes(from: $0) }
      }
      let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
      guard result == 0 else { throw POSIXError(.ECONNREFUSED) }
      var enabled: Int32 = 1
      setsockopt(
        descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
      var timeout = timeval(tv_sec: 2, tv_usec: 0)
      setsockopt(
        descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
      setsockopt(
        descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
      guard
        SSHProtectedOwnerPeer.verify(
          descriptor: descriptor, expectedBundle: expectedServerBundle,
          stateDirectory: URL(fileURLWithPath: socketPath).deletingLastPathComponent()),
        Self.writeFrame(resource, descriptor: descriptor), Self.readResult(descriptor) == 1
      else { throw POSIXError(.EPERM) }
    } catch {
      // All stored properties are initialized, so deinit owns this close even on throw.
      throw error
    }
  }

  deinit { Darwin.close(descriptor) }

  public func cancel() {
    lock.withLock {
      consumed = true
      shutdown(descriptor, SHUT_RDWR)
    }
  }

  public func deliver(_ secret: Data) -> SSHSecretDeliveryResult {
    lock.withLock {
      guard !consumed, !secret.isEmpty, secret.count <= 4096 else { return .unavailable }
      consumed = true
      defer { shutdown(descriptor, SHUT_RDWR) }
      // Once framing starts, a missing acknowledgement has uncertain delivery.
      guard Self.writeFrame(secret, descriptor: descriptor) else { return .failedMayBePartial }
      switch Self.readResult(descriptor) {
      case 1: return .delivered
      case 2: return .unavailable
      case 3: return .failedBeforeDelivery
      default: return .failedMayBePartial
      }
    }
  }

  private static func writeFrame(_ data: Data, descriptor: Int32) -> Bool {
    var count = UInt32(data.count).bigEndian
    let header = withUnsafeBytes(of: &count) { Data($0) }
    for part in [header, data] {
      let success = part.withUnsafeBytes { bytes in
        var offset = 0
        while offset < bytes.count {
          let written = Darwin.write(
            descriptor, bytes.baseAddress?.advanced(by: offset), bytes.count - offset)
          if written < 0 && errno == EINTR { continue }
          guard written > 0 else { return false }
          offset += written
        }
        return true
      }
      if !success { return false }
    }
    return true
  }

  private static func readResult(_ descriptor: Int32) -> UInt8? {
    var result: UInt8 = 0
    while true {
      let count = Darwin.read(descriptor, &result, 1)
      if count < 0 && errno == EINTR { continue }
      return count == 1 ? result : nil
    }
  }
}
