import Foundation
import Testing

@testable import IbudoCore
@testable import IbudoTerminalRuntime

@Suite struct SSHRemoteFilesStoreSwiftPMTests {
  @Test(arguments: SSHRemoteFilesMethod.allCases)
  func authenticatedFilesystemTransportReturnsTypedPayload(method: SSHRemoteFilesMethod)
    async throws
  {
    let fixture = try await Fixture()
    let request = try SSHRemoteFilesRequest(
      method: method, root: "/project", path: method == .search ? "/project" : "/project/file",
      offset: method == .read ? 0 : nil, maxBytes: method == .read ? 16 : nil,
      query: method == .search ? "file" : nil)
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
    case .search:
      payload = #"{"paths":["/project/file"],"limited":false}"#
      expected = .search(paths: ["/project/file"], limited: false)
    case .stat:
      payload = "{\"kind\":\"file\",\"size\":2}"
      expected = .stat(.init(kind: .file, size: 2))
    case .resolve:
      payload = #"{"path":"/elsewhere/file","kind":"file"}"#
      expected = .resolve(path: "/elsewhere/file", kind: .file)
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

  @Test(arguments: ["title", "capabilities", "cwdABA", "lifecycle", "removal"])
  func authenticatedToolUpdatesClassifyPendingReads(change: String) async throws {
    let fixture = try await Fixture(liveTools: true)
    let task = Task { try await fixture.read() }
    while await fixture.io.requestIDs.isEmpty { await Task.yield() }
    let revision = await fixture.store.remoteFilesContextRevision
    try await fixture.publishTool(
      revision: 2, title: "Renamed pane", cwd: change == "cwdABA" ? "/other" : "/project",
      registrationGeneration: change == "lifecycle" ? 2 : 1,
      capabilities: change == "capabilities" ? ["tmux.select"] : [], removed: change == "removal")
    if change == "cwdABA" || change == "removal" {
      try await fixture.publishTool(revision: 3)
    }
    let compatible = change == "title" || change == "capabilities"
    #expect((await fixture.store.remoteFilesContextRevision == revision) == compatible)
    let id = try #require(await fixture.io.requestIDs.first)
    let frame = RemoteCapabilityFrame(
      protocolVersion: 1, channel: .filesystem, requestID: .init(rawValue: id),
      sequence: 1, messageKind: .response, payload: Data("{\"entries\":[]}".utf8))
    await fixture.io.enqueue(try JSONEncoder().encode(frame) + Data([10]))
    if compatible {
      #expect(try await task.value == .list([]))
    } else {
      await #expect(throws: SSHRemoteFilesError.staleContext) { try await task.value }
    }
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

  @Test(arguments: ["change", "invalid", "malformed"])
  func selectedToolReadSurvivesShellUpdates(change: String) async throws {
    let fixture = try await Fixture(liveTools: true)
    try await fixture.publishCWD(sequence: 0, path: "/project")
    let revision = await fixture.store.remoteFilesContextRevision
    let task = Task { try await fixture.read() }
    while await fixture.io.requestIDs.isEmpty { await Task.yield() }
    try await fixture.publishCWD(
      sequence: 1, path: change == "change" ? "/elsewhere" : nil,
      malformed: change == "malformed")
    #expect(await fixture.store.remoteFilesContextRevision == revision)
    let id = try #require(await fixture.io.requestIDs.first)
    let frame = RemoteCapabilityFrame(
      protocolVersion: 1, channel: .filesystem, requestID: .init(rawValue: id),
      sequence: 1, messageKind: .response, payload: Data("{\"entries\":[]}".utf8))
    await fixture.io.enqueue(try JSONEncoder().encode(frame) + Data([10]))
    #expect(try await task.value == .list([]))
    await fixture.store.end()
  }

  @Test(arguments: ["tool", "cwdABA", "clear"])
  func shellReadRejectsEffectiveSourceChanges(change: String) async throws {
    let fixture = try await Fixture(liveTools: true)
    try await fixture.publishTool(revision: 2, removed: true)
    try await fixture.publishCWD(sequence: 0, path: "/project")
    let target = TerminalContextTarget(
      locality: .remote, paneContentID: fixture.target.paneContentID,
      cwdSource: .sshRemote, path: "/project",
      remoteConnectionGeneration: fixture.target.remoteConnectionGeneration,
      remoteCapabilitySessionID: fixture.target.remoteCapabilitySessionID,
      remoteSession: nil, remoteTool: nil, registrationGeneration: nil,
      localToolInstanceID: nil)
    let task = Task {
      try await fixture.store.readRemoteFiles(
        target: target,
        request: SSHRemoteFilesRequest(method: .list, root: "/project", path: "/project"),
        processGeneration: fixture.process, launchIdentity: fixture.identity)
    }
    while await fixture.io.requestIDs.isEmpty { await Task.yield() }
    switch change {
    case "tool": try await fixture.publishTool(revision: 3)
    case "cwdABA":
      try await fixture.publishCWD(sequence: 1, path: "/elsewhere")
      try await fixture.publishCWD(sequence: 2, path: "/project")
    default: try await fixture.publishCWD(sequence: 1, path: nil, malformed: true)
    }
    let id = try #require(await fixture.io.requestIDs.first)
    let frame = RemoteCapabilityFrame(
      protocolVersion: 1, channel: .filesystem, requestID: .init(rawValue: id),
      sequence: 1, messageKind: .response, payload: Data("{\"entries\":[]}".utf8))
    await fixture.io.enqueue(try JSONEncoder().encode(frame) + Data([10]))
    await #expect(throws: SSHRemoteFilesError.staleContext) { try await task.value }
    await fixture.store.end()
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
    let primaryIO: ScriptedTransportIO
    let target: TerminalContextTarget
    let process = SSHProcessGeneration()
    let identity = SSHPaneLaunchIdentity.testProfile(address: "example.com")
    init(liveTools: Bool = false) async throws {
      let transport = TransportFixture()
      primaryIO = ScriptedTransportIO(role: .primary, pid: 701, ingressAvailable: liveTools)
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
        session: session, toolKind: liveTools ? .tmux : .nvim,
        toolInstanceID: "editor", toolGeneration: 1)
      target = TerminalContextTarget(
        locality: .remote, paneContentID: transport.paneContentID,
        cwdSource: liveTools ? .tmuxActivePane : .nvimPlugin,
        path: "/project", remoteConnectionGeneration: transport.generation,
        remoteCapabilitySessionID: "files-session", remoteSession: session, remoteTool: address,
        registrationGeneration: 1, localToolInstanceID: nil)
      try await store.installFilesToolForTesting(target: target, registrationGeneration: 1)
    }
    func publishTool(
      revision: UInt64, title: String = "Original", cwd: String = "/project",
      registrationGeneration: UInt64 = 1, capabilities: [String] = [], removed: Bool = false
    ) async throws {
      let event = RemoteToolSnapshotEvent(
        address: target.remoteSession!, revision: revision,
        registrations: removed ? [] : [
          .init(
            address: target.remoteTool!, registrationID: "registration",
            registrationGeneration: registrationGeneration, capabilityID: "cap", cwd: cwd,
            tmux: .init(
              serverID: "server", sessionID: "$1", windowID: "@1", paneID: "%1",
              targets: [.init(kind: .pane, id: "%1", name: title)]),
            capabilities: capabilities)
        ])
      let frame = RemoteCapabilityFrame(
        protocolVersion: 1, channel: .remoteTool,
        requestID: .init(rawValue: "tool-snapshot-\(revision)"),
        sequence: 0, messageKind: .event, payload: try JSONEncoder().encode(event))
      await primaryIO.enqueue(try JSONEncoder().encode(frame) + Data([10]))
      let deadline = ContinuousClock.now.advanced(by: .seconds(2))
      while await store.remoteToolBridge?.snapshot?.revision != revision,
        ContinuousClock.now < deadline
      {
        await Task.yield()
      }
      #expect(await store.remoteToolBridge?.snapshot?.revision == revision)
    }
    func publishCWD(sequence: UInt64, path: String?, malformed: Bool = false) async throws {
      var report: [String: Any] = [
        "method": "shell.cwd.report", "configurationGeneration": 1,
        "reporterInstanceID": "reporter", "reportSequence": sequence, "shell": "zsh",
      ]
      if let path { report["path"] = path } else { report["invalidCurrent"] = true }
      let frame = RemoteCapabilityFrame(
        protocolVersion: 1, channel: .remoteTool,
        requestID: .init(rawValue: "cwd-" + String(format: "%032llx", sequence + 1)),
        sequence: 0, messageKind: .event,
        payload: malformed ? Data("{}".utf8) : try JSONSerialization.data(withJSONObject: report))
      await primaryIO.enqueue(try JSONEncoder().encode(frame) + Data([10]))
      let deadline = ContinuousClock.now.advanced(by: .seconds(2))
      while await store.remoteCWDSnapshot?.location.path != path,
        ContinuousClock.now < deadline
      {
        await Task.yield()
      }
      #expect(await store.remoteCWDSnapshot?.location.path == path)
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
          registrationGeneration: registrationGeneration, capabilityID: "cap", cwd: "/project",
          tmux: target.remoteTool?.toolKind == .tmux
            ? .init(
              serverID: "server", sessionID: "$1", windowID: "@1", paneID: "%1",
              targets: [.init(kind: .pane, id: "%1", name: "Original")])
            : nil)
      ])
    try bridge.accept(JSONEncoder().encode(event))
    remoteToolBridge = bridge
    remoteFilesContextRevision &+= 1
  }
  fileprivate func clearFilesToolForTesting() { remoteToolBridge = nil }
}
