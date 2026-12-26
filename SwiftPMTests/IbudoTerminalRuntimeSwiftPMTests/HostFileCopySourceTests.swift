import CryptoKit
import Foundation
import IbudoCore
import IbudoServices
import Testing

@testable import IbudoTerminalRuntime

@Suite struct HostFileCopySourceTests {
  @Test func rejectsRequestsAboveTheClientCaps() async throws {
    let transport = UnixServerServiceTransport(socketPath: "/unused")
    let identity = ServerIdentity(serverID: "server", epoch: "epoch")
    let client = ServerServiceClient(transport: transport, recordFailure: { _ in })
    let files = ServerFilesService(client: client)
    await #expect(throws: ServerServiceError.tooLarge) {
      try await files.read(root: "/", path: "/file", offset: 0, identity: identity, limit: (1 << 20) + 1)
    }
    await #expect(throws: ServerServiceError.tooLarge) {
      try await client.execute(
        method: "files.upload.append", payload: Data(repeating: 0xff, count: 2 << 20),
        identity: identity, returning: Data.self)
    }
    await #expect(throws: ServerServiceError.tooLarge) {
      try await transport.exchange(Data(repeating: 0x20, count: (2 << 20) + 1), timeout: 5)
    }
  }

  @Test func downloadsBinaryWithPinnedReads() async throws {
    try await withLocalFolder { folder in
      let source = CopyHostFixture(role: .source)
      let reader = try await source.reader()
      let result = try await SSHFileDownloadTransfer.copy(reader, to: folder)
      #expect(result.bytes == Int64(CopyHostFixture.bytes.count))
      #expect(try Data(contentsOf: URL(filePath: result.path)) == CopyHostFixture.bytes)
      #expect(
        try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == [reader.basename])

      let reads = await source.reads
      #expect(reads.map(\.offset) == [0, 0, 0, 1 << 20, 2 << 20, 0])
      #expect(reads.map(\.limit) == [1, 1, 1 << 20, 1 << 20, 8_935, 1])
      #expect(reads.first?.revision == nil)
      #expect(reads.dropFirst().allSatisfy { $0.revision == CopyHostFixture.revision })
    }
  }

  @Test func downloadsEmptyFile() async throws {
    try await withLocalFolder { folder in
      let source = CopyHostFixture(role: .source, bytes: Data())
      let result = try await SSHFileDownloadTransfer.copy(source.reader(), to: folder)
      #expect(result.bytes == 0)
      #expect(try Data(contentsOf: URL(filePath: result.path)).isEmpty)
      #expect(
        await source.reads.map(\.revision) == [
          nil, CopyHostFixture.revision, CopyHostFixture.revision,
        ])
    }
  }

  @Test(arguments: [CopyHostFixture.Failure.midCopy, .finalValidation, .missing, .replaced])
  fileprivate func changedSourceLeavesNoLocalFile(failure: CopyHostFixture.Failure) async throws {
    try await withLocalFolder { folder in
      let source = CopyHostFixture(role: .source, failure: failure)
      let reader = try await source.reader()
      await #expect(throws: SSHFileUploadError.sourceChanged) {
        try await SSHFileDownloadTransfer.copy(reader, to: folder)
      }
      #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).isEmpty)
      #expect(await source.reads.count > 3)
    }
  }

  @MainActor @Test func staleOwnerAndMalformedReplyAreDistinct() async throws {
    let stale = CopyHostFixture(role: .source, failure: .stale)
    let staleReader = try await stale.reader()
    await #expect(throws: SSHFileUploadError.staleSession) { try await staleReader.validate() }

    let malformed = CopyHostFixture(role: .source, failure: .malformed)
    let malformedReader = try await malformed.reader()
    await #expect(throws: SSHFileUploadError.protocolFailure) {
      try await malformedReader.validate()
    }

    let owner = CopyHostFixture(role: .source)
    let ownerState = OwnerState()
    let reader = try await owner.reader(isCurrent: { ownerState.isCurrent })
    ownerState.isCurrent = false
    await #expect(throws: SSHFileUploadError.staleSession) { try await reader.validate() }
    #expect(await owner.reads.count == 1)
  }

  @Test(arguments: [false, true])
  func relaysOnlyToTheCapturedDestination(changeSource: Bool) async throws {
    let source = CopyHostFixture(role: .source, failure: changeSource ? .midCopy : nil)
    let destination = CopyHostFixture(role: .destination)
    let reader = try await source.reader()
    let upload = try HostFileUpload(
      client: destination.client, identity: destination.identity,
      advertisedMethods: HostFileUpload.hostMethods)
    if changeSource {
      await #expect(throws: SSHFileUploadError.sourceChanged) {
        try await upload.upload(
          reader, to: CopyHostFixture.directory, policy: .keepBoth, isCurrent: { true })
      }
      #expect(await destination.operations == ["beginHost", "append", "release"])
      #expect(await destination.uploaded == CopyHostFixture.bytes.prefix(1 << 20))
      #expect(await destination.digest == nil)
    } else {
      let result = try await upload.upload(
        reader, to: CopyHostFixture.directory, policy: .keepBoth, isCurrent: { true })
      #expect(result.path == CopyHostFixture.path)
      #expect(
        await destination.operations == ["beginHost"] + Array(repeating: "append", count: 3) + [
          "commit", "release",
        ])
      #expect(await destination.uploaded == CopyHostFixture.bytes)
      let expected = SHA256.hash(data: CopyHostFixture.bytes).map { String(format: "%02x", $0) }
        .joined()
      #expect(await destination.digest == expected)
    }
    #expect(await source.operations.isEmpty)
    #expect(await destination.reads.isEmpty)
    #expect(await source.reads.dropFirst().allSatisfy { $0.revision == CopyHostFixture.revision })
  }

  @Test(arguments: [false, true])
  func sendsExecutableAndCreatesFoldersOnlyWithFolderSupport(supportsFolders: Bool) async throws {
    let source = CopyHostFixture(role: .source, bytes: Data("#!".utf8), executable: true)
    let destination = CopyHostFixture(role: .destination)
    let upload = try HostFileUpload(
      client: destination.client, identity: destination.identity,
      advertisedMethods: HostFileUpload.hostMethods.union(supportsFolders ? ["files.mkdir"] : []))
    #expect(upload.supportsFolders == supportsFolders)
    _ = try await upload.upload(
      source.reader(), to: CopyHostFixture.directory, policy: .keepBoth, isCurrent: { true })
    #expect(await destination.sentExecutable == (supportsFolders ? true : nil))

    let begun = await destination.operations
    if supportsFolders {
      try await upload.createFolder(CopyHostFixture.directory + "/new")
      await #expect(throws: SSHFileUploadError.folderExists) {
        try await upload.createFolder(CopyHostFixture.directory + "/new")
      }
      #expect(await destination.operations == begun + ["mkdir", "mkdir"])
    } else {
      await #expect(throws: SSHFileUploadError.destinationUnavailable) {
        try await upload.createFolder(CopyHostFixture.directory + "/new")
      }
      #expect(await destination.operations == begun)
    }
  }

  @Test func hostUploadRequiresAdvertisedMethod() {
    let destination = CopyHostFixture(role: .destination)
    #expect(throws: ServerServiceError.unsupported) {
      try HostFileUpload(
        client: destination.client, identity: destination.identity,
        advertisedMethods: HostFileUpload.methods)
    }
  }

  private func withLocalFolder(_ copy: (SSHLocalCopyFolder) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    try await copy(SSHLocalCopyFolder.capture(directory))
  }
}

