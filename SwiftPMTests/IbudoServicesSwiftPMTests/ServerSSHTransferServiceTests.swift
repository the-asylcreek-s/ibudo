import Darwin
import Foundation
import IbudoCore
import XCTest

@testable import IbudoServices

final class ServerSSHTransferServiceTests: XCTestCase {
  func testUploadReceiptCommandsReachNativeTransport() async throws {
    let peer = try UploadReceiptPeer()
    defer { peer.wait() }
    let service = ServerSSHService(
      client: ServerServiceClient(transport: UploadReceiptTransport(path: peer.path)))
    let resource = ServerSSHConnectionResource(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: "connection",
      generation: "generation", terminalID: "terminal", profileID: "profile", profileRevision: 1)
    var request = ServerSSHUploadRequest(resource: resource, sessionID: "helper")
    request.id = "11111111-2222-3333-4444-555555555555"
    request.offset = 0
    request.sha256 = String(repeating: "a", count: 64)
    for method in ["status", "append", "commit", "cancel", "release"] {
      // A full chunk must pass every client-side limit on its way to the owner.
      request.data =
        method == "append" ? Data(repeating: 7, count: ServerSSHUploadRequest.maximumChunkBytes) : nil
      let result = try await service.transferRequest(
        resource: resource, sessionID: "helper", method: "ssh.upload." + method,
        payload: JSONEncoder().encode(request))
      let receipt = try JSONDecoder().decode(ServerSSHUploadStatus.self, from: result)
      XCTAssertEqual(receipt.id, request.id)
      XCTAssertEqual(receipt.received, 1)
    }
  }
}

/// Keep identity lookup in memory while exercising the production Unix transport for receipts.
private struct UploadReceiptTransport: ServerServiceTransport {
  let path: String
  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try XCTUnwrap(envelope["service"] as? [String: Any])
    if service["method"] as? String == "server.info" {
      return try uploadReceiptReply(
        service,
        result: [
          "hostname": "owner", "home": "/home/owner", "os": "darwin", "methods": [],
        ])
    }
    return try await UnixServerServiceTransport(socketPath: path).exchange(
      request, timeout: timeout)
  }
}

private final class UploadReceiptPeer: @unchecked Sendable {
  let path = "/tmp/ibudo-upload-" + UUID().uuidString
  private let fd: Int32
  private let finished = DispatchSemaphore(value: 0)

  init() throws {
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
    guard bound == 0, listen(fd, 5) == 0 else {
      close(fd)
      unlink(path)
      throw ServerServiceError.transport(errno)
    }
    DispatchQueue.global().async { [self] in
      defer { finished.signal() }
      for _ in 0..<5 {
        var listener = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&listener, 1, 2_000) > 0 else { return }
        let client = accept(fd, nil, nil)
        guard client >= 0 else { return }
        defer { close(client) }
        var deadline = timeval(tv_sec: 2, tv_usec: 0)
        _ = setsockopt(
          client, SOL_SOCKET, SO_RCVTIMEO, &deadline, socklen_t(MemoryLayout<timeval>.size))
        var line = Data()
        var bytes = [UInt8](repeating: 0, count: 65_536)
        while line.last != 10 {
          let count = read(client, &bytes, bytes.count)
          guard count > 0 else { return }
          line.append(contentsOf: bytes.prefix(count))
        }
        guard
          let envelope = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
          let service = envelope["service"] as? [String: Any],
          let payload = service["payload"] as? [String: Any],
          let id = payload["id"] as? String,
          let reply = try? uploadReceiptReply(
            service,
            result: [
              "id": id, "state": "receiving", "received": 1, "expectedSize": 1,
            ])
        else { return }
        let frame = reply + Data([10])
        _ = frame.withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
      }
    }
  }

  func wait() { _ = finished.wait(timeout: .now() + 3) }
  deinit {
    close(fd)
    unlink(path)
  }
}

private func uploadReceiptReply(_ service: [String: Any], result: [String: Any]) throws -> Data {
  try JSONSerialization.data(withJSONObject: [
    "type": "service",
    "service": [
      "version": 1, "id": try XCTUnwrap(service["id"] as? String),
      "identity": ["serverID": "owner", "epoch": "epoch"], "revision": 0, "result": result,
    ],
  ])
}
