import Foundation
import GRDB
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoTerminalRuntime

extension SSHRemoteCWDAcceptanceFixture {
  func assertTraceActivityTerminalAndRestorePrivacy() async throws {
    try writeStartupFileForPrivacy()
    let activityDatabase = try StorageTestFixture.migratedDatabase()
    let activityStore = ActivityEventStore(database: activityDatabase)
    let traceSink = SSHRemoteCWDTraceSink()
    let traceRecorder = RuntimeTraceRecorder(lineSink: traceSink.append)
    let adapter = SSHRemoteCWDCapturingTerminalAdapter()
    let runtime = SSHRemoteCapabilityRuntimeCoordinator(
      bundleRootURL: capability.bundleRootURL,
      resolver: SSHCapabilityLaunchResolver(
        argvBuilder: SSHCapabilityArgvBuilder(executablePath: capability.sshExecutablePath)
      ),
      temporaryDirectoryURL: capability.temporaryDirectoryURL,
      systemConfigURL: capability.systemConfigURL
    )
    let registry = TerminalRuntimeRegistry(
      adapter: adapter,
      sshRemoteCapabilityRuntime: runtime,
      traceRecorder: { event in
        TerminalRuntimeBootstrap.recordTraceEvent(
          event,
          runtimeTraceRecorder: traceRecorder,
          activityEventStore: activityStore
        )
      }
    )
    let paneID = PaneContentID("ssh-remote-cwd-privacy-(UUID().uuidString)")
    let session = try await prepareSession(
      paneID: paneID,
      identity: capability.manualIdentity,
      registry: registry,
      adapter: adapter
    )
    let terminalOutput = try await reportCWD(named: "privacy-cwd", session: session)
    let cwd = try XCTUnwrap(registry.sshRemoteCWDSnapshot(for: paneID))
    let capabilitySnapshot = try XCTUnwrap(registry.sshRemoteCapabilitySnapshot(for: paneID))
    let capabilitySessionID = try XCTUnwrap(capabilitySnapshot.sessionID)
    let binding = try XCTUnwrap(registry.sshRemoteCWDBindings[paneID])
    let ingress = try XCTUnwrap(capability.ingressPaths().first)
    let channel = binding.channel.environmentValue
    let channelFields = channel.split(separator: ".").map(String.init)
    XCTAssertEqual(channelFields.count, 3)
    let rawReportPayload =
      #"{"path":"\#(cwd.location.path ?? "")","reportSequence":\#(cwd.reportSequence),"reporterInstanceID":"\#(cwd.reporterInstanceID.rawValue)","shell":"bash"}"#
    let forbidden = Set(
      [
        cwd.location.path,
        cwd.remoteCapabilitySessionID,
        capabilitySessionID,
        cwd.reporterInstanceID.rawValue,
        channel,
        channelFields[1],
        channelFields[2],
        ingress.path,
        #""reportSequence":\#(cwd.reportSequence)"#,
        rawReportPayload,
        String(reflecting: cwd.processGeneration),
        String(reflecting: cwd.capabilityConnectionGeneration),
        String(reflecting: capabilitySnapshot.generation),
      ].compactMap { $0 })

    let traceRecords = try traceSink.records()
    XCTAssertFalse(traceRecords.isEmpty)
    XCTAssertFalse(
      traceRecords.filter { $0["name"] as? String == "terminal.ssh.remote_cwd_operation" }
        .isEmpty
    )
    XCTAssertEqual(
      SSHOpenSSHTracePrivacyAuditor.violations(
        in: traceRecords,
        forbiddenStrings: forbidden,
        forbiddenIntegers: []
      ),
      []
    )
    XCTAssertTrue(try activityStore.recent(limit: 20).isEmpty)
    for value in forbidden {
      XCTAssertFalse(terminalOutput.contains(value), value)
    }
    let remoteEnvironmentOutput = try runInteractiveSSH(
      invocation: session.launch.argv,
      environment: session.launch.childEnvironment,
      remoteCommand: SSHRemoteCWDAcceptanceShell.bash.remoteCommand(
        home: capability.remoteHomeURL.path),
      input: "printf 'IBUDO_REMOTE_CHANNEL=%s\\n' \"${IBUDO_REMOTE_CWD_CHANNEL-unset}\"\nexit\n"
    )
    XCTAssertTrue(remoteEnvironmentOutput.contains("IBUDO_REMOTE_CHANNEL=unset"))
    try assertAbsent(forbidden, from: remoteEnvironmentOutput)
    try assertAbsent(forbidden, from: session.launch.argv.arguments.joined(separator: "\u{0}"))
    try assertAbsent(
      forbidden,
      from: String(reflecting: registry.debugSnapshot(for: paneID))
        + String(reflecting: binding.channel)
        + capability.capabilityInvocationArguments
    )

    let restorableIdentity = try controlledRestorableIdentity()
    let rows = try persistedRows(
      requestedPath: "/requested/startup",
      liveSnapshot: cwd,
      capabilitySnapshot: capabilitySnapshot,
      forbidden: forbidden,
      launchIdentity: restorableIdentity
    )
    let restored = try SessionRestorePlanner(defaultTerminalCWD: "/local").plan(
      from: rows,
      restoreOnStartup: .lastSession
    )
    let restoredContext = try XCTUnwrap(
      restored.workspaces.first?.tabs.first?.paneContents.first?.sshTerminalContext
    )
    XCTAssertEqual(restoredContext.requestedRemoteCWD?.path, "/requested/startup")
    XCTAssertNil(restoredContext.reportedRemoteCWD)
    XCTAssertNil(restoredContext.remoteCapabilitySessionID)
    XCTAssertEqual(restoredContext.remoteCapabilityState, SSHRemoteCapabilityState.notStarted)
    XCTAssertEqual(restoredContext.processState, SSHProcessState.notStarted)

    try await assertProductionRestoreLaunchesFreshOpenSSH(
      plan: restored,
      oldSession: session,
      oldBinding: binding,
      oldSnapshot: cwd,
      oldIngress: ingress
    )
    try await assertFailedHelperCopyPrivacy(forbidden: forbidden)
  }

