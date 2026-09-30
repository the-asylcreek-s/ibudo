import Foundation
import Testing

@testable import IbudoCore
@testable import IbudoTerminalRuntime

@Suite struct SSHRemoteFilesStoreSwiftPMTests {
  @Test(arguments: [SSHRemoteFilesMethod.list, .stat, .read])
  func authenticatedFilesystemTransportReturnsTypedPayload(method: SSHRemoteFilesMethod)
    async throws
  {
    let fixture = try await Fixture()
    let request = try SSHRemoteFilesRequest(
      method: method, root: "/project", path: "/project/file",
      offset: method == .read ? 0 : nil, maxBytes: method == .read ? 16 : nil)
    let task = Task {
      try await fixture.store.readRemoteFiles(
        target: fixture.target, request: request,
        processGeneration: fixture.process, launchIdentity: fixture.identity)
    }
    while await fixture.io.requestIDs.isEmpty { await Task.yield() }
    let id = try #require(await fixture.io.requestIDs.first)
    let payload: String
    let expected: SSHRemoteFilesResponse
    switch method {
    case .list:
      payload = "{\"entries\":[]}"
      expected = .list([])
    case .stat:
      payload = "{\"kind\":\"file\",\"size\":2}"
      expected = .stat(.init(kind: .file, size: 2))
    case .read:
      payload =
        "{\"kind\":\"file\",\"size\":2,\"offset\":0,\"text\":\"ok\",\"isBinary\":false,\"hasMore\":false}"
      expected = .read(
        .init(kind: .file, size: 2, offset: 0, text: "ok", isBinary: false, hasMore: false))
    }
    let frame = RemoteCapabilityFrame(
      protocolVersion: 1, channel: .filesystem,
      requestID: .init(rawValue: id), sequence: 1, messageKind: .response,
      payload: Data(payload.utf8))
    await fixture.io.enqueue(try JSONEncoder().encode(frame) + Data([10]))
    #expect(try await task.value == expected)
    #expect(await fixture.io.writtenChannels == [.filesystem])
    await fixture.store.end()
  }

  @Test(arguments: [false, true])
  func authoritativeToolReplacementRejectsDelayedReply(fails: Bool) async throws {
    let fixture = try await Fixture()
    let task = Task { try await fixture.read() }
    while await fixture.io.requestIDs.isEmpty { await Task.yield() }
    try await fixture.store.installFilesToolForTesting(
      target: fixture.target, registrationGeneration: 2)
    if fails {
      await fixture.io.cancel()
    } else {
      let id = try #require(await fixture.io.requestIDs.first)
      let frame = RemoteCapabilityFrame(
        protocolVersion: 1, channel: .filesystem, requestID: .init(rawValue: id),
        sequence: 1, messageKind: .response, payload: Data("{\"entries\":[]}".utf8))
      await fixture.io.enqueue(try JSONEncoder().encode(frame) + Data([10]))
    }
    await #expect(throws: SSHRemoteFilesError.staleContext) { try await task.value }
    await fixture.store.end()
  }

  @Test(arguments: [false, true])
  func savedRootSurvivesDirectoryChangesButNotEndedSession(endSession: Bool) async throws {
    let fixture = try await Fixture()
    let request = try SSHRemoteFilesRequest(method: .stat, root: "/saved", path: "/saved/file")
    let task = Task {
      try await fixture.store.readRemoteFiles(target: fixture.target, request: request,
        processGeneration: fixture.process, launchIdentity: fixture.identity, capturedRoot: "/saved")
    }
    while await fixture.io.requestIDs.isEmpty { await Task.yield() }
    try await fixture.store.installFilesToolForTesting(target: fixture.target, registrationGeneration: 2)
    if endSession {
      await fixture.store.end()
      await #expect(throws: SSHRemoteFilesError.staleContext) { try await task.value }
    } else {
      let id = try #require(await fixture.io.requestIDs.first)
      let frame = RemoteCapabilityFrame(protocolVersion: 1, channel: .filesystem,
        requestID: .init(rawValue: id), sequence: 1, messageKind: .response,
        payload: Data("{\"kind\":\"file\",\"size\":2}".utf8))
      await fixture.io.enqueue(try JSONEncoder().encode(frame) + Data([10]))
      #expect(try await task.value == .stat(.init(kind: .file, size: 2)))
      await fixture.store.end()
    }
  }

