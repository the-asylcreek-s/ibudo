import AppKit
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
@Suite("SSHRemoteCWDProcessBindingSwiftPMTests")
struct SSHRemoteCWDProcessBindingSwiftPMTests {
  @Test func launchRequestDescriptionsAndReflectionExcludeChildChannel() throws {
    let sentinel = "SSH_REMOTE_CWD_UNIQUE_PRIVATE_SENTINEL"
    let request = SSHTerminalLaunchRequest(
      workspaceTabID: "workspace",
      paneContentID: "ssh-cwd-private-description",
      paneIndex: 0,
      launchIdentity: .manual(SSHHostIntent(rawHost: "example.com")),
      argv: try SSHArgvBuilder().buildInvocation(
        for: SSHHostIntent(rawHost: "example.com")
      ),
      environment: ["VISIBLE": "public"],
      childEnvironment: [
        "VISIBLE": "public",
        SSHRemoteCWDChannel.environmentName: sentinel,
      ],
      generation: SSHProcessGeneration()
    )

    let publicFacts = [
      String(describing: request),
      String(reflecting: request),
      String(describing: Mirror(reflecting: request)),
      String(describing: request.environment),
    ].joined(separator: "|")

    #expect(!publicFacts.contains(sentinel))
    #expect(!publicFacts.contains(SSHRemoteCWDChannel.environmentName))
    #expect(request.childEnvironment[SSHRemoteCWDChannel.environmentName] == sentinel)
  }

