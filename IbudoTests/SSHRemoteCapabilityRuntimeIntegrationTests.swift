import AppKit
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@MainActor
final class SSHRemoteCapabilityRuntimeIntegrationTests: XCTestCase {
  #if IBUDO_COMPONENT_TESTS
    func testCapabilityTraceBoundaryDropsForbiddenFieldsAndCreatesNoActivityEvent() throws {
      let sentinels = [
        "host": "SSH_REMOTE_CAPABILITY_HOST_SENTINEL.invalid",
        "address": "SSH_REMOTE_CAPABILITY_ADDRESS_SENTINEL.invalid",
        "alias": "SSH_REMOTE_CAPABILITY_ALIAS_SENTINEL",
        "username": "SSH_REMOTE_CAPABILITY_USERNAME_SENTINEL",
        "port": "SSH_REMOTE_CAPABILITY_PORT_SENTINEL",
        "profile_identity": "SSH_REMOTE_CAPABILITY_PROFILE_ID_SENTINEL",
        "credential_identity": "SSH_REMOTE_CAPABILITY_CREDENTIAL_ID_SENTINEL",
        "path": "SSH_REMOTE_CAPABILITY_PATH_SENTINEL",
        "argv": "SSH_REMOTE_CAPABILITY_ARGV_SENTINEL",
        "command_text": "SSH_REMOTE_CAPABILITY_COMMAND_SENTINEL",
        "configuration": "SSH_REMOTE_CAPABILITY_CONFIG_SENTINEL",
        "environment": "SSH_REMOTE_CAPABILITY_ENVIRONMENT_SENTINEL",
        "digest": "SSH_REMOTE_CAPABILITY_DIGEST_SENTINEL",
        "payload": "SSH_REMOTE_CAPABILITY_PAYLOAD_SENTINEL",
        "raw_output": "SSH_REMOTE_CAPABILITY_RAW_OUTPUT_SENTINEL",
        "secret": "SSH_REMOTE_CAPABILITY_SECRET_SENTINEL",
        "socket_name": "SSH_REMOTE_CAPABILITY_SOCKET_SENTINEL",
        "registrations": "SSH_REMOTE_CAPABILITY_REGISTRATION_SENTINEL",
        "generation_identity": "SSH_REMOTE_CAPABILITY_GENERATION_SENTINEL",
        "session_identity": "SSH_REMOTE_CAPABILITY_SESSION_ID_SENTINEL",
      ]
      let databaseURL = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString).appendingPathExtension("sqlite")
      defer { try? FileManager.default.removeItem(at: databaseURL) }
      let database = try AppDatabase.open(at: databaseURL)
      _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
      let activityStore = ActivityEventStore(database: database)
      let lines = SSHCapabilityTraceLines()
      let event = TerminalRuntimeTraceEvent(
        name: "terminal.ssh.remote_capability_operation",
        workspaceTabID: "workspace",
        paneContentID: "pane",
        requestedCWD: sentinels["path"],
        reportedCWD: sentinels["host"],
        effectiveCWD: sentinels["address"],
        state: .running,
        configFingerprint: sentinels["configuration"],
        configLayerNames: [sentinels["environment"]!],
        metadataAttributes: sentinels.merging([
          "ssh_capability_operation": "session_transition",
          "ssh_capability_state": "unavailable",
          "ssh_capability_result": "failed",
          "diagnostic.code": "pre_handshake_unavailable",
          "ssh_capability_duration_ms": "42",
        ]) { _, allowed in allowed }
      )

