import CryptoKit
import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite struct SSHRemoteCapabilityTransportSwiftPMTests {
  @Test func twoIndependentTransportsAuthenticateAndRouteTheirChannels() async throws {
    let fixture = TransportFixture()
    let primaryIO = ScriptedTransportIO(role: .primary, pid: 101)
    let filesystemIO = ScriptedTransportIO(role: .filesystem, pid: 202)
    let primary = fixture.transport(.primary, io: primaryIO)
    let filesystem = fixture.transport(.filesystem, io: filesystemIO)
    let primaryHello = await primary.clientHelloForTesting
    let filesystemHello = await filesystem.clientHelloForTesting
    #expect(primaryHello.challenge != filesystemHello.challenge)
    #expect(primaryHello.sessionSecret != filesystemHello.sessionSecret)
    await primaryIO.installHello(for: primary, fixture: fixture)
    await filesystemIO.installHello(for: filesystem, fixture: fixture)
    let store = SSHRemoteCapabilityStore(
      paneContentID: fixture.paneContentID,
      generation: fixture.generation,
      primary: primary,
      filesystem: filesystem
    )

    try await store.start()
    async let first = store.request(
      channel: .filesystem,
      requestID: RemoteCapabilityRequestID(rawValue: "fs-1"),
      payload: Data("one".utf8)
    )
    async let second = store.request(
      channel: .filesystem,
      requestID: RemoteCapabilityRequestID(rawValue: "fs-2"),
      payload: Data("two".utf8)
    )
    _ = try await (first, second)
    try await primaryIO.enqueueRemoteToolRequest(id: "tool-1")
    await primaryIO.waitForMessageKind(.error)
    #expect(await store.snapshot.state == .ready)
    #expect(Set(await filesystemIO.requestIDs) == ["fs-1", "fs-2"])
    #expect(await primaryIO.requestIDs.filter { $0 == "tool-1" } == ["tool-1"])
    #expect(Set(await filesystemIO.observedProcessIDs) == [202])
    #expect(Set(await primaryIO.observedProcessIDs) == [101])
    #expect(await primary.hasReleasedHandshakeMaterial)
    #expect(await filesystem.hasReleasedHandshakeMaterial)
    #expect(await primary.zeroedHandshakeSecretForTesting)
    #expect(await filesystem.zeroedHandshakeSecretForTesting)
  }

  @Test func readySessionIdentifierIsAllocatedOnceRetainedOnDegradeAndClearedOnEnd()
    async throws
  {
    let fixture = TransportFixture()
    let primaryIO = ScriptedTransportIO(role: .primary, pid: 91)
    let filesystemIO = ScriptedTransportIO(role: .filesystem, pid: 92)
    let primary = fixture.transport(.primary, io: primaryIO)
    let filesystem = fixture.transport(.filesystem, io: filesystemIO)
    await primaryIO.installHello(for: primary, fixture: fixture)
    await filesystemIO.installHello(for: filesystem, fixture: fixture)
    let store = SSHRemoteCapabilityStore(
      paneContentID: fixture.paneContentID,
      generation: fixture.generation,
      primary: primary,
      filesystem: filesystem,
      sessionIdentifier: { "session-transport-1" }
    )

    #expect(await store.snapshot.sessionID == nil)
    try await store.start()
    #expect(await store.snapshot.sessionID == "session-transport-1")

    await store.requiredTransportLost(.filesystem, diagnostic: .malformedFrame)
    #expect(await store.snapshot.state == .degraded)
    #expect(await store.snapshot.sessionID == "session-transport-1")

    await store.end()
    #expect(await store.snapshot.sessionID == nil)
  }

  @Test func productionBootstrapHandlesDriveOneFilesystemProcess() async throws {
    let fixture = TransportFixture()
    let primaryIO = ScriptedTransportIO(
      role: .primary,
      pid: 111,
      automaticHandshakeDigest: fixture.digest
    )
    let filesystemIO = ScriptedTransportIO(
      role: .filesystem,
      pid: 222,
      automaticHandshakeDigest: fixture.digest
    )
    let manifest = try SSHRemoteHelperManifest.decode(
      Data(
        """
        {"format":1,"appVersion":"1.0","helperVersion":"0.2.0","protocolVersion":1,"artifacts":[{"platform":"linux-amd64","path":"bin/ibudo-remote/linux-amd64/ibudo-remote","size":1,"sha256":"\(fixture.digest)","executable":true,"capabilities":["control","filesystem.transport","remote_tool.ingress"]}]}
        """.utf8
      ))
    let selection = try #require(manifest.select(platform: .linuxAMD64))
    let bootstrap = SSHRemoteHelperBootstrapResult(
      selection: SSHRemoteHelperVerifiedArtifact(selection: selection, bytes: Data([0])),
      primary: primaryIO,
      filesystem: filesystemIO
    )
    let store = SSHRemoteCapabilityStore(
      paneContentID: fixture.paneContentID,
      generation: fixture.generation,
      bootstrapResult: bootstrap
    )

    try await store.start()
    for index in 0..<3 {
      _ = try await store.request(
        channel: .filesystem,
        requestID: RemoteCapabilityRequestID(rawValue: "production-fs-\(index)"),
        payload: Data()
      )
    }

    #expect(Set(await filesystemIO.observedProcessIDs) == [222])
    #expect(await filesystemIO.requestIDs.filter { $0.hasPrefix("production-fs-") }.count == 3)

    await primaryIO.armFrameWriteBlock()
    let blockedRequest = Task {
      try await store.request(
        channel: .control,
        requestID: RemoteCapabilityRequestID(rawValue: "blocked-before-loss"),
        payload: try JSONEncoder().encode(["method": "control.health"])
      )
    }
    await primaryIO.waitUntilFrameWriteBlocked()
    let loss = Task { await store.requiredTransportLost(.filesystem, diagnostic: .deadline) }
    try await Task.sleep(for: .milliseconds(20))
    let cancelledPromptly = await primaryIO.wasCancelled
    #expect(cancelledPromptly)
    if !cancelledPromptly { await primaryIO.releaseFrameWrites() }
    await loss.value
    _ = try? await blockedRequest.value
    let forwardedBeforeLoss = await primaryIO.messageKinds.filter { $0 == .error }.count
    try await primaryIO.enqueueRemoteToolRequest(id: "after-filesystem-loss")
    try await Task.sleep(for: .milliseconds(10))
    #expect(await primaryIO.messageKinds.filter { $0 == .error }.count == forwardedBeforeLoss)
  }

  @Test func bootstrapReadinessRunsOnlyAfterHealthAndOnlyOnce() async throws {
    let fixture = TransportFixture()
    let readiness = InvocationCounter()
    let primaryIO = ScriptedTransportIO(
      role: .primary,
      pid: 231,
      automaticHandshakeDigest: fixture.digest,
      blockHealthResponse: true
    )
    let filesystemIO = ScriptedTransportIO(
      role: .filesystem,
      pid: 232,
      automaticHandshakeDigest: fixture.digest
    )
    let bootstrap = fixture.bootstrapResult(
      primary: primaryIO,
      filesystem: filesystemIO,
      onTransportsReady: { await readiness.record() }
    )
    let store = SSHRemoteCapabilityStore(
      paneContentID: fixture.paneContentID,
      generation: fixture.generation,
      bootstrapResult: bootstrap
    )

    let start = Task { try await store.start() }
    await primaryIO.waitUntilHealthResponseBlocked()
    #expect(await readiness.count == 0)
    await primaryIO.releaseHealthResponse()
    try await start.value
    #expect(await readiness.count == 1)

    await store.end()
    #expect(await readiness.count == 1)
  }

  @Test func normalReachableEndRequestsHelperShutdownBeforeCancellation() async throws {
    let fixture = TransportFixture()
    let primaryIO = ScriptedTransportIO(role: .primary, pid: 241)
    let filesystemIO = ScriptedTransportIO(role: .filesystem, pid: 242)
    let primary = fixture.transport(.primary, io: primaryIO)
    let filesystem = fixture.transport(.filesystem, io: filesystemIO)
    await primaryIO.installHello(for: primary, fixture: fixture)
    await filesystemIO.installHello(for: filesystem, fixture: fixture)
    let store = SSHRemoteCapabilityStore(
      paneContentID: fixture.paneContentID,
      generation: fixture.generation,
      primary: primary,
      filesystem: filesystem
    )
    try await store.start()

    await store.end()

    #expect(await primaryIO.lifecycleOperations.prefix(3) == [.shutdown, .naturalExit, .cancel])
    #expect(!(await primaryIO.ingressSocketExists))
    #expect(!(await filesystemIO.lifecycleOperations.contains(.shutdown)))
  }

  @Test func gracefulShutdownDeadlineFallsBackToCancellation() async throws {
    let fixture = TransportFixture()
    let io = ScriptedTransportIO(role: .primary, pid: 251, respondsToShutdown: false)
    let transport = fixture.transport(.primary, io: io)
    await io.installHello(for: transport, fixture: fixture)
    try await transport.start()

    await transport.gracefulEnd(deadline: .milliseconds(20))

    #expect(await io.lifecycleOperations == [.shutdown, .cancel])
    #expect(await io.wasCancelled)
  }

  @Test(arguments: [PreHelloFailure.eof, .readFailure])
  func preHelloTransportFailureMapsToPreHandshakeUnavailable(
    _ failure: PreHelloFailure
  )
    async throws
  {
    let fixture = TransportFixture()
    let primaryIO = ScriptedTransportIO(role: .primary, pid: 261, preHelloFailure: failure)
    let filesystemIO = ScriptedTransportIO(role: .filesystem, pid: 262)
    let primary = fixture.transport(.primary, io: primaryIO)
    let filesystem = fixture.transport(.filesystem, io: filesystemIO)
    await filesystemIO.installHello(for: filesystem, fixture: fixture)
    let store = SSHRemoteCapabilityStore(
      paneContentID: fixture.paneContentID,
      generation: fixture.generation,
      primary: primary,
      filesystem: filesystem
    )

    await #expect(throws: SSHRemoteCapabilityTransportError.preHandshakeUnavailable) {
      try await store.start()
    }
    #expect(await store.snapshot.diagnostic == .preHandshakeUnavailable)
  }

  @Test func authenticatedHelloMismatchMapsToProtocolMismatch() async throws {
    let fixture = TransportFixture()
    let primaryIO = ScriptedTransportIO(role: .primary, pid: 271)
    let filesystemIO = ScriptedTransportIO(role: .filesystem, pid: 272)
    let primary = fixture.transport(.primary, io: primaryIO)
    let filesystem = fixture.transport(.filesystem, io: filesystemIO)
    await primaryIO.installMismatchedHello(for: primary, fixture: fixture)
    await filesystemIO.installHello(for: filesystem, fixture: fixture)
    let store = SSHRemoteCapabilityStore(
      paneContentID: fixture.paneContentID,
      generation: fixture.generation,
      primary: primary,
      filesystem: filesystem
    )

    await #expect(throws: SSHRemoteCapabilityTransportError.protocolMismatch) {
      try await store.start()
    }
    #expect(await store.snapshot.diagnostic == .protocolMismatch)
  }

  @Test func handshakeDeadlineBeforeAcceptanceMapsToPreHandshakeUnavailable() async throws {
    let fixture = TransportFixture()
    let primaryIO = ScriptedTransportIO(role: .primary, pid: 281, acceptsHandshake: false)
    let filesystemIO = ScriptedTransportIO(role: .filesystem, pid: 282)
    let primary = fixture.transport(.primary, io: primaryIO)
    let filesystem = fixture.transport(.filesystem, io: filesystemIO)
    await primaryIO.installHello(for: primary, fixture: fixture)
    await filesystemIO.installHello(for: filesystem, fixture: fixture)
    let store = SSHRemoteCapabilityStore(
      paneContentID: fixture.paneContentID,
      generation: fixture.generation,
      primary: primary,
      filesystem: filesystem
    )

    await #expect(throws: SSHRemoteCapabilityTransportError.preHandshakeUnavailable) {
      try await store.start()
    }
    #expect(await store.snapshot.diagnostic == .preHandshakeUnavailable)
  }

  @Test func invalidHelloFailsClosedAndReleasesSecret() async throws {
    let fixture = TransportFixture()
    let io = ScriptedTransportIO(role: .primary, pid: 303)
    let transport = fixture.transport(.primary, io: io)
    await io.installInvalidHello(for: transport, fixture: fixture)

    await #expect(throws: SSHRemoteCapabilityTransportError.self) {
      try await transport.start()
    }
    await io.waitUntilCancelled()
    #expect(await io.wasCancelled)
    #expect(await transport.hasReleasedHandshakeMaterial)
  }

  @Test func storeRefusesTransportsThatShareAProcessOrGroup() async throws {
    let fixture = TransportFixture()
    let primary = fixture.transport(
      .primary,
      io: ScriptedTransportIO(role: .primary, pid: 303)
    )
    let filesystem = fixture.transport(
      .filesystem,
      io: ScriptedTransportIO(role: .filesystem, pid: 303)
    )
    let store = SSHRemoteCapabilityStore(
      paneContentID: fixture.paneContentID,
      generation: fixture.generation,
      primary: primary,
      filesystem: filesystem
    )

    await #expect(throws: SSHRemoteCapabilityTransportError.invalidRole) {
      try await store.start()
    }
    #expect(await store.snapshot.state == .unavailable)
  }

  @Test func fragmentedFramesCompleteAndMalformedFramesCloseTransport() async throws {
    let fixture = TransportFixture()
    let io = ScriptedTransportIO(role: .filesystem, pid: 404, fragmentSize: 3)
    let transport = fixture.transport(.filesystem, io: io)
    await io.installHello(for: transport, fixture: fixture)
    try await transport.start()

    let response = try await transport.request(
      channel: .filesystem,
      requestID: RemoteCapabilityRequestID(rawValue: "fragmented"),
      payload: Data()
    )
    #expect(response.requestID.rawValue == "fragmented")

    await io.enqueue(Data("{not-json}\n".utf8))
    await io.waitUntilCancelled()
    #expect(await io.wasCancelled)
  }

  @Test func duplicateIDAndSequenceGapCloseTheWholeTransport() async throws {
    let fixture = TransportFixture()
    let duplicateIO = ScriptedTransportIO(role: .filesystem, pid: 411)
    let duplicate = fixture.transport(.filesystem, io: duplicateIO)
    await duplicateIO.installHello(for: duplicate, fixture: fixture)
    try await duplicate.start()
    let identifier = RemoteCapabilityRequestID(rawValue: "duplicate")
    _ = try await duplicate.request(channel: .filesystem, requestID: identifier, payload: Data())
    await #expect(throws: RemoteCapabilityFrameValidationError.duplicateRequestID) {
      try await duplicate.request(channel: .filesystem, requestID: identifier, payload: Data())
    }
    await duplicateIO.waitUntilCancelled()

    let gapIO = ScriptedTransportIO(role: .filesystem, pid: 412, responseSequence: 2)
    let gap = fixture.transport(.filesystem, io: gapIO)
    await gapIO.installHello(for: gap, fixture: fixture)
    try await gap.start()
    await #expect(throws: RemoteCapabilityFrameValidationError.sequenceGap) {
      try await gap.request(
        channel: .filesystem,
        requestID: RemoteCapabilityRequestID(rawValue: "gap"),
        payload: Data()
      )
    }
    await gapIO.waitUntilCancelled()
  }

  @Test func slowWriterFloodFailsClosedAndQueuedControlRunsFirst() async throws {
    let fixture = TransportFixture()
    let io = ScriptedTransportIO(role: .primary, pid: 413, blockFrameWrites: true)
    let transport = fixture.transport(.primary, io: io)
    await io.installHello(for: transport, fixture: fixture)
    try await transport.start()
    try await io.enqueueRemoteToolRequest(id: "blocked-tool")
    await io.waitUntilFrameWriteBlocked()
    for index in 0..<8 {
      try await io.enqueueRemoteToolRequest(id: "queued-tool-\(index)")
    }
    let control = Task {
      try await transport.request(
        channel: .control,
        requestID: RemoteCapabilityRequestID(rawValue: "reserved-control"),
        payload: try JSONEncoder().encode(["method": "control.health"])
      )
    }
    await Task.yield()
    await io.releaseFrameWrites()
    _ = try await control.value
    let channels = await io.writtenChannels
    #expect(channels.first == .remoteTool)
    #expect(channels.dropFirst().first == .control)

    let floodIO = ScriptedTransportIO(role: .primary, pid: 414, blockFrameWrites: true)
    let flood = fixture.transport(.primary, io: floodIO)
    await floodIO.installHello(for: flood, fixture: fixture)
    try await flood.start()
    for index in 0...SSHRemoteCapabilityProtocolLimits.maximumQueuedFramesPerChannel {
      try await floodIO.enqueueRemoteToolRequest(id: "flood-\(index)")
    }
    await floodIO.waitUntilCancelled()
    #expect(await floodIO.wasCancelled)
  }

  @Test func requiredLossDegradesButIngressLossDoesNot() async throws {
    let fixture = TransportFixture()
    let primaryIO = ScriptedTransportIO(role: .primary, pid: 505)
    let filesystemIO = ScriptedTransportIO(role: .filesystem, pid: 606)
    let primary = fixture.transport(.primary, io: primaryIO)
    let filesystem = fixture.transport(.filesystem, io: filesystemIO)
    await primaryIO.installHello(for: primary, fixture: fixture)
    await filesystemIO.installHello(for: filesystem, fixture: fixture)
    let store = SSHRemoteCapabilityStore(
      paneContentID: fixture.paneContentID,
      generation: fixture.generation,
      primary: primary,
      filesystem: filesystem
    )
    try await store.start()

    #expect(await store.snapshot.state == .ready)
    #expect(await store.remoteToolIngressAvailable)
    #expect(
      await store.snapshot.summary?.capabilities == [
        .control, .filesystemTransport, .remoteToolIngress,
      ])
    await store.requiredTransportLost(.filesystem, diagnostic: .deadline)
    #expect(await store.snapshot.state == .degraded)
    #expect(!(await store.remoteToolIngressAvailable))
  }

  @Test func ingressFailureDoesNotPreventDualTransportReadiness() async throws {
    let fixture = TransportFixture()
    let primaryIO = ScriptedTransportIO(role: .primary, pid: 515, ingressAvailable: false)
    let filesystemIO = ScriptedTransportIO(role: .filesystem, pid: 616)
    let primary = fixture.transport(.primary, io: primaryIO)
    let filesystem = fixture.transport(.filesystem, io: filesystemIO)
    await primaryIO.installHello(for: primary, fixture: fixture)
    await filesystemIO.installHello(for: filesystem, fixture: fixture)
    let store = SSHRemoteCapabilityStore(
      paneContentID: fixture.paneContentID,
      generation: fixture.generation,
      primary: primary,
      filesystem: filesystem
    )

    try await store.start()

    #expect(await store.snapshot.state == .ready)
    #expect(!(await store.remoteToolIngressAvailable))
    #expect(
      await store.snapshot.summary?.capabilities == [.control, .filesystemTransport])
  }

  @Test func staleGenerationCancellationAndDeadlineFailClosed() async throws {
    let fixture = TransportFixture()
    let io = ScriptedTransportIO(role: .filesystem, pid: 707, responds: false)
    let transport = fixture.transport(.filesystem, io: io)
    await io.installHello(for: transport, fixture: fixture)
    try await transport.start()

    await #expect(throws: RemoteCapabilityFrameValidationError.deadline) {
      try await transport.request(
        channel: .filesystem,
        requestID: RemoteCapabilityRequestID(rawValue: "deadline"),
        payload: Data(),
        deadline: .milliseconds(20)
      )
    }
    fixture.generation.markEnded()
    await #expect(throws: RemoteCapabilityFrameValidationError.staleGeneration) {
      try await transport.request(
        channel: .filesystem,
        requestID: RemoteCapabilityRequestID(rawValue: "stale"),
        payload: Data()
      )
    }
    await io.waitUntilCancelled()
    #expect(await io.wasCancelled)
  }

  @Test func explicitCancellationRejectsLateResponse() async throws {
    let fixture = TransportFixture()
    let io = ScriptedTransportIO(role: .filesystem, pid: 808, responds: false)
    let transport = fixture.transport(.filesystem, io: io)
    await io.installHello(for: transport, fixture: fixture)
    try await transport.start()
    let requestID = RemoteCapabilityRequestID(rawValue: "cancel-me")
    let request = Task {
      try await transport.request(
        channel: .filesystem,
        requestID: requestID,
        payload: Data()
      )
    }
    await io.waitForRequestCount(1)

    request.cancel()

    await #expect(throws: CancellationError.self) { try await request.value }
    #expect(await io.messageKinds.contains(.cancellation))
    try await io.enqueueResponse(id: "cancel-me", channel: .filesystem, sequence: 1)
    await io.waitUntilCancelled()
  }

  @Test func protocolCorruptionAfterReadinessAutomaticallyDegradesStore() async throws {
    let fixture = TransportFixture()
    let primaryIO = ScriptedTransportIO(role: .primary, pid: 909)
    let filesystemIO = ScriptedTransportIO(role: .filesystem, pid: 1_010)
    let primary = fixture.transport(.primary, io: primaryIO)
    let filesystem = fixture.transport(.filesystem, io: filesystemIO)
    await primaryIO.installHello(for: primary, fixture: fixture)
    await filesystemIO.installHello(for: filesystem, fixture: fixture)
    let store = SSHRemoteCapabilityStore(
      paneContentID: fixture.paneContentID,
      generation: fixture.generation,
      primary: primary,
      filesystem: filesystem
    )
    try await store.start()

    await filesystemIO.enqueue(Data(repeating: 0x41, count: 1_024 * 1_024 + 1))
    await filesystemIO.waitUntilCancelled()
    await store.waitForState(.degraded)

    #expect(await store.snapshot.state == .degraded)
  }
}

