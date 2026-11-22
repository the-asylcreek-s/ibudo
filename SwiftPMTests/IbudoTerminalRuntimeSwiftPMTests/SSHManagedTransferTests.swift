import CryptoKit
import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

struct SSHManagedTransferTests {
  @Test func identityChangeDuringReceiptReleaseRemainsUnconfirmed() async throws {
    let owner = ManagedUploadStub(size: 0)
    let transfer = make(owner)
    await #expect(throws: SSHFileUploadError.unconfirmed) {
      try await transfer.upload(
        emptyReader, destination: "/dest", collisionPolicy: .replace,
        validate: {
          if await owner.methods.contains("ssh.upload.release") {
            throw SSHFileUploadError.staleSession
          }
        }, progress: { _ in }, finalizing: {})
    }
    #expect(await owner.methods.filter { $0 == "ssh.upload.begin" }.count == 1)
    #expect(await owner.methods.last == "ssh.upload.release")
  }

  @Test(arguments: [false, true])
  func completedReceiptCannotBypassLateSessionValidation(polled: Bool) async throws {
    let owner = ManagedUploadStub(size: 0)
    let invalidation = TransferInvalidation()
    let completed = try JSONDecoder().decode(
      ServerSSHUploadStatus.self,
      from: JSONSerialization.data(withJSONObject: [
        "id": "11111111-2222-3333-4444-555555555555", "state": "completed",
        "expectedSize": 0, "received": 0,
      ]))
    let transfer = SSHManagedTransfer(
      request: { _, _ in
        await invalidation.invalidate()
        return try JSONEncoder().encode(completed)
      }, reference: make(owner).reference)
    var command = transfer.reference
    command.id = completed.id
    let accepted: ServerSSHUploadStatus
    if polled {
      accepted = try JSONDecoder().decode(
        ServerSSHUploadStatus.self,
        from: JSONSerialization.data(withJSONObject: [
          "id": completed.id, "state": "finalizing", "expectedSize": 0, "received": 0,
        ]))
    } else {
      accepted = completed
      await invalidation.invalidate()
    }
    await #expect(throws: SSHFileUploadError.unconfirmed) {
      try await transfer.wait(
        accepted, command: command, validate: { try await invalidation.validate() },
        progress: { _ in }, finalizing: {})
    }
  }

  @Test(arguments: ["id", "size", "negative", "overflow", "state"])
  func copyAcceptanceCannotPollAnUnboundOrMalformedReceipt(change: String) throws {
    let owner = ManagedUploadStub(size: 10)
    let value: [String: Any] = [
      "id": change == "id" ? "invalid" : "11111111-2222-3333-4444-555555555555",
      "state": change == "state" ? "unknown" : "receiving",
      "received": change == "negative" ? -1 : (change == "overflow" ? 11 : 0),
      "expectedSize": change == "size" ? 11 : 10,
    ]
    let status = try JSONDecoder().decode(
      ServerSSHUploadStatus.self,
      from: JSONSerialization.data(withJSONObject: value))
    #expect(throws: SSHFileUploadError.unconfirmed) {
      try make(owner).validateAcceptance(status, expectedSize: 10)
    }
  }

  @Test func uploadsBoundedChunksAndPublishesOnlyAfterCompleteSourceValidation() async throws {
    let bytes = Data(repeating: 7, count: 70_001)
    let owner = ManagedUploadStub(size: Int64(bytes.count))
    let transfer = make(owner)
    let source = SSHFileCopyReader(
      basename: "source.bin", size: Int64(bytes.count), validate: {},
      readChunk: { offset, count in
        bytes.subdata(in: Int(offset)..<min(Int(offset) + count, bytes.count))
      })
    let result = try await transfer.upload(
      source, destination: "/dest", collisionPolicy: .replace,
      validate: {}, progress: { _ in }, finalizing: {})
    #expect(result.path == "/dest/source.bin")
    #expect(await owner.chunks == [32_768, 32_768, 4_465])
    #expect(
      await owner.hash == SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
    #expect(await owner.methods.filter { $0 == "ssh.upload.begin" }.count == 1)
    #expect(await owner.methods.last == "ssh.upload.release")
  }

  @Test func lostCommitIsUnconfirmedAndNeverCancelsOrBeginsAgain() async throws {
    let owner = ManagedUploadStub(size: 0, loseCommit: true)
    await #expect(throws: SSHFileUploadError.unconfirmed) {
      try await make(owner).upload(
        emptyReader, destination: "/dest", collisionPolicy: .keepBoth,
        validate: {}, progress: { _ in }, finalizing: {})
    }
    #expect(await owner.methods == ["ssh.upload.begin", "ssh.upload.status", "ssh.upload.commit"])
  }

  @Test func sourceChangeBeforeCommitCancelsOnlyTransferAndReleasesReceipt() async throws {
    let owner = ManagedUploadStub(size: 1)
    let source = SSHFileCopyReader(
      basename: "source.bin", size: 1, validate: {},
      readChunk: { _, _ in throw SSHFileUploadError.sourceChanged })
    await #expect(throws: SSHFileUploadError.sourceChanged) {
      try await make(owner).upload(
        source, destination: "/dest", collisionPolicy: .keepBoth,
        validate: {}, progress: { _ in }, finalizing: {})
    }
    #expect(
      await owner.methods == [
        "ssh.upload.begin", "ssh.upload.status", "ssh.upload.cancel", "ssh.upload.release",
      ])
  }

  private var emptyReader: SSHFileCopyReader {
    SSHFileCopyReader(basename: "source.bin", size: 0, validate: {}, readChunk: { _, _ in Data() })
  }
  private func make(_ owner: ManagedUploadStub) -> SSHManagedTransfer {
    SSHManagedTransfer(
      request: { try await owner.request($0, $1) },
      reference: ServerSSHUploadRequest(
        resource: ServerSSHConnectionResource(
          owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: "connection",
          generation: "generation", terminalID: "terminal", profileID: "profile", profileRevision: 1
        ), sessionID: "helper"))
  }
}

