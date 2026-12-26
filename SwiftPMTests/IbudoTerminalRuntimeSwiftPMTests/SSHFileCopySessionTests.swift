import CryptoKit
import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite @MainActor struct SSHFileCopySessionTests {
  private let revision = String(repeating: "a", count: 64)

  @Test func captureIgnoresFocusAndPinsRevisionOutsideCWD() async throws {
    let owner = ManagedCopyScript(changeAtFinalProbe: false, changeOnOwner: false)
    let registry = TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter())
    let session = try managedSession(managedResource("source", owner: "owner-a"), registry: registry)
    registry.bindManagedSSHFilesRequest { _, _, data in try await owner.read(data) }
    registry.focusedPaneContentID = "unrelated-pane"

    let file = try await registry.captureRemoteCopyFile("/outside/日本語.bin", session: session)

    #expect(file.basename == "日本語.bin")
    #expect(file.size == Int64(ManagedCopyScript.bytes.count))
    #expect(file.revision == revision)
    #expect(file.session.option.id == session.option.id)
    session.generation.markEnded()
    await #expect(throws: SSHFileUploadError.staleSession) {
      try await registry.copyReader(.remote(file)).readChunk(0, 1)
    }
  }

  @Test(arguments: ["not_found", "permission_denied", "is_directory", "file_changed"])
  func captureNormalizesFilesystemFailures(code: String) async throws {
    let registry = TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter())
    let session = try managedSession(managedResource("source", owner: "owner-a"), registry: registry)
    registry.bindManagedSSHFilesRequest { _, _, _ in
      RemoteCapabilityFrame(
        protocolVersion: 1, channel: .filesystem, requestID: .init(rawValue: "read"), sequence: 1,
        messageKind: .error, payload: try JSONEncoder().encode(["code": code]))
    }
    let expected: SSHFileUploadError =
      code == "is_directory"
      ? .sourceNotRegular
      : code == "file_changed" ? .sourceChanged : .sourceUnavailable

    await #expect(throws: expected) {
      try await registry.captureRemoteCopyFile("/source", session: session)
    }
  }

  @Test(arguments: ["short", "offset", "revision", "invalidBase64", "stale"])
  func capturedReadsRejectMalformedChangedAndStaleResponses(mode: String) async throws {
    let registry = TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter())
    let session = try managedSession(managedResource("source", owner: "owner-a"), registry: registry)
    let generation = session.generation
    let revision = revision
    registry.bindManagedSSHFilesRequest { _, _, _ in
      if mode == "stale" { generation.markEnded() }
      let bytes = mode == "short" ? Data([1]) : Data([1, 2])
      let payload: [String: Any] = [
        "kind": "file", "size": 2, "offset": mode == "offset" ? 1 : 0, "encoding": "base64",
        "data": mode == "invalidBase64" ? "**" : bytes.base64EncodedString(),
        "revision": mode == "revision" ? String(repeating: "b", count: 64) : revision,
        "hasMore": false,
      ]
      return RemoteCapabilityFrame(
        protocolVersion: 1, channel: .filesystem, requestID: .init(rawValue: "read"), sequence: 1,
        messageKind: .response, payload: try JSONSerialization.data(withJSONObject: payload))
    }
    do {
      _ = try await registry.readCopyFile(
        "/file", session: session, offset: 0, maxBytes: 2, revision: revision)
      Issue.record("Read accepted \(mode)")
    } catch {
      if mode == "revision" {
        #expect(error as? SSHFileUploadError == .sourceChanged)
      } else if mode == "stale" {
        #expect(error as? SSHFileUploadError == .staleSession)
      } else {
        #expect(error as? SSHRemoteFilesError == .protocolFailure)
      }
    }
  }

  @Test(arguments: [true, false])
  func uploadKeepsTheExecutableBitOnlyWhenTheOwnerAcceptsIt(supported: Bool) async throws {
    let script = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try #require(
      FileManager.default.createFile(
        atPath: script.path, contents: Data("run".utf8), attributes: [.posixPermissions: 0o700]))
    defer { try? FileManager.default.removeItem(at: script) }
    let registry = TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter())
    let session = try managedSession(managedResource("target", owner: "owner-a"), registry: registry)
    try await confirmation { begun in
      registry.bindManagedSSHTransferRequest(supportsFolders: { supported }) {
        _, _, method, data, _ in
        if method == "ssh.upload.begin" {
          let request = try JSONDecoder().decode(ServerSSHUploadRequest.self, from: data)
          #expect(request.executable == (supported ? true : nil))
          begun()
        }
        throw SSHFileUploadError.protocolFailure
      }
      let file = try SSHLocalUploadFile.capture(script)
      await #expect(throws: (any Error).self) {
        try await registry.uploadFile(file, destination: "/dest", session: session)
      }
    }
  }

  @Test func copiedNamesMayJoinEmojiButNotHoldControlCharacters() {
    #expect(SSHFileUploadTransfer.validBasename("👨\u{200D}👩\u{200D}👧.png"))
    #expect(!SSHFileUploadTransfer.validBasename("Icon\r"))
  }

  @Test(arguments: [nil, "0081;0;Browser;"] as [String?])
  func copyWithinThisMacKeepsTheQuarantineAndRefusesToReplaceItself(quarantine: String?) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let script = directory.appending(path: "run.sh")
    try #require(
      FileManager.default.createFile(
        atPath: script.path, contents: Data("run".utf8), attributes: [.posixPermissions: 0o755]))
    if let quarantine {
      try #require(
        setxattr(script.path, "com.apple.quarantine", quarantine, quarantine.utf8.count, 0, 0) == 0)
    }
    let registry = TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter())
    let source = SSHFileCopySource.local(try .capture(script))
    let folder = SSHFileCopyDestination.local(try .capture(directory))

    await #expect(throws: SSHFileUploadError.sameFile) {
      try await registry.copyFile(source, to: folder, collisionPolicy: .replace)
    }
    let copy = try await registry.copyFile(source, to: folder)

    #expect(copy.basename == "run (1).sh")
    #expect(try Data(contentsOf: URL(filePath: copy.path)) == Data("run".utf8))
    #expect(FileManager.default.isExecutableFile(atPath: copy.path))
    let marked = getxattr(copy.path, "com.apple.quarantine", nil, 0, 0, 0) > 0
    #expect(marked == (quarantine != nil))
  }

  @Test(arguments: [true, false])
  func captureAsksForTheExecutableBitOnlyWhenTheOwnerAcceptsIt(supported: Bool) async throws {
    let registry = TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter())
    let session = try managedSession(managedResource("source", owner: "owner-a"), registry: registry)
    registry.bindManagedSSHTransferRequest(supportsFolders: { supported }) { _, _, _, _, _ in Data() }
    try await confirmation { asked in
      registry.bindManagedSSHFilesRequest { _, _, data in
        let request = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(request["executable"] as? Bool == (supported ? true : nil))
        asked()
        throw SSHFileUploadError.protocolFailure
      }
      await #expect(throws: (any Error).self) {
        try await registry.captureRemoteCopyFile("/src/run.sh", session: session)
      }
    }
  }

  @Test(arguments: ["none", "source", "destination"])
  func registryRelayUsesTwoCapturesAndRejectsEitherStaleEndpoint(invalidate: String) async throws {
    let owner = ManagedCopyScript(changeAtFinalProbe: false, changeOnOwner: false)
    let registry = TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter())
    let source = try managedSession(managedResource("source", owner: "owner-a"), registry: registry)
    let target = try managedSession(managedResource("target", owner: "owner-b"), registry: registry)
    registry.bindManagedSSHFilesRequest { _, _, data in try await owner.read(data) }
    registry.bindManagedSSHTransferRequest { _, _, method, data, beforeSubmit in
      try await beforeSubmit?()
      return try await owner.transfer(method, data)
    }
    let file = try await registry.captureRemoteCopyFile("/src/file.bin", session: source)
    let sourceGeneration = source.generation
    let targetGeneration = target.generation

    let copy = {
      try await registry.copyFile(
        .remote(file), to: .remote(path: "/dest", session: target),
        progress: { _ in
          if invalidate == "source" { sourceGeneration.markEnded() }
          if invalidate == "destination" { targetGeneration.markEnded() }
        })
    }

    if invalidate == "none" {
      #expect(try await copy().bytes == Int64(ManagedCopyScript.bytes.count))
      #expect(await owner.events.contains("ssh.upload.commit"))
    } else {
      await #expect(throws: SSHFileUploadError.staleSession) { try await copy() }
      #expect(!(await owner.events.contains("ssh.upload.commit")))
    }
  }

  @Test(arguments: ["sameOwner", "sameOwnerChanged", "relay", "changed"], [false, true])
  func managedCopyRoutesByOwnerAndPinsTheSource(mode: String, viewerIndependent: Bool) async throws
  {
    let owner = ManagedCopyScript(
      changeAtFinalProbe: mode == "changed", changeOnOwner: mode == "sameOwnerChanged")
    let targetOwner = mode.hasPrefix("sameOwner") ? "owner-a" : "owner-b"
    let sourceResource = managedResource("source", owner: "owner-a")
    let targetResource = managedResource("target", owner: targetOwner)
    let size: Int64 = Int64(ManagedCopyScript.bytes.count)
    let copy: () async throws -> SSHFileUploadResult
    if viewerIndependent {
      let source = SSHManagedCopyEndpoint(
        paneID: "source", label: "Source", resource: sourceResource, sessionID: "helper-source",
        isCurrent: { true },
        filesRequest: { try await owner.read($0) },
        transferRequest: { _, _, _ in throw SSHFileUploadError.protocolFailure })
      let target = SSHManagedCopyEndpoint(
        paneID: "target", label: "Target", resource: targetResource, sessionID: "helper-target",
        isCurrent: { true },
        filesRequest: { _ in throw SSHFileUploadError.protocolFailure },
        transferRequest: { method, data, beforeSubmit in
          try await beforeSubmit?()
          return try await owner.transfer(method, data)
        })
      let file = try await source.captureCopyFile(path: "/src/file.bin")
      #expect(file.size == size)
      copy = { try await target.copy(file, to: "/dest") }
    } else {
      let registry = TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter())
      let source = try managedSession(sourceResource, registry: registry)
      let target = try managedSession(targetResource, registry: registry)
      registry.bindManagedSSHFilesRequest { resource, sessionID, data in
        #expect(resource == sourceResource)
        #expect(sessionID == source.sessionID)
        return try await owner.read(data)
      }
      registry.bindManagedSSHTransferRequest { resource, sessionID, method, data, beforeSubmit in
        try await beforeSubmit?()
        #expect(resource == targetResource)
        #expect(sessionID == target.sessionID)
        return try await owner.transfer(method, data)
      }
      let file = try await registry.captureRemoteCopyFile("/src/file.bin", session: source)
      #expect(file.size == size)
      copy = {
        try await registry.copyFile(.remote(file), to: .remote(path: "/dest", session: target))
      }
    }
    if mode == "changed" || mode == "sameOwnerChanged" {
      await #expect(throws: SSHFileUploadError.sourceChanged) { try await copy() }
    } else {
      #expect(try await copy().bytes == size)
    }
    let events = await owner.events
    if mode == "sameOwner" {
      #expect(events == ["capture", "ssh.copy.begin", "ssh.upload.release"])
    } else if mode == "sameOwnerChanged" {
      #expect(events == ["capture", "ssh.copy.begin", "ssh.upload.status", "ssh.upload.release"])
    } else {
      #expect(
        events == [
          "capture", "read:0:1", "ssh.upload.begin",
          "read:0:40000", "ssh.upload.append",
          "read:0:1", "read:0:1",
          mode == "changed" ? "ssh.upload.cancel" : "ssh.upload.commit", "ssh.upload.release",
        ])
      #expect(await owner.body == ManagedCopyScript.bytes)
    }
  }

  private func managedResource(_ name: String, owner: String) -> ServerSSHConnectionResource {
    ServerSSHConnectionResource(
      owner: .init(serverID: owner, epoch: "epoch"), connectionID: name,
      generation: "generation", terminalID: name, profileID: name, profileRevision: 1)
  }

  private func managedSession(
    _ resource: ServerSSHConnectionResource, registry: TerminalRuntimeRegistry
  ) throws -> SSHCapturedUploadSession {
    let name = resource.connectionID
    let pane = PaneContentID(rawValue: name)
    registry.sshProcessLifecycleStore.publishManaged(
      try managedSSHSnapshot("connected", resource: resource), for: pane)
    registry.entries[pane] = Entry(paneContentID: pane, state: .running, isSSH: true)
    registry.sshRemoteCWDBindings[pane] = .init(
      processGeneration: SSHProcessGeneration(managed: resource),
      launchIdentity: .testProfile(address: "\(name).invalid"), managedResource: resource)
    let generation = SSHCapabilityConnectionGeneration()
    let helper = try JSONDecoder().decode(
      ServerSSHHelperSnapshot.self,
      from: Data(
        #"{"generation":"helper","sessionID":"helper-\#(name)","state":"ready","capabilities":["control","filesystem.transport"]}"#
          .utf8))
    registry.sshRemoteCapabilityGenerations[pane] = generation
    registry.sshRemoteCapabilitySnapshots[pane] = .init(
      ownerHelper: helper, paneContentID: pane, generation: generation)
    return try registry.captureUploadSession(pane)
  }

  @Test func replacementRefusesSamePathAndKnownHostHardlinkBeforeUpload() async throws {
    let requests = RequestCounter()
    let registry = TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter())
    let session = try managedSession(managedResource("source", owner: "owner-a"), registry: registry)
    let revision = revision
    registry.bindManagedSSHFilesRequest { _, _, _ in
      await requests.increment()
      let payload: [String: Any] = [
        "kind": "file", "size": 2, "offset": 0, "encoding": "base64",
        "data": Data([1]).base64EncodedString(), "revision": revision, "hasMore": true,
      ]
      return RemoteCapabilityFrame(
        protocolVersion: 1, channel: .filesystem, requestID: .init(rawValue: "read"), sequence: 1,
        messageKind: .response, payload: try JSONSerialization.data(withJSONObject: payload))
    }
    let source = SSHRemoteCopyFile(
      path: "/source/file", size: 2, revision: revision, isExecutable: false, session: session)
    await #expect(throws: SSHFileUploadError.sameFile) {
      try await registry.copyFile(
        .remote(source), to: .remote(path: "/source", session: session),
        collisionPolicy: .replace)
    }
    #expect(await requests.count == 0)
    await #expect(throws: SSHFileUploadError.sameFile) {
      try await registry.copyFile(
        .remote(source), to: .remote(path: "/hardlink", session: session),
        collisionPolicy: .replace)
    }
    #expect(await requests.count == 1)
    // Keep Both reaches upload setup without reading or refusing an existing destination.
    await #expect(throws: (any Error).self) {
      try await registry.copyFile(
        .remote(source), to: .remote(path: "/source", session: session),
        collisionPolicy: .keepBoth)
    }
    #expect(await requests.count == 1)
  }
}