  @Test func deadlineAndCancellationUseTypedResults() async throws {
    let fixture = try await Fixture()
    await #expect(throws: SSHRemoteFilesError.deadline) {
      try await fixture.read(deadline: .milliseconds(20))
    }
    await fixture.store.end()
    let cancellationFixture = try await Fixture()
    let task = Task { try await cancellationFixture.read() }
    while await cancellationFixture.io.requestIDs.isEmpty { await Task.yield() }
    task.cancel()
    await #expect(throws: SSHRemoteFilesError.cancelled) { try await task.value }
    await cancellationFixture.store.end()
  }

  @Test func storeRejectsProcessAndLaunchIdentityMismatch() async throws {
    let fixture = try await Fixture()
    let request = try SSHRemoteFilesRequest(method: .list, root: "/project", path: "/project")
    await #expect(throws: SSHRemoteFilesError.staleContext) {
      try await fixture.store.readRemoteFiles(
        target: fixture.target, request: request,
        processGeneration: SSHProcessGeneration(), launchIdentity: fixture.identity)
    }
    await #expect(throws: SSHRemoteFilesError.staleContext) {
      try await fixture.store.readRemoteFiles(
        target: fixture.target, request: request,
        processGeneration: fixture.process,
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "changed.example"))
    }
    #expect(await fixture.io.requestIDs.isEmpty)
    await fixture.store.end()
  }

  @Test func missingAuthoritativeRegistrationRejectsValidProjection() async throws {
    let fixture = try await Fixture()
    await fixture.store.clearFilesToolForTesting()
    await #expect(throws: SSHRemoteFilesError.staleContext) { try await fixture.read() }
    #expect(await fixture.io.requestIDs.isEmpty)
    await fixture.store.end()
  }

  private struct Fixture {
    let store: SSHRemoteCapabilityStore
    let io: ScriptedTransportIO
    let target: TerminalContextTarget
    let process = SSHProcessGeneration()
    let identity = SSHPaneLaunchIdentity.testProfile(address: "example.com")
    init() async throws {
      let transport = TransportFixture()
      let primaryIO = ScriptedTransportIO(role: .primary, pid: 701, ingressAvailable: false)
      io = ScriptedTransportIO(role: .filesystem, pid: 702, responds: false)
      let primary = transport.transport(.primary, io: primaryIO)
      let filesystem = transport.transport(.filesystem, io: io)
      await primaryIO.installHello(for: primary, fixture: transport)
      await io.installHello(for: filesystem, fixture: transport)
      store = SSHRemoteCapabilityStore(
        paneContentID: transport.paneContentID, processGeneration: process,
        generation: transport.generation, launchIdentity: identity,
        primary: primary, filesystem: filesystem, sessionIdentifier: { "files-session" })
      try await store.start()
      let session = RemoteToolSessionAddress(
        remoteCapabilitySessionID: "files-session",
        paneContentID: transport.paneContentID.rawValue, connectionGeneration: "tools")
      let address = RemoteToolContextAddress(
        session: session, toolKind: .nvim,
        toolInstanceID: "editor", toolGeneration: 1)
      target = TerminalContextTarget(
        locality: .remote, paneContentID: transport.paneContentID,
        cwdSource: .nvimPlugin, path: "/project", remoteConnectionGeneration: transport.generation,
        remoteCapabilitySessionID: "files-session", remoteSession: session, remoteTool: address,
        registrationGeneration: 1, localToolInstanceID: nil)
      try await store.installFilesToolForTesting(target: target, registrationGeneration: 1)
    }
    func read(deadline: Duration = .seconds(2)) async throws -> SSHRemoteFilesResponse {
      try await store.readRemoteFiles(
        target: target,
        request: SSHRemoteFilesRequest(method: .list, root: "/project", path: "/project"),
        processGeneration: process, launchIdentity: identity, deadline: deadline)
    }
  }
}

extension SSHRemoteCapabilityStore {
  fileprivate func installFilesToolForTesting(
    target: TerminalContextTarget, registrationGeneration: UInt64
  ) throws {
    var bridge = RemoteToolBridge(address: target.remoteSession!)
    let event = RemoteToolSnapshotEvent(
      address: target.remoteSession!, revision: registrationGeneration,
      registrations: [
        .init(
          address: target.remoteTool!, registrationID: "registration",
          registrationGeneration: registrationGeneration, capabilityID: "cap", cwd: "/project")
      ])
    try bridge.accept(JSONEncoder().encode(event))
    remoteToolBridge = bridge
    remoteFilesContextRevision &+= 1
  }
  fileprivate func clearFilesToolForTesting() { remoteToolBridge = nil }
}
