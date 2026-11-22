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
