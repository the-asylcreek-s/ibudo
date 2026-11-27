import CryptoKit
import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite @MainActor struct SSHFileCopySessionTests {
  @Test func captureIgnoresFocusAndPinsRevisionOutsideCWD() async throws {
    let fixture = try await CopySessionFixture.make()
    defer { fixture.session.connection?.close() }
    fixture.registry.focusedPaneContentID = "unrelated-pane"
    let task = Task {
      try await fixture.registry.captureRemoteCopyFile("/outside/日本語.bin", session: fixture.session)
    }
    await fixture.reply(bytes: Data([255]), size: 70_000)
    let file = try await task.value
    #expect(file.basename == "日本語.bin")
    #expect(file.size == 70_000)
    #expect(file.revision == fixture.revision)
    #expect(file.session.option.id == fixture.session.option.id)
    await fixture.store.end()
    await #expect(throws: SSHFileUploadError.staleSession) {
      try await fixture.store.readCopyFile(
        file.path, session: fixture.session, offset: 0, maxBytes: 1)
    }
  }

  @Test(arguments: ["not_found", "permission_denied", "is_directory", "file_changed"])
  func captureNormalizesFilesystemFailures(code: String) async throws {
    let fixture = try await CopySessionFixture.make()
    defer { fixture.session.connection?.close() }
    let task = Task {
      try await fixture.registry.captureRemoteCopyFile("/source", session: fixture.session)
    }
    await fixture.waitForRequest()
    let id = try #require(await fixture.io.requestIDs.first)
    let frame = RemoteCapabilityFrame(
      protocolVersion: 1, channel: .filesystem, requestID: .init(rawValue: id), sequence: 1,
      messageKind: .error, payload: try JSONEncoder().encode(["code": code]))
    await fixture.io.enqueue(try JSONEncoder().encode(frame) + Data([10]))
    let expected: SSHFileUploadError =
      code == "is_directory"
      ? .sourceNotRegular
      : code == "file_changed" ? .sourceChanged : .sourceUnavailable
    await #expect(throws: expected) { try await task.value }
    await fixture.store.end()
  }

  @Test(arguments: ["short", "offset", "revision", "invalidBase64", "stale"])
  func capturedReadsRejectMalformedChangedAndStaleResponses(mode: String) async throws {
    let fixture = try await CopySessionFixture.make()
    defer { fixture.session.connection?.close() }
    let task = Task {
      try await fixture.store.readCopyFile(
        "/file", session: fixture.session, offset: 0, maxBytes: 2, revision: fixture.revision)
    }
    await fixture.waitForRequest()
    if mode == "stale" { fixture.session.generation.markEnded() }
    await fixture.reply(
      bytes: mode == "short" ? Data([1]) : Data([1, 2]), size: 2,
      offset: mode == "offset" ? 1 : 0,
      revision: mode == "revision" ? String(repeating: "b", count: 64) : nil,
      encoded: mode == "invalidBase64" ? "**" : nil)
    do {
      _ = try await task.value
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
    await fixture.store.end()
  }

  @Test(arguments: ["none", "source", "destination"])
  func registryRelayUsesTwoCapturesAndRejectsEitherStaleEndpoint(invalidate: String) async throws {
    let source = try await CopySessionFixture.make()
    let destination = try await CopySessionFixture.make(
      registry: source.registry, pane: "destination")
    defer {
      source.session.connection?.close()
      destination.session.connection?.close()
    }
    let handle = UploadTestHandle()
    await destination.store.installCopyUploadHandle(handle)
    let file = SSHRemoteCopyFile(
      path: "/file", size: 2, revision: source.revision, session: source.session)
    let sourceGeneration = source.session.generation
    let destinationGeneration = destination.session.generation
    let task = Task {
      try await source.registry.copyFile(
        .remote(file), to: .remote(path: "/remote", session: destination.session),
        progress: { _ in
          if invalidate == "source" { sourceGeneration.markEnded() }
          if invalidate == "destination" { destinationGeneration.markEnded() }
        })
    }
    await source.reply(bytes: Data([1]), size: 2)
    await source.reply(bytes: Data([1, 2]), size: 2, requestNumber: 2)
    if invalidate == "none" {
      await source.reply(bytes: Data([1]), size: 2, requestNumber: 3)
      await source.reply(bytes: Data([1]), size: 2, requestNumber: 4)
      #expect(try await task.value.bytes == 2)
      #expect(handle.body == Data([1, 2]))
      #expect(handle.commitHash != nil)
    } else {
      await #expect(throws: SSHFileUploadError.staleSession) { try await task.value }
      #expect(handle.commitHash == nil)
    }
    #expect(handle.cancelled)
    await source.store.end()
    await destination.store.end()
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
          "read:0:32768", "ssh.upload.append", "read:32768:7232", "ssh.upload.append",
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
    let process = registry.sshProcessLifecycleStore.beginGeneration(for: pane)
    registry.sshProcessLifecycleStore.apply(
      .execSucceeded, paneContentID: pane, generation: process.generation)
    registry.entries[pane] = Entry(paneContentID: pane, state: .running, isSSH: true)
    registry.sshRemoteCWDBindings[pane] = .init(
      processGeneration: process.generation, channel: nil,
      launchIdentity: .testProfile(address: "\(name).invalid"), capabilityEnvironment: [:],
      managedResource: resource)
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
    let fixture = try await CopySessionFixture.make()
    defer { fixture.session.connection?.close() }
    let source = SSHRemoteCopyFile(
      path: "/source/file", size: 2, revision: fixture.revision, session: fixture.session)
    await #expect(throws: SSHFileUploadError.sameFile) {
      try await fixture.registry.copyFile(
        .remote(source), to: .remote(path: "/source", session: fixture.session),
        collisionPolicy: .replace)
    }
    #expect(await fixture.io.requestIDs.isEmpty)
    let task = Task {
      try await fixture.registry.copyFile(
        .remote(source), to: .remote(path: "/hardlink", session: fixture.session),
        collisionPolicy: .replace)
    }
    await fixture.reply(bytes: Data([1]), size: 2)
    await #expect(throws: SSHFileUploadError.sameFile) { try await task.value }
    // Keep Both reaches upload setup without reading or refusing an existing destination.
    await #expect(throws: SSHFileUploadError.helperUnavailable) {
      try await fixture.registry.copyFile(
        .remote(source), to: .remote(path: "/source", session: fixture.session),
        collisionPolicy: .keepBoth)
    }
    #expect(await fixture.io.requestIDs.count == 1)
    let other = try SSHOwnedConnection(
      base: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["elsewhere.invalid"]))
    defer { other.close() }
    let unrelated = SSHCapturedUploadSession(
      option: .init(
        paneContentID: "other", profileID: fixture.session.option.profileID, label: "other",
        helperAvailable: true),
      processGeneration: SSHProcessGeneration(),
      launchIdentity: .testProfile(address: "elsewhere.invalid"),
      connection: other, generation: SSHCapabilityConnectionGeneration(), sessionID: "other")
    // Editing a profile can leave its older connection attached to a different host.
    #expect(!fixture.session.refersToSameHost(as: unrelated))
    await fixture.store.end()
  }
}

