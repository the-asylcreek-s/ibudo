import CryptoKit
import Foundation
@_spi(SSHCapabilityLifecycle) @testable import IbudoCore
import Testing
@testable import IbudoTerminalRuntime

@Suite struct SSHRemoteGitTransportSwiftPMTests {
  @Test func chunkedBinaryInputOutputAndStartEvidence() async throws {
    let io = GitWireIO(mode: .echo)
    let transport = makeTransport(io)
    try await transport.start()
    let input = Data((0..<(2 * 1024 * 1024)).map { UInt8($0 % 256) })
    var request = GitRemoteRequest(method: .run)
    request.inputBytes = input.count
    request.stdoutLimit = UInt64(input.count)
    let started = StartCounter()
    let result = try await transport.perform(request, input: input) { started.record() }
    #expect(result.stdout == input)
    #expect(result.result.didStart)
    #expect(started.count == 1)
    #expect(await io.maximumFrameSize < SSHRemoteCapabilityProtocolLimits.maximumFrameBytes)
    await transport.end()
  }

  @Test(arguments: [GitWireIO.Mode.disconnectBeforeStart, .disconnectAfterStart])
  fileprivate func disconnectPreservesUncertainty(_ mode: GitWireIO.Mode) async throws {
    let io = GitWireIO(mode: mode)
    let transport = makeTransport(io)
    try await transport.start()
    do {
      _ = try await transport.perform(GitRemoteRequest(method: .run), input: Data(), onStart: {})
      Issue.record("Disconnected command returned success")
    } catch GitRemoteTransportError.interrupted(let didStart, let dispatched) {
      #expect(dispatched)
      #expect(didStart == (mode == .disconnectAfterStart))
    }
  }

  @Test func cancellationWaitsForTerminalAcknowledgement() async throws {
    let io = GitWireIO(mode: .waitForCancellation)
    let transport = makeTransport(io)
    try await transport.start()
    let signal = AsyncStream<Void>.makeStream()
    let task = Task {
      try await transport.perform(GitRemoteRequest(method: .run), input: Data()) {
        signal.continuation.yield(())
      }
    }
    var events = signal.stream.makeAsyncIterator()
    await events.next()
    task.cancel()
    let response = try await task.value
    #expect(response.result.cancelled)
    #expect(response.result.didStart)
    await transport.end()
  }