private actor TransferInvalidation {
  private var invalid = false
  func invalidate() { invalid = true }
  func validate() throws {
    if invalid { throw SSHFileUploadError.staleSession }
  }
}

private actor ManagedUploadStub {
  let id = "11111111-2222-3333-4444-555555555555"
  let size: Int64
  let loseCommit: Bool
  var methods: [String] = []
  var chunks: [Int] = []
  var received: Int64 = 0
  var hash: String?
  init(size: Int64, loseCommit: Bool = false) {
    self.size = size
    self.loseCommit = loseCommit
  }
  func request(_ method: String, _ request: ServerSSHUploadRequest) throws -> Data {
    methods.append(method)
    #expect(
      request.connectionID == "connection" && request.generation == "generation"
        && request.sessionID == "helper")
    if method != "ssh.upload.begin" { #expect(request.id == id) }
    var state = "receiving"
    var result: [String: Any] = [:]
    switch method {
    case "ssh.upload.begin":
      #expect(request.expectedSize == size)
      state = "starting"
    case "ssh.upload.append":
      let data = try #require(request.data)
      #expect(request.offset == received)
      chunks.append(data.count)
      received += Int64(data.count)
    case "ssh.upload.commit":
      hash = request.sha256
      if loseCommit { throw ServerServiceError.disconnected }
      state = "completed"
      result = [
        "type": "result", "operationID": id, "outcome": "uploaded", "basename": "source.bin",
        "path": "/dest/source.bin", "bytes": size,
      ]
    case "ssh.upload.cancel": state = "failed"
    default: break
    }
    var value: [String: Any] = [
      "id": id, "state": state, "received": received, "expectedSize": size,
    ]
    if !result.isEmpty { value["result"] = result }
    return try JSONSerialization.data(withJSONObject: value)
  }
}
