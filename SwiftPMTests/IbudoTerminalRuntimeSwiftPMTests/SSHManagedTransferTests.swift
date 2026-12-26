import AppKit
import CryptoKit
import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore
import IbudoServices
import Testing

@testable import IbudoTerminalRuntime

struct SSHManagedTransferTests {
  enum PasteOutcome: CaseIterable {
    case delivered, deliveryFailed, uploadAndCleanupFailed
  }

  @MainActor @Test(arguments: [false, true], PasteOutcome.allCases)
  func managedPasteKeepsStagedDirectoryOnlyWhenDelivered(
    isFile: Bool, outcome: PasteOutcome
  ) async throws {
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
    let uploadFails = outcome == .uploadAndCleanupFailed
    let owner = ManagedUploadStub(
      size: size, commitState: uploadFails ? "failed" : "completed", failPasteCleanup: uploadFails)
    let resource = ServerSSHConnectionResource(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: "connection",
      generation: "generation", terminalID: "terminal", profileID: "profile", profileRevision: 1)
    let pane: PaneContentID = "managed-paste"
    let adapter = RecordingTerminalRuntimeAdapter()
    let pasteboard = RecordingTerminalPasteboard(initialText: "original")
    adapter.pasteSucceeds = outcome == .delivered
    pasteboard.restoreSucceeds = outcome != .delivered
    adapter.clipboardTextProvider = { pasteboard.string }
    let registry = TerminalRuntimeRegistry(adapter: adapter, pasteboard: pasteboard)
    registry.sshProcessLifecycleStore.publishManaged(
      try managedSSHSnapshot("connected", resource: resource), for: pane)
    registry.entries[pane] = Entry(paneContentID: pane, state: .running, isSSH: true)
    registry.sshRemoteCWDBindings[pane] = .init(
      processGeneration: SSHProcessGeneration(managed: resource),
      launchIdentity: .testProfile(address: "example.invalid"), managedResource: resource)
    let generation = SSHCapabilityConnectionGeneration()
    let helper = try JSONDecoder().decode(
      ServerSSHHelperSnapshot.self,
      from: Data(#"{"generation":"helper","sessionID":"helper","state":"ready","capabilities":["control","filesystem.transport"]}"#.utf8))
    registry.sshRemoteCapabilityGenerations[pane] = generation
    registry.sshRemoteCapabilitySnapshots[pane] = .init(
      ownerHelper: helper, paneContentID: pane, generation: generation)
    registry.bindManagedSSHTransferRequest { _, _, method, payload, _ in
      let request = try JSONDecoder().decode(ServerSSHUploadRequest.self, from: payload)
      return try await owner.request(method, request)
    }
    var completion: SSHImagePasteEvent?
    registry.bindImagePasteObserver { event in
      if event.phase == .failed || event.phase == .succeeded { completion = event }
    }

    try #require(registry.captureImagePaste(in: pane, pasteboard: board))
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while completion == nil && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }

    switch outcome {
    case .delivered:
      #expect(adapter.deliveredPasteTexts.count == 1)
      #expect(completion?.phase == .succeeded)
      let methods = await owner.methods
      #expect(methods.suffix(2) == ["ssh.upload.release", "ssh.paste.release"])
      #expect(!methods.contains("ssh.paste.cleanup"))
      let stagedDirectory = await owner.stagedDirectory
      #expect(stagedDirectory != nil)
    case .deliveryFailed:
      #expect(adapter.deliveredPasteTexts.count == 1)
      #expect(completion?.diagnosticCode == SSHImagePasteError.deliveryFailed.rawValue)
      #expect(await owner.methods.suffix(2) == ["ssh.upload.release", "ssh.paste.cleanup"])
      #expect(await owner.stagedDirectory == nil)
    case .uploadAndCleanupFailed:
      #expect(adapter.deliveredPasteTexts.isEmpty)
      #expect(completion?.phase == .failed)
      #expect(completion?.diagnosticCode == "file_paste_remote_failure_cleanup_failed")
      #expect(await owner.methods.suffix(2) == ["ssh.upload.release", "ssh.paste.cleanup"])
    }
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
      request: { _, _, _ in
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

  @Test(arguments: [
    ("source_changed", SSHFileUploadError.sourceChanged),
    ("same_file", SSHFileUploadError.sameFile),
    ("remote:create_failed", SSHFileUploadError.remote("create_failed")),
  ])
  func failedReceiptKeepsTypedCopyErrors(code: String, expected: SSHFileUploadError) throws {
    let status = try JSONDecoder().decode(
      ServerSSHUploadStatus.self,
      from: JSONSerialization.data(withJSONObject: [
        "id": "11111111-2222-3333-4444-555555555555", "state": "failed",
        "received": 0, "expectedSize": 10, "error": code,
      ]))
    #expect(throws: expected) { try make(ManagedUploadStub(size: 10)).checkFailure(status) }
  }

  @Test(arguments: [1, 2])
  func uploadsBoundedChunksAndPublishesOnlyAfterCompleteSourceValidation(sharing: Int) async throws {
    let chunk = ServerSSHUploadRequest.maximumChunkBytes
    let bytes = Data(repeating: 7, count: 2 * chunk + 4_465)
    let owner = ManagedUploadStub(size: Int64(bytes.count))
    let transfer = make(owner)
    var source = SSHFileCopyReader(
      basename: "source.bin", size: Int64(bytes.count), chunkSize: chunk, validate: {},
      readChunk: { offset, count in
        bytes.subdata(in: Int(offset)..<min(Int(offset) + count, bytes.count))
      })
    source.share = { chunk / sharing }
    let result = try await transfer.upload(
      source, destination: "/dest", collisionPolicy: .replace,
      validate: {}, progress: { _ in }, finalizing: {})
    #expect(result.path == "/dest/source.bin")
    #expect(
      await owner.chunks == Array(repeating: chunk / sharing, count: 2 * sharing) + [4_465])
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

  @Test(arguments: ["completed", "failed"])
  func cancellingAfterTheCommitReportsWhatTheOwnerDid(state: String) async throws {
    let commit = TransferSuspension()
    let owner = ManagedUploadStub(size: 0, commitState: state, commitPause: commit)
    let task = Task {
      try await make(owner).upload(
        emptyReader, destination: "/dest", collisionPolicy: .keepBoth,
        validate: {}, progress: { _ in }, finalizing: {})
    }
    await commit.waitUntilPaused()
    task.cancel()
    await commit.resume()
    if state == "completed" {
      #expect(try await task.value.path == "/dest/source.bin")
    } else {
      await #expect(throws: SSHFileUploadError.remote("collision")) { try await task.value }
    }
    #expect(
      await owner.methods == [
        "ssh.upload.begin", "ssh.upload.status", "ssh.upload.commit", "ssh.upload.status",
        "ssh.upload.release",
      ])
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

  @Test(arguments: [false, true], [false, true])
  func invalidatingStagedBeginReleasesWithoutSubmitting(copy: Bool, cancel: Bool) async throws {
    let owner = ManagedBeginExchange(pauseMethod: "ssh.exchange.append")
    let invalidation = TransferInvalidation()
    let task = Task {
      try await begin(owner, copy: copy, validate: { try await invalidation.validate() })
    }
    await owner.reply.waitUntilPaused()
    if cancel {
      task.cancel()
    } else {
      await invalidation.invalidate()
    }
    await owner.reply.resume()
    let expected: SSHFileUploadError = cancel ? .cancelled : .staleSession
    await #expect(throws: expected) { try await task.value }
    #expect(
      await owner.methods == ["ssh.exchange.begin", "ssh.exchange.append", "ssh.exchange.release"])
  }

  @Test(arguments: [false, true], ["failed", "completed", "unconfirmed"])
  func cancellingAcceptedBeginReconcilesItsReceipt(copy: Bool, cancelState: String) async throws {
    let owner = ManagedBeginExchange(pauseMethod: "ssh.exchange.submit", cancelState: cancelState)
    let task = Task { try await begin(owner, copy: copy, validate: {}) }
    await owner.reply.waitUntilPaused()
    task.cancel()
    await owner.reply.resume()
    // An upload has committed nothing yet; a copy runs on the owner and may have published.
    if copy && cancelState == "completed" {
      #expect(try await task.value.path == "/dest/source.bin")
    } else {
      let expected: SSHFileUploadError =
        copy && cancelState == "unconfirmed" ? .unconfirmed : .cancelled
      await #expect(throws: expected) { try await task.value }
    }
    var methods = [
      "ssh.exchange.begin", "ssh.exchange.append", "ssh.exchange.submit", "ssh.exchange.page",
      "ssh.exchange.release", "ssh.upload.cancel",
    ]
    if cancelState != "unconfirmed" { methods.append("ssh.upload.release") }
    #expect(await owner.methods == methods)
  }

  private func begin(
    _ owner: ManagedBeginExchange, copy: Bool, validate: @escaping @Sendable () async throws -> Void
  ) async throws -> SSHFileUploadResult {
    let resource = ServerSSHConnectionResource(
      owner: .init(serverID: "owner", epoch: "epoch"), connectionID: "connection",
      generation: "generation", terminalID: "terminal", profileID: "profile", profileRevision: 1)
    let service = ServerSSHService(client: .init(transport: owner))
    let request: @Sendable (
      String, Data, (@Sendable () async throws -> Void)?
    ) async throws -> Data = { method, payload, beforeSubmit in
      try await service.transferRequest(
        resource: resource, sessionID: "helper", method: method, payload: payload,
        beforeSubmit: beforeSubmit)
    }
    let transfer = SSHManagedTransfer(
      request: { try await request($0, JSONEncoder().encode($1), $2) },
      reference: ServerSSHUploadRequest(resource: resource, sessionID: "helper"))
    if copy {
      let session = ServerSSHTransferSession(resource: resource, sessionID: "helper")
      return try await transfer.copy(
        ServerSSHCopyRequest(
          source: session, destination: session, path: "/source.bin", revision: "revision",
          size: 0, directory: "/dest", collisionPolicy: .keepBoth),
        basename: "source.bin", begin: { try await request("ssh.copy.begin", $0, $1) },
        validate: validate, progress: { _ in }, finalizing: {})
    }
    return try await transfer.upload(
      emptyReader, destination: "/dest", collisionPolicy: .keepBoth,
      validate: validate, progress: { _ in }, finalizing: {})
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
      request: { method, request, beforeSubmit in
        try await beforeSubmit?()
        return try await owner.request(method, request)
      },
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
  let commitState: String
  let pollCommit: Bool
  let failPasteCleanup: Bool
  let commitPause: TransferSuspension?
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
    size: Int64, loseCommit: Bool = false, commitState: String = "completed",
    pollCommit: Bool = false, failPasteCleanup: Bool = false,
    commitPause: TransferSuspension? = nil
  ) {
    self.size = size
    self.loseCommit = loseCommit
    self.commitState = commitState
    self.pollCommit = pollCommit
    self.failPasteCleanup = failPasteCleanup
    self.commitPause = commitPause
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
        if failPasteCleanup { throw ServerServiceError.disconnected }
        if pasteReleased { throw ServerServiceError.remote(code: "missing_paste", message: "Released") }
        stagedDirectory = nil
      case "ssh.paste.release":
        #expect(request.id == pasteID)
        pasteReleased = true
      default: throw ServerServiceError.unsupported
      }
      return try JSONSerialization.data(withJSONObject: ["id": pasteID])
    }
    #expect(request.id == (method == "ssh.upload.begin" ? nil : id))
    var state = "receiving"
    switch method {
    case "ssh.upload.begin":
      #expect(request.expectedSize == size)
      basename = try #require(request.basename)
      destination = try #require(request.destination)
      state = "starting"
    case "ssh.upload.append":
      let data = try #require(request.data)
      #expect(request.offset == received)
      chunks.append(data.count)
      received += Int64(data.count)
    case "ssh.upload.commit":
      hash = request.sha256
      if loseCommit { throw ServerServiceError.disconnected }
      committed = true
      if let commitPause {
        await commitPause.pause()
        try Task.checkCancellation()
      }
      state = pollCommit ? "finalizing" : commitState
    case "ssh.upload.status" where committed: state = commitState
    case "ssh.upload.cancel": state = "failed"
    default: break
    }
    var value: [String: Any] = [
      "id": id, "state": state, "received": received, "expectedSize": size,
    ]
    if state == "completed" {
      value["result"] = [
        "type": "result", "operationID": id, "outcome": "uploaded", "basename": basename,
        "path": destination + "/" + basename, "bytes": size,
      ]
    }
    if state == "failed" && committed { value["error"] = "collision" }
    return try JSONSerialization.data(withJSONObject: value)
  }
}

