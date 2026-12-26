import Darwin
import Foundation
import IbudoCore
@testable import IbudoTerminalRuntime
import Testing

@Suite struct SSHFileCopyTransferTests {
  @Test func downloadsZeroBinaryAndUnicodeWithBoundedReads() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder.url) }
    for (name, bytes) in [("empty", Data()), ("日本語.bin", Data((0..<180_007).map { UInt8($0 % 256) }))] {
      let reader = CopyReaderFixture(bytes: bytes, name: name)
      var source = reader.source
      source.share = { 50_000 }
      let result = try await SSHFileDownloadTransfer.copy(source, to: folder)
      #expect(result.outcome == .uploaded)
      #expect(result.bytes == Int64(bytes.count))
      #expect(try Data(contentsOf: URL(filePath: result.path)) == bytes)
      var quarantine = [UInt8](repeating: 0, count: 256)
      let length = quarantine.withUnsafeMutableBytes {
        getxattr(result.path, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0)
      }
      #expect(length > 0)
      if length > 0 {
        let value = String(decoding: quarantine.prefix(length), as: UTF8.self)
        #expect(value.hasPrefix("0081;"))
        #expect(value.contains(";Ibudo;"))
      }
      #expect(await reader.maximumRequested <= 50_000)
      #expect(await reader.validations == 2)
      let attributes = try FileManager.default.attributesOfItem(atPath: result.path)
      #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }
    #expect(try partials(folder).isEmpty)
  }

  @Test func malformedShortAndChangedSourcesNeverPublish() async throws {
    for mode in [CopyReaderFixture.Mode.short, .oversized, .changed, .finalChanged] {
      let folder = try temporaryFolder()
      defer { try? FileManager.default.removeItem(at: folder.url) }
      let reader = CopyReaderFixture(bytes: Data(repeating: 42, count: 70_000), mode: mode)
      await #expect(throws: SSHFileUploadError.sourceChanged) {
        try await SSHFileDownloadTransfer.copy(reader.source, to: folder)
      }
      #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).isEmpty)
    }
  }

  @Test func activeReadsDoNotUseWholeTransferDeadline() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder.url) }
    let source = CopyReaderFixture(bytes: Data(repeating: 42, count: 786_432), mode: .slow)
    let idleTimeout: Duration = .milliseconds(1_500)
    let start = ContinuousClock.now
    _ = try await SSHFileDownloadTransfer.copy(
      source.source, to: folder, idleTimeout: idleTimeout)
    #expect(start.duration(to: .now) > idleTimeout)
  }

  @Test func localCollisionPoliciesAndSymlinks() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder.url) }
    let original = folder.url.appendingPathComponent("日本語.bin")
    try Data("original".utf8).write(to: original)
    let source = CopyReaderFixture(bytes: Data("new".utf8), name: "日本語.bin")
    let kept = try await SSHFileDownloadTransfer.copy(source.source, to: folder)
    #expect(kept.basename == "日本語 (1).bin")
    #expect(try Data(contentsOf: original) == Data("original".utf8))
    let skipped = try await SSHFileDownloadTransfer.copy(source.source, to: folder, collisionPolicy: .skip)
    #expect(skipped.outcome == .skipped)
    #expect(try Data(contentsOf: original) == Data("original".utf8))
    let replaced = try await SSHFileDownloadTransfer.copy(source.source, to: folder, collisionPolicy: .replace)
    #expect(replaced.basename == "日本語.bin")
    #expect(try Data(contentsOf: original) == Data("new".utf8))
    let target = folder.url.appendingPathComponent("target")
    try Data("untouched".utf8).write(to: target)
    try FileManager.default.removeItem(at: original)
    try FileManager.default.createSymbolicLink(at: original, withDestinationURL: target)
    _ = try await SSHFileDownloadTransfer.copy(source.source, to: folder, collisionPolicy: .replace)
    #expect(try Data(contentsOf: target) == Data("untouched".utf8))
    #expect(try Data(contentsOf: original) == Data("new".utf8))
    try FileManager.default.removeItem(at: original)
    try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
    await #expect(throws: SSHFileUploadError.remote("destination_is_directory")) {
      try await SSHFileDownloadTransfer.copy(source.source, to: folder, collisionPolicy: .replace)
    }
    #expect(try partials(folder).isEmpty)
  }

  @Test func nameOverrideReplacesSourceBasename() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder.url) }
    let source = CopyReaderFixture(bytes: Data("new".utf8), name: "remote.txt")
    try Data("old".utf8).write(to: folder.url.appendingPathComponent("chosen.txt"))
    let result = try await SSHFileDownloadTransfer.copy(
      source.source, to: folder, name: "chosen.txt", collisionPolicy: .replace)
    #expect(result.basename == "chosen.txt")
    #expect(try Data(contentsOf: URL(filePath: result.path)) == Data("new".utf8))
    #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("remote.txt").path))
    await #expect(throws: SSHFileUploadError.invalidDestination) {
      try await SSHFileDownloadTransfer.copy(source.source, to: folder, name: "a/b")
    }
  }

  @Test func cancellationAndIdleTimeoutCleanOnlyOwnedPartial() async throws {
    for timeout in [false, true] {
      let folder = try temporaryFolder()
      defer { try? FileManager.default.removeItem(at: folder.url) }
      let unrelated = folder.url.appendingPathComponent(".ibudo-copy-unrelated.partial")
      try Data("keep".utf8).write(to: unrelated)
      let source = CopyReaderFixture(bytes: Data(repeating: 1, count: 70_000), mode: .stall)
      let task = Task {
        try await SSHFileDownloadTransfer.copy(
          source.source, to: folder, idleTimeout: timeout ? .milliseconds(80) : .seconds(10))
      }
      if !timeout {
        while await source.reads == 0 { await Task.yield() }
        task.cancel()
      }
      await #expect(throws: timeout ? SSHFileUploadError.idleTimeout : .cancelled) { try await task.value }
      #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == [unrelated.lastPathComponent])
    }
  }

  @Test func staleDestinationAndStaleSourceCannotPublish() async throws {
    let folder = try temporaryFolder()
    let moved = folder.url.appendingPathExtension("moved")
    defer {
      try? FileManager.default.removeItem(at: folder.url)
      try? FileManager.default.removeItem(at: moved)
    }
    let source = CopyReaderFixture(bytes: Data(repeating: 1, count: 70_000))
    await #expect(throws: SSHFileUploadError.destinationUnavailable) {
      try await SSHFileDownloadTransfer.copy(source.source, to: folder, finalizing: {
        try? FileManager.default.moveItem(at: folder.url, to: moved)
        try? FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: false)
      })
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: moved.path).isEmpty)
    let stale = SSHFileCopyReader(basename: "file", size: 1, validate: {
      throw SSHFileUploadError.staleSession
    }, readChunk: { _, _ in Data([1]) })
    let fresh = try SSHLocalCopyFolder.capture(folder.url)
    await #expect(throws: SSHFileUploadError.staleSession) {
      try await SSHFileDownloadTransfer.copy(stale, to: fresh)
    }
  }

  @Test func downloadedExecutableKeepsOwnerExecute() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder.url) }
    let source = SSHFileCopyReader(
      basename: "run.sh", size: 2, isExecutable: true, validate: {},
      readChunk: { _, _ in Data("#!".utf8) })
    let result = try await SSHFileDownloadTransfer.copy(source, to: folder)
    let attributes = try FileManager.default.attributesOfItem(atPath: result.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
  }

  @Test func createsOneLocalFolderAndNamesEveryOtherOutcome() throws {
    let root = try temporaryFolder().url
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("folder")
    try SSHLocalCopyFolder.create(folder)
    var isDirectory: ObjCBool = false
    #expect(FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory))
    #expect(isDirectory.boolValue)
    let file = root.appendingPathComponent("file")
    try Data().write(to: file)
    let link = root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
    let readOnly = root.appendingPathComponent("readOnly")
    try FileManager.default.createDirectory(
      at: readOnly, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o500])
    var outcomes: [(URL, SSHFileUploadError)] = [
      (folder, .folderExists), (file, .nameTaken), (link, .nameTaken),
      (file.appendingPathComponent("new"), .nameTaken),
      (root.appendingPathComponent("missing/new"), .destinationUnavailable),
    ]
    if geteuid() != 0 {
      outcomes.append((readOnly.appendingPathComponent("new"), .permissionDenied))
    }
    for (url, error) in outcomes {
      #expect(throws: error) { try SSHLocalCopyFolder.create(url) }
    }
  }

  @Test func localWriterRejectsByteMismatch() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder.url) }
    let writer = try SSHLocalCopyWriter(folder: folder)
    try writer.write(Data("good".utf8))
    #expect(throws: SSHFileUploadError.writeFailed) { try writer.verify(expectedSize: 5) }
  }

  private func temporaryFolder() throws -> SSHLocalCopyFolder {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("copy-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return try SSHLocalCopyFolder.capture(url)
  }

  private func partials(_ folder: SSHLocalCopyFolder) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.url.path).filter { $0.hasSuffix(".partial") }
  }
}