      TerminalRuntimeBootstrap.recordTraceEvent(
        event,
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.append),
        activityEventStore: activityStore
      )

      let line = try XCTUnwrap(lines.values.first)
      for sentinel in sentinels.values {
        XCTAssertFalse(line.contains(sentinel), sentinel)
      }
      XCTAssertTrue(line.contains("pre_handshake_unavailable"))
      XCTAssertTrue(line.contains("\"ssh_capability_duration_ms\":\"42\""))
      let activityEvents = try activityStore.recent(limit: 10)
      XCTAssertTrue(activityEvents.isEmpty)
      let activityText = String(describing: activityEvents)
      let pasteboard = CapabilityPrivacyPasteboard()
      let accessibilityText = [
        SSHRemoteCapabilityState.unavailable.rawValue,
        SSHRemoteCapabilityDiagnostic.preHandshakeUnavailable.rawValue,
      ].joined(separator: " ")
      for sentinel in sentinels.values {
        XCTAssertFalse(activityText.contains(sentinel), sentinel)
        XCTAssertFalse(pasteboard.operations.joined().contains(sentinel), sentinel)
        XCTAssertFalse(accessibilityText.contains(sentinel), sentinel)
      }
    }
  #endif

  func testCoordinatorPublishesInitialSnapshotBeforeStartingCapabilityWork() throws {
    let probe = CapabilityCallbackOrderingProbe()
    let paneID = PaneContentID("capability-callback-order")
    let generation = SSHCapabilityConnectionGeneration()
    let coordinator = SSHRemoteCapabilityRuntimeCoordinator(
      bundleRootURL: URL(filePath: "/missing-remote-helper-bundle")
    )

    coordinator.start(
      paneContentID: paneID,
      generation: generation,
      launchIdentity: .manual(SSHHostIntent(rawHost: "example.com")),
      environment: ["HOME": "/tmp"]
    ) { snapshot in
      probe.record(snapshot.state)
    }

    XCTAssertFalse(probe.receivedLaterSnapshotDuringInitialPublication)
    _ = coordinator.end(paneContentID: paneID, generation: generation)
  }

  func testPublicCoordinatorSanitizesReservedChannelFromCapabilityProcesses() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let home = root.appendingPathComponent("home")
    let sshDirectory = home.appendingPathComponent(".ssh")
    let logURL = root.appendingPathComponent("environment-log")
    let executableURL = root.appendingPathComponent("record-environment")
    let systemConfigURL = root.appendingPathComponent("system-config")
    try FileManager.default.createDirectory(at: sshDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data().write(to: sshDirectory.appendingPathComponent("config"))
    try Data().write(to: systemConfigURL)
    let script = """
      #!/bin/sh
      printf 'reserved_set=%s\n' "${IBUDO_REMOTE_CWD_CHANNEL+x}" >> '\(logURL.path)'
      printf 'reserved_value=%s\n' "$IBUDO_REMOTE_CWD_CHANNEL" >> '\(logURL.path)'
      printf 'unrelated=%s\n' "$UNRELATED_PUBLIC_VALUE" >> '\(logURL.path)'
      case " $* " in
        *" -G "*)
          printf 'hostname example.com\nuser test\nport 22\ncanonicalizehostname false\n'
          exit 0
          ;;
      esac
      exit 1
      """
    try Data(script.utf8).write(to: executableURL)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: executableURL.path)
    let repositoryRoot = URL(filePath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent()
    let coordinator = SSHRemoteCapabilityRuntimeCoordinator(
      bundleRootURL: repositoryRoot.appendingPathComponent("Ibudo/remote-helpers"),
      resolver: SSHCapabilityLaunchResolver(
        argvBuilder: SSHCapabilityArgvBuilder(executablePath: executableURL.path)
      ),
      temporaryDirectoryURL: root,
      systemConfigURL: systemConfigURL
    )
    let environment = [
      "HOME": home.path,
      "UNRELATED_PUBLIC_VALUE": "preserved",
      SSHRemoteCWDChannel.environmentName: "PUBLIC_DIRECT_CHANNEL_SENTINEL",
    ]
    let paneID = PaneContentID("public-direct-environment")
    let generation = SSHCapabilityConnectionGeneration()
    let helperProbeFinished = XCTestExpectation(description: "helper probe finished")
    coordinator.start(
      paneContentID: paneID,
      generation: generation,
      launchIdentity: .manual(SSHHostIntent(rawHost: "example.com")),
      environment: environment,
      snapshotHandler: { _ in },
      diagnosticHandler: { event in
        if event.operation == .probeHelper, event.result == .failed {
          helperProbeFinished.fulfill()
        }
      }
    )
    await fulfillment(of: [helperProbeFinished], timeout: 5)
    _ = coordinator.end(paneContentID: paneID, generation: generation)

    let log = try String(contentsOf: logURL, encoding: .utf8)
    XCTAssertEqual(log.components(separatedBy: "reserved_set=\n").count - 1, 2)
    XCTAssertEqual(log.components(separatedBy: "reserved_value=\n").count - 1, 2)
    XCTAssertEqual(log.components(separatedBy: "unrelated=preserved\n").count - 1, 2)
    XCTAssertFalse(log.contains("PUBLIC_DIRECT_CHANNEL_SENTINEL"))
  }

  func testManualAndProfileLaunchesOwnFreshCapabilityGenerationsAndSessions() async throws {
    let runtime = CapabilityRuntimeDouble()
    let adapter = CapabilityTerminalAdapter()
    let registry = TerminalRuntimeRegistry(
      adapter: adapter,
      sshRemoteCapabilityRuntime: runtime
    )
    let profile = try SSHProfileEditableDraft(
      displayName: "production",
      address: "example.com",
      username: "deploy",
      port: 22
    ).makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    let identities: [SSHPaneLaunchIdentity] = [
      .manual(SSHHostIntent(rawHost: "manual-host")),
      try SSHPaneLaunchIdentity(profile: profile),
    ]

    for (index, identity) in identities.enumerated() {
      let paneID = PaneContentID("capability-pane-\(index)")
      _ = registry.prepareSSHTerminal(request(paneID: paneID, identity: identity))
      let start = try XCTUnwrap(runtime.starts.last)
      runtime.publishReady(start)
      await waitForCapabilityState(.ready, paneID: paneID, registry: registry)
    }

    XCTAssertEqual(runtime.starts.count, 2)
    XCTAssertNotEqual(runtime.starts[0].generation, runtime.starts[1].generation)
    XCTAssertNotEqual(runtime.starts[0].sessionID, runtime.starts[1].sessionID)
    XCTAssertEqual(runtime.starts.map(\.identity), identities)
    for (index, start) in runtime.starts.enumerated() {
      XCTAssertEqual(
        registry.sshRemoteCapabilitySnapshot(for: PaneContentID("capability-pane-\(index)"))?
          .sessionID,
        start.sessionID
      )
    }
  }

  func testProjectionRejectsStaleCallbacksAndCapabilityFailureLeavesTerminalLive() async throws {
    let runtime = CapabilityRuntimeDouble()
    let adapter = CapabilityTerminalAdapter()
    let workspaceStore = WorkspaceStore(paneContentIDGenerator: .deterministic(prefix: "pane"))
    let tabStore = try XCTUnwrap(workspaceStore.selectedWorkspace?.tabStore)
    let created = tabStore.createSSHTerminalPane(
      hostIntent: SSHHostIntent(rawHost: "example.com"),
      in: tabStore.selectedTabID
    )
    guard case .created(let paneID) = created else {
      return XCTFail("Expected SSH pane creation")
    }
    let registry = TerminalRuntimeRegistry(
      adapter: adapter,
      sshRemoteCapabilityRuntime: runtime
    )
    registry.bindSSHRemoteCapabilityTransitionHandler { projectedPaneID, snapshot in
      _ = tabStore.updateSSHTerminalRemoteCapability(snapshot, for: projectedPaneID)
    }
    let request = request(
      paneID: paneID,
      identity: .manual(SSHHostIntent(rawHost: "example.com"))
    )

    _ = registry.prepareSSHTerminal(request)
    let first = try XCTUnwrap(runtime.starts.first)
    runtime.publishUnavailable(first)
    await waitForCapabilityState(.unavailable, paneID: paneID, registry: registry)

    XCTAssertEqual(registry.sshRemoteCapabilitySnapshot(for: paneID)?.state, .unavailable)
    XCTAssertNil(registry.sshRemoteCapabilitySnapshot(for: paneID)?.sessionID)
    XCTAssertNotEqual(registry.debugSnapshot(for: paneID)?.state, .destroyed)

    registry.destroy(paneID)
    _ = registry.prepareSSHTerminal(request)
    let second = try XCTUnwrap(runtime.starts.last)
    runtime.publishReady(first)
    await Task.yield()

    XCTAssertEqual(registry.sshRemoteCapabilitySnapshot(for: paneID)?.generation, second.generation)
    XCTAssertEqual(registry.sshRemoteCapabilitySnapshot(for: paneID)?.state, .notStarted)
    XCTAssertNil(registry.sshRemoteCapabilitySnapshot(for: paneID)?.sessionID)

    runtime.publishReady(second)
    await waitForCapabilityState(.ready, paneID: paneID, registry: registry)
    let readySummary = try XCTUnwrap(
      registry.sshRemoteCapabilitySnapshot(for: paneID)?.summary
    )
    XCTAssertEqual(registry.sshRemoteCapabilitySnapshot(for: paneID)?.sessionID, second.sessionID)

    runtime.publishDegraded(second)
    await waitForCapabilityState(.degraded, paneID: paneID, registry: registry)

    XCTAssertEqual(
      registry.sshRemoteCapabilitySnapshot(for: paneID)?.diagnostic,
      .malformedFrame
    )
    XCTAssertEqual(registry.sshRemoteCapabilitySnapshot(for: paneID)?.summary, readySummary)
    let projectedContext = try XCTUnwrap(
      tabStore.tabs.flatMap(\.paneContents).first(where: { $0.id == paneID })?.sshTerminalContext
    )
    XCTAssertEqual(projectedContext.remoteCapabilityState, .degraded)
    XCTAssertEqual(projectedContext.remoteCapabilitySessionID, second.sessionID)
    XCTAssertEqual(projectedContext.remoteCapabilityDiagnostic, .malformedFrame)
    XCTAssertEqual(projectedContext.remoteCapabilitySummary, readySummary)

    registry.destroy(paneID)

    let endedContext = try XCTUnwrap(
      tabStore.tabs.flatMap(\.paneContents).first(where: { $0.id == paneID })?.sshTerminalContext
    )
    XCTAssertNil(endedContext.remoteCapabilitySessionID)
  }

  private func waitForCapabilityState(
    _ state: SSHRemoteCapabilityState,
    paneID: PaneContentID,
    registry: TerminalRuntimeRegistry
  ) async {
    for _ in 0..<20 {
      if registry.sshRemoteCapabilitySnapshot(for: paneID)?.state == state { return }
      await Task.yield()
    }
  }

  func testAcceptedUserCloseAndCloseCancellationKeepCapabilityEnded() async throws {
    let runtime = CapabilityRuntimeDouble()
    let adapter = CapabilityTerminalAdapter()
    let registry = TerminalRuntimeRegistry(
      adapter: adapter,
      sshRemoteCapabilityRuntime: runtime
    )
    let firstPaneID = PaneContentID("capability-close")
    _ = registry.prepareSSHTerminal(
      request(
        paneID: firstPaneID,
        identity: .manual(SSHHostIntent(rawHost: "close-host"))
      ))
    let firstGeneration = try XCTUnwrap(runtime.starts.last?.generation)
    let start = try XCTUnwrap(runtime.starts.last)
    runtime.publishReady(start)
    await waitForCapabilityState(.ready, paneID: firstPaneID, registry: registry)
    XCTAssertEqual(
      registry.sshRemoteCapabilitySnapshot(for: firstPaneID)?.sessionID,
      start.sessionID
    )

    XCTAssertEqual(
      registry.preflightUserClose(firstPaneID, reason: .userRequested), .closed(firstPaneID))
    XCTAssertTrue(registry.commitUserClose(firstPaneID))

    XCTAssertEqual(runtime.ends.last?.generation, firstGeneration)
    XCTAssertEqual(registry.sshRemoteCapabilitySnapshot(for: firstPaneID)?.state, .ended)
    XCTAssertNil(registry.sshRemoteCapabilitySnapshot(for: firstPaneID)?.sessionID)
    XCTAssertEqual(adapter.terminatedPaneContentIDs, [firstPaneID])

    registry.cancelClose(firstPaneID)

    XCTAssertEqual(registry.sshRemoteCapabilitySnapshot(for: firstPaneID)?.state, .ended)
    XCTAssertEqual(runtime.starts.count, 1)
    XCTAssertEqual(adapter.cancelledPaneContentIDs, [firstPaneID])
  }

  func testTerminalExitSynchronouslyEndsCapabilityGeneration() throws {
    let runtime = CapabilityRuntimeDouble()
    let registry = TerminalRuntimeRegistry(
      adapter: CapabilityTerminalAdapter(),
      sshRemoteCapabilityRuntime: runtime
    )

    let secondPaneID = PaneContentID("capability-exit")
    _ = registry.prepareSSHTerminal(
      request(
        paneID: secondPaneID,
        identity: .manual(SSHHostIntent(rawHost: "exit-host"))
      ))
    let secondGeneration = try XCTUnwrap(runtime.starts.last?.generation)
    let start = try XCTUnwrap(runtime.starts.last)
    runtime.publishReady(start)

    registry.processExited(secondPaneID, status: .exited(code: 0))

    XCTAssertEqual(runtime.ends.last?.generation, secondGeneration)
    XCTAssertEqual(registry.sshRemoteCapabilitySnapshot(for: secondPaneID)?.state, .ended)
    XCTAssertNil(registry.sshRemoteCapabilitySnapshot(for: secondPaneID)?.sessionID)
  }

  func testProfileEditAndDeleteDoNotRetargetLaunchedGeneration() throws {
    let databaseURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).appendingPathExtension("sqlite")
    defer { try? FileManager.default.removeItem(at: databaseURL) }
    let database = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let store = SSHProfileStore(database: database)
    let original = try SSHProfileEditableDraft(
      displayName: "production",
      address: "original.example.com",
      username: "deploy",
      port: 22
    ).makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    try store.insert(profile: original)
    let originalIdentity = try SSHPaneLaunchIdentity(profile: original)
    let runtime = CapabilityRuntimeDouble()
    let registry = TerminalRuntimeRegistry(
      adapter: CapabilityTerminalAdapter(),
      sshRemoteCapabilityRuntime: runtime
    )
    let paneID = PaneContentID("capability-profile-mutation")

    _ = registry.prepareSSHTerminal(request(paneID: paneID, identity: originalIdentity))
    let launched = try XCTUnwrap(runtime.starts.last)
    let update = try store.updateProfile(
      id: original.id,
      expectedRevision: try SSHProfileRevision(original.profileRevision),
      draft: try SSHProfileEditableDraft(
        displayName: "renamed",
        address: "edited.example.com",
        username: "other-user",
        port: 2200
      )
    )
    guard case .succeeded(let edited) = update else {
      return XCTFail("Expected profile update to succeed")
    }

    guard case .valid(let persistedEdit) = try store.profile(id: original.id) else {
      return XCTFail("Expected edited profile to remain valid")
    }
    XCTAssertEqual(persistedEdit.id, edited.id)
    XCTAssertEqual(persistedEdit.profileRevision, edited.profileRevision)
    XCTAssertEqual(persistedEdit.address, "edited.example.com")
    XCTAssertEqual(persistedEdit.username, "other-user")
    XCTAssertEqual(persistedEdit.port, 2200)
    XCTAssertEqual(runtime.starts.count, 1)
    XCTAssertEqual(runtime.starts.last?.identity, originalIdentity)
    XCTAssertEqual(runtime.starts.last?.generation, launched.generation)

    let deletion = try store.deleteProfile(
      id: edited.id,
      expectedRevision: try SSHProfileRevision(edited.profileRevision)
    )
    guard case .succeeded = deletion else {
      return XCTFail("Expected profile deletion to succeed")
    }

    XCTAssertNil(try store.profile(id: original.id))
    XCTAssertEqual(runtime.starts.count, 1)
    XCTAssertEqual(runtime.starts.last?.identity, originalIdentity)
    XCTAssertEqual(runtime.starts.last?.generation, launched.generation)
  }

  func testRestoreKeepsStaticProfileIdentityAndAllocatesFreshCapabilityGenerationAndSession()
    async throws
  {
    let profileID = UUID()
    let originalProfile = try SSHProfileEditableDraft(
      displayName: "production",
      address: "original.example.com",
      username: "deploy",
      port: 22
    ).makeProfile(
      id: profileID,
      profileRevision: 9,
      createdAt: .distantPast,
      updatedAt: .distantPast
    )
    let originalIdentity = try SSHPaneLaunchIdentity(profile: originalProfile)
    let persisted = try JSONEncoder().encode(
      SSHTerminalPaneContext(
        launchIdentity: originalIdentity,
        remoteCapabilitySessionID: "live-session",
        remoteCapabilityState: .ready,
        remoteCapabilitySummary: try SSHRemoteCapabilitySessionSummary(
          protocolCategory: .version1,
          helperVersionCategory: .bundledCompatible,
          capabilities: [.control, .filesystemTransport]
        )
      ))
    let restored = try JSONDecoder().decode(SSHTerminalPaneContext.self, from: persisted)
    _ = try SSHProfileEditableDraft(
      displayName: "production",
      address: "edited.example.com",
      username: "other-user",
      port: 2200
    ).makeProfile(
      id: profileID,
      profileRevision: 10,
      createdAt: .distantPast,
      updatedAt: .now
    )
    let runtime = CapabilityRuntimeDouble()
    let registry = TerminalRuntimeRegistry(
      adapter: CapabilityTerminalAdapter(),
      sshRemoteCapabilityRuntime: runtime
    )
    let paneID = PaneContentID("capability-restore")
    let restoredRequest = request(paneID: paneID, identity: restored.launchIdentity)

    _ = registry.prepareSSHTerminal(restoredRequest)
    let firstStart = try XCTUnwrap(runtime.starts.last)
    let firstGeneration = firstStart.generation
    runtime.publishReady(firstStart)
    await waitForCapabilityState(.ready, paneID: paneID, registry: registry)
    XCTAssertEqual(
      registry.sshRemoteCapabilitySnapshot(for: paneID)?.sessionID,
      firstStart.sessionID
    )
    registry.destroy(paneID)
    _ = registry.prepareSSHTerminal(restoredRequest)
    let secondStart = try XCTUnwrap(runtime.starts.last)
    let secondGeneration = secondStart.generation
    XCTAssertNil(registry.sshRemoteCapabilitySnapshot(for: paneID)?.sessionID)
    runtime.publishReady(secondStart)
    await waitForCapabilityState(.ready, paneID: paneID, registry: registry)

    XCTAssertEqual(restored.launchIdentity, originalIdentity)
    XCTAssertEqual(restored.remoteCapabilityState, .notStarted)
    XCTAssertNil(restored.remoteCapabilitySessionID)
    XCTAssertNil(restored.remoteCapabilitySummary)
    XCTAssertNotEqual(firstGeneration, secondGeneration)
    XCTAssertNotEqual(firstStart.sessionID, secondStart.sessionID)
    XCTAssertEqual(
      registry.sshRemoteCapabilitySnapshot(for: paneID)?.sessionID,
      secondStart.sessionID
    )
    XCTAssertEqual(runtime.starts.last?.identity, originalIdentity)
    let json = try XCTUnwrap(String(data: persisted, encoding: .utf8))
    XCTAssertFalse(json.contains("live-session"))
    XCTAssertFalse(json.contains("remoteCapability"))
  }

  private func request(
    paneID: PaneContentID,
    identity: SSHPaneLaunchIdentity
  ) -> SSHTerminalPreparationRequest {
    SSHTerminalPreparationRequest(
      workspaceTabID: "workspace",
      paneContentID: paneID,
      paneIndex: 0,
      launchIdentity: identity,
      argv: SSHInvocation(executable: "/usr/bin/ssh", arguments: [identity.displayLabel]),
      environment: ["HOME": "/tmp"]
    )
  }
}

