import Darwin
import Foundation
import IbudoCommands
import Testing

struct LocalControlDiscoverySecuritySwiftPMTests {
  @Test
  func rejectUnsafeDirectoriesAndRecords() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let uid = Int(getuid())
    try LocalControlDiscoverySecurity.prepareDirectory(directory, currentUserID: uid)
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(LocalControlDiscoverySecurity.isTrustedDirectory(directory, currentUserID: uid))
    #expect(!LocalControlDiscoverySecurity.isTrustedDirectory(directory, currentUserID: uid + 1))
    #expect(throws: (any Error).self) {
      try LocalControlDiscoverySecurity.prepareDirectory(directory, currentUserID: uid + 1)
    }

    for mode: mode_t in [0o770, 0o707, 0o777] {
      #expect(chmod(directory.path, mode) == 0)
      #expect(!LocalControlDiscoverySecurity.isTrustedDirectory(directory, currentUserID: uid))
      try LocalControlDiscoverySecurity.prepareDirectory(directory, currentUserID: uid)
      var info = stat()
      #expect(lstat(directory.path, &info) == 0)
      #expect(info.st_mode & 0o777 == 0o700)
    }

    let root = directory.appendingPathComponent("ibudo-\(uid)", isDirectory: true)
    let namespace = root.appendingPathComponent("Ibudo", isDirectory: true)
    try LocalControlDiscoverySecurity.prepareDirectory(root, currentUserID: uid)
    try LocalControlDiscoverySecurity.prepareDirectory(namespace, currentUserID: uid)
    let record = namespace.appendingPathComponent("endpoint.json")
    try Data("{}".utf8).write(to: record)
    #expect(LocalControlDiscoverySecurity.isTrustedRecord(record, currentUserID: uid))
    #expect(!LocalControlDiscoverySecurity.isTrustedRecord(record, currentUserID: uid + 1))
    #expect(chmod(record.path, 0o666) == 0)
    #expect(!LocalControlDiscoverySecurity.isTrustedRecord(record, currentUserID: uid))
    #expect(chmod(record.path, 0o600) == 0)
    #expect(chmod(root.path, 0o777) == 0)
    #expect(!LocalControlDiscoverySecurity.isTrustedRecord(record, currentUserID: uid))
    #expect(chmod(root.path, 0o700) == 0)
    let link = directory.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: directory)
    #expect(!LocalControlDiscoverySecurity.isTrustedDirectory(link, currentUserID: uid))
    #expect(throws: (any Error).self) {
      try LocalControlDiscoverySecurity.prepareDirectory(link, currentUserID: uid)
    }
    try FileManager.default.removeItem(at: record)
    try FileManager.default.createSymbolicLink(at: record, withDestinationURL: link)
    #expect(!LocalControlDiscoverySecurity.isTrustedRecord(record, currentUserID: uid))
    try FileManager.default.removeItem(at: record)
    try FileManager.default.createDirectory(at: record, withIntermediateDirectories: false)
    #expect(!LocalControlDiscoverySecurity.isTrustedRecord(record, currentUserID: uid))
  }
}

@Test(arguments: ["Ibudo", "Custom", "Override"])
func localControlHelperDiscoveryProbeUsesNamespaceRecord(_ selectedNamespace: String) throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let namespaceDirectory = directory.appendingPathComponent(selectedNamespace, isDirectory: true)
  try LocalControlDiscoverySecurity.prepareDirectory(namespaceDirectory, currentUserID: Int(getuid()))
  let socketPath = namespaceDirectory.appendingPathComponent("c.sock").path
  let descriptor = try boundSocket(at: socketPath)
  defer { close(descriptor) }
  let record = LocalControlDiscoveryRecord(
    protocolName: LocalControlProtocol.name,
    schemaVersion: LocalControlProtocol.schemaVersion,
    appBootID: "boot-1",
    instanceID: "instance-1",
    pid: getpid(),
    bundleID: "dev.asyl.ibudo",
    socketPath: socketPath,
    startedAt: Date(timeIntervalSince1970: 100),
    capabilities: ["app.ping", "action.run"],
    actions: ["pane.focus_left"]
  )
  try JSONEncoder.localControl.encode(record)
    .write(to: namespaceDirectory.appendingPathComponent("endpoint.json"))

  let probe = LocalControlDiscoveryProbe.helperProbe(
    environment: selectedNamespace == "Override" ? ["IBUDO_NAMESPACE": "Override"] : [:],
    namespace: selectedNamespace == "Custom" ? "Custom" : "Ibudo",
    runtimeDirectory: directory,
    connect: { $0 == socketPath ? .compatible(record) : .unreachable },
    now: { Date() }
  )

  switch probe.probe(requestID: "helper-record", expectedAppBootID: "boot-1") {
  case .compatible(let endpoint):
    expectEqual(endpoint.socketPath, socketPath)
  case .failure(let response):
    Issue.record(
      "Expected helper probe to use private record, got \(String(data: response.encoded(), encoding: .utf8) ?? "")"
    )
  }
}