private actor CopyReaderFixture {
  enum Mode { case normal, short, oversized, changed, finalChanged, stall, slow }
  let bytes: Data
  let name: String
  let mode: Mode
  var maximumRequested = 0
  var validations = 0
  var reads = 0
  init(bytes: Data, name: String = "file", mode: Mode = .normal) {
    self.bytes = bytes
    self.name = name
    self.mode = mode
  }
  nonisolated var source: SSHFileCopyReader {
    .init(basename: name, size: Int64(bytes.count), validate: { try await self.validate() },
          readChunk: { try await self.read(offset: $0, count: $1) })
  }
  func validate() throws {
    validations += 1
    if mode == .finalChanged, validations > 1 { throw SSHFileUploadError.sourceChanged }
  }
  func read(offset: Int64, count: Int) async throws -> Data {
    reads += 1
    maximumRequested = max(maximumRequested, count)
    if mode == .slow { try await Task.sleep(for: .milliseconds(150)) }
    if mode == .stall { try await Task.sleep(for: .seconds(10)) }
    if mode == .changed { throw SSHFileUploadError.sourceChanged }
    var result = Data(bytes.dropFirst(Int(offset)).prefix(count))
    if mode == .short { result = Data(result.dropLast()) }
    if mode == .oversized { result.append(1) }
    return result
  }
}