@MainActor
private final class OwnerState {
  var isCurrent = true
}

private actor CopyHostFixture: ServerServiceTransport {
  enum Role: String { case source, destination }
  enum Failure: Sendable { case midCopy, finalValidation, missing, replaced, stale, malformed }
  struct Read {
    let offset, limit: Int
    let revision: String?
  }

  static let bytes = Data((0..<((2 << 20) + 8_935)).map { UInt8(truncatingIfNeeded: $0) })
  static let revision = String(repeating: "a", count: 64)
  static let directory = "/same/folder"
  static let path = directory + "/binary.dat"
  let identity: ServerIdentity
  private let role: Role
  private let bytes: Data
  private let failure: Failure?
  private let uploadID = UUID().uuidString
  private var expectedSize = 0
  private(set) var reads: [Read] = []
  private(set) var operations: [String] = []
  private(set) var appendSizes: [Int] = []
  private(set) var uploaded = Data()
  private(set) var digest: String?
  private(set) var sentExecutable: Bool?
  private let executable: Bool

  init(
    role: Role, bytes: Data = CopyHostFixture.bytes, failure: Failure? = nil,
    executable: Bool = false
  ) {
    self.executable = executable
    self.role = role
    self.bytes = bytes
    self.failure = failure
    identity = ServerIdentity(serverID: role.rawValue, epoch: "original")
  }

  nonisolated var client: ServerServiceClient {
    ServerServiceClient(transport: self, boundIdentity: identity, recordFailure: { _ in })
  }

  nonisolated func reader(
    isCurrent: @escaping @MainActor @Sendable () -> Bool = { true }
  ) async throws -> SSHFileCopyReader {
    try await HostFileCopySource.capture(
      client: client, identity: identity, path: Self.path, isCurrent: isCurrent)
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let frame = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try #require(frame["service"] as? [String: Any])
    let method = try #require(service["method"] as? String)
    let payload = try #require(service["payload"] as? [String: Any])
    let owner = try #require(service["identity"] as? [String: String])
    #expect(owner == ["serverID": identity.serverID, "epoch": identity.epoch])
    var reply: [String: Any] = [
      "version": 1, "id": try #require(service["id"] as? String), "identity": owner, "revision": 0,
    ]
    switch method {
    case "server.info":
      reply["result"] = [
        "hostname": identity.serverID, "home": "/", "os": "linux",
        "methods": Array(HostFileUpload.hostMethods),
      ]
    case "files.read":
      try #require(role == .source)
      try read(payload, reply: &reply)
    case "files.mkdir":
      #expect(Set(payload.keys) == ["path"])
      if operations.contains("mkdir") {
        reply["error"] = ["code": "exists", "message": "exists"]
      } else {
        reply["result"] = ["kind": "directory", "size": 64]
      }
      operations.append("mkdir")
    default:
      try #require(role == .destination)
      reply["result"] = try upload(method, payload: payload)
    }
    return try JSONSerialization.data(
      withJSONObject: ["type": "service", "service": reply], options: .withoutEscapingSlashes)
  }

  private func read(_ payload: [String: Any], reply: inout [String: Any]) throws {
    #expect(payload["root"] as? String == Self.directory)
    #expect(payload["path"] as? String == Self.path)
    #expect(payload["encoding"] as? String == "base64")
    let offset = try #require(payload["offset"] as? Int)
    let limit = try #require(payload["max_bytes"] as? Int)
    let revision = payload["expected_revision"] as? String
    #expect(revision == (reads.isEmpty ? nil : Self.revision))
    reads.append(Read(offset: offset, limit: limit, revision: revision))
    let code: String?
    switch failure {
    case .midCopy where offset > 0, .finalValidation where offset == 0 && reads.count > 3:
      code = "file_changed"
    case .missing where offset > 0: code = "not_found"
    case .replaced where offset > 0: code = "is_directory"
    default: code = nil
    }
    if let code {
      reply["error"] = ["code": code, "message": code]
      return
    }
    if failure == .stale && reads.count > 1 {
      reply["identity"] = ["serverID": identity.serverID, "epoch": "different"]
    }
    let end = min(offset + limit, bytes.count)
    reply["result"] = [
      "kind": "file", "size": bytes.count, "offset": offset, "hasMore": end < bytes.count,
      "revision": Self.revision,
      "data": failure == .malformed && reads.count > 1
        ? "!" : bytes[offset..<end].base64EncodedString(),
    ].merging(executable ? ["executable": true] : [:]) { first, _ in first }
  }

  private func upload(_ method: String, payload: [String: Any]) throws -> [String: Any] {
    let operation = try #require(method.split(separator: ".").last).description
    operations.append(operation)
    var state = "staging"
    switch method {
    case "files.upload.beginHost":
      sentExecutable = payload["executable"] as? Bool
      #expect(
        Set(payload.keys).subtracting(["executable"]) == ["directory", "name", "size", "collision"])
      #expect(payload["directory"] as? String == Self.directory)
      #expect(payload["name"] as? String == "binary.dat")
      #expect(payload["collision"] as? String == "keepBoth")
      expectedSize = try #require(payload["size"] as? Int)
    case "files.upload.append":
      #expect(payload["offset"] as? Int == uploaded.count)
      let encoded = try #require(payload["data"] as? String)
      let chunk = try #require(Data(base64Encoded: encoded))
      appendSizes.append(chunk.count)
      uploaded.append(chunk)
    case "files.upload.commit":
      digest = try #require(payload["digest"] as? String)
      state = "published"
    case "files.upload.release":
      break
    default:
      Issue.record("Unexpected upload method \(method)")
      throw ServerServiceError.unsupported
    }
    if operation != "beginHost" { #expect(payload["id"] as? String == uploadID) }
    var receipt: [String: Any] = [
      "id": uploadID, "size": expectedSize, "received": uploaded.count, "state": state,
    ]
    if operation == "beginHost" { receipt["destinationIdentity"] = ["device": 1, "inode": 2] }
    if operation == "commit" { receipt["path"] = Self.path }
    return receipt
  }
}