private actor ManagedBeginExchange: ServerServiceTransport {
  let reply = TransferSuspension()
  let pauseMethod: String
  let cancelState: String
  private let exchangeID = "11111111-2222-3333-4444-555555555555"
  private let jobID = "11111111-2222-3333-4444-555555555556"
  private(set) var methods: [String] = []
  private var received = 0
  private var result = Data()

  init(pauseMethod: String, cancelState: String = "failed") {
    self.pauseMethod = pauseMethod
    self.cancelState = cancelState
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try #require(envelope["service"] as? [String: Any])
    let payload = try #require(service["payload"] as? [String: Any])
    let method = try #require(service["method"] as? String)
    if method != "server.info" { methods.append(method) }
    if method == pauseMethod {
      await reply.pause()
      if method == "ssh.exchange.submit" { try Task.checkCancellation() }
    }
    let value: [String: Any]
    switch method {
    case "server.info":
      value = ["hostname": "owner", "home": "/owner", "os": "darwin", "methods": [] as [String]]
    case "ssh.exchange.begin":
      value = receipt()
    case "ssh.exchange.append":
      #expect(payload["id"] as? String == exchangeID)
      let encoded = try #require(payload["data"] as? String)
      let data = try #require(Data(base64Encoded: encoded))
      received += data.count
      value = receipt()
    case "ssh.exchange.submit":
      #expect(payload["id"] as? String == exchangeID)
      result = try JSONSerialization.data(withJSONObject: job(state: "starting"))
      value = receipt()
    case "ssh.exchange.page":
      value = [
        "id": exchangeID, "offset": 0, "size": result.count, "data": result.base64EncodedString(),
      ]
    case "ssh.exchange.release":
      #expect(payload["id"] as? String == exchangeID)
      value = receipt()
    case "ssh.upload.cancel", "ssh.upload.release", "ssh.upload.status":
      #expect(payload["id"] as? String == jobID)
      value = job(state: cancelState)
    default:
      throw ServerServiceError.unsupported
    }
    return try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "id": try #require(service["id"] as? String), "version": 1,
        "identity": ["serverID": "owner", "epoch": "epoch"], "revision": 1, "result": value,
      ],
    ])
  }

  private func receipt() -> [String: Any] {
    ["id": exchangeID, "state": result.isEmpty ? "staging" : "completed",
      "received": received, "size": result.count, "revision": 1]
  }

  private func job(state: String) -> [String: Any] {
    var job: [String: Any] = ["id": jobID, "state": state, "expectedSize": 0, "received": 0]
    if state == "completed" {
      job["result"] = [
        "type": "result", "operationID": jobID, "outcome": "uploaded", "basename": "source.bin",
        "path": "/dest/source.bin", "bytes": 0,
      ]
    }
    return job
  }
}