extension SSHRemoteCapabilityStore {
  fileprivate func waitForState(_ expected: SSHRemoteCapabilityState) async {
    while snapshot.state != expected { await Task.yield() }
  }
}

struct TransportFixture: Sendable {
  let paneContentID: PaneContentID = "transport-pane"
  let generation = SSHCapabilityConnectionGeneration()
  let digest = String(repeating: "a", count: 64)

  func transport(
    _ kind: RemoteCapabilityTransport,
    io: ScriptedTransportIO
  ) -> SSHRemoteCapabilityProtocolTransport {
    SSHRemoteCapabilityProtocolTransport(
      paneContentID: paneContentID,
      generation: generation,
      transport: kind,
      platform: .linuxAMD64,
      buildDigest: digest,
      io: io,
      randomBytes: { count in
        Data(repeating: kind == .primary ? 7 : 8, count: count)
      },
      sessionSecret: {
        Data(repeating: kind == .primary ? 9 : 10, count: 32)
      }
    )
  }

  func bootstrapResult(
    primary: any SSHRemoteHelperStreamingHandle,
    filesystem: any SSHRemoteHelperStreamingHandle,
    onTransportsReady: @escaping @Sendable () async -> Void
  ) -> SSHRemoteHelperBootstrapResult {
    let manifest = try! SSHRemoteHelperManifest.decode(
      Data(
        """
        {"format":1,"appVersion":"1.0","helperVersion":"0.2.0","protocolVersion":1,"artifacts":[{"platform":"linux-amd64","path":"bin/ibudo-remote/linux-amd64/ibudo-remote","size":1,"sha256":"\(digest)","executable":true,"capabilities":["control","filesystem.transport","remote_tool.ingress"]}]}
        """.utf8
      ))
    let selection = manifest.select(platform: .linuxAMD64)!
    return SSHRemoteHelperBootstrapResult(
      selection: SSHRemoteHelperVerifiedArtifact(selection: selection, bytes: Data([0])),
      primary: primary,
      filesystem: filesystem,
      onTransportsReady: onTransportsReady
    )
  }
}

