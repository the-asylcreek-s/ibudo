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

    let record = directory.appendingPathComponent("endpoint.json")
    try Data("{}".utf8).write(to: record)
    #expect(LocalControlDiscoverySecurity.isTrustedRecord(record, currentUserID: uid))
    #expect(!LocalControlDiscoverySecurity.isTrustedRecord(record, currentUserID: uid + 1))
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