#if IBUDO_COMPONENT_TESTS
  private final class CapabilityPrivacyPasteboard {
    private(set) var operations: [String] = []
  }

  private final class SSHCapabilityTraceLines: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var values: [String] { lock.withLock { storage } }

    func append(_ line: String) {
      lock.withLock { storage.append(line) }
    }
  }
#endif

private final class CapabilityCallbackOrderingProbe: @unchecked Sendable {
  private let lock = NSLock()
  private let laterSnapshot = DispatchSemaphore(value: 0)
  private var publishingInitial = false
  private var observedOverlap = false

  var receivedLaterSnapshotDuringInitialPublication: Bool {
    lock.withLock { observedOverlap }
  }

  func record(_ state: SSHRemoteCapabilityState) {
    if state == .notStarted {
      lock.withLock { publishingInitial = true }
      _ = laterSnapshot.wait(timeout: .now() + 0.25)
      lock.withLock { publishingInitial = false }
      return
    }
    if lock.withLock({ publishingInitial }) {
      lock.withLock { observedOverlap = true }
      laterSnapshot.signal()
    }
  }
}

private final class CapabilityRuntimeDouble: SSHRemoteCapabilityRuntimeManaging,
  @unchecked Sendable
{
  struct Start {
    let paneID: PaneContentID
    let generation: SSHCapabilityConnectionGeneration
    let identity: SSHPaneLaunchIdentity
    let sessionID: String
    let handler: @Sendable (SSHRemoteCapabilitySnapshot) -> Void
    let diagnosticHandler: @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void
  }

  struct End {
    let paneID: PaneContentID
    let generation: SSHCapabilityConnectionGeneration
  }

  private let lock = NSLock()
  private var recordedStarts: [Start] = []
  private var recordedEnds: [End] = []

  var starts: [Start] { lock.withLock { recordedStarts } }
  var ends: [End] { lock.withLock { recordedEnds } }

  func start(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    launchIdentity: SSHPaneLaunchIdentity,
    environment _: [String: String],
    snapshotHandler: @escaping @Sendable (SSHRemoteCapabilitySnapshot) -> Void,
    diagnosticHandler: @escaping @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void
  ) {
    lock.withLock {
      recordedStarts.append(
        Start(
          paneID: paneContentID,
          generation: generation,
          identity: launchIdentity,
          sessionID: UUID().uuidString,
          handler: snapshotHandler,
          diagnosticHandler: diagnosticHandler
        ))
    }
  }

  func end(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) -> SSHRemoteCapabilitySnapshot {
    lock.withLock { recordedEnds.append(End(paneID: paneContentID, generation: generation)) }
    let snapshot = SSHRemoteCapabilitySnapshot(
      paneContentID: paneContentID,
      generation: generation
    )
    return SSHRemoteCapabilityReducer.reduce(
      snapshot,
      event: .owningEnded(paneContentID: paneContentID, generation: generation)
    )!
  }

  func publishUnavailable(_ start: Start) {
    var snapshot = SSHRemoteCapabilitySnapshot(
      paneContentID: start.paneID,
      generation: start.generation
    )
    snapshot = SSHRemoteCapabilityReducer.reduce(
      snapshot,
      event: .evaluationStarted(paneContentID: start.paneID, generation: start.generation)
    )!
    start.handler(
      SSHRemoteCapabilityReducer.reduce(
        snapshot,
        event: .failedBeforeReady(
          paneContentID: start.paneID,
          generation: start.generation,
          diagnostic: .preHandshakeUnavailable
        )
      )!)
  }

  func publishReady(_ start: Start) {
    let summary = try! SSHRemoteCapabilitySessionSummary(
      protocolCategory: .version1,
      helperVersionCategory: .bundledCompatible,
      capabilities: [.control, .filesystemTransport]
    )
    var snapshot = SSHRemoteCapabilitySnapshot(
      paneContentID: start.paneID,
      generation: start.generation
    )
    let events: [SSHRemoteCapabilityEvent] = [
      .evaluationStarted(paneContentID: start.paneID, generation: start.generation),
      .probeStarted(paneContentID: start.paneID, generation: start.generation),
      .bootstrapStarted(paneContentID: start.paneID, generation: start.generation),
      .helperStartBegan(paneContentID: start.paneID, generation: start.generation),
      .becameReady(
        paneContentID: start.paneID,
        generation: start.generation,
        sessionID: start.sessionID,
        summary: summary
      ),
    ]
    for event in events {
      snapshot = SSHRemoteCapabilityReducer.reduce(snapshot, event: event)!
    }
    start.handler(snapshot)
  }

  func publishDegraded(_ start: Start) {
    let summary = try! SSHRemoteCapabilitySessionSummary(
      protocolCategory: .version1,
      helperVersionCategory: .bundledCompatible,
      capabilities: [.control, .filesystemTransport]
    )
    var snapshot = SSHRemoteCapabilitySnapshot(
      paneContentID: start.paneID,
      generation: start.generation
    )
    let events: [SSHRemoteCapabilityEvent] = [
      .evaluationStarted(paneContentID: start.paneID, generation: start.generation),
      .probeStarted(paneContentID: start.paneID, generation: start.generation),
      .bootstrapStarted(paneContentID: start.paneID, generation: start.generation),
      .helperStartBegan(paneContentID: start.paneID, generation: start.generation),
      .becameReady(
        paneContentID: start.paneID,
        generation: start.generation,
        sessionID: start.sessionID,
        summary: summary
      ),
      .requiredTransportFailed(
        paneContentID: start.paneID,
        generation: start.generation,
        diagnostic: .malformedFrame
      ),
    ]
    for event in events {
      snapshot = SSHRemoteCapabilityReducer.reduce(snapshot, event: event)!
    }
    start.handler(snapshot)
  }
}