  @Test func endedGenerationNeverDispatches() async throws {
    let io = GitWireIO(mode: .echo)
    let generation = SSHCapabilityConnectionGeneration()
    let transport = makeTransport(io, generation: generation)
    try await transport.start()
    generation.markEnded()
    await #expect(throws: GitRemoteTransportError.unavailable) {
      try await transport.perform(GitRemoteRequest(method: .run), input: Data(), onStart: {})
    }
    #expect(await io.requestCount == 0)
    await transport.end()
  }

  @Test(arguments: [GitWireIO.Mode.echo, .disconnectBeforeStart, .disconnectAfterStart, .protocolFailure, .watchdog])
  fileprivate func lazyStoreBindsRepositoriesToTrustedReceiptAndKeepsOtherTransportsReady(mode: GitWireIO.Mode) async throws {
    let fixture = TransportFixture()
    let primaryIO = ScriptedTransportIO(role: .primary, pid: 1101, automaticHandshakeDigest: fixture.digest)
    let filesIO = ScriptedTransportIO(role: .filesystem, pid: 1102, automaticHandshakeDigest: fixture.digest)
    let profile = try SSHProfileEditableDraft(displayName: "test", address: "test.invalid")
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    let identity = try SSHPaneLaunchIdentity(profile: profile)
    let store = SSHRemoteCapabilityStore(
      paneContentID: fixture.paneContentID, generation: fixture.generation, launchIdentity: identity,
      primary: fixture.transport(.primary, io: primaryIO), filesystem: fixture.transport(.filesystem, io: filesIO),
      sessionIdentifier: { "git-session" })
    try await store.start()
    let session = RemoteToolSessionAddress(
      remoteCapabilitySessionID: "git-session", paneContentID: fixture.paneContentID.rawValue,
      connectionGeneration: "tools")
    let address = RemoteToolContextAddress(session: session, toolKind: .nvim, toolInstanceID: "editor", toolGeneration: 1)
    let target = TerminalContextTarget(
      locality: .remote, paneContentID: fixture.paneContentID, cwdSource: .nvimPlugin, path: "/project",
      remoteConnectionGeneration: fixture.generation, remoteCapabilitySessionID: "git-session",
      remoteSession: session, remoteTool: address, registrationGeneration: 1, localToolInstanceID: nil)
    let receipt = try #require(GitRemoteExecutionReceipt(endpoint: .ssh(identity), terminalTarget: target))
    let io = GitWireIO(mode: mode)
    let recoveredIO = GitWireIO(mode: .echo, token: "renewed")
    let channels = [io, recoveredIO] + (2..<7).map { GitWireIO(mode: .echo, token: "renewed-\($0)") }
    let starts = StartCounter()
    try await store.installGitFixture(target: target) {
      starts.record()
      let transport = SSHRemoteGitTransport(
        paneContentID: fixture.paneContentID, generation: fixture.generation,
        platform: .linuxAMD64, buildDigest: fixture.digest, io: channels[starts.count - 1])
      try await transport.start()
      return transport
    }
    #expect(starts.count == 0)
    var discover = GitRemoteRequest(method: .discover)
    discover.cwd = "/project"
    let initialDiscovery = try await store.performGit(discover, receipt: receipt, input: Data(), onStart: {})
    let binding = try #require(initialDiscovery.result.repositories?.first)
    #expect(starts.count == 1)
    var command = GitRemoteRequest(method: .run)
    command.repository = binding.token
    command.root = "/other"
    await #expect(throws: GitRemoteTransportError.invalidRepository) {
      try await store.performGit(command, receipt: receipt, input: Data(), onStart: {})
    }
    command.root = "/project"
    if mode == .watchdog { command.timeoutMS = 1 }
    if mode == .echo {
      _ = try await store.performGit(command, receipt: receipt, input: Data(), onStart: {})
    } else {
      do {
        _ = try await store.performGit(command, receipt: receipt, input: Data(), onStart: {})
        Issue.record("Interrupted request succeeded")
      } catch {
        #expect(error as? GitRemoteTransportError == .interrupted(
          didStart: mode == .disconnectAfterStart || mode == .watchdog, dispatched: true))
      }
      #expect(starts.count == 1)
      #expect(await io.requestCount == 2)
      let response = try await store.performGit(command, receipt: receipt, input: Data(), onStart: {})
      #expect(response.result.exitCode == 0)
      #expect(starts.count == 2)
      #expect(await io.requestCount == 2)
      #expect(await recoveredIO.requestCount == 2)
    }
    for _ in 0..<4 {
      await store.closeGitFixtureChannel()
      let renewedDiscovery = try await store.performGit(discover, receipt: receipt, input: Data(), onStart: {})
      #expect(renewedDiscovery.result.repositories == [binding])
      #expect(await store.gitRepositories.count == 1)
      let response = try await store.performGit(command, receipt: receipt, input: Data(), onStart: {})
      #expect(response.result.exitCode == 0)
    }
    for registrationGeneration in 2...5 {
      let revisedTarget = TerminalContextTarget(
        locality: .remote, paneContentID: fixture.paneContentID, cwdSource: .nvimPlugin, path: "/project",
        remoteConnectionGeneration: fixture.generation, remoteCapabilitySessionID: "git-session",
        remoteSession: session, remoteTool: address, registrationGeneration: UInt64(registrationGeneration),
        localToolInstanceID: nil)
      let revisedReceipt = try #require(GitRemoteExecutionReceipt(endpoint: receipt.endpoint, terminalTarget: revisedTarget))
      try await store.installGitFixture(target: revisedTarget)
      let discovery = try await store.performGit(discover, receipt: revisedReceipt, input: Data(), onStart: {})
      #expect(await store.gitRepositories.count == 1)
      var revisedCommand = command
      revisedCommand.repository = try #require(discovery.result.repositories?.first?.token)
      _ = try await store.performGit(revisedCommand, receipt: revisedReceipt, input: Data(), onStart: {})
      await #expect(throws: GitRemoteTransportError.staleContext) {
        try await store.performGit(command, receipt: receipt, input: Data(), onStart: {})
      }
    }
    await store.clearGitFixtureContext()
    await #expect(throws: GitRemoteTransportError.staleContext) {
      try await store.performGit(command, receipt: receipt, input: Data(), onStart: {})
    }
    await store.endGit()
    #expect(await store.snapshot.state == .ready)
    await store.end()
  }

  @Test func capturedRepositorySurvivesCWDChangeAndChannelRenewal() async throws {
    let fixture = TransportFixture()
    let primaryIO = ScriptedTransportIO(role: .primary, pid: 1101, automaticHandshakeDigest: fixture.digest)
    let filesIO = ScriptedTransportIO(role: .filesystem, pid: 1102, automaticHandshakeDigest: fixture.digest)
    let profile = try SSHProfileEditableDraft(displayName: "test", address: "test.invalid")
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    let identity = try SSHPaneLaunchIdentity(profile: profile)
    let store = SSHRemoteCapabilityStore(
      paneContentID: fixture.paneContentID, generation: fixture.generation, launchIdentity: identity,
      primary: fixture.transport(.primary, io: primaryIO), filesystem: fixture.transport(.filesystem, io: filesIO),
      sessionIdentifier: { "git-session" })
    try await store.start()
    let session = RemoteToolSessionAddress(
      remoteCapabilitySessionID: "git-session", paneContentID: fixture.paneContentID.rawValue,
      connectionGeneration: "tools")
    let address = RemoteToolContextAddress(session: session, toolKind: .nvim, toolInstanceID: "editor", toolGeneration: 1)
    let target = TerminalContextTarget(
      locality: .remote, paneContentID: fixture.paneContentID, cwdSource: .nvimPlugin, path: "/project",
      remoteConnectionGeneration: fixture.generation, remoteCapabilitySessionID: "git-session",
      remoteSession: session, remoteTool: address, registrationGeneration: 1, localToolInstanceID: nil)
    let receipt = try #require(GitRemoteExecutionReceipt(endpoint: .ssh(identity), terminalTarget: target))
    let io = GitWireIO(mode: .echo)
    let recoveredIO = GitWireIO(mode: .echo, token: "renewed")
    let channels = [io, recoveredIO] + (2..<7).map { GitWireIO(mode: .echo, token: "renewed-\($0)") }
    let starts = StartCounter()
    try await store.installGitFixture(target: target) {
      starts.record()
      let transport = SSHRemoteGitTransport(
        paneContentID: fixture.paneContentID, generation: fixture.generation,
        platform: .linuxAMD64, buildDigest: fixture.digest, io: channels[starts.count - 1])
      try await transport.start()
      return transport
    }
    #expect(starts.count == 0)
    var discover = GitRemoteRequest(method: .discover)
    discover.cwd = "/project"
    let response = try await store.performGit(discover, receipt: receipt, input: Data(), onStart: {})
    let binding = try #require(response.result.repositories?.first)
    let captured = try #require(GitRemoteExecutionReceipt(endpoint: receipt.endpoint,
      terminalTarget: receipt.terminalTarget, repositoryRoot: "/project"))
    await store.clearGitFixtureContext()
    var command = GitRemoteRequest(method: .run)
    command.repository = binding.token
    command.root = "/project"
    _ = try await store.performGit(command, receipt: captured, input: Data(), onStart: {})
    await store.closeGitFixtureChannel()
    _ = try await store.performGit(command, receipt: captured, input: Data(), onStart: {})
    #expect(await recoveredIO.discoveryPaths == ["/project"])
    await #expect(throws: GitRemoteTransportError.staleContext) {
      try await store.performGit(discover, receipt: receipt, input: Data(), onStart: {})
    }
    var wrongRoot = discover
    wrongRoot.cwd = "/other"
    await #expect(throws: GitRemoteTransportError.staleContext) {
      try await store.performGit(wrongRoot, receipt: captured, input: Data(), onStart: {})
    }
    await store.end()
    await #expect(throws: GitRemoteTransportError.staleContext) {
      try await store.performGit(command, receipt: captured, input: Data(), onStart: {})
    }
  }

  @Test func githubContextCannotRenewOnReplacementChannel() async throws {
    let fixture = TransportFixture()
    let profile = try SSHProfileEditableDraft(displayName: "test", address: "test.invalid")
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    let identity = try SSHPaneLaunchIdentity(profile: profile)
    let store = SSHRemoteCapabilityStore(
      paneContentID: fixture.paneContentID, generation: fixture.generation, launchIdentity: identity,
      primary: fixture.transport(.primary, io: ScriptedTransportIO(role: .primary, pid: 1101,
        automaticHandshakeDigest: fixture.digest)),
      filesystem: fixture.transport(.filesystem, io: ScriptedTransportIO(role: .filesystem, pid: 1102,
        automaticHandshakeDigest: fixture.digest)), sessionIdentifier: { "git-session" })
    try await store.start()
    let target = TerminalContextTarget(locality: .remote, paneContentID: fixture.paneContentID,
      cwdSource: .sshRemote, path: "/project", remoteConnectionGeneration: fixture.generation,
      remoteCapabilitySessionID: "git-session", remoteSession: nil, remoteTool: nil,
      registrationGeneration: nil, localToolInstanceID: nil)
    let receipt = try #require(GitRemoteExecutionReceipt(endpoint: .ssh(identity), terminalTarget: target,
      repositoryRoot: "/project"))
    let io = GitWireIO(mode: .githubEcho)
    let replacement = GitWireIO(mode: .githubEcho)
    let first = SSHRemoteGitTransport(paneContentID: fixture.paneContentID, generation: fixture.generation,
      platform: .linuxAMD64, buildDigest: fixture.digest, io: io)
    let second = SSHRemoteGitTransport(paneContentID: fixture.paneContentID, generation: fixture.generation,
      platform: .linuxAMD64, buildDigest: fixture.digest, io: replacement)
    let starts = StartCounter()
    await store.installGitFactory {
      starts.record()
      let value = starts.count == 1 ? first : second
      try await value.start()
      return value
    }
    var discovery = GitRemoteRequest(method: .discover)
    discovery.cwd = "/project"
    let discovered = try await store.performGit(discovery, receipt: receipt, input: Data(), onStart: {})
    let binding = try #require(discovered.result.repositories?.first)
    var begin = GitHubRemoteRequest(method: .begin)
    begin.repository = binding.token
    begin.root = binding.root
    let context = try await store.performGitHub(begin, receipt: receipt, input: Data())
    #expect(context.result.context == "opaque")
    await first.end()
    var http = GitHubRemoteRequest(method: .http)
    http.repository = binding.token
    http.root = binding.root
    http.context = context.result.context
    await #expect(throws: GitRemoteTransportError.staleContext) {
      try await store.performGitHub(http, receipt: receipt, input: Data())
    }
    #expect(await replacement.requestCount == 0)
    await store.end()
  }

  @Test func githubStreamsBoundedBodiesWithoutGitStartEvents() async throws {
    let io = GitWireIO(mode: .githubEcho)
    let transport = makeTransport(io)
    try await transport.start()
    #expect(await transport.supportsGitHub)
    let body = Data(repeating: 42, count: 100_000)
    var request = GitHubRemoteRequest(method: .http)
    request.inputBytes = body.count
    request.responseLimit = body.count
    let response = try await transport.performGitHub(request, input: body)
    #expect(response.body == body)
    #expect(response.result.statusCode == 200)
    #expect(response.result.outcome == "responseReceived")
    await transport.end()
  }

  @Test func githubOversizedResponseClosesWithoutReplay() async throws {
    let io = GitWireIO(mode: .githubEcho)
    let transport = makeTransport(io)
    try await transport.start()
    var request = GitHubRemoteRequest(method: .http)
    request.inputBytes = 4
    request.responseLimit = 3
    do {
      _ = try await transport.performGitHub(request, input: Data([1, 2, 3, 4]))
      Issue.record("Oversized response accepted")
    } catch GitRemoteTransportError.interrupted(_, let dispatched) { #expect(dispatched) }
    #expect(await io.requestCount == 1)
    #expect(await transport.isClosed)
  }

  @Test func githubMissingCapabilityRefusesBeforeDispatch() async throws {
    let io = GitWireIO(mode: .echo)
    let transport = makeTransport(io)
    try await transport.start()
    await #expect(throws: GitRemoteTransportError.unavailable) {
      try await transport.performGitHub(GitHubRemoteRequest(method: .begin), input: Data())
    }
    #expect(await io.requestCount == 0)
    await transport.end()
  }

  @Test func githubLostResponseIsUncertainEvenWithoutStart() async throws {
    let io = GitWireIO(mode: .githubDisconnect)
    let transport = makeTransport(io)
    try await transport.start()
    do {
      _ = try await transport.performGitHub(GitHubRemoteRequest(method: .http), input: Data())
      Issue.record("Lost response accepted")
    } catch GitRemoteTransportError.interrupted(let started, let dispatched) {
      #expect(!started)
      #expect(dispatched)
    }
    #expect(await io.requestCount == 1)
  }

  private func makeTransport(
    _ io: GitWireIO, generation: SSHCapabilityConnectionGeneration = .init()
  ) -> SSHRemoteGitTransport {
    SSHRemoteGitTransport(
      paneContentID: "git-test", generation: generation, platform: .linuxAMD64,
      buildDigest: String(repeating: "a", count: 64), io: io)
  }
}