  @Test(arguments: [SSHLaunchKind.manual])
  func acceptedLaunchAddsOneFreshChannelOnlyToChildEnvironment(_ kind: SSHLaunchKind) throws {
    let adapter = CWDRecordingTerminalAdapter()
    let runtime = CWDRecordingCapabilityRuntime()
    let registry = TerminalRuntimeRegistry(adapter: adapter, sshRemoteCapabilityRuntime: runtime)
    let first = try request(kind: kind, paneContentID: "ssh-cwd-first")
    let second = try request(kind: kind, paneContentID: "ssh-cwd-second")

    _ = registry.prepareSSHTerminal(first)
    _ = registry.prepareSSHTerminal(second)

    let firstLaunch = try #require(adapter.requests.first)
    let secondLaunch = try #require(adapter.requests.last)
    let firstValue = try #require(
      firstLaunch.childEnvironment[SSHRemoteCWDChannel.environmentName]
    )
    let secondValue = try #require(
      secondLaunch.childEnvironment[SSHRemoteCWDChannel.environmentName]
    )
    _ = try SSHRemoteCWDChannel(environmentValue: firstValue)
    _ = try SSHRemoteCWDChannel(environmentValue: secondValue)

    #expect(firstValue != secondValue)
    #expect(firstLaunch.environment == ["CALLER": "preserved"])
    #expect(firstLaunch.childEnvironment["CALLER"] == "preserved")
    #expect(firstValue != "stale-caller-channel")
    #expect(
      firstLaunch.argv.arguments.filter {
        $0 == "SendEnv=\(SSHRemoteCWDChannel.environmentName)"
      }.count == 1
    )
    #expect(!firstLaunch.argv.arguments.contains(where: { $0.contains(firstValue) }))
    #expect(runtime.starts.first?.processGeneration == firstLaunch.generation)
    #expect(runtime.starts.first?.channel.environmentValue == firstValue)
    #expect(runtime.starts.first?.environment == ["CALLER": "preserved"])
  }

  @Test func profileLaunchUsesOnlyLocatorAndKeepsChannelOutOfChildEnvironment() throws {
    let adapter = CWDRecordingTerminalAdapter()
    let runtime = CWDRecordingCapabilityRuntime()
    let registry = TerminalRuntimeRegistry(adapter: adapter, sshRemoteCapabilityRuntime: runtime)
    _ = registry.prepareSSHTerminal(try request(kind: .profile, paneContentID: "managed"))
    let launch = try #require(adapter.requests.first)
    let channel = try #require(runtime.starts.first?.channel)
    #expect(launch.childEnvironment[SSHRemoteCWDChannel.environmentName] == nil)
    #expect(!launch.argv.arguments.contains("SendEnv=\(SSHRemoteCWDChannel.environmentName)"))
    #expect(launch.argv.executable == "/bin/sh")
    #expect(launch.ownedConnection === registry.sshRemoteCWDBindings["managed"]?.ownedConnection)
    #expect(launch.argv.arguments.last?.contains("'-tt'") == true)
    #expect(launch.argv.arguments.last?.contains(channel.locator) == true)
    #expect(!launch.argv.arguments.joined().contains(channel.environmentValue))
    #expect(launch.childEnvironment["CALLER"] == "preserved")
  }

  @Test func profileCapabilityRetryRetainsSocketAndReconnectRotatesIt() throws {
    let adapter = CWDRecordingTerminalAdapter()
    let runtime = CWDRecordingCapabilityRuntime()
    let registry = TerminalRuntimeRegistry(adapter: adapter, sshRemoteCapabilityRuntime: runtime)
    let request = try request(kind: .profile, paneContentID: "owned-reconnect")
    _ = registry.prepareSSHTerminal(request)
    let first = try #require(adapter.requests.first?.ownedConnection)
    #expect(registry.replaceSSHRemoteCapability(for: request.paneContentID))
    #expect(registry.sshRemoteCWDBindings[request.paneContentID]?.ownedConnection === first)
    registry.destroy(request.paneContentID)
    _ = registry.prepareSSHTerminal(request)
    let next = try #require(adapter.requests.last?.ownedConnection)
    #expect(first.socketPath != next.socketPath)
    registry.destroy(request.paneContentID)
  }

  @Test func duplicatePrepareRetainsProcessGenerationAndChannel() throws {
    let adapter = CWDRecordingTerminalAdapter()
    let runtime = CWDRecordingCapabilityRuntime()
    let registry = TerminalRuntimeRegistry(adapter: adapter, sshRemoteCapabilityRuntime: runtime)
    let launch = try request(kind: .manual, paneContentID: "ssh-cwd-duplicate")

    _ = registry.prepareSSHTerminal(launch)
    _ = registry.prepareSSHTerminal(launch)

    #expect(adapter.requests.count == 1)
    #expect(runtime.starts.count == 1)
    #expect(
      runtime.starts[0].channel.environmentValue
        == adapter.requests[0].childEnvironment[SSHRemoteCWDChannel.environmentName]
    )
  }

  @Test func capabilityReplacementKeepsProcessBindingAndRejectsOldCallbacks() throws {
    let adapter = CWDRecordingTerminalAdapter()
    let runtime = CWDRecordingCapabilityRuntime()
    let registry = TerminalRuntimeRegistry(adapter: adapter, sshRemoteCapabilityRuntime: runtime)
    let launch = try request(kind: .manual, paneContentID: "ssh-cwd-capability-replacement")

    _ = registry.prepareSSHTerminal(launch)
    let oldStart = try #require(runtime.starts.first)
    #expect(registry.replaceSSHRemoteCapability(for: launch.paneContentID))
    let replacement = try #require(runtime.starts.last)

    #expect(replacement.processGeneration == oldStart.processGeneration)
    #expect(replacement.channel.environmentValue == oldStart.channel.environmentValue)
    #expect(replacement.generation != oldStart.generation)
    #expect(
      runtime.events == [
        .started(oldStart.generation), .ended(oldStart.generation),
        .started(replacement.generation),
      ])

    oldStart.handler(readySnapshot(for: oldStart))
    #expect(
      registry.sshRemoteCapabilitySnapshot(for: launch.paneContentID)?.generation
        == replacement.generation
    )
    #expect(
      registry.sshRemoteCapabilitySnapshot(for: launch.paneContentID)?.state == .notStarted
    )
  }

  @Test func processReplacementRotatesAllGenerationsAndChannel() throws {
    let adapter = CWDRecordingTerminalAdapter()
    let runtime = CWDRecordingCapabilityRuntime()
    let registry = TerminalRuntimeRegistry(adapter: adapter, sshRemoteCapabilityRuntime: runtime)
    let launch = try request(kind: .manual, paneContentID: "ssh-cwd-process-replacement")

    _ = registry.prepareSSHTerminal(launch)
    let oldStart = try #require(runtime.starts.first)
    registry.destroy(launch.paneContentID)
    _ = registry.prepareSSHTerminal(launch)
    let replacement = try #require(runtime.starts.last)

    #expect(replacement.processGeneration != oldStart.processGeneration)
    #expect(replacement.generation != oldStart.generation)
    #expect(replacement.channel.environmentValue != oldStart.channel.environmentValue)
    oldStart.handler(readySnapshot(for: oldStart))
    #expect(
      registry.sshRemoteCapabilitySnapshot(for: launch.paneContentID)?.generation
        == replacement.generation
    )
  }

  @Test func capabilityFailureLeavesInteractiveLaunchAndProcessAuthorityUnchanged() throws {
    let adapter = CWDRecordingTerminalAdapter()
    let runtime = CWDRecordingCapabilityRuntime()
    let registry = TerminalRuntimeRegistry(adapter: adapter, sshRemoteCapabilityRuntime: runtime)
    let launch = try request(kind: .manual, paneContentID: "ssh-cwd-capability-failure")

    _ = registry.prepareSSHTerminal(launch)
    let failedStart = try #require(runtime.starts.first)
    failedStart.handler(unavailableSnapshot(for: failedStart))
    #expect(registry.replaceSSHRemoteCapability(for: launch.paneContentID))
    let replacement = try #require(runtime.starts.last)

    #expect(adapter.requests.count == 1)
    #expect(replacement.processGeneration == failedStart.processGeneration)
    #expect(replacement.channel.environmentValue == failedStart.channel.environmentValue)
  }

  @Test func registryProjectsOnlyCurrentFullCWDBindingAndClearsBeforeReplacement() async throws {
    let adapter = CWDRecordingTerminalAdapter()
    let runtime = CWDRecordingCapabilityRuntime()
    let registry = TerminalRuntimeRegistry(adapter: adapter, sshRemoteCapabilityRuntime: runtime)
    let launch = try request(kind: .manual, paneContentID: "ssh-cwd-registry-projection")
    var transitions: [SSHRemoteCWDSnapshot?] = []
    registry.bindSSHRemoteCWDTransitionHandler { _, snapshot in transitions.append(snapshot) }

    _ = registry.prepareSSHTerminal(launch)
    let first = try #require(runtime.starts.first)
    first.handler(capabilityReadySnapshot(for: first, sessionID: "session-first"))
    let current = try cwdSnapshot(for: first, sessionID: "session-first", path: "/current")
    first.remoteCWDHandler(transition(for: first, revision: 1, snapshot: current))
    for _ in 0..<20 {
      if registry.sshRemoteCWDSnapshot(for: launch.paneContentID) == current { break }
      await Task.yield()
    }

    #expect(registry.sshRemoteCWDSnapshot(for: launch.paneContentID) == current)
    #expect(registry.replaceSSHRemoteCapability(for: launch.paneContentID))
    #expect(registry.sshRemoteCWDSnapshot(for: launch.paneContentID) == nil)
    #expect(transitions.last! == nil)

    first.remoteCWDHandler(transition(for: first, revision: 2, snapshot: current))
    for _ in 0..<20 { await Task.yield() }
    #expect(registry.sshRemoteCWDSnapshot(for: launch.paneContentID) == nil)
  }

  @Test func registryProjectsCWDThatArrivesBeforeReadySnapshot() async throws {
    let adapter = CWDRecordingTerminalAdapter()
    let runtime = CWDRecordingCapabilityRuntime()
    let registry = TerminalRuntimeRegistry(adapter: adapter, sshRemoteCapabilityRuntime: runtime)
    let launch = try request(kind: .manual, paneContentID: "ssh-cwd-before-ready")

    _ = registry.prepareSSHTerminal(launch)
    let start = try #require(runtime.starts.first)
    let current = try cwdSnapshot(for: start, sessionID: "session-first", path: "/current")
    start.remoteCWDHandler(transition(for: start, revision: 1, snapshot: current))
    for _ in 0..<20 { await Task.yield() }
    #expect(registry.sshRemoteCWDSnapshot(for: launch.paneContentID) == nil)

    start.handler(capabilityReadySnapshot(for: start, sessionID: "session-first"))
    for _ in 0..<20 {
      if registry.sshRemoteCWDSnapshot(for: launch.paneContentID) == current { break }
      await Task.yield()
    }
    #expect(registry.sshRemoteCWDSnapshot(for: launch.paneContentID) == current)
  }

  @Test func registryRejectsReversedAndWrongBindingCWDTransitions() async throws {
    let adapter = CWDRecordingTerminalAdapter()
    let runtime = CWDRecordingCapabilityRuntime()
    let registry = TerminalRuntimeRegistry(adapter: adapter, sshRemoteCapabilityRuntime: runtime)
    let launch = try request(kind: .manual, paneContentID: "ssh-cwd-reversed")

    _ = registry.prepareSSHTerminal(launch)
    let start = try #require(runtime.starts.first)
    start.handler(capabilityReadySnapshot(for: start, sessionID: "session-first"))
    let old = try cwdSnapshot(for: start, sessionID: "session-first", path: "/old")
    let newest = try cwdSnapshot(for: start, sessionID: "session-first", path: "/newest")
    start.remoteCWDHandler(transition(for: start, revision: 2, snapshot: newest))
    start.remoteCWDHandler(transition(for: start, revision: 1, snapshot: old))
    for _ in 0..<20 { await Task.yield() }
    #expect(registry.sshRemoteCWDSnapshot(for: launch.paneContentID) == newest)

    start.remoteCWDHandler(
      SSHRemoteCWDStoreTransition(
        revision: 3,
        paneContentID: start.paneContentID,
        processGeneration: SSHProcessGeneration(),
        capabilityGeneration: start.generation,
        remoteCapabilitySessionID: "session-first",
        channel: start.channel,
        launchIdentity: start.launchIdentity,
        snapshot: old,
        diagnostic: .accepted
      ))
    for _ in 0..<20 { await Task.yield() }
    #expect(registry.sshRemoteCWDSnapshot(for: launch.paneContentID) == newest)

    start.remoteCWDHandler(transition(for: start, revision: 4, snapshot: nil))
    start.remoteCWDHandler(transition(for: start, revision: 3, snapshot: old))
    for _ in 0..<20 { await Task.yield() }
    #expect(registry.sshRemoteCWDSnapshot(for: launch.paneContentID) == nil)
  }

  @Test func registryPublishesCWDClearBeforeCapabilityDegradation() async throws {
    let adapter = CWDRecordingTerminalAdapter()
    let runtime = CWDRecordingCapabilityRuntime()
    let registry = TerminalRuntimeRegistry(adapter: adapter, sshRemoteCapabilityRuntime: runtime)
    let launch = try request(kind: .manual, paneContentID: "ssh-cwd-degraded-order")
    var outwardEvents: [String] = []
    registry.bindSSHRemoteCWDTransitionHandler { _, snapshot in
      outwardEvents.append(snapshot == nil ? "cwd-clear" : "cwd-current")
    }
    registry.bindSSHRemoteCapabilityTransitionHandler { _, snapshot in
      outwardEvents.append("capability-\(snapshot.state.rawValue)")
    }

    _ = registry.prepareSSHTerminal(launch)
    let start = try #require(runtime.starts.first)
    let ready = capabilityReadySnapshot(for: start, sessionID: "session-first")
    start.handler(ready)
    let current = try cwdSnapshot(for: start, sessionID: "session-first", path: "/current")
    start.remoteCWDHandler(transition(for: start, revision: 1, snapshot: current))
    for _ in 0..<20 { await Task.yield() }
    outwardEvents.removeAll()

    let degraded = try #require(
      SSHRemoteCapabilityReducer.reduce(
        ready,
        event: .requiredTransportFailed(
          paneContentID: start.paneContentID,
          generation: start.generation,
          diagnostic: .malformedFrame
        )
      ))
    start.handler(degraded)
    for _ in 0..<20 { await Task.yield() }

    #expect(outwardEvents == ["cwd-clear", "capability-degraded"])
  }

  @Test(arguments: SSHBindingEndPath.allCases, SSHLaunchKind.allCases)
  func processEndPathsRemoveBindingBeforeCapabilityReplacement(
    _ path: SSHBindingEndPath, _ kind: SSHLaunchKind
  ) async throws {
    let adapter = CWDRecordingTerminalAdapter()
    let runtime = CWDRecordingCapabilityRuntime()
    let registry = TerminalRuntimeRegistry(adapter: adapter, sshRemoteCapabilityRuntime: runtime)
    let launch = try request(
      kind: kind, paneContentID: PaneContentID("ssh-cwd-end-\(path.rawValue)"))

    if path == .launchFailure {
      adapter.prepareResult = .failed(
        .init(code: .terminalRuntimeUnavailable, paneContentID: launch.paneContentID)
      )
    }
    _ = registry.prepareSSHTerminal(launch)
    let generation = try #require(adapter.requests.first?.generation)
    if path != .launchFailure {
      adapter.reportProcessEvidence(
        launch.paneContentID, generation: generation, evidence: .execSucceeded)
    }

    switch path {
    case .launchFailure:
      break
    case .processEvidenceExit:
      adapter.reportProcessEvidence(
        launch.paneContentID,
        generation: generation,
        evidence: .exited(status: .exited(code: 0), runtimeDurationNanos: 1)
      )
    case .explicitExit:
      registry.processExited(launch.paneContentID, status: .exited(code: 0))
    case .surfaceFailure:
      adapter.reportSurface(
        launch.paneContentID,
        state: .failed,
        failureCode: .terminalSurfaceCreationFailed
      )
    case .destroy:
      registry.destroy(launch.paneContentID)
    case .cancel:
      adapter.closePreflightResult = .closed(launch.paneContentID)
      _ = registry.preflightUserClose(launch.paneContentID, reason: .userRequested)
      #expect(registry.commitUserClose(launch.paneContentID))
    }

    #expect(!registry.replaceSSHRemoteCapability(for: launch.paneContentID))
    if let connection = adapter.requests.first?.ownedConnection {
      let deadline = ContinuousClock.now.advanced(by: .seconds(2))
      while FileManager.default.fileExists(atPath: connection.directoryURL.path)
        && ContinuousClock.now < deadline
      {
        try await Task.sleep(for: .milliseconds(20))
      }
      #expect(!FileManager.default.fileExists(atPath: connection.directoryURL.path))
    }
  }

  @Test func failedPrepareClearsBindingEvenAfterSynchronousExecEvidence() throws {
    let adapter = CWDRecordingTerminalAdapter()
    let runtime = CWDRecordingCapabilityRuntime()
    let registry = TerminalRuntimeRegistry(adapter: adapter, sshRemoteCapabilityRuntime: runtime)
    let launch = try request(kind: .manual, paneContentID: "ssh-cwd-failed-after-exec")
    adapter.evidenceDuringPrepare = .execSucceeded
    adapter.prepareResult = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: launch.paneContentID)
    )

    _ = registry.prepareSSHTerminal(launch)

    #expect(!registry.replaceSSHRemoteCapability(for: launch.paneContentID))
  }

  private func request(
    kind: SSHLaunchKind,
    paneContentID: PaneContentID
  ) throws -> SSHTerminalPreparationRequest {
    let identity: SSHPaneLaunchIdentity
    switch kind {
    case .manual:
      identity = .manual(SSHHostIntent(rawHost: "example.com"))
    case .profile:
      identity = try SSHPaneLaunchIdentity(
        profile: SSHProfile(
          profileRevision: 1,
          displayName: "Example",
          address: "example.com",
          authenticationMode: .interactive,
          createdAt: Date(timeIntervalSince1970: 1),
          updatedAt: Date(timeIntervalSince1970: 1)
        )
      )
    }
    return SSHTerminalPreparationRequest(
      workspaceTabID: "workspace",
      paneContentID: paneContentID,
      paneIndex: 0,
      launchIdentity: identity,
      argv: try SSHArgvBuilder().buildInvocation(for: identity),
      environment: [
        "CALLER": "preserved",
        SSHRemoteCWDChannel.environmentName: "stale-caller-channel",
      ]
    )
  }

  private func readySnapshot(
    for start: CWDRecordingCapabilityRuntime.Start
  ) -> SSHRemoteCapabilitySnapshot {
    var snapshot = SSHRemoteCapabilitySnapshot(
      paneContentID: start.paneContentID,
      generation: start.generation
    )
    snapshot = SSHRemoteCapabilityReducer.reduce(
      snapshot,
      event: .evaluationStarted(
        paneContentID: start.paneContentID,
        generation: start.generation
      )
    )!
    return snapshot
  }

  private func unavailableSnapshot(
    for start: CWDRecordingCapabilityRuntime.Start
  ) -> SSHRemoteCapabilitySnapshot {
    let evaluating = readySnapshot(for: start)
    return SSHRemoteCapabilityReducer.reduce(
      evaluating,
      event: .failedBeforeReady(
        paneContentID: start.paneContentID,
        generation: start.generation,
        diagnostic: .preHandshakeUnavailable
      )
    )!
  }

  private func capabilityReadySnapshot(
    for start: CWDRecordingCapabilityRuntime.Start,
    sessionID: String
  ) -> SSHRemoteCapabilitySnapshot {
    var snapshot = SSHRemoteCapabilitySnapshot(
      paneContentID: start.paneContentID, generation: start.generation)
    for event in [
      SSHRemoteCapabilityEvent.evaluationStarted(
        paneContentID: start.paneContentID, generation: start.generation),
      .probeStarted(paneContentID: start.paneContentID, generation: start.generation),
      .bootstrapStarted(paneContentID: start.paneContentID, generation: start.generation),
      .helperStartBegan(paneContentID: start.paneContentID, generation: start.generation),
    ] {
      snapshot = SSHRemoteCapabilityReducer.reduce(snapshot, event: event)!
    }
    return SSHRemoteCapabilityReducer.reduce(
      snapshot,
      event: .becameReady(
        paneContentID: start.paneContentID,
        generation: start.generation,
        sessionID: sessionID,
        summary: try! SSHRemoteCapabilitySessionSummary(
          protocolCategory: .version1,
          helperVersionCategory: .bundledCompatible,
          capabilities: [.control, .filesystemTransport, .remoteToolIngress]
        )
      ))!
  }

  private func cwdSnapshot(
    for start: CWDRecordingCapabilityRuntime.Start,
    sessionID: String,
    path: String
  ) throws -> SSHRemoteCWDSnapshot {
    let reduction = SSHRemoteCWDReducer.reduce(
      nil,
      event: SSHRemoteCWDReducerEvent(
        authentication: .authenticated,
        report: SSHRemoteCWDReportInput(
          reporterInstanceID: try SSHRemoteCWDReporterInstanceID("reporter"),
          reportSequence: 0,
          shell: .zsh,
          path: path
        ),
        paneContentID: start.paneContentID,
        processGeneration: start.processGeneration,
        capabilityConnectionGeneration: start.generation,
        remoteCapabilitySessionID: sessionID,
        launchIdentity: start.launchIdentity
      )
    )
    return try #require(reduction.state?.snapshot)
  }

  private func transition(
    for start: CWDRecordingCapabilityRuntime.Start,
    revision: UInt64,
    snapshot: SSHRemoteCWDSnapshot?
  ) -> SSHRemoteCWDStoreTransition {
    SSHRemoteCWDStoreTransition(
      revision: revision,
      paneContentID: start.paneContentID,
      processGeneration: start.processGeneration,
      capabilityGeneration: start.generation,
      remoteCapabilitySessionID: "session-first",
      channel: start.channel,
      launchIdentity: start.launchIdentity,
      snapshot: snapshot,
      diagnostic: snapshot == nil ? .cleared : .accepted
    )
  }
}

