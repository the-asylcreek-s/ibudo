import CryptoKit
import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite("SSHRemoteCWDTransportSwiftPMTests")
struct SSHRemoteCWDTransportSwiftPMTests {
  @Test func configuresExactChannelAndDeliversOneWayEventWithoutResponse() async throws {
    let fixture = CWDTransportFixture()
    let io = CWDTransportIO(role: .primary, pid: 501, digest: fixture.digest)
    let transport = fixture.transport(.primary, io: io)
    let events = CWDHelperEventCollector()

    try await transport.start()
    _ = try await transport.configureRemoteCWD(
      channel: fixture.channel,
      eventHandler: { event in await events.append(event) }
    )
    let writesBeforeEvent = await io.frames.count
    try await io.enqueueEvent(
      payload:
        #"{"method":"shell.cwd.report","configurationGeneration":1,"reporterInstanceID":"reporter-1","reportSequence":0,"shell":"zsh","path":"/srv/app"}"#
    )
    await events.waitForCount(1)

    let configuration = try #require(await io.frames.first)
    let payload = try #require(
      JSONSerialization.jsonObject(with: configuration.payload) as? [String: String]
    )
    #expect(configuration.channel == .control)
    #expect(configuration.messageKind == .request)
    #expect(
      payload == [
        "method": "control.configure_remote_cwd",
        "channel": fixture.channel.environmentValue,
      ])
    #expect(await events.values.first?.report.path == "/srv/app")
    #expect(await io.frames.count == writesBeforeEvent)
  }

  @Test func wrongGenerationEventIsRejectedWithoutAffectingTransport() async throws {
    let fixture = CWDTransportFixture()
    let io = CWDTransportIO(role: .primary, pid: 502, digest: fixture.digest)
    let transport = fixture.transport(.primary, io: io)
    let events = CWDHelperEventCollector()
    let failures = CWDTransportFailureCollector()

    try await transport.start()
    _ = try await transport.configureRemoteCWD(
      channel: fixture.channel,
      eventHandler: { event in await events.append(event) },
      failureHandler: { await failures.record() }
    )
    try await io.enqueueEvent(
      payload:
        #"{"method":"shell.cwd.report","configurationGeneration":2,"reporterInstanceID":"reporter-1","reportSequence":0,"shell":"zsh","path":"/srv/app"}"#
    )
    for _ in 0..<20 { await Task.yield() }
    let response = try await transport.request(
      channel: .control,
      requestID: RemoteCapabilityRequestID("health-after-bad-cwd"),
      payload: Data(#"{"method":"control.health"}"#.utf8)
    )

    #expect(await events.values.isEmpty)
    #expect(await failures.count == 0)
    #expect(response.messageKind == .response)
  }

  @Test func directRemoteToolRequestIsRejectedBeforeWriting() async throws {
    let fixture = CWDTransportFixture()
    let io = CWDTransportIO(role: .primary, pid: 508, digest: fixture.digest)
    let transport = fixture.transport(.primary, io: io)

    try await transport.start()
    await #expect(throws: RemoteCapabilityFrameValidationError.channelNotAllowed) {
      try await transport.request(
        channel: .remoteTool,
        requestID: RemoteCapabilityRequestID("remote-tool-direct"),
        payload: Data(#"{"method":"shell.cwd.report"}"#.utf8)
      )
    }
    #expect(await io.frames.isEmpty)
  }

  @Test func helperIssuedGenerationIncrementsAcrossReconfiguration() async throws {
    let fixture = CWDTransportFixture()
    let io = CWDTransportIO(role: .primary, pid: 509, digest: fixture.digest)
    let transport = fixture.transport(.primary, io: io)
    let events = CWDHelperEventCollector()

    try await transport.start()
    let first = try await transport.configureRemoteCWD(
      channel: fixture.channel,
      eventHandler: { event in await events.append(event) }
    )
    let second = try await transport.configureRemoteCWD(
      channel: fixture.channel,
      eventHandler: { event in await events.append(event) }
    )
    try await io.enqueueEvent(
      payload:
        #"{"method":"shell.cwd.report","configurationGeneration":2,"reporterInstanceID":"reporter-1","reportSequence":0,"shell":"zsh","path":"/second"}"#
    )
    await events.waitForCount(1)

    #expect(first == 1)
    #expect(second == 2)
    #expect(await events.values.first?.report.path == "/second")
  }

  @Test func reconfigurationDeliversOldThenBufferedCandidateAndRejectsOldAfterCommit() async throws
  {
    let fixture = CWDTransportFixture()
    let io = CWDTransportIO(role: .primary, pid: 518, digest: fixture.digest)
    let transport = fixture.transport(.primary, io: io)
    let oldEvents = CWDHelperEventCollector()
    let newEvents = CWDHelperEventCollector()
    let failures = CWDTransportFailureCollector()

    try await transport.start()
    _ = try await transport.configureRemoteCWD(
      channel: fixture.channel,
      eventHandler: { await oldEvents.append($0) }
    )
    await io.setHoldConfigurationResponses(true)
    let reconfiguration = Task {
      try await transport.configureRemoteCWD(
        channel: fixture.channel,
        eventHandler: { await newEvents.append($0) },
        failureHandler: { await failures.record() }
      )
    }
    await io.waitForConfigurationWriteCount(2)
    try await io.enqueueEvent(
      payload: cwdPayload(generation: 1, sequence: 0, path: "/old"),
      requestID: "cwd-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    await oldEvents.waitForCount(1)
    try await io.enqueueEvent(
      payload: cwdPayload(generation: 2, sequence: 0, path: "/new"),
      requestID: "cwd-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
    #expect(await newEvents.values.isEmpty)
    await io.releaseConfigurationResponse()
    #expect(try await reconfiguration.value == 2)
    await newEvents.waitForCount(1)

    try await io.enqueueEvent(
      payload: cwdPayload(generation: 1, sequence: 1, path: "/stale"),
      requestID: "cwd-cccccccccccccccccccccccccccccccc")
    for _ in 0..<20 { await Task.yield() }
    #expect(await oldEvents.values.map(\.report.path) == ["/old"])
    #expect(await newEvents.values.map(\.report.path) == ["/new"])
    #expect(await failures.count == 0)
  }

  @Test func arrivalsDuringCandidateDrainPreserveReceiveOrder() async throws {
    let fixture = CWDTransportFixture()
    let io = CWDTransportIO(role: .primary, pid: 519, digest: fixture.digest)
    let transport = fixture.transport(.primary, io: io)
    let events = CWDHelperEventCollector()
    let barrier = CWDConfigurationBarrier()

    try await transport.start()
    _ = try await transport.configureRemoteCWD(channel: fixture.channel, eventHandler: { _ in })
    await io.setHoldConfigurationResponses(true)
    let reconfiguration = Task {
      try await transport.configureRemoteCWD(
        channel: fixture.channel,
        eventHandler: { await events.append($0) },
        configurationHandler: { _ in await barrier.block() }
      )
    }
    await io.waitForConfigurationWriteCount(2)
    try await io.enqueueEvent(
      payload: cwdPayload(generation: 2, sequence: 0, path: "/zero"),
      requestID: "cwd-dddddddddddddddddddddddddddddddd")
    await io.releaseConfigurationResponse()
    await barrier.waitUntilBlocked()
    try await io.enqueueEvent(
      payload: cwdPayload(generation: 2, sequence: 1, path: "/one"),
      requestID: "cwd-eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee")
    try await io.enqueueEvent(
      payload: cwdPayload(generation: 2, sequence: 2, path: "/two"),
      requestID: "cwd-ffffffffffffffffffffffffffffffff")
    await barrier.release()
    _ = try await reconfiguration.value
    await events.waitForCount(3)

    #expect(await events.values.map(\.report.path) == ["/zero", "/one", "/two"])
  }

  @Test func overlappingConfigurationIsRejectedWithoutTouchingFirstAttempt() async throws {
    let fixture = CWDTransportFixture()
    let io = CWDTransportIO(role: .primary, pid: 520, digest: fixture.digest)
    let transport = fixture.transport(.primary, io: io)
    let firstEvents = CWDHelperEventCollector()
    let secondEvents = CWDHelperEventCollector()

    try await transport.start()
    await io.setHoldConfigurationResponses(true)
    let first = Task {
      try await transport.configureRemoteCWD(
        channel: fixture.channel,
        eventHandler: { await firstEvents.append($0) }
      )
    }
    await io.waitForConfigurationWrite()
    await #expect(throws: SSHRemoteCapabilityTransportError.configurationInProgress) {
      try await transport.configureRemoteCWD(
        channel: fixture.channel,
        eventHandler: { await secondEvents.append($0) }
      )
    }
    #expect(await io.configurationRequestCount() == 1)
    await io.releaseConfigurationResponse()
    _ = try await first.value
    try await io.enqueueEvent(payload: cwdPayload(generation: 1, sequence: 0, path: "/first"))
    await firstEvents.waitForCount(1)
    #expect(await secondEvents.values.isEmpty)
  }

  @Test func replayedEventRequestIDDoesNotClearRemoteCWD() async throws {
    let fixture = CWDTransportFixture()
    let io = CWDTransportIO(role: .primary, pid: 510, digest: fixture.digest)
    let transport = fixture.transport(.primary, io: io)
    let events = CWDHelperEventCollector()
    let failures = CWDTransportFailureCollector()
    let requestID = "cwd-0123456789abcdef0123456789abcdef"

    try await transport.start()
    _ = try await transport.configureRemoteCWD(
      channel: fixture.channel,
      eventHandler: { event in await events.append(event) },
      failureHandler: { await failures.record() }
    )
    let payload =
      #"{"method":"shell.cwd.report","configurationGeneration":1,"reporterInstanceID":"reporter-1","reportSequence":0,"shell":"zsh","path":"/srv/app"}"#
    try await io.enqueueEvent(payload: payload, requestID: requestID)
    await events.waitForCount(1)
    try await io.enqueueEvent(payload: payload, requestID: requestID)
    for _ in 0..<20 { await Task.yield() }
    let response = try await transport.request(
      channel: .control,
      requestID: RemoteCapabilityRequestID("health-after-replay"),
      payload: Data(#"{"method":"control.health"}"#.utf8)
    )

    #expect(await events.values.count == 1)
    #expect(await failures.count == 0)
    #expect(response.messageKind == .response)
  }

  @Test func requestIDReplayWindowAllowsOngoingTrafficAndRejectsRecentReplay() async throws {
    let fixture = CWDTransportFixture()
    let io = CWDTransportIO(role: .primary, pid: 522, digest: fixture.digest)
    let transport = fixture.transport(.primary, io: io)
    let events = CWDHelperEventCollector()
    let failures = CWDTransportFailureCollector()
    let limit = SSHRemoteCapabilityProtocolLimits.maximumTrackedRequestIDs

    try await transport.start()
    _ = try await transport.configureRemoteCWD(
      channel: fixture.channel,
      eventHandler: { await events.append($0) },
      failureHandler: { await failures.record() }
    )
    for index in 0..<limit {
      try await io.enqueueEvent(
        payload: cwdPayload(generation: 1, sequence: UInt64(index), path: "/\(index)"),
        requestID: cwdRequestID(index)
      )
    }
    await events.waitForCount(limit)

    try await io.enqueueEvent(
      payload: cwdPayload(generation: 1, sequence: UInt64(limit), path: "/overflow"),
      requestID: cwdRequestID(limit)
    )
    #expect(await events.reachesCount(limit + 1))
    try await io.enqueueEvent(
      payload: cwdPayload(generation: 1, sequence: UInt64(limit + 1), path: "/replay"),
      requestID: cwdRequestID(limit)
    )
    for _ in 0..<20 { await Task.yield() }
    #expect(await events.values.count == limit + 1)

    try await io.enqueueEvent(
      payload: cwdPayload(generation: 1, sequence: UInt64(limit + 1), path: "/continued"),
      requestID: cwdRequestID(limit + 1)
    )
    #expect(await events.reachesCount(limit + 2))
    #expect(await events.values.last?.report.path == "/continued")
    #expect(await failures.count == 0)
  }

  @Test func duplicateOuterEventKeyDisablesOnlyRemoteCWD() async throws {
    let fixture = CWDTransportFixture()
    let io = CWDTransportIO(role: .primary, pid: 511, digest: fixture.digest)
    let transport = fixture.transport(.primary, io: io)
    let failures = CWDTransportFailureCollector()

    try await transport.start()
    _ = try await transport.configureRemoteCWD(
      channel: fixture.channel,
      eventHandler: { _ in },
      failureHandler: { await failures.record() }
    )
    try await io.enqueueEventWithDuplicateRequestID(
      payload:
        #"{"method":"shell.cwd.report","configurationGeneration":1,"reporterInstanceID":"reporter-1","reportSequence":0,"shell":"zsh","path":"/srv/app"}"#
    )
    await failures.waitForFailure()
    let response = try await transport.request(
      channel: .control,
      requestID: RemoteCapabilityRequestID("health-after-duplicate-key"),
      payload: Data(#"{"method":"control.health"}"#.utf8)
    )

    #expect(response.messageKind == .response)
  }

  @Test func configurationRefusalLeavesRequiredCapabilityReadyAndCWDUnavailable() async throws {
    let fixture = CWDTransportFixture()
    let primaryIO = CWDTransportIO(
      role: .primary, pid: 503, digest: fixture.digest, configureAccepted: false)
    let filesystemIO = CWDTransportIO(role: .filesystem, pid: 504, digest: fixture.digest)
    let transitions = CWDSnapshotCollector()
    let store = SSHRemoteCapabilityStore(
      paneContentID: fixture.paneContentID,
      processGeneration: fixture.processGeneration,
      generation: fixture.generation,
      remoteCWDChannel: fixture.channel,
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
      primary: fixture.transport(.primary, io: primaryIO),
      filesystem: fixture.transport(.filesystem, io: filesystemIO),
      sessionIdentifier: { "cwd-session" },
      remoteCWDHandler: { transition in Task { await transitions.append(transition) } }
    )

    try await store.start()
    await transitions.waitForCount(1)

    #expect(await store.snapshot.state == .ready)
    #expect(await store.remoteCWDSnapshot == nil)
    #expect(await transitions.values.last?.diagnostic == .configurationFailed)
    await store.end()
  }

  @Test func unavailableIngressSkipsConfigurationAndReportsReason() async throws {
    let fixture = CWDTransportFixture()
    let primaryIO = CWDTransportIO(
      role: .primary, pid: 505, digest: fixture.digest, ingressAvailable: false)
    let filesystemIO = CWDTransportIO(role: .filesystem, pid: 506, digest: fixture.digest)
    let transitions = CWDSnapshotCollector()
    let store = SSHRemoteCapabilityStore(
      paneContentID: fixture.paneContentID,
      processGeneration: fixture.processGeneration,
      generation: fixture.generation,
      remoteCWDChannel: fixture.channel,
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
      primary: fixture.transport(.primary, io: primaryIO),
      filesystem: fixture.transport(.filesystem, io: filesystemIO),
      sessionIdentifier: { "cwd-session" },
      remoteCWDHandler: { transition in Task { await transitions.append(transition) } }
    )

    try await store.start()
    await transitions.waitForCount(1)

    #expect(await store.snapshot.state == .ready)
    #expect(await primaryIO.configurationRequestCount() == 0)
    #expect(await transitions.values.last?.diagnostic == .ingressUnavailable)
    await store.end()
  }

  @Test func eventAdmittedBeforeConfigurationResponseProjectsAfterExactResponse() async throws {
    let fixture = CWDTransportFixture()
    let primaryIO = CWDTransportIO(
      role: .primary,
      pid: 512,
      digest: fixture.digest,
      preResponseEventCount: 1
    )
    let filesystemIO = CWDTransportIO(role: .filesystem, pid: 513, digest: fixture.digest)
    let transitions = CWDSnapshotCollector()
    let store = SSHRemoteCapabilityStore(
      paneContentID: fixture.paneContentID,
      processGeneration: fixture.processGeneration,
      generation: fixture.generation,
      remoteCWDChannel: fixture.channel,
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
      primary: fixture.transport(.primary, io: primaryIO),
      filesystem: fixture.transport(.filesystem, io: filesystemIO),
      sessionIdentifier: { "cwd-session" },
      remoteCWDHandler: { transition in Task { await transitions.append(transition) } }
    )

    try await store.start()
    await transitions.waitForCount(1)

    #expect(await store.snapshot.state == .ready)
    #expect(await store.remoteCWDSnapshot?.location.path == "/early-0")
    await store.end()
  }

  @Test func staleBufferedGenerationIsIgnored() async throws {
    let fixture = CWDTransportFixture()
    let io = CWDTransportIO(
      role: .primary,
      pid: 514,
      digest: fixture.digest,
      preResponseEventCount: 1,
      preResponseEventGeneration: 2
    )
    let transport = fixture.transport(.primary, io: io)
    let events = CWDHelperEventCollector()

    try await transport.start()
    let generation = try await transport.configureRemoteCWD(
      channel: fixture.channel,
      eventHandler: { event in await events.append(event) }
    )
    let response = try await transport.request(
      channel: .control,
      requestID: RemoteCapabilityRequestID("health-after-cwd-generation-mismatch"),
      payload: Data(#"{"method":"control.health"}"#.utf8)
    )

    #expect(generation == 1)
    #expect(await events.values.isEmpty)
    #expect(response.messageKind == .response)
  }

  @Test func configurationBufferOverflowFailsOnlyCWD() async throws {
    let fixture = CWDTransportFixture()
    let io = CWDTransportIO(
      role: .primary,
      pid: 515,
      digest: fixture.digest,
      preResponseEventCount: SSHRemoteCapabilityProtocolLimits.maximumQueuedFramesPerChannel + 1
    )
    let transport = fixture.transport(.primary, io: io)

    try await transport.start()
    await #expect(throws: RemoteCapabilityFrameValidationError.malformedFrame) {
      try await transport.configureRemoteCWD(
        channel: fixture.channel,
        eventHandler: { _ in }
      )
    }
    let response = try await transport.request(
      channel: .control,
      requestID: RemoteCapabilityRequestID("health-after-cwd-buffer-overflow"),
      payload: Data(#"{"method":"control.health"}"#.utf8)
    )
    #expect(response.messageKind == .response)
  }

  @Test func configurationFailureDiscardsBufferedEvents() async throws {
    let fixture = CWDTransportFixture()
    let io = CWDTransportIO(
      role: .primary,
      pid: 516,
      digest: fixture.digest,
      configureAccepted: false,
      preResponseEventCount: 1
    )
    let transport = fixture.transport(.primary, io: io)
    let events = CWDHelperEventCollector()

    try await transport.start()
    await #expect(throws: RemoteCapabilityFrameValidationError.malformedFrame) {
      try await transport.configureRemoteCWD(
        channel: fixture.channel,
        eventHandler: { event in await events.append(event) }
      )
    }
    #expect(await events.values.isEmpty)
  }

  @Test func endingDuringConfigurationDiscardsBufferedEvents() async throws {
    let fixture = CWDTransportFixture()
    let io = CWDTransportIO(
      role: .primary,
      pid: 517,
      digest: fixture.digest,
      preResponseEventCount: 1
    )
    let transport = fixture.transport(.primary, io: io)
    let events = CWDHelperEventCollector()

    try await transport.start()
    await io.setHoldConfigurationResponses(true)
    let configuration = Task { () -> Bool in
      do {
        _ = try await transport.configureRemoteCWD(
          channel: fixture.channel,
          eventHandler: { event in await events.append(event) }
        )
        return false
      } catch {
        return true
      }
    }
    await io.waitForConfigurationWrite()
    for _ in 0..<20 { await Task.yield() }
    await transport.end()
    await io.releaseConfigurationResponse()
    for _ in 0..<20 { await Task.yield() }

    #expect(await configuration.value)
    #expect(await events.values.isEmpty)
  }

  @Test func cancelledConfigurationIgnoresStaleResponseAndAllowsFreshAttempt() async throws {
    let fixture = CWDTransportFixture()
    let io = CWDTransportIO(role: .primary, pid: 521, digest: fixture.digest)
    let transport = fixture.transport(.primary, io: io)
    let failures = CWDTransportFailureCollector()
    let freshEvents = CWDHelperEventCollector()

    try await transport.start()
    await io.setHoldConfigurationResponses(true)
    let cancelled = Task {
      try await transport.configureRemoteCWD(
        channel: fixture.channel,
        eventHandler: { _ in },
        failureHandler: { await failures.record() }
      )
    }
    await io.waitForConfigurationWrite()
    cancelled.cancel()
    _ = await cancelled.result
    await failures.waitForFailure()
    await io.releaseConfigurationResponse()
    for _ in 0..<20 { await Task.yield() }
    await io.setHoldConfigurationResponses(false)

    #expect(
      try await transport.configureRemoteCWD(
        channel: fixture.channel,
        eventHandler: { await freshEvents.append($0) }
      ) == 2)
    try await io.enqueueEvent(payload: cwdPayload(generation: 2, sequence: 0, path: "/fresh"))
    await freshEvents.waitForCount(1)
    #expect(await freshEvents.values.first?.report.path == "/fresh")
  }

  @Test func configurationTimeoutDoesNotCloseOtherwiseReadyPrimaryTransport() async throws {
    let fixture = CWDTransportFixture()
    let io = CWDTransportIO(
      role: .primary,
      pid: 507,
      digest: fixture.digest,
      configureResponds: false,
      preResponseEventCount: 1
    )
    let transport = fixture.transport(.primary, io: io)
    let events = CWDHelperEventCollector()
    let failures = CWDTransportFailureCollector()

    try await transport.start()
    await #expect(throws: RemoteCapabilityFrameValidationError.deadline) {
      try await transport.configureRemoteCWD(
        channel: fixture.channel,
        eventHandler: { await events.append($0) },
        failureHandler: { await failures.record() },
        deadline: .milliseconds(1)
      )
    }
    await failures.waitForFailure()
    let response = try await transport.request(
      channel: .control,
      requestID: RemoteCapabilityRequestID("health-after-cwd-timeout"),
      payload: Data(#"{"method":"control.health"}"#.utf8)
    )
    #expect(await events.values.isEmpty)
    #expect(response.messageKind == .response)
  }

  @Test func storeProjectsCurrentBindingAndOnlyCurrentInvalidReportClears() async throws {
    let fixture = CWDTransportFixture()
    let primaryIO = CWDTransportIO(role: .primary, pid: 505, digest: fixture.digest)
    let filesystemIO = CWDTransportIO(role: .filesystem, pid: 506, digest: fixture.digest)
    let transitions = CWDSnapshotCollector()
    let store = SSHRemoteCapabilityStore(
      paneContentID: fixture.paneContentID,
      processGeneration: fixture.processGeneration,
      generation: fixture.generation,
      remoteCWDChannel: fixture.channel,
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "trusted-alias"),
      primary: fixture.transport(.primary, io: primaryIO),
      filesystem: fixture.transport(.filesystem, io: filesystemIO),
      sessionIdentifier: { "cwd-session" },
      remoteCWDHandler: { transition in Task { await transitions.append(transition) } }
    )

    try await store.start()
    try await primaryIO.enqueueEvent(
      payload:
        #"{"method":"shell.cwd.report","configurationGeneration":1,"reporterInstanceID":"reporter-1","reportSequence":0,"shell":"zsh","path":"/srv/app"}"#,
      requestID: "cwd-0123456789abcdef0123456789abcdef"
    )
    await transitions.waitForCount(1)
    let projected = try #require(await transitions.values.first?.snapshot)
    #expect(projected.paneContentID == fixture.paneContentID)
    #expect(projected.processGeneration == fixture.processGeneration)
    #expect(projected.capabilityConnectionGeneration == fixture.generation)
    #expect(projected.remoteCapabilitySessionID == "cwd-session")
    #expect(projected.location.authority == "trusted-alias")
    #expect(projected.location.path == "/srv/app")

    try await primaryIO.enqueueEvent(
      payload:
        #"{"method":"shell.cwd.report","configurationGeneration":2,"reporterInstanceID":"reporter-1","reportSequence":1,"shell":"zsh","invalidCurrent":true}"#,
      requestID: "cwd-1023456789abcdef0123456789abcdef"
    )
    try await primaryIO.enqueueEvent(
      payload:
        #"{"method":"shell.cwd.report","configurationGeneration":1,"reporterInstanceID":"reporter-1","reportSequence":2,"shell":"zsh","path":"/newer"}"#,
      requestID: "cwd-0123456789abcdef0123456789abcdef"
    )
    for _ in 0..<20 { await Task.yield() }
    #expect(await transitions.values.count == 1)
    #expect(await store.remoteCWDSnapshot == projected)

    try await primaryIO.enqueueEvent(
      payload:
        #"{"method":"shell.cwd.report","configurationGeneration":1,"reporterInstanceID":"reporter-1","reportSequence":0,"shell":"zsh","invalidCurrent":true}"#,
      requestID: "cwd-1123456789abcdef0123456789abcdef"
    )
    for _ in 0..<20 { await Task.yield() }
    #expect(await transitions.values.count == 1)

    try await primaryIO.enqueueEvent(
      payload:
        #"{"method":"shell.cwd.report","configurationGeneration":1,"reporterInstanceID":"reporter-1","reportSequence":1,"shell":"zsh","invalidCurrent":true}"#,
      requestID: "cwd-2123456789abcdef0123456789abcdef"
    )
    await transitions.waitForCount(2)
    #expect(await transitions.values[1].snapshot == nil)
    #expect(await store.remoteCWDSnapshot == nil)
    await store.end()
  }
}

private func cwdPayload(generation: UInt64, sequence: UInt64, path: String) -> String {
  #"{"method":"shell.cwd.report","configurationGeneration":\#(generation),"reporterInstanceID":"reporter-1","reportSequence":\#(sequence),"shell":"zsh","path":"\#(path)"}"#
}

private func cwdRequestID(_ index: Int) -> String {
  String(format: "cwd-%032llx", UInt64(index))
}

private struct CWDTransportFixture {
  let paneContentID = PaneContentID("cwd-transport")
  let processGeneration = SSHProcessGeneration()
  let generation = SSHCapabilityConnectionGeneration()
  let channel = SSHRemoteCWDChannel()
  let digest = String(repeating: "a", count: 64)

  func transport(
    _ role: RemoteCapabilityTransport,
    io: CWDTransportIO
  ) -> SSHRemoteCapabilityProtocolTransport {
    SSHRemoteCapabilityProtocolTransport(
      paneContentID: paneContentID,
      generation: generation,
      transport: role,
      platform: .linuxAMD64,
      buildDigest: digest,
      io: io,
      randomBytes: { Data(repeating: 1, count: $0) },
      sessionSecret: { Data(repeating: 2, count: 32) }
    )
  }
}

private actor CWDHelperEventCollector {
  var values: [SSHRemoteCWDHelperEvent] = []

  func append(_ event: SSHRemoteCWDHelperEvent) { values.append(event) }

  func waitForCount(_ count: Int) async {
    while values.count < count { await Task.yield() }
  }

  func reachesCount(_ count: Int) async -> Bool {
    for _ in 0..<1_000 {
      if values.count >= count { return true }
      try? await Task.sleep(for: .milliseconds(2))
    }
    return values.count >= count
  }
}

private actor CWDTransportFailureCollector {
  private(set) var count = 0

  func record() { count += 1 }

  func waitForFailure() async {
    while count == 0 { await Task.yield() }
  }
}

private actor CWDConfigurationBarrier {
  private var blocked = false
  private var released = false

  func block() async {
    blocked = true
    while !released { await Task.yield() }
  }

  func waitUntilBlocked() async {
    while !blocked { await Task.yield() }
  }

  func release() { released = true }
}

private actor CWDSnapshotCollector {
  var values: [SSHRemoteCWDStoreTransition] = []

  func append(_ transition: SSHRemoteCWDStoreTransition) { values.append(transition) }

  func waitForCount(_ count: Int) async {
    while values.count < count { await Task.yield() }
  }
}

private actor CWDTransportIO: SSHRemoteHelperStreamingHandle {
  nonisolated let role: SSHCapabilityProcessRole
  nonisolated let processID: pid_t
  nonisolated let processGroupID: pid_t
  private let digest: String
  private let ingressAvailable: Bool
  private let configureAccepted: Bool
  private let configureResponds: Bool
  private let preResponseEventCount: Int
  private let preResponseEventGeneration: UInt64
  private var chunks: [Data] = []
  private var waiter: CheckedContinuation<Data?, Never>?
  private var cancelled = false
  private var configurationGeneration: UInt64 = 0
  private var configurationWrites = 0
  private var holdConfigurationResponses = false
  private var heldConfigurationResponses: [Data] = []
  private(set) var frames: [RemoteCapabilityFrame] = []

  init(
    role: SSHCapabilityProcessRole,
    pid: pid_t,
    digest: String,
    ingressAvailable: Bool = true,
    configureAccepted: Bool = true,
    configureResponds: Bool = true,
    preResponseEventCount: Int = 0,
    preResponseEventGeneration: UInt64 = 1
  ) {
    self.role = role
    processID = pid
    processGroupID = pid
    self.digest = digest
    self.ingressAvailable = ingressAvailable
    self.configureAccepted = configureAccepted
    self.configureResponds = configureResponds
    self.preResponseEventCount = preResponseEventCount
    self.preResponseEventGeneration = preResponseEventGeneration
  }

  func write(_ data: Data) async throws {
    let line = Data(data.dropLast())
    if let hello = try? JSONDecoder().decode(RemoteCapabilityClientHello.self, from: line) {
      enqueue(try serverHello(for: hello))
      return
    }
    guard let frame = try? JSONDecoder().decode(RemoteCapabilityFrame.self, from: line) else {
      return
    }
    frames.append(frame)
    guard frame.messageKind == .request else { return }
    let method =
      (try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any])?[
        "method"] as? String
    let responsePayload: Data
    let responseKind: RemoteCapabilityMessageKind
    if method == "control.configure_remote_cwd" {
      configurationWrites += 1
      for index in 0..<preResponseEventCount {
        let payload =
          #"{"method":"shell.cwd.report","configurationGeneration":\#(preResponseEventGeneration),"#
          + #""reporterInstanceID":"reporter-1","reportSequence":\#(index),"#
          + #""shell":"zsh","path":"/early-\#(index)"}"#
        try enqueueEvent(
          payload: payload,
          requestID: Self.cwdRequestID(index)
        )
      }
    }
    switch method {
    case "control.health":
      responsePayload = Data(
        #"{"status":"ok","ingressAvailable":\#(ingressAvailable)}"#.utf8)
      responseKind = .response
    case "control.configure_remote_cwd" where configureAccepted:
      guard configureResponds else { return }
      configurationGeneration += 1
      responsePayload = Data(
        #"{"status":"configured","configurationGeneration":\#(configurationGeneration)}"#.utf8)
      responseKind = .response
    case "control.shutdown":
      responsePayload = Data(#"{"status":"shutting_down"}"#.utf8)
      responseKind = .response
    default:
      responsePayload = Data(#"{"code":"unsupported_method"}"#.utf8)
      responseKind = .error
    }
    let encodedResponse =
      try JSONEncoder().encode(
        RemoteCapabilityFrame(
          protocolVersion: 1,
          channel: frame.channel,
          requestID: frame.requestID,
          sequence: 1,
          messageKind: responseKind,
          payload: responsePayload
        )) + Data([0x0A])
    if method == "control.configure_remote_cwd", holdConfigurationResponses {
      heldConfigurationResponses.append(encodedResponse)
    } else {
      enqueue(encodedResponse)
    }
  }

  func enqueueEvent(
    payload: String,
    requestID: String = "cwd-0123456789abcdef0123456789abcdef"
  ) throws {
    enqueue(
      try JSONEncoder().encode(
        RemoteCapabilityFrame(
          protocolVersion: 1,
          channel: .remoteTool,
          requestID: RemoteCapabilityRequestID(requestID),
          sequence: 0,
          messageKind: .event,
          payload: Data(payload.utf8)
        )) + Data([0x0A])
    )
  }

  func enqueueEventWithDuplicateRequestID(payload: String) throws {
    let requestID = "cwd-0123456789abcdef0123456789abcdef"
    let frame = RemoteCapabilityFrame(
      protocolVersion: 1,
      channel: .remoteTool,
      requestID: try RemoteCapabilityRequestID(requestID),
      sequence: 0,
      messageKind: .event,
      payload: Data(payload.utf8)
    )
    var line = String(decoding: try JSONEncoder().encode(frame), as: UTF8.self)
    line = line.replacingOccurrences(
      of: #""requestID":"\#(requestID)""#,
      with: #""requestID":"\#(requestID)","requestID":"\#(requestID)""#
    )
    enqueue(Data((line + "\n").utf8))
  }

  func waitForConfigurationWrite() async {
    while configurationWrites == 0 { await Task.yield() }
  }

  func waitForConfigurationWriteCount(_ count: Int) async {
    while configurationWrites < count { await Task.yield() }
  }

  func setHoldConfigurationResponses(_ hold: Bool) {
    holdConfigurationResponses = hold
  }

  func releaseConfigurationResponse() {
    guard !heldConfigurationResponses.isEmpty else { return }
    enqueue(heldConfigurationResponses.removeFirst())
  }

  func configurationRequestCount() -> Int { configurationWrites }

  func read(maxBytes _: Int) async throws -> Data? {
    if !chunks.isEmpty { return chunks.removeFirst() }
    return await withCheckedContinuation { waiter = $0 }
  }

  func acceptHandshake() -> Bool { true }
  func closeStdin() async {}
  func waitUntilExit(before _: ContinuousClock.Instant) async -> Bool { true }
  nonisolated func cancel() { Task { await self.finish() } }

  func wait() async -> SSHCapabilityProcessResult {
    while !cancelled { await Task.yield() }
    return SSHCapabilityProcessResult(
      identity: SSHCapabilityProcessIdentity(
        paneContentID: "cwd-transport", generation: SSHCapabilityConnectionGeneration(), role: role),
      stdout: Data(),
      stderr: Data(),
      exitCode: 0,
      timedOut: false,
      cancelled: true,
      stdoutTruncated: false,
      stderrTruncated: false,
      processID: processID,
      processGroupID: processGroupID,
      wasReaped: true,
      processGroupTerminated: true
    )
  }

  private func serverHello(for client: RemoteCapabilityClientHello) throws -> Data {
    let capabilities: [SSHRemoteHelperCapability] =
      role == .primary ? [.control, .remoteToolIngress] : [.filesystemTransport]
    var hello = RemoteCapabilityServerHello(
      helperName: "ibudo-remote",
      helperVersion: "0.3.0",
      negotiatedProtocolVersion: 1,
      platform: .linuxAMD64,
      buildDigest: digest,
      supportedCapabilities: capabilities,
      challengeResponse: Data(repeating: 0, count: 32)
    )
    hello = RemoteCapabilityServerHello(
      helperName: hello.helperName,
      helperVersion: hello.helperVersion,
      negotiatedProtocolVersion: hello.negotiatedProtocolVersion,
      platform: hello.platform,
      buildDigest: hello.buildDigest,
      supportedCapabilities: hello.supportedCapabilities,
      challengeResponse: Data(
        HMAC<SHA256>.authenticationCode(
          for: hello.canonicalTranscript(clientHello: client),
          using: SymmetricKey(data: client.sessionSecret)
        ))
    )
    return try JSONEncoder().encode(hello) + Data([0x0A])
  }

  private func enqueue(_ data: Data) {
    if let waiter {
      self.waiter = nil
      waiter.resume(returning: data)
    } else {
      chunks.append(data)
    }
  }

  private func finish() {
    cancelled = true
    waiter?.resume(returning: nil)
    waiter = nil
  }

  private static func cwdRequestID(_ index: Int) -> String {
    let suffix = String(index, radix: 16)
    return "cwd-" + String(repeating: "0", count: 32 - suffix.count) + suffix
  }
}