private actor InvocationCounter {
  private(set) var count = 0

  func record() { count += 1 }
}

enum PreHelloFailure: Sendable {
  case eof
  case readFailure
}

enum TransportLifecycleOperation: Sendable, Equatable {
  case shutdown
  case naturalExit
  case cancel
}

private struct ScriptedReadError: Error {}

actor ScriptedTransportIO: SSHRemoteHelperStreamingHandle {
  nonisolated let role: SSHCapabilityProcessRole
  nonisolated let processID: Int32
  nonisolated let processGroupID: Int32
  private let fragmentSize: Int
  private let responds: Bool
  private let ingressAvailable: Bool
  private let responseSequence: UInt64
  private let automaticHandshakeDigest: String?
  private let respondsToShutdown: Bool
  private let preHelloFailure: PreHelloFailure?
  private let acceptsHandshake: Bool
  private var failNextWrite = false
  func failNextFrameWrite() { failNextWrite = true }
  private var shouldBlockFrameWrite: Bool
  private var shouldBlockHealthResponse: Bool
  private var healthResponseGate: CheckedContinuation<Void, Never>?
  private var healthResponseWasBlocked = false
  private var shutdownAcknowledged = false
  private var frameWriteGate: CheckedContinuation<Void, Never>?
  private var frameWriteWasBlocked = false
  private var activeFrameWrites = 0
  private var closeStdinWaiters: [CheckedContinuation<Void, Never>] = []
  private var chunks: [Data] = []
  private var waiting: CheckedContinuation<Data?, Never>?
  private(set) var requestIDs: [String] = []
  private(set) var messageKinds: [RemoteCapabilityMessageKind] = []
  private(set) var observedProcessIDs: [Int32] = []
  private(set) var writtenChannels: [RemoteCapabilityChannel] = []
  private(set) var wasCancelled = false
  private(set) var lifecycleOperations: [TransportLifecycleOperation] = []
  private(set) var ingressSocketExists = true

  init(
    role: SSHCapabilityProcessRole,
    pid: Int32,
    fragmentSize: Int = .max,
    responds: Bool = true,
    ingressAvailable: Bool = true,
    responseSequence: UInt64 = 1,
    automaticHandshakeDigest: String? = nil,
    blockFrameWrites: Bool = false,
    blockHealthResponse: Bool = false,
    respondsToShutdown: Bool = true,
    preHelloFailure: PreHelloFailure? = nil,
    acceptsHandshake: Bool = true
  ) {
    self.role = role
    processID = pid
    processGroupID = pid
    self.fragmentSize = fragmentSize
    self.responds = responds
    self.ingressAvailable = ingressAvailable
    self.responseSequence = responseSequence
    self.automaticHandshakeDigest = automaticHandshakeDigest
    self.respondsToShutdown = respondsToShutdown
    self.preHelloFailure = preHelloFailure
    self.acceptsHandshake = acceptsHandshake
    shouldBlockFrameWrite = blockFrameWrites
    shouldBlockHealthResponse = blockHealthResponse
  }

  func installHello(
    for transport: SSHRemoteCapabilityProtocolTransport,
    fixture: TransportFixture
  ) async {
    let hello = await transport.clientHelloForTesting
    let capabilities: [SSHRemoteHelperCapability] =
      role == .primary ? [.control, .remoteToolIngress] : [.filesystemTransport]
    var server = RemoteCapabilityServerHello(
      helperName: "ibudo-remote",
      helperVersion: "0.2.0",
      negotiatedProtocolVersion: 1,
      platform: .linuxAMD64,
      buildDigest: fixture.digest,
      supportedCapabilities: capabilities,
      challengeResponse: Data(repeating: 0, count: 32)
    )
    let response = Data(
      HMAC<SHA256>.authenticationCode(
        for: server.canonicalTranscript(clientHello: hello),
        using: SymmetricKey(data: hello.sessionSecret)
      ))
    server = RemoteCapabilityServerHello(
      helperName: server.helperName,
      helperVersion: server.helperVersion,
      negotiatedProtocolVersion: server.negotiatedProtocolVersion,
      platform: server.platform,
      buildDigest: server.buildDigest,
      supportedCapabilities: server.supportedCapabilities,
      challengeResponse: response
    )
    enqueue((try! JSONEncoder().encode(server)) + Data([0x0A]))
  }

  func installInvalidHello(
    for transport: SSHRemoteCapabilityProtocolTransport,
    fixture: TransportFixture
  ) async {
    await installHello(for: transport, fixture: fixture)
    chunks = [Data("{}\n".utf8)]
  }

  func installMismatchedHello(
    for transport: SSHRemoteCapabilityProtocolTransport,
    fixture: TransportFixture
  ) async {
    let client = await transport.clientHelloForTesting
    let capabilities: [SSHRemoteHelperCapability] =
      role == .primary ? [.control, .remoteToolIngress] : [.filesystemTransport]
    let server = RemoteCapabilityServerHello(
      helperName: "ibudo-remote",
      helperVersion: "0.2.0",
      negotiatedProtocolVersion: 1,
      platform: .linuxAMD64,
      buildDigest: fixture.digest,
      supportedCapabilities: capabilities,
      challengeResponse: Data(repeating: client.challenge.first ?? 0, count: 32)
    )
    enqueue((try! JSONEncoder().encode(server)) + Data([0x0A]))
  }

  func write(_ data: Data) async throws {
    if let automaticHandshakeDigest,
      let hello = try? JSONDecoder().decode(
        RemoteCapabilityClientHello.self,
        from: Data(data.dropLast())
      )
    {
      enqueueServerHello(client: hello, digest: automaticHandshakeDigest)
      return
    }
    guard let line = data.split(separator: 0x0A).first,
      let frame = try? JSONDecoder().decode(RemoteCapabilityFrame.self, from: line)
    else { return }
    if failNextWrite { failNextWrite = false; throw ScriptedReadError() }
    requestIDs.append(frame.requestID.rawValue)
    messageKinds.append(frame.messageKind)
    observedProcessIDs.append(processID)
    writtenChannels.append(frame.channel)
    activeFrameWrites += 1
    defer { finishFrameWrite() }
    if shouldBlockFrameWrite {
      shouldBlockFrameWrite = false
      frameWriteWasBlocked = true
      await withCheckedContinuation { frameWriteGate = $0 }
    }
    guard responds, frame.messageKind == .request else { return }
    let responsePayload: Data
    if frame.channel == .control,
      let request = try? JSONDecoder().decode([String: String].self, from: frame.payload),
      request["method"] == "control.health"
    {
      if shouldBlockHealthResponse {
        shouldBlockHealthResponse = false
        healthResponseWasBlocked = true
        await withCheckedContinuation { healthResponseGate = $0 }
      }
      responsePayload = Data(
        "{\"status\":\"ok\",\"ingressAvailable\":\(ingressAvailable)}".utf8
      )
    } else if frame.channel == .control,
      let request = try? JSONDecoder().decode([String: String].self, from: frame.payload),
      request["method"] == "control.shutdown"
    {
      lifecycleOperations.append(.shutdown)
      guard respondsToShutdown else { return }
      shutdownAcknowledged = true
      responsePayload = Data("{\"status\":\"shutting_down\"}".utf8)
    } else if (try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any])?["method"] as? String == "control.configure_remote_tools" {
      responsePayload = Data(#"{"status":"configured"}"#.utf8)
    } else {
      responsePayload = Data("ok".utf8)
    }
    let response = RemoteCapabilityFrame(
      protocolVersion: 1,
      channel: frame.channel,
      requestID: frame.requestID,
      sequence: responseSequence,
      messageKind: .response,
      payload: responsePayload
    )
    enqueue((try JSONEncoder().encode(response)) + Data([0x0A]))
  }

  func read(maxBytes: Int) async throws -> Data? {
    if !chunks.isEmpty { return chunks.removeFirst() }
    if preHelloFailure == .eof { return nil }
    if preHelloFailure == .readFailure { throw ScriptedReadError() }
    return await withCheckedContinuation { waiting = $0 }
  }

  func acceptHandshake() -> Bool { acceptsHandshake }

  func closeStdin() async {
    guard activeFrameWrites > 0 else { return }
    await withCheckedContinuation { closeStdinWaiters.append($0) }
  }

  func waitUntilExit(before deadline: ContinuousClock.Instant) async -> Bool {
    while ContinuousClock.now < deadline {
      if shutdownAcknowledged {
        lifecycleOperations.append(.naturalExit)
        ingressSocketExists = false
        return true
      }
      await Task.yield()
    }
    return false
  }

  func wait() async -> SSHCapabilityProcessResult {
    while !wasCancelled { await Task.yield() }
    return SSHCapabilityProcessResult(
      identity: SSHCapabilityProcessIdentity(
        paneContentID: "scripted",
        generation: SSHCapabilityConnectionGeneration(),
        role: role
      ),
      stdout: Data(),
      stderr: Data(),
      exitCode: 0,
      timedOut: false,
      cancelled: wasCancelled,
      stdoutTruncated: false,
      stderrTruncated: false,
      processID: processID,
      processGroupID: processGroupID,
      wasReaped: true,
      processGroupTerminated: true
    )
  }

  nonisolated func cancel() { Task { await markCancelled() } }

  func enqueue(_ data: Data) {
    let pieces = stride(from: 0, to: data.count, by: min(fragmentSize, data.count)).map {
      data[$0..<min($0 + fragmentSize, data.count)]
    }
    for piece in pieces {
      let value = Data(piece)
      if let waiting {
        self.waiting = nil
        waiting.resume(returning: value)
      } else {
        chunks.append(value)
      }
    }
  }

  func waitUntilCancelled() async {
    while !wasCancelled { await Task.yield() }
  }

  func waitForRequestCount(_ count: Int) async {
    while requestIDs.count < count { await Task.yield() }
  }

  func waitForMessageKind(_ kind: RemoteCapabilityMessageKind) async {
    while !messageKinds.contains(kind) { await Task.yield() }
  }

  func waitUntilFrameWriteBlocked() async {
    while !frameWriteWasBlocked { await Task.yield() }
  }

  func waitUntilHealthResponseBlocked() async {
    while !healthResponseWasBlocked { await Task.yield() }
  }

  func releaseHealthResponse() {
    healthResponseGate?.resume()
    healthResponseGate = nil
  }

  func releaseFrameWrites() {
    frameWriteGate?.resume()
    frameWriteGate = nil
  }

  func armFrameWriteBlock() {
    frameWriteWasBlocked = false
    shouldBlockFrameWrite = true
  }

  func enqueueRemoteToolRequest(id: String) throws {
    let frame = RemoteCapabilityFrame(
      protocolVersion: 1,
      channel: .remoteTool,
      requestID: RemoteCapabilityRequestID(rawValue: id),
      sequence: 0,
      messageKind: .request,
      payload: Data(#"{"method":"tool.register"}"#.utf8)
    )
    enqueue((try JSONEncoder().encode(frame)) + Data([0x0A]))
  }

  func enqueueResponse(
    id: String,
    channel: RemoteCapabilityChannel,
    sequence: UInt64
  ) throws {
    let frame = RemoteCapabilityFrame(
      protocolVersion: 1,
      channel: channel,
      requestID: RemoteCapabilityRequestID(rawValue: id),
      sequence: sequence,
      messageKind: .response,
      payload: Data()
    )
    enqueue((try JSONEncoder().encode(frame)) + Data([0x0A]))
  }

  private func enqueueServerHello(client: RemoteCapabilityClientHello, digest: String) {
    let capabilities: [SSHRemoteHelperCapability] =
      role == .primary ? [.control, .remoteToolIngress] : [.filesystemTransport]
    var server = RemoteCapabilityServerHello(
      helperName: "ibudo-remote",
      helperVersion: "0.2.0",
      negotiatedProtocolVersion: 1,
      platform: .linuxAMD64,
      buildDigest: digest,
      supportedCapabilities: capabilities,
      challengeResponse: Data(repeating: 0, count: 32)
    )
    let response = Data(
      HMAC<SHA256>.authenticationCode(
        for: server.canonicalTranscript(clientHello: client),
        using: SymmetricKey(data: client.sessionSecret)
      ))
    server = RemoteCapabilityServerHello(
      helperName: server.helperName,
      helperVersion: server.helperVersion,
      negotiatedProtocolVersion: server.negotiatedProtocolVersion,
      platform: server.platform,
      buildDigest: server.buildDigest,
      supportedCapabilities: server.supportedCapabilities,
      challengeResponse: response
    )
    enqueue((try! JSONEncoder().encode(server)) + Data([0x0A]))
  }

  private func markCancelled() {
    lifecycleOperations.append(.cancel)
    wasCancelled = true
    releaseFrameWrites()
    waiting?.resume(returning: nil)
    waiting = nil
  }

  private func finishFrameWrite() {
    activeFrameWrites -= 1
    if activeFrameWrites == 0 {
      for waiter in closeStdinWaiters { waiter.resume() }
      closeStdinWaiters.removeAll()
    }
  }
}
