import Darwin
import Foundation
import IbudoCore

struct NvimRPCOpenFileRequest: Equatable, Sendable {
  let rpcAddress: String
  let paneID: PaneContentID
  let instanceID: String
  let path: String
  let mode: NvimOpenFileMode
}

enum NvimRPCNavigationKind: String, Equatable, Sendable {
  case tryMove = "tool.nvim.try_move"
  case focusEdge = "tool.nvim.focus_edge"
}

struct NvimRPCNavigationRequest: Equatable, Sendable {
  let kind: NvimRPCNavigationKind
  let rpcAddress: String
  let paneID: PaneContentID
  let instanceID: String
  let direction: ToolPaneNavigationDirection
}

enum NvimRPCNavigationOutcome: String, Equatable, Sendable {
  case handled
  case edge
  case unavailable
}

enum NvimRPCOpenFileFailure: Equatable, Sendable, Error {
  case unavailable
  case timeout
  case rejected(String)
}

enum NvimRPCNavigationFailure: Equatable, Sendable, Error {
  case unavailable
  case timeout
  case rejected(String)
}

protocol NvimRPCClient: Sendable {
  func openFile(_ request: NvimRPCOpenFileRequest) -> Result<Void, NvimRPCOpenFileFailure>
  func navigate(_ request: NvimRPCNavigationRequest)
    -> Result<NvimRPCNavigationOutcome, NvimRPCNavigationFailure>
}

struct NvimUnixRPCClient: NvimRPCClient {
  private let timeout: TimeInterval

  init(timeout: TimeInterval = 2) {
    self.timeout = timeout
  }

  private struct WireRequest: Encodable {
    let kind: String
    let path: String?
    let mode: String?
    let direction: String?
    let paneID: String
    let instanceID: String

    enum CodingKeys: String, CodingKey {
      case kind
      case path
      case mode
      case direction
      case paneID = "pane_id"
      case instanceID = "instance_id"
    }
  }

  private struct WireResponse: Decodable {
    let ok: Bool
    let code: String?
    let message: String?
    let result: String?
  }

  func openFile(_ request: NvimRPCOpenFileRequest) -> Result<Void, NvimRPCOpenFileFailure> {
    do {
      let payload = try JSONEncoder().encode(
        WireRequest(
          kind: "tool.nvim.open_file",
          path: request.path,
          mode: request.mode.rawValue,
          direction: nil,
          paneID: request.paneID.rawValue,
          instanceID: request.instanceID
        )
      )
      let responseData = try send(payload, to: request.rpcAddress)
      let response = try JSONDecoder().decode(WireResponse.self, from: responseData)
      guard response.ok else {
        return .failure(.rejected(response.message ?? response.code ?? "nvim_rpc_rejected"))
      }
      return .success(())
    } catch let failure as NvimRPCOpenFileFailure {
      return .failure(failure)
    } catch {
      return .failure(.unavailable)
    }
  }

  func navigate(_ request: NvimRPCNavigationRequest)
    -> Result<NvimRPCNavigationOutcome, NvimRPCNavigationFailure>
  {
    do {
      let payload = try JSONEncoder().encode(
        WireRequest(
          kind: request.kind.rawValue,
          path: nil,
          mode: nil,
          direction: request.direction.rawValue,
          paneID: request.paneID.rawValue,
          instanceID: request.instanceID
        )
      )
      let responseData = try send(payload, to: request.rpcAddress)
      let response = try JSONDecoder().decode(WireResponse.self, from: responseData)
      guard response.ok else {
        return .failure(.rejected(response.message ?? response.code ?? "nvim_rpc_rejected"))
      }
      guard let result = response.result.flatMap(NvimRPCNavigationOutcome.init(rawValue:)) else {
        return .failure(.rejected("invalid_nvim_navigation_result"))
      }
      return .success(result)
    } catch let failure as NvimRPCOpenFileFailure {
      return .failure(failure.navigationFailure)
    } catch {
      return .failure(.unavailable)
    }
  }

  private func send(_ payload: Data, to socketPath: String) throws -> Data {
    guard socketPath.utf8.count < MemoryLayout<sockaddr_un>.size - 2 else {
      throw NvimRPCOpenFileFailure.unavailable
    }
    let fileDescriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fileDescriptor >= 0 else {
      throw NvimRPCOpenFileFailure.unavailable
    }
    defer { close(fileDescriptor) }
    var value: Int32 = 1
    setsockopt(
      fileDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &value, socklen_t(MemoryLayout.size(ofValue: value))
    )
    try setNonblocking(fileDescriptor)
    let deadline = Date().timeIntervalSince1970 + timeout
    try withSockaddr(path: socketPath) { pointer, length in
      try connect(fileDescriptor, to: pointer, length: length, deadline: deadline)
    }
    try writeAll(payload, to: fileDescriptor, deadline: deadline)
    shutdown(fileDescriptor, SHUT_WR)
    return try readResponse(from: fileDescriptor, deadline: deadline)
  }