@MainActor
private final class CapabilityTerminalAdapter: TerminalRuntimeAdapter, SSHTerminalRuntimeAdapter,
  TerminalClosePreflightingAdapter, TerminalChildTerminatingAdapter,
  TerminalCloseCancellationAdapter
{
  private(set) var terminatedPaneContentIDs: [PaneContentID] = []
  private(set) var cancelledPaneContentIDs: [PaneContentID] = []

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .failed(.init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID))
  }

  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .prepared(request.paneContentID, state: .pendingSurface)
  }

  func hostView(for _: PaneContentID) -> NSView { NSView() }
  func focus(_: PaneContentID) {}
  func blur(_: PaneContentID) {}
  func resize(_: PaneContentID, to _: CGSize, scale _: CGFloat) {}
  func close(_ paneContentID: PaneContentID, reason _: TerminalCloseReason)
    -> TerminalClosePolicyResult
  {
    .closed(paneContentID)
  }
  func preflightClose(
    _ paneContentID: PaneContentID,
    reason _: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    .closed(paneContentID)
  }
  func terminateChild(_ paneContentID: PaneContentID) {
    terminatedPaneContentIDs.append(paneContentID)
  }
  func cancelClose(_ paneContentID: PaneContentID) {
    cancelledPaneContentIDs.append(paneContentID)
  }
  func destroy(_: PaneContentID) {}
  func debugSnapshot(for _: PaneContentID) -> TerminalRuntimeDebugSnapshot? { nil }
}