@MainActor private struct CopySessionFixture {
  let registry: TerminalRuntimeRegistry
  let store: SSHRemoteCapabilityStore
  let session: SSHCapturedUploadSession
  let io: ScriptedTransportIO
  let revision = String(repeating: "a", count: 64)

  static func make(
    registry existingRegistry: TerminalRuntimeRegistry? = nil,
    pane: PaneContentID = "transport-pane"
  ) async throws -> Self {
    let transport = TransportFixture()
    let io = ScriptedTransportIO(role: .filesystem, pid: 802, responds: false)
    let primaryIO = ScriptedTransportIO(role: .primary, pid: 801, ingressAvailable: false)
    func channel(_ kind: RemoteCapabilityTransport, _ handle: ScriptedTransportIO)
      -> SSHRemoteCapabilityProtocolTransport
    {
      SSHRemoteCapabilityProtocolTransport(
        paneContentID: pane, generation: transport.generation, transport: kind,
        platform: .linuxAMD64, buildDigest: transport.digest, io: handle,
        randomBytes: { Data(repeating: 7, count: $0) },
        sessionSecret: { Data(repeating: 9, count: 32) })
    }
    let primary = channel(.primary, primaryIO)
    let filesystem = channel(.filesystem, io)
    await primaryIO.installHello(for: primary, fixture: transport)
    await io.installHello(for: filesystem, fixture: transport)
    let runtime =
      (existingRegistry?.sshRemoteCapabilityRuntime as? SSHRemoteCapabilityRuntimeCoordinator)
      ?? SSHRemoteCapabilityRuntimeCoordinator(bundleRootURL: URL(filePath: "/unused"))
    let registry =
      existingRegistry
      ?? TerminalRuntimeRegistry(
        adapter: HeadlessTerminalRuntimeAdapter(), sshRemoteCapabilityRuntime: runtime)
    let process = registry.sshProcessLifecycleStore.beginGeneration(for: pane)
    registry.sshProcessLifecycleStore.apply(
      .execSucceeded, paneContentID: pane, generation: process.generation)
    registry.entries[pane] = Entry(paneContentID: pane, state: .running, isSSH: true)
    let identity = SSHPaneLaunchIdentity.testProfile(address: "example.invalid")
    let connection = try SSHOwnedConnection(
      base: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.invalid"]))
    let channel = SSHRemoteCWDChannel()
    registry.sshRemoteCWDBindings[pane] = .init(
      processGeneration: process.generation, channel: channel, launchIdentity: identity,
      capabilityEnvironment: [:], ownedConnection: connection)
    let store = SSHRemoteCapabilityStore(
      paneContentID: pane, processGeneration: process.generation, generation: transport.generation,
      launchIdentity: identity, primary: primary, filesystem: filesystem,
      sessionIdentifier: { "copy-session" })
    try await store.start()
    let snapshot = await store.snapshot
    registry.sshRemoteCapabilityGenerations[pane] = transport.generation
    registry.sshRemoteCapabilitySnapshots[pane] = snapshot
    runtime.entries[pane] = .init(
      processGeneration: process.generation, generation: transport.generation,
      remoteCWDChannel: channel,
      launchIdentity: identity, handler: { _ in }, diagnosticHandler: { _ in },
      remoteCWDHandler: { _ in },
      pendingRemoteToolDiagnostics: [], remoteToolRevision: 0, snapshot: snapshot, store: store)
    return Self(
      registry: registry, store: store, session: try registry.captureUploadSession(pane), io: io)
  }

  func waitForRequest() async {
    while await io.requestIDs.isEmpty { await Task.yield() }
  }

  func reply(
    bytes: Data, size: Int64, offset: Int64 = 0, revision: String? = nil, encoded: String? = nil,
    requestNumber: Int = 1
  ) async {
    while await io.requestIDs.count < requestNumber { await Task.yield() }
    let id = await io.requestIDs[requestNumber - 1]
    let payload: [String: Any] = [
      "kind": "file", "size": size, "offset": offset, "encoding": "base64",
      "data": encoded ?? bytes.base64EncodedString(), "revision": revision ?? self.revision,
      "hasMore": offset + Int64(bytes.count) < size,
    ]
    do {
      let frame = RemoteCapabilityFrame(
        protocolVersion: 1, channel: .filesystem, requestID: .init(rawValue: id), sequence: 1,
        messageKind: .response, payload: try JSONSerialization.data(withJSONObject: payload))
      await io.enqueue(try JSONEncoder().encode(frame) + Data([10]))
    } catch { Issue.record(error) }
  }
}

extension SSHRemoteCapabilityStore {
  fileprivate func installCopyUploadHandle(_ handle: any SSHRemoteHelperStreamingHandle) {
    uploadFactory = { _ in handle }
  }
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
    let changed = changeAtFinalProbe && events.count == 9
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
