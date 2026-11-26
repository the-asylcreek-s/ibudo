import AppKit
import CryptoKit
import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

struct SSHManagedTransferTests {
  @MainActor @Test(arguments: [false, true])
  func managedPasteDeliveryFailureCleansStagedDirectory(isFile: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let file = URL(filePath: #filePath)
    let png = Data([137, 80, 78, 71, 0, 255, 10, 13])
    let size: Int64
    if isFile {
      try #require(board.writeObjects([file as NSURL]))
      size = try SSHLocalUploadFile.capture(file).size
    } else {
      try #require(board.setData(png, forType: .png))
      size = Int64(png.count)
    }
    let owner = ManagedUploadStub(size: size)
    let resource = ServerSSHConnectionResource(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: "connection",
      generation: "generation", terminalID: "terminal", profileID: "profile", profileRevision: 1)
    let pane: PaneContentID = "managed-paste"
    let adapter = RecordingTerminalRuntimeAdapter()
    let pasteboard = RecordingTerminalPasteboard(initialText: "original")
    adapter.pasteSucceeds = false
    adapter.clipboardTextProvider = { pasteboard.string }
    let registry = TerminalRuntimeRegistry(adapter: adapter, pasteboard: pasteboard)
    let process = registry.sshProcessLifecycleStore.beginGeneration(for: pane)
    registry.sshProcessLifecycleStore.apply(
      .execSucceeded, paneContentID: pane, generation: process.generation)
    registry.entries[pane] = Entry(paneContentID: pane, state: .running, isSSH: true)
    registry.sshRemoteCWDBindings[pane] = .init(
      processGeneration: process.generation, channel: nil,
      launchIdentity: .testProfile(address: "example.invalid"), capabilityEnvironment: [:],
      managedResource: resource)
    let generation = SSHCapabilityConnectionGeneration()
    let helper = try JSONDecoder().decode(
      ServerSSHHelperSnapshot.self,
      from: Data(#"{"generation":"helper","sessionID":"helper","state":"ready","capabilities":["control","filesystem.transport"]}"#.utf8))
    registry.sshRemoteCapabilityGenerations[pane] = generation
    registry.sshRemoteCapabilitySnapshots[pane] = .init(
      ownerHelper: helper, paneContentID: pane, generation: generation)
    registry.bindManagedSSHTransferRequest { _, _, method, payload in
      let request = try JSONDecoder().decode(ServerSSHUploadRequest.self, from: payload)
      return try await owner.request(method, request)
    }
    var failure: SSHImagePasteEvent?
    registry.bindImagePasteObserver { event in
      if event.phase == .failed { failure = event }
    }

    try #require(registry.captureImagePaste(in: pane, pasteboard: board))
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while failure == nil && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }

    #expect(adapter.deliveredPasteTexts.count == 1)
    #expect(failure?.diagnosticCode == SSHImagePasteError.deliveryFailed.rawValue)
    #expect(await owner.methods.suffix(2) == ["ssh.upload.release", "ssh.paste.cleanup"])
    #expect(await owner.stagedDirectory == nil)
  }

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

  @Test(arguments: ["failed", "cancelled", "unconfirmed"], [false, true])
  func commitReleasesOnlyDefinitiveFailures(state: String, polled: Bool) async throws {
    let owner = ManagedUploadStub(size: 0, commitState: state, pollCommit: polled)
    let expected: SSHFileUploadError =
      state == "failed" ? .remote("collision") : state == "cancelled" ? .cancelled : .unconfirmed
    await #expect(throws: expected) {
      try await make(owner).upload(
        emptyReader, destination: "/dest", collisionPolicy: .keepBoth,
        validate: {}, progress: { _ in }, finalizing: {})
    }
    var methods = ["ssh.upload.begin", "ssh.upload.status", "ssh.upload.commit"]
    if polled { methods.append("ssh.upload.status") }
    if state != "unconfirmed" { methods.append("ssh.upload.release") }
    #expect(await owner.methods == methods)
  }

  @Test func destinationInvalidatedDuringSourceProbeNeverBegins() async throws {
    let owner = ManagedUploadStub(size: 0)
    let invalidation = TransferInvalidation()
    let probe = TransferSuspension()
    let source = SSHFileCopyReader(
      basename: "source.bin", size: 0, validate: { await probe.pause() },
      readChunk: { _, _ in Data() })
    let task = Task {
      try await make(owner).upload(
        source, destination: "/dest", collisionPolicy: .keepBoth,
        validate: { try await invalidation.validate() }, progress: { _ in }, finalizing: {})
    }
    await probe.waitUntilPaused()
    await invalidation.invalidate()
    await probe.resume()
    await #expect(throws: SSHFileUploadError.staleSession) { try await task.value }
    #expect(await owner.methods.isEmpty)
  }

  @Test(arguments: [false, true], ["failed", "completed", "unconfirmed"])
  func cancellingAcceptedBeginReconcilesItsReceipt(copy: Bool, cancelState: String) async throws {
    let receipt = TransferSuspension()
    let owner = ManagedUploadStub(size: 0, beginReply: receipt, cancelState: cancelState)
    let transfer = make(owner)
    let task = Task {
      if copy {
        let session = ServerSSHTransferSession(
          resource: ServerSSHConnectionResource(
            owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: "connection",
            generation: "generation", terminalID: "terminal", profileID: "profile",
            profileRevision: 1),
          sessionID: "helper")
        return try await transfer.copy(
          ServerSSHCopyRequest(
            source: session, destination: session, path: "/source.bin", revision: "revision",
            size: 0, directory: "/dest", collisionPolicy: .keepBoth),
          basename: "source.bin",
          begin: { _ in try await owner.request("ssh.copy.begin", transfer.reference) },
          validate: {}, progress: { _ in }, finalizing: {})
      }
      return try await transfer.upload(
        emptyReader, destination: "/dest", collisionPolicy: .keepBoth,
        validate: {}, progress: { _ in }, finalizing: {})
    }
    await receipt.waitUntilPaused()
    task.cancel()
    await receipt.resume()
    let expected: SSHFileUploadError = cancelState == "failed" ? .cancelled : .unconfirmed
    await #expect(throws: expected) { try await task.value }
    var methods = [copy ? "ssh.copy.begin" : "ssh.upload.begin", "ssh.upload.cancel"]
    if cancelState != "unconfirmed" { methods.append("ssh.upload.release") }
    #expect(await owner.methods == methods)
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

private actor TransferSuspension {
  private var continuation: CheckedContinuation<Void, Never>?
  private var observer: CheckedContinuation<Void, Never>?

  func pause() async {
    await withCheckedContinuation {
      continuation = $0
      observer?.resume()
      observer = nil
    }
  }

  func waitUntilPaused() async {
    if continuation == nil { await withCheckedContinuation { observer = $0 } }
  }

  func resume() {
    continuation?.resume()
    continuation = nil
  }
}

private actor ManagedUploadStub {
  let id = "11111111-2222-3333-4444-555555555555"
  let pasteID = "55555555-4444-3333-2222-111111111111"
  let size: Int64
  let loseCommit: Bool
  let beginReply: TransferSuspension?
  let cancelState: String
  let commitState: String
  let pollCommit: Bool
  private var committed = false
  var methods: [String] = []
  var chunks: [Int] = []
  var received: Int64 = 0
  var hash: String?
  var stagedDirectory: String?
  private var pasteReleased = false
  private var basename = "source.bin"
  private var destination = "/dest"
  init(
    size: Int64, loseCommit: Bool = false, beginReply: TransferSuspension? = nil,
    cancelState: String = "failed", commitState: String = "completed", pollCommit: Bool = false
  ) {
    self.size = size
    self.loseCommit = loseCommit
    self.beginReply = beginReply
    self.cancelState = cancelState
    self.commitState = commitState
    self.pollCommit = pollCommit
  }
  func request(_ method: String, _ request: ServerSSHUploadRequest) async throws -> Data {
    methods.append(method)
    #expect(
      request.connectionID == "connection" && request.generation == "generation"
        && request.sessionID == "helper")
    if method.hasPrefix("ssh.paste.") {
      switch method {
      case "ssh.paste.create":
        stagedDirectory = "/tmp/ibudo-paste-\(pasteID)-0123456789"
        return try JSONSerialization.data(withJSONObject: [
          "id": pasteID, "directory": try #require(stagedDirectory),
        ])
      case "ssh.paste.cleanup":
        #expect(request.id == pasteID)
        if pasteReleased { throw ServerServiceError.remote(code: "missing_paste", message: "Released") }
        stagedDirectory = nil
      case "ssh.paste.release":
        #expect(request.id == pasteID)
        pasteReleased = true
      default: throw ServerServiceError.unsupported
      }
      return try JSONSerialization.data(withJSONObject: ["id": pasteID])
    }
    if method.hasSuffix(".begin") {
      #expect(request.id == nil)
      if let beginReply {
        await beginReply.pause()
        if Task.isCancelled { throw SSHFileUploadError.unconfirmed }
      }
    } else {
      #expect(request.id == id)
    }
    var state = "receiving"
    var result: [String: Any] = [:]
    switch method {
    case "ssh.upload.begin":
      #expect(request.expectedSize == size)
      basename = try #require(request.basename)
      destination = try #require(request.destination)
      state = "starting"
    case "ssh.copy.begin": state = "starting"
    case "ssh.upload.append":
      let data = try #require(request.data)
      #expect(request.offset == received)
      chunks.append(data.count)
      received += Int64(data.count)
    case "ssh.upload.commit":
      hash = request.sha256
      if loseCommit { throw ServerServiceError.disconnected }
      committed = true
      state = pollCommit ? "finalizing" : commitState
      if state == "completed" {
        result = [
          "type": "result", "operationID": id, "outcome": "uploaded", "basename": basename,
          "path": destination + "/" + basename, "bytes": size,
        ]
      }
    case "ssh.upload.status" where committed: state = commitState
    case "ssh.upload.cancel": state = cancelState
    default: break
    }
    var value: [String: Any] = [
      "id": id, "state": state, "received": received, "expectedSize": size,
    ]
    if !result.isEmpty { value["result"] = result }
    if state == "failed" && committed { value["error"] = "collision" }
    return try JSONSerialization.data(withJSONObject: value)
  }
}