private actor RequestCounter {
  private(set) var count = 0
  func increment() { count += 1 }
}

private actor ManagedCopyScript {
  static let bytes = Data((0..<40_000).map { UInt8(truncatingIfNeeded: $0) })
  private let revision = String(repeating: "a", count: 64)
  private let id = "11111111-2222-3333-4444-555555555555"
  let changeAtFinalProbe: Bool
  let changeOnOwner: Bool
  private(set) var events: [String] = []
  private(set) var body = Data()

  init(changeAtFinalProbe: Bool, changeOnOwner: Bool) {
    self.changeAtFinalProbe = changeAtFinalProbe
    self.changeOnOwner = changeOnOwner
  }

  func read(_ data: Data) throws -> RemoteCapabilityFrame {
    struct Read: Decodable {
      let offset: Int64?
      let maxBytes: Int?
      let expectedRevision: String?

      enum CodingKeys: String, CodingKey {
        case offset
        case maxBytes = "max_bytes"
        case expectedRevision = "expected_revision"
      }
    }
    let request = try JSONDecoder().decode(Read.self, from: data)
    let offset = try #require(request.offset)
    let count = try #require(request.maxBytes)
    let capture = events.isEmpty
    #expect(request.expectedRevision == (capture ? nil : revision))
    events.append(capture ? "capture" : "read:\(offset):\(count)")
    let changed = changeAtFinalProbe && events.count == 7
    let end = min(Self.bytes.count, Int(offset) + count)
    let payload: [String: Any] = [
      "kind": "file", "size": Self.bytes.count, "offset": offset, "encoding": "base64",
      "data": Self.bytes[Int(offset)..<end].base64EncodedString(),
      "revision": changed ? String(repeating: "b", count: 64) : revision,
      "hasMore": end < Self.bytes.count,
    ]
    return RemoteCapabilityFrame(
      protocolVersion: 1, channel: .filesystem, requestID: .init(rawValue: "read"),
      sequence: 1, messageKind: .response,
      payload: try JSONSerialization.data(withJSONObject: payload))
  }

  func transfer(_ method: String, _ data: Data) throws -> Data {
    events.append(method)
    var state = "receiving"
    if method == "ssh.copy.begin" {
      let args = try JSONDecoder().decode(ServerSSHCopyRequest.self, from: data)
      #expect(args.source.connectionID == "source")
      #expect(args.source.sessionID == "helper-source")
      #expect(args.destination.connectionID == "target")
      #expect(args.revision == revision)
      if !changeOnOwner { body = Self.bytes }
      state = changeOnOwner ? "receiving" : "completed"
    } else {
      let args = try JSONDecoder().decode(ServerSSHUploadRequest.self, from: data)
      #expect(args.connectionID == "target")
      #expect(args.generation == "generation")
      #expect(args.sessionID == "helper-target")
      switch method {
      case "ssh.upload.status" where changeOnOwner: state = "failed"
      case "ssh.upload.append":
        #expect(args.offset == Int64(body.count))
        body.append(try #require(args.data))
      case "ssh.upload.commit":
        #expect(
          args.sha256 == SHA256.hash(data: Self.bytes).map { String(format: "%02x", $0) }.joined())
        state = "completed"
      case "ssh.upload.cancel", "ssh.upload.release":
        state = "cancelled"
      default: break
      }
    }
    var receipt: [String: Any] = [
      "id": id, "state": state, "received": body.count, "expectedSize": Self.bytes.count,
    ]
    if state == "failed" { receipt["error"] = "source_changed" }
    if state == "completed" {
      receipt["result"] = [
        "type": "result", "operationID": id, "bytes": body.count, "basename": "file.bin",
        "path": "/dest/file.bin", "outcome": "uploaded",
      ]
    }
    return try JSONSerialization.data(withJSONObject: receipt)
  }
}