  private func assertFailedHelperCopyPrivacy(forbidden: Set<String>) async throws {
    let invalidBundle = try capability.makeInvalidSelfCheckBundle()
    try FileManager.default.removeItem(at: capability.installedHelperURL)
    let traceSink = SSHRemoteCWDTraceSink()
    let adapter = SSHRemoteCWDCapturingTerminalAdapter()
    let runtime = SSHRemoteCapabilityRuntimeCoordinator(
      bundleRootURL: invalidBundle,
      resolver: SSHCapabilityLaunchResolver(
        argvBuilder: SSHCapabilityArgvBuilder(executablePath: capability.sshExecutablePath)
      ),
      temporaryDirectoryURL: capability.temporaryDirectoryURL,
      systemConfigURL: capability.systemConfigURL
    )
    let registry = TerminalRuntimeRegistry(
      adapter: adapter,
      sshRemoteCapabilityRuntime: runtime,
      traceRecorder: { event in
        TerminalRuntimeBootstrap.recordTraceEvent(
          event,
          runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceSink.append),
          activityEventStore: nil
        )
      }
    )
    let paneID = PaneContentID("ssh-remote-cwd-failed-copy-\(UUID().uuidString)")
    let invocation = try SSHArgvBuilder(executablePath: terminalSSHExecutablePath)
      .buildInvocation(for: capability.manualIdentity)
    _ = registry.prepareSSHTerminal(
      SSHTerminalPreparationRequest(
        workspaceTabID: "ssh-remote-cwd-failed-copy-workspace",
        paneContentID: paneID,
        paneIndex: 0,
        launchIdentity: capability.manualIdentity,
        argv: invocation,
        environment: capability.clientEnvironment
      ))
    let binding = try XCTUnwrap(registry.sshRemoteCWDBindings[paneID])
    let channelFields = binding.channel.environmentValue.split(separator: ".").map(String.init)
    let failureForbidden = forbidden.union(
      [binding.channel.environmentValue, channelFields[1], channelFields[2]])
    for _ in 0..<2_000 {
      if registry.sshRemoteCapabilitySnapshot(for: paneID)?.state == .unavailable { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(registry.sshRemoteCapabilitySnapshot(for: paneID)?.state, .unavailable)
    let records = try traceSink.records()
    XCTAssertTrue(
      records.contains { record in
        (record["attributes"] as? [String: Any])?["ssh_capability_result"] as? String == "failed"
      })
    try assertAbsent(
      failureForbidden,
      from: String(describing: records) + String(reflecting: registry.debugSnapshot(for: paneID))
        + capability.capabilityInvocationArguments
    )
    registry.destroy(paneID)
    try await waitUntilEnded(paneID: paneID, registry: registry)
  }

  private func persistedRows(
    requestedPath: String,
    liveSnapshot: SSHRemoteCWDSnapshot,
    capabilitySnapshot: SSHRemoteCapabilitySnapshot,
    forbidden: Set<String>,
    launchIdentity: SSHPaneLaunchIdentity
  ) throws -> SessionRowSnapshot {
    let workspaceStore = WorkspaceStore(defaultTerminalCWD: "/local")
    let tabStore = workspaceStore.selectedTabStore
    let tab = try XCTUnwrap(tabStore.selectedTab)
    let original = try XCTUnwrap(tab.paneContents.first)
    let context = SSHTerminalPaneContext(
      launchIdentity: launchIdentity,
      requestedRemoteCWD: RemoteLocation(
        authority: "127.0.0.1", path: requestedPath, trust: .requested),
      reportedRemoteCWD: liveSnapshot.location,
      remoteCapabilitySessionID: capabilitySnapshot.sessionID,
      remoteCapabilityState: capabilitySnapshot.state,
      processState: .running,
      titleMetadata: TerminalTitleMetadata(programTitle: "static-title")
    )
    let pane = PaneContentRecord(
      id: original.id,
      displayIndex: original.displayIndex,
      kind: .sshTerminal,
      sshTerminalContext: context,
      fallbackTitle: "ssh 127.0.0.1"
    )
    _ = tabStore.replacePaneContent(original.id, with: pane, in: tab.id)
    let snapshot = try SessionSnapshotProjection().snapshot(
      from: workspaceStore,
      selectedWindowID: "window",
      now: Date(timeIntervalSince1970: 1)
    )
    try assertAbsent(forbidden, from: snapshot.paneTabs.map(\.payload).joined())

    let databaseDirectory = capability.temporaryDirectoryURL.appendingPathComponent(
      "privacy-(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: databaseDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: databaseDirectory) }
    let databaseURL = databaseDirectory.appendingPathComponent("session.sqlite")
    let database = try AppDatabase.open(at: databaseURL)
    var databaseIsOpen = true
    defer { if databaseIsOpen { try? database.close() } }
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    try SessionStore(database: database).replaceCurrentSession(
      snapshot, updatedAt: snapshot.updatedAt)
    let rows = try SessionStore(database: database).currentSessionRows()
    try assertAbsent(
      forbidden, from: String(describing: rows) + rows.paneTabs.map(\.payload).joined())

    let databaseFiles = [databaseURL, URL(filePath: databaseURL.path + "-wal")]
    let beforeCheckpoint = databaseFiles.compactMap { try? Data(contentsOf: $0) }
    try database.close()
    databaseIsOpen = false
    _ = try DatabaseQueue(path: databaseURL.path).writeWithoutTransaction { db in
      try Row.fetchAll(db, sql: "PRAGMA wal_checkpoint(FULL)")
    }
    let afterCheckpoint = databaseFiles.compactMap { try? Data(contentsOf: $0) }
    let bytes = (beforeCheckpoint + afterCheckpoint).reduce(into: Data()) { $0.append($1) }
    try assertAbsent(forbidden, from: String(decoding: bytes, as: UTF8.self))
    return rows
  }

  func controlledRestorableIdentity() throws -> SSHPaneLaunchIdentity {
    guard case .profile(_, _, let snapshot) = capability.profileIdentity else {
      throw SSHOpenSSHFixture.FixtureError.unavailable("profile fixture unavailable")
    }
    var options = snapshot.identityFileReferences.map {
      SSHOption(key: "IdentityFile", value: $0.path)
    }
    options.append(contentsOf: [
      SSHOption(key: "IdentitiesOnly", value: "yes"),
      SSHOption(key: "UserKnownHostsFile", value: fixture.acceptanceKnownHostsPath),
      SSHOption(key: "GlobalKnownHostsFile", value: "/dev/null"),
      SSHOption(key: "StrictHostKeyChecking", value: "yes"),
      SSHOption(key: "BatchMode", value: "yes"),
      SSHOption(key: "LogLevel", value: "ERROR"),
    ])
    return .manual(
      SSHHostIntent(
        rawHost: snapshot.address,
        requestedUser: snapshot.username,
        requestedPort: Int(snapshot.port),
        requestedOptions: options
      ))
  }

  private func assertAbsent(_ forbidden: Set<String>, from text: String) throws {
    for value in forbidden {
      XCTAssertFalse(text.contains(value), value)
    }
  }

  private func writeStartupFileForPrivacy() throws {
    let source =
      "[ -r \"$HOME/.ibudo/shell-integration/ibudo.bash\" ] && . \"$HOME/.ibudo/shell-integration/ibudo.bash\"\n"
    try Data(source.utf8).write(
      to: capability.remoteHomeURL.appendingPathComponent(".bashrc"), options: .atomic)
  }
}

private final class SSHRemoteCWDTraceSink: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []

  func append(_ line: String) {
    lock.lock()
    lines.append(line)
    lock.unlock()
  }

  func records() throws -> [[String: Any]] {
    lock.lock()
    let snapshot = lines
    lock.unlock()
    return try snapshot.map { line in
      let data = try XCTUnwrap(line.data(using: .utf8))
      return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
  }
}
