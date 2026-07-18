import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import Testing

func requestData(_ json: String) -> Data {
  Data(json.utf8)
}

func temporaryDirectory() throws -> URL {
  let url = URL(fileURLWithPath: "/tmp", isDirectory: true)
    .appendingPathComponent("ibudo-lc-\(UUID().uuidString.prefix(8))", isDirectory: true)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

func boundSocket(at path: String) throws -> Int32 {
  let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
  guard descriptor >= 0 else {
    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
  do {
    try withSockaddr(path: path) { pointer, length in
      guard Darwin.bind(descriptor, pointer, length) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
    }
  } catch {
    close(descriptor)
    throw error
  }
  return descriptor
}

func withSockaddr<Result>(
  path: String,
  _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> Result
) throws -> Result {
  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  let length = MemoryLayout<sockaddr_un>.offset(of: \.sun_path)! + path.utf8.count + 1
  let sunPathSize = MemoryLayout.size(ofValue: address.sun_path)
  address.sun_len = UInt8(length)
  path.withCString { source in
    withUnsafeMutablePointer(to: &address.sun_path.0) { destination in
      _ = strncpy(destination, source, sunPathSize)
    }
  }
  return try withUnsafePointer(to: &address) {
    try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      try body($0, socklen_t(length))
    }
  }
}

func localControlDecodeError(_ json: String) throws -> LocalControlRequestError {
  do {
    _ = try LocalControlRequest.decode(from: requestData(json))
  } catch let error as LocalControlRequestError {
    return error
  }
  throw TestFailure("Expected LocalControlRequestError")
}

func decodeJSONObject(_ data: Data) throws -> [String: Any] {
  try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

func localControlDiscoveryRecord(socketPath: String) -> LocalControlDiscoveryRecord {
  LocalControlDiscoveryRecord(
    protocolName: "ibudo-control",
    schemaVersion: 1,
    appBootID: "boot-1",
    instanceID: "instance-1",
    pid: 42,
    bundleID: "dev.asyl.ibudo",
    socketPath: socketPath,
    startedAt: Date(timeIntervalSince1970: 100),
    capabilities: ["app.ping", "action.run"],
    actions: ["pane.focus_left"]
  )
}

func expectProbeFailure(
  record: LocalControlDiscoveryRecord,
  ownerUserID: Int = 501,
  fileKind: LocalControlEndpointFileMetadata.Kind = .socket,
  modificationDate: Date = Date(),
  now: Date = Date(),
  alive: Bool = true,
  connect: LocalControlEndpointConnectResult = .compatible(
    localControlDiscoveryRecord(socketPath: "/record.sock")),
  code: LocalControlErrorCode
) {
  let probe = LocalControlDiscoveryProbe(
    environment: [:],
    discoveryRecord: { record },
    fileMetadata: { _ in
      LocalControlEndpointFileMetadata(
        ownerUserID: ownerUserID,
        kind: fileKind,
        modificationDate: modificationDate
      )
    },
    processIsAlive: { _ in alive },
    connect: { _ in connect },
    currentUserID: 501,
    now: { now }
  )

  expectProbeResultFailure(
    probe.probe(requestID: "probe_failure", expectedAppBootID: "boot-1"),
    code: code
  )
}

func expectProbeResultFailure(
  _ result: LocalControlDiscoveryProbeResult,
  code: LocalControlErrorCode
) {
  switch result {
  case .compatible:
    Issue.record("Expected probe failure \(code.rawValue)")
  case .failure(let response):
    do {
      let json = try decodeJSONObject(response.encoded())
      let error = try #require(json["error"] as? [String: Any])
      expectEqual(error["code"] as? String, code.rawValue)
    } catch {
      Issue.record(error)
    }
  }
}

struct TestFailure: Error, CustomStringConvertible {
  let description: String

  init(_ description: String) {
    self.description = description
  }
}

extension LocalControlDiscoveryRecord {
  func with(
    schemaVersion: Int? = nil,
    appBootID: String? = nil,
    pid: Int32? = nil
  ) -> LocalControlDiscoveryRecord {
    LocalControlDiscoveryRecord(
      protocolName: protocolName,
      schemaVersion: schemaVersion ?? self.schemaVersion,
      appBootID: appBootID ?? self.appBootID,
      instanceID: instanceID,
      pid: pid ?? self.pid,
      bundleID: bundleID,
      socketPath: socketPath,
      startedAt: startedAt,
      capabilities: capabilities,
      actions: actions
    )
  }
}