  private func withSockaddr<T>(
    path: String,
    perform: (UnsafePointer<sockaddr>, socklen_t) throws -> T
  ) throws -> T {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let maxPathLength = MemoryLayout.size(ofValue: address.sun_path)
    try path.withCString { pathPointer in
      let count = strlen(pathPointer)
      guard count < maxPathLength else {
        throw NvimRPCOpenFileFailure.unavailable
      }
      _ = withUnsafeMutableBytes(of: &address.sun_path) { destination in
        strcpy(destination.baseAddress!.assumingMemoryBound(to: CChar.self), pathPointer)
      }
    }
    return try withUnsafePointer(to: &address) { pointer in
      try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        try perform($0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
  }

  private func setNonblocking(_ fileDescriptor: Int32) throws {
    let flags = fcntl(fileDescriptor, F_GETFL, 0)
    guard flags >= 0, fcntl(fileDescriptor, F_SETFL, flags | O_NONBLOCK) >= 0 else {
      throw NvimRPCOpenFileFailure.unavailable
    }
  }

  private func connect(
    _ fileDescriptor: Int32,
    to pointer: UnsafePointer<sockaddr>,
    length: socklen_t,
    deadline: TimeInterval
  ) throws {
    if Darwin.connect(fileDescriptor, pointer, length) == 0 {
      return
    }
    guard errno == EINPROGRESS || errno == EALREADY else {
      throw NvimRPCOpenFileFailure.unavailable
    }
    try waitFor(fileDescriptor, events: Int16(POLLOUT), deadline: deadline)
    var socketError: Int32 = 0
    var socketErrorLength = socklen_t(MemoryLayout.size(ofValue: socketError))
    guard
      getsockopt(
        fileDescriptor,
        SOL_SOCKET,
        SO_ERROR,
        &socketError,
        &socketErrorLength
      ) == 0, socketError == 0
    else {
      throw NvimRPCOpenFileFailure.unavailable
    }
  }

  private func writeAll(_ data: Data, to fileDescriptor: Int32, deadline: TimeInterval) throws {
    try data.withUnsafeBytes { rawBuffer in
      guard let baseAddress = rawBuffer.baseAddress else {
        return
      }
      var offset = 0
      while offset < data.count {
        try waitFor(fileDescriptor, events: Int16(POLLOUT), deadline: deadline)
        let written = write(fileDescriptor, baseAddress.advanced(by: offset), data.count - offset)
        if written > 0 {
          offset += written
        } else if errno == EINTR {
          continue
        } else if errno == EAGAIN || errno == EWOULDBLOCK {
          try waitFor(fileDescriptor, events: Int16(POLLOUT), deadline: deadline)
        } else {
          throw NvimRPCOpenFileFailure.unavailable
        }
      }
    }
  }

  private func readResponse(from fileDescriptor: Int32, deadline: TimeInterval) throws -> Data {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while data.count < 65_536 {
      try waitFor(fileDescriptor, events: Int16(POLLIN), deadline: deadline)
      let count = read(fileDescriptor, &buffer, buffer.count)
      if count == 0 {
        return data
      }
      if count > 0 {
        data.append(buffer, count: count)
      } else if errno == EINTR {
        continue
      } else if errno == EAGAIN || errno == EWOULDBLOCK {
        try waitFor(fileDescriptor, events: Int16(POLLIN), deadline: deadline)
      } else {
        throw NvimRPCOpenFileFailure.unavailable
      }
    }
    throw NvimRPCOpenFileFailure.rejected("nvim_rpc_response_too_large")
  }

  private func waitFor(_ fileDescriptor: Int32, events: Int16, deadline: TimeInterval) throws {
    while true {
      let timeoutMilliseconds = try remainingMilliseconds(until: deadline)
      var descriptor = pollfd(fd: fileDescriptor, events: events, revents: 0)
      let result = poll(&descriptor, 1, timeoutMilliseconds)
      if result > 0 {
        if descriptor.revents & events != 0 {
          return
        }
        if descriptor.revents & (Int16(POLLERR) | Int16(POLLHUP) | Int16(POLLNVAL)) != 0 {
          return
        }
        continue
      }
      if result == 0 {
        throw NvimRPCOpenFileFailure.timeout
      }
      if errno != EINTR {
        throw NvimRPCOpenFileFailure.unavailable
      }
    }
  }

  private func remainingMilliseconds(until deadline: TimeInterval) throws -> Int32 {
    let remaining = deadline - Date().timeIntervalSince1970
    guard remaining > 0 else {
      throw NvimRPCOpenFileFailure.timeout
    }
    return max(1, Int32((remaining * 1000).rounded(.up)))
  }
}

extension NvimRPCOpenFileFailure {
  fileprivate var navigationFailure: NvimRPCNavigationFailure {
    switch self {
    case .unavailable:
      .unavailable
    case .timeout:
      .timeout
    case .rejected(let detail):
      .rejected(detail)
    }
  }
}