private final class StartCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0
  var count: Int { lock.withLock { value } }
  func record() { lock.withLock { value += 1 } }
}

private actor GitWireIO: SSHRemoteHelperStreamingHandle {
  enum Mode: Sendable { case githubEcho, githubDisconnect, echo, disconnectBeforeStart, disconnectAfterStart, protocolFailure, watchdog, waitForCancellation }
  nonisolated let role = SSHCapabilityProcessRole.git
  nonisolated let processID: Int32 = 903
  nonisolated let processGroupID: Int32 = 903
  private let mode: Mode
  private let token: String
  private var chunks: [Data] = []
  private var waiter: CheckedContinuation<Data?, Never>?
  private var ended = false
  private var request: RemoteCapabilityFrame?
  private var input = Data()
  private var expectedInput = 0
  private var githubRequest = false
  private(set) var maximumFrameSize = 0
  private(set) var requestCount = 0
  private(set) var discoveryPaths: [String] = []

  init(mode: Mode, token: String = "verified") { self.mode = mode; self.token = token }

  func write(_ data: Data) async throws {
    maximumFrameSize = max(maximumFrameSize, data.count)
    if let hello = try? JSONDecoder().decode(RemoteCapabilityClientHello.self, from: data) {
      let capabilities: [SSHRemoteHelperCapability] = mode == .githubEcho || mode == .githubDisconnect
        ? [.gitTransport, .githubHTTP] : [.gitTransport]
      let empty = RemoteCapabilityServerHello(
        helperName: "ibudo-remote", helperVersion: "0.3.0", negotiatedProtocolVersion: 1,
        platform: .linuxAMD64, buildDigest: String(repeating: "a", count: 64),
        supportedCapabilities: capabilities, challengeResponse: Data())
      let mac = Data(HMAC<SHA256>.authenticationCode(
        for: empty.canonicalTranscript(clientHello: hello), using: SymmetricKey(data: hello.sessionSecret)))
      let response = RemoteCapabilityServerHello(
        helperName: empty.helperName, helperVersion: empty.helperVersion,
        negotiatedProtocolVersion: 1, platform: empty.platform, buildDigest: empty.buildDigest,
        supportedCapabilities: capabilities, challengeResponse: mac)
      enqueue(try JSONEncoder().encode(response) + Data([0x0A]))
      return
    }
    let frame = try JSONDecoder().decode(RemoteCapabilityFrame.self, from: data)
    if frame.messageKind == .request {
      requestCount += 1
      request = frame
      githubRequest = false
      if let decoded = try? JSONDecoder().decode(GitHubRemoteRequest.self, from: frame.payload) {
        githubRequest = true
        if decoded.method == .begin {
          try emit(.response, sequence: 1, payload: Data(#"{"context":"opaque"}"#.utf8))
          return
        }
        expectedInput = decoded.inputBytes ?? 0
        if mode == .githubDisconnect { finish(); return }
        if expectedInput == 0 { try complete() }
        return
      }
      let decoded = try JSONDecoder().decode(GitRemoteRequest.self, from: frame.payload)
      expectedInput = decoded.inputBytes ?? 0
      if decoded.method == .discover {
        discoveryPaths.append(decoded.cwd ?? "")
        try emit(.response, sequence: 1, payload: Data(
          #"{"repositories":[{"root":"/project","token":"\#(token)"}],"exitCode":0,"didStart":false,"timedOut":false,"cancelled":false,"stdoutTruncated":false,"stderrTruncated":false}"#.utf8))
        return
      }
      #expect(decoded.repository == nil || decoded.repository == token)
      if mode == .disconnectBeforeStart { finish(); return }
      if mode == .protocolFailure {
        try emit(.event, sequence: 99, payload: JSONEncoder().encode(GitRemoteEvent(kind: "started")))
        return
      }
      try emit(.event, sequence: 1, payload: JSONEncoder().encode(GitRemoteEvent(kind: "started")))
      if mode == .disconnectAfterStart { finish(); return }
      if expectedInput == 0, mode == .echo || mode == .githubEcho { try complete() }
    } else if frame.messageKind == .event {
      let event = try JSONDecoder().decode(GitRemoteEvent.self, from: frame.payload)
      input.append(event.data ?? Data())
      if input.count == expectedInput { try complete() }
    } else if frame.messageKind == .cancellation {
      try complete(cancelled: true)
    }
  }

  private func complete(cancelled: Bool = false) throws {
    var sequence: UInt64 = githubRequest ? 1 : 2
    for offset in stride(from: 0, to: input.count, by: GitRemoteLimits.chunkBytes) {
      try emit(.event, sequence: sequence, payload: JSONEncoder().encode(GitRemoteEvent(
        kind: githubRequest ? "body" : "stdout", data: input.subdata(in: offset..<min(offset + GitRemoteLimits.chunkBytes, input.count)))))
      sequence += 1
    }
    if githubRequest {
      try emit(.response, sequence: sequence, payload: Data(#"{"statusCode":200,"outcome":"responseReceived"}"#.utf8))
      return
    }
    let payload = Data("{\"exitCode\":0,\"didStart\":true,\"timedOut\":false,\"cancelled\":\(cancelled),\"stdoutTruncated\":false,\"stderrTruncated\":false}".utf8)
    try emit(.response, sequence: sequence, payload: payload)
  }

  private func emit(_ kind: RemoteCapabilityMessageKind, sequence: UInt64, payload: Data) throws {
    guard let request else { return }
    enqueue(try JSONEncoder().encode(RemoteCapabilityFrame(
      protocolVersion: 1, channel: .git, requestID: request.requestID, sequence: sequence,
      messageKind: kind, payload: payload)) + Data([0x0A]))
  }

  private func enqueue(_ data: Data) {
    if let waiter { self.waiter = nil; waiter.resume(returning: data) } else { chunks.append(data) }
  }

  func read(maxBytes: Int) async throws -> Data? {
    if !chunks.isEmpty { return chunks.removeFirst() }
    if ended { return nil }
    return await withCheckedContinuation { waiter = $0 }
  }

  func acceptHandshake() -> Bool { true }
  func closeStdin() { finish() }
  func waitUntilExit(before deadline: ContinuousClock.Instant) -> Bool { true }
  nonisolated func cancel() { Task { await finish() } }
  private func finish() { ended = true; waiter?.resume(returning: nil); waiter = nil }
  func wait() -> SSHCapabilityProcessResult {
    SSHCapabilityProcessResult(
      identity: .init(paneContentID: "git-test", generation: .init(), role: .git),
      stdout: Data(), stderr: Data(), exitCode: 0, timedOut: false, cancelled: ended,
      stdoutTruncated: false, stderrTruncated: false, processID: processID,
      processGroupID: processGroupID, wasReaped: true, processGroupTerminated: true)
  }
}

extension SSHRemoteCapabilityStore {
  fileprivate func installGitFactory(_ factory: @escaping @Sendable () async throws -> SSHRemoteGitTransport) {
    gitFactory = factory
  }

  fileprivate func installGitFixture(
    target: TerminalContextTarget,
    factory: (@Sendable () async throws -> SSHRemoteGitTransport)? = nil
  ) throws {
    var bridge = RemoteToolBridge(address: target.remoteSession!)
    let event = RemoteToolSnapshotEvent(
      address: target.remoteSession!, revision: 1,
      registrations: [.init(address: target.remoteTool!, registrationID: "registration",
        registrationGeneration: target.registrationGeneration!, capabilityID: "cap", cwd: "/project")])
    try bridge.accept(JSONEncoder().encode(event))
    remoteToolBridge = bridge
    if let factory { gitFactory = factory }
    remoteFilesContextRevision &+= 1
  }

  fileprivate func closeGitFixtureChannel() async {
    if let transport = try? await gitStart?.value { await transport.end() }
  }

  fileprivate func clearGitFixtureContext() {
    remoteToolBridge = nil
    remoteFilesContextRevision &+= 1
  }
}
