import Darwin
import Foundation
import IbudoCore
import IbudoServices
import XCTest

final class LocalPortScannerEnvironmentTests: XCTestCase {
  func testRealMacOSScannerFindsAndDropsLoopbackListener() async throws {
    let listener = try LoopbackTCPListener()
    defer { listener.close() }
    let scanner = LocalPortScanner()

    let first = await scanner.scan()
    let firstFound = first.listeners.contains { $0.port == listener.port }
    let observed = firstFound ? first : await scanner.scan()

    let found = try XCTUnwrap(observed.listeners.first { $0.port == listener.port })
    XCTAssertTrue(found.endpoints.contains { $0.scope == .loopback })
    if found.process.pid != nil {
      XCTAssertTrue(found.process.quality == .complete || found.process.quality == .partial)
    }

    listener.close()

    let second = await scanner.scan()
    XCTAssertFalse(second.listeners.contains { $0.port == listener.port })
  }
}

private final class LoopbackTCPListener {
  private(set) var port: Int = 0
  private var descriptor: Int32 = -1

  init() throws {
    let socketDescriptor = socket(AF_INET, SOCK_STREAM, 0)
    guard socketDescriptor >= 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    var reuse: Int32 = 1
    setsockopt(
      socketDescriptor,
      SOL_SOCKET,
      SO_REUSEADDR,
      &reuse,
      socklen_t(MemoryLayout<Int32>.size)
    )

    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = 0
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

    let bindResult = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(socketDescriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bindResult == 0 else {
      let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      Darwin.close(socketDescriptor)
      throw error
    }

    guard listen(socketDescriptor, SOMAXCONN) == 0 else {
      let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      Darwin.close(socketDescriptor)
      throw error
    }

    var bound = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let nameResult = withUnsafeMutablePointer(to: &bound) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        getsockname(socketDescriptor, $0, &length)
      }
    }
    guard nameResult == 0 else {
      let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      Darwin.close(socketDescriptor)
      throw error
    }

    port = Int(UInt16(bigEndian: bound.sin_port))
    descriptor = socketDescriptor
  }

  func close() {
    guard descriptor >= 0 else { return }
    Darwin.close(descriptor)
    descriptor = -1
  }

  deinit {
    close()
  }
}