enum SSHLaunchKind: CaseIterable, CustomTestStringConvertible {
  case manual
  case profile

  var testDescription: String { String(describing: self) }
}

enum SSHBindingEndPath: String, CaseIterable, CustomTestStringConvertible {
  case launchFailure
  case processEvidenceExit
  case explicitExit
  case surfaceFailure
  case destroy
  case cancel

  var testDescription: String { rawValue }
}

final class CWDRecordingCapabilityRuntime: SSHRemoteCapabilityBindingRuntimeManaging,
  @unchecked Sendable
{
  struct Start: @unchecked Sendable {
    let paneContentID: PaneContentID
    let processGeneration: SSHProcessGeneration
    let generation: SSHCapabilityConnectionGeneration
    let channel: SSHRemoteCWDChannel
    let environment: [String: String]
    let launchIdentity: SSHPaneLaunchIdentity
    let handler: @Sendable (SSHRemoteCapabilitySnapshot) -> Void
    let remoteCWDHandler: @Sendable (SSHRemoteCWDStoreTransition) -> Void
  }

  enum Event: Equatable {
    case started(SSHCapabilityConnectionGeneration)
    case ended(SSHCapabilityConnectionGeneration)
  }

  private(set) var starts: [Start] = []
  private(set) var events: [Event] = []

  func start(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    launchIdentity: SSHPaneLaunchIdentity,
    environment: [String: String],
    snapshotHandler: @escaping @Sendable (SSHRemoteCapabilitySnapshot) -> Void,
    diagnosticHandler: @escaping @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void
  ) {
    start(
      paneContentID: paneContentID,
      processGeneration: SSHProcessGeneration(),
      generation: generation,
      remoteCWDChannel: SSHRemoteCWDChannel(),
      launchIdentity: launchIdentity,
      environment: environment,
      snapshotHandler: snapshotHandler,
      remoteCWDHandler: { _ in },
      diagnosticHandler: diagnosticHandler
    )
  }

  func start(
    paneContentID: PaneContentID,
    processGeneration: SSHProcessGeneration,
    generation: SSHCapabilityConnectionGeneration,
    remoteCWDChannel: SSHRemoteCWDChannel,
    ownedConnection: SSHOwnedConnection? = nil,
    launchIdentity: SSHPaneLaunchIdentity,
    environment: [String: String],
    snapshotHandler: @escaping @Sendable (SSHRemoteCapabilitySnapshot) -> Void,
    remoteCWDHandler: @escaping @Sendable (SSHRemoteCWDStoreTransition) -> Void,
    diagnosticHandler _: @escaping @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void
  ) {
    starts.append(
      Start(
        paneContentID: paneContentID,
        processGeneration: processGeneration,
        generation: generation,
        channel: remoteCWDChannel,
        environment: environment,
        launchIdentity: launchIdentity,
        handler: snapshotHandler,
        remoteCWDHandler: remoteCWDHandler
      )
    )
    events.append(.started(generation))
  }

  func end(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) -> SSHRemoteCapabilitySnapshot {
    events.append(.ended(generation))
    let snapshot = SSHRemoteCapabilitySnapshot(paneContentID: paneContentID, generation: generation)
    return SSHRemoteCapabilityReducer.reduce(
      snapshot,
      event: .owningEnded(paneContentID: paneContentID, generation: generation)
    )!
  }
}

@MainActor
final class CWDRecordingTerminalAdapter: TerminalRuntimeAdapter, SSHTerminalRuntimeAdapter,
  SSHProcessEvidenceReportingAdapter, TerminalLifecycleReportingAdapter,
  TerminalClosePreflightingAdapter, TerminalChildTerminatingAdapter
{
  var sshProcessEvidenceHandler: SSHProcessEvidenceHandler?
  var lifecycleHandler:
    (@MainActor (PaneContentID, TerminalRuntimeState, TerminalRuntimeFailureCode?) -> Void)?
  var prepareResult: TerminalAdapterPrepareResult?
  var evidenceDuringPrepare: SSHProcessEvidence?
  var closePreflightResult: TerminalClosePolicyResult?
  private(set) var requests: [SSHTerminalLaunchRequest] = []

  func prepare(_: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .failed(.init(code: .terminalRuntimeUnavailable, paneContentID: "local"))
  }

  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    requests.append(request)
    if let evidenceDuringPrepare {
      sshProcessEvidenceHandler?(request.paneContentID, request.generation, evidenceDuringPrepare)
    }
    return prepareResult ?? .prepared(request.paneContentID, state: .pendingSurface)
  }

  func reportProcessEvidence(
    _ paneContentID: PaneContentID,
    generation: SSHProcessGeneration,
    evidence: SSHProcessEvidence
  ) {
    sshProcessEvidenceHandler?(paneContentID, generation, evidence)
  }

  func reportSurface(
    _ paneContentID: PaneContentID,
    state: TerminalRuntimeState,
    failureCode: TerminalRuntimeFailureCode?
  ) {
    lifecycleHandler?(paneContentID, state, failureCode)
  }

  func preflightClose(
    _ paneContentID: PaneContentID,
    reason _: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    closePreflightResult ?? .closed(paneContentID)
  }

  func terminateChild(_: PaneContentID) {}
  func hostView(for _: PaneContentID) -> NSView { NSView() }
  func focus(_: PaneContentID) {}
  func blur(_: PaneContentID) {}
  func resize(_: PaneContentID, to _: CGSize, scale _: CGFloat) {}
  func close(_ paneContentID: PaneContentID, reason _: TerminalCloseReason)
    -> TerminalClosePolicyResult
  {
    .closed(paneContentID)
  }
  func destroy(_: PaneContentID) {}
  func debugSnapshot(for _: PaneContentID) -> TerminalRuntimeDebugSnapshot? { nil }
}
