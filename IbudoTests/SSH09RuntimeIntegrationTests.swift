import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class SSH09RuntimeIntegrationTests: XCTestCase {
  func testProfileRefreshPublishesCurrentRowsWithoutKeystrokeReads() async throws {
    let initial = try Self.profile(name: "SSH Production", address: "prod.example.com")
    let imported = try Self.profile(name: "SSH Imported", address: "imported.example.com")
    let invalid = try SSHProfileInvalidResult(profileID: UUID(), reasonCodes: [.emptyAddress])
    let loader = SSH09MutableProfileLoader(results: [.valid(initial), .invalid(invalid)])
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: loader.load)
    let runtime = try Self.runtime(
      profileRuntime: profileRuntime,
      currentProfileRead: { id in id == initial.id ? .valid(initial) : nil }
    )

    await profileRuntime.waitForPendingLoadForTesting()
    runtime.commandPaletteController.open(
      context: runtime.currentActionContext(focusedWindowID: "window-1"))
    runtime.commandPaletteController.updateQuery("ssh")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    var rows = Self.paletteRows(runtime)

    XCTAssertEqual(loader.callCount, 1)
    XCTAssertEqual(profileRuntime.validProfiles, [initial])
    XCTAssertTrue(rows.contains { $0.id == Self.profileRowID(initial) })
    XCTAssertTrue(rows.contains { $0.kind == .action })

    for query in ["prod", "deploy", "22"] {
      runtime.commandPaletteController.updateQuery(query)
    }
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    XCTAssertEqual(loader.callCount, 1)

    let succeeded = SSHImportCoordinator(
      state: SSHImportPreviewState(),
      chooseConfig: { nil },
      loadPreview: { _ in try! SSHImportPreview() },
      confirmProfiles: { _ in
        loader.results = [.valid(initial), .valid(imported), .invalid(invalid)]
        return .succeeded(importedCount: 1)
      },
      refreshProfiles: runtime.refreshSSHProfiles
    )
    let succeededResult = await succeeded.confirm([imported])
    XCTAssertEqual(succeededResult, .succeeded(importedCount: 1))
    await profileRuntime.waitForPendingLoadForTesting()
    runtime.commandPaletteController.updateQuery("Imported")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    rows = Self.paletteRows(runtime)

    XCTAssertEqual(loader.callCount, 2)
    XCTAssertEqual(profileRuntime.validProfiles, [initial, imported])
    XCTAssertTrue(rows.contains { $0.id == Self.profileRowID(imported) })

    for result in [SSHImportConfirmationResult.cancelled, .failure(.confirmationFailed)] {
      let coordinator = SSHImportCoordinator(
        state: SSHImportPreviewState(),
        chooseConfig: { nil },
        loadPreview: { _ in try! SSHImportPreview() },
        confirmProfiles: { _ in result },
        refreshProfiles: runtime.refreshSSHProfiles
      )
      let confirmation = await coordinator.confirm([])
      XCTAssertEqual(confirmation, result)
    }
    await profileRuntime.waitForPendingLoadForTesting()

    XCTAssertEqual(loader.callCount, 2)
    XCTAssertEqual(profileRuntime.validProfiles, [initial, imported])
  }

  func testSelectionResolvesCurrentProfileAndKeepsManualAndProfileInvocationDistinct()
    async throws
  {
    let profileID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    let stale = try Self.profile(id: profileID, revision: 1, address: "stale.example.com")
    let edited = try Self.profile(id: profileID, revision: 2, address: "edited.example.com")
    let later = try Self.profile(id: profileID, revision: 3, address: "later.example.com")
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: { [.valid(stale)] })
    let reader = MutableSSHProfileReader(result: nil)
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(
      profileRuntime: profileRuntime,
      currentProfileRead: reader.read,
      adapter: adapter
    )

    await profileRuntime.waitForPendingLoadForTesting()
    runtime.commandPaletteController.open(
      context: runtime.currentActionContext(focusedWindowID: "window-1"))
    runtime.commandPaletteController.updateQuery("Production")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.runSelected()
    await runtime.commandPaletteController.waitForPendingDispatchForTesting()
    XCTAssertTrue(adapter.sshPrepareRequests.isEmpty)

    reader.result = .invalid(
      try SSHProfileInvalidResult(profileID: profileID, reasonCodes: [.emptyAddress]))
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.runSelected()
    await runtime.commandPaletteController.waitForPendingDispatchForTesting()
    XCTAssertTrue(adapter.sshPrepareRequests.isEmpty)

    reader.result = .valid(edited)
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.runSelected()
    await runtime.commandPaletteController.waitForPendingDispatchForTesting()
    reader.result = .valid(later)

    let profileRequest = try XCTUnwrap(adapter.sshPrepareRequests.first)
    let profilePane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.last?.sshTerminalContext)
    XCTAssertEqual(profileRequest.launchIdentity, try SSHPaneLaunchIdentity(profile: edited))
    XCTAssertEqual(profilePane.launchIdentity, try SSHPaneLaunchIdentity(profile: edited))
    XCTAssertEqual(profileRequest.argv.arguments.prefix(2), ["-F", "/dev/null"])
    XCTAssertTrue(profileRequest.argv.arguments.contains("edited.example.com"))
    XCTAssertFalse(profileRequest.argv.arguments.contains("later.example.com"))

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "ssh.new_pane", payload: ["host": .string("manual-alias")]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    let manualRequest = try XCTUnwrap(adapter.sshPrepareRequests.last)
    XCTAssertEqual(manualRequest.launchIdentity, .manual(SSHHostIntent(rawHost: "manual-alias")))
    XCTAssertEqual(
      manualRequest.argv.arguments,
      ["-o", "SendEnv=IBUDO_REMOTE_CWD_CHANNEL", "manual-alias"]
    )
    XCTAssertFalse(manualRequest.argv.arguments.contains("-F"))
  }

  func testProcessEvidenceProjectsIntoPanePortsExitPolicyAndRedactedDiagnostics()
    async throws
  {
    let profile = try Self.privateProfile()
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: { [.valid(profile)] })
    let adapter = RuntimeLaunchBootstrapHostManagedSSHDebugAdapter()
    let traceLines = RuntimeTraceLineSink()
    let scanner = SSH09CountingLocalPortScanner()
    let runtime = try Self.runtime(
      profileRuntime: profileRuntime,
      currentProfileRead: { id in id == profile.id ? .valid(profile) : nil },
      adapter: adapter,
      traceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue),
      localPortScanner: scanner
    )

    await profileRuntime.waitForPendingLoadForTesting()
    runtime.commandPaletteController.open(
      context: runtime.currentActionContext(focusedWindowID: "window-1"))
    runtime.commandPaletteController.updateQuery("PRIVATE_DISPLAY")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.runSelected()
    await runtime.commandPaletteController.waitForPendingDispatchForTesting()

    let sshPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .sshTerminal })
    let launchRequest = try XCTUnwrap(adapter.sshPrepareRequests.first)
    XCTAssertEqual(adapter.sshPrepareRequests.count, 1)
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.sshProcessSnapshot(for: sshPane.id)?.state,
      .launching
    )

    adapter.startHostManagedSSH(for: sshPane.id)
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == sshPane.id }?
        .sshTerminalContext?.processState,
      .running
    )
    XCTAssertEqual(adapter.lifecycleCounters[sshPane.id], 1)

    var remotePane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == sshPane.id })
    remotePane.sshTerminalContext?.reportedRemoteCWD = RemoteLocation(
      authority: "PRIVATE_REMOTE_AUTHORITY",
      path: "/PRIVATE_REMOTE_PATH",
      trust: .reported
    )
    _ = runtime.workspaceTabStore.replacePaneContent(
      sshPane.id,
      with: remotePane,
      in: launchRequest.workspaceTabID
    )
    let actionContext = runtime.currentActionContext(focusedWindowID: "window-1")
    XCTAssertEqual(actionContext.selectedPane?.kind, .sshTerminal)
    XCTAssertEqual(actionContext.selectedPane?.remoteCWD, "/PRIVATE_REMOTE_PATH")

    let portOutcome = await runtime.refreshLocalPorts(reason: .manual)
    XCTAssertNil(portOutcome.request.context.localCWD)
    XCTAssertNil(portOutcome.request.context.localScanRoot)
    XCTAssertEqual(portOutcome.request.context.remoteContextState?.processState, .running)
    XCTAssertEqual(
      portOutcome.request.context.remoteContextState?.reportedRemoteCWD?.path,
      "/PRIVATE_REMOTE_PATH"
    )
    let scanCount = await scanner.callCount()
    XCTAssertEqual(scanCount, 1)

    adapter.simulateSSHExit(sshPane.id, report: .statusOnly(.exited(code: 255)))

    XCTAssertFalse(
      runtime.workspaceTabStore.selectedTab?.paneContents.contains { $0.id == sshPane.id } ?? true)
    let activity = try runtime.activityEventStore.recent(limit: 20).map(\.draft)
    XCTAssertEqual(
      activity.filter { $0.eventType == "terminal.process_exit.closed_pane" }.count,
      1
    )
    let lifecycleRecords = try traceLines.records(named: "terminal.ssh.process_state")
    let states = lifecycleRecords.compactMap {
      ($0["attributes"] as? [String: Any])?["ssh_process_state"] as? String
    }
    XCTAssertEqual(states, ["not_started", "launching", "running", "exited"])
    let exitAttributes = try XCTUnwrap(lifecycleRecords.last?["attributes"] as? [String: Any])
    XCTAssertEqual(exitAttributes["ssh_exit_disposition"] as? String, "exited")
    XCTAssertEqual(exitAttributes["exit_code"] as? String, "255")

    let diagnostics = try Self.diagnosticText(traceLines: traceLines, activity: activity)
    for sentinel in Self.privateSentinels + ["argv", "environment", "generation"] {
      XCTAssertFalse(diagnostics.contains(sentinel), sentinel)
    }
  }

  func testSaveRestoreKeepsIdentityWithoutPersistingLifecycleAndAllocatesFreshGeneration()
    async throws
  {
    let profile = try Self.profile(revision: 7, address: "saved.example.com")
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: { [.valid(profile)] })
    let freshAdapter = RecordingBootstrapTerminalRuntimeAdapter()
    let database = try StorageTestFixture.migratedDatabase()
    let runtime = try Self.runtime(
      database: database,
      profileRuntime: profileRuntime,
      currentProfileRead: { id in id == profile.id ? .valid(profile) : nil },
      adapter: freshAdapter
    )

    await profileRuntime.waitForPendingLoadForTesting()
    runtime.commandPaletteController.open(
      context: runtime.currentActionContext(focusedWindowID: "window-1"))
    runtime.commandPaletteController.updateQuery("Production")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.runSelected()
    await runtime.commandPaletteController.waitForPendingDispatchForTesting()

    let freshRequest = try XCTUnwrap(freshAdapter.sshPrepareRequests.first)
    XCTAssertEqual(freshAdapter.sshPrepareRequests.count, 1)
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.sshProcessSnapshot(for: freshRequest.paneContentID)?
        .generation,
      freshRequest.generation
    )
    runtime.sessionPersistenceCoordinator?.writeNow(reason: "ssh09.integration")
    let savedRows = try SessionStore(database: database).currentSessionRows()
    let savedPayload = try XCTUnwrap(
      savedRows.paneTabs.first { $0.kind == PaneKind.sshTerminal.rawValue }?.payload)
    XCTAssertFalse(savedPayload.contains("processState"))
    XCTAssertFalse(savedPayload.contains("generation"))
    XCTAssertFalse(savedPayload.contains("running"))

    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/tmp/ibudo-ssh09").plan(
      from: savedRows,
      restoreOnStartup: .lastSession
    )
    let plannedPane = try XCTUnwrap(
      plan.workspaces.flatMap(\.tabs).flatMap(\.paneContents)
        .first { $0.kind == .sshTerminal })
    XCTAssertEqual(plannedPane.sshTerminalContext?.launchIdentity, freshRequest.launchIdentity)
    XCTAssertEqual(plannedPane.sshTerminalContext?.processState, .notStarted)

    let restoredAdapter = RecordingBootstrapTerminalRuntimeAdapter()
    let restored = try Self.runtime(
      database: StorageTestFixture.migratedDatabase(),
      profileRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      currentProfileRead: { _ in nil },
      adapter: restoredAdapter,
      restorePlan: plan
    )
    let restoredRequest = try XCTUnwrap(restoredAdapter.sshPrepareRequests.first)
    XCTAssertEqual(restoredAdapter.sshPrepareRequests.count, 1)
    XCTAssertEqual(restoredRequest.launchIdentity, freshRequest.launchIdentity)
    XCTAssertNotEqual(restoredRequest.generation, freshRequest.generation)
    XCTAssertEqual(
      restored.terminalRuntimeRegistry.sshProcessSnapshot(for: restoredRequest.paneContentID)?
        .state,
      .launching
    )
  }
}

extension SSH09RuntimeIntegrationTests {
  private static let privateSentinels = [
    "PRIVATE_DISPLAY", "PRIVATE_HOST", "PRIVATE_USER",
    "11111111-1111-1111-1111-111111111111", "/PRIVATE_IDENTITY",
    "PRIVATE_ENV", "PRIVATE_REMOTE_AUTHORITY", "/PRIVATE_REMOTE_PATH",
    "PRIVATE_TERMINAL_OUTPUT",
  ]

  private static func runtime(
    database: AppDatabase? = nil,
    profileRuntime: SSHProfileRuntimeStore,
    currentProfileRead: @escaping @Sendable (UUID) throws -> SSHProfileReadResult?,
    adapter: TerminalRuntimeAdapter = RecordingBootstrapTerminalRuntimeAdapter(),
    traceRecorder: RuntimeTraceRecorder? = nil,
    localPortScanner: any LocalPortScanning = SSH09CountingLocalPortScanner(),
    restorePlan: SessionRestorePlan? = nil
  ) throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: try database ?? StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: traceRecorder ?? RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      sshProfileSearchRuntime: profileRuntime,
      sshCurrentProfileRead: currentProfileRead,
      restorePlan: restorePlan,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/tmp/ibudo-ssh09",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      localPortScanner: localPortScanner,
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil }
    )
  }

  private static func profile(
    id: UUID = UUID(),
    name: String = "Production",
    revision: UInt64 = 1,
    address: String,
    username: String = "deploy"
  ) throws -> SSHProfile {
    try SSHProfile(
      id: id,
      profileRevision: revision,
      displayName: name,
      address: address,
      username: username,
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: Double(revision + 1))
    )
  }

  private static func privateProfile() throws -> SSHProfile {
    try SSHProfile(
      id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
      profileRevision: 1,
      displayName: "PRIVATE_DISPLAY",
      address: "PRIVATE_HOST",
      username: "PRIVATE_USER",
      authenticationMode: .identityFile,
      identityFileReferences: [try SSHIdentityFileReference(path: "/PRIVATE_IDENTITY")],
      supportedOptions: try SSHProfileOptions(
        setEnv: [try SSHEnvironmentAssignment(name: "TOKEN", value: "PRIVATE_ENV")]
      ),
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
  }

  private static func paletteRows(_ runtime: IbudoRuntime) -> [RootSearchRow] {
    runtime.commandPaletteController.results.sections.flatMap(\.rows)
  }

  private static func profileRowID(_ profile: SSHProfile) -> String {
    "ssh-profile:\(profile.id.uuidString)"
  }

  private static func diagnosticText(
    traceLines: RuntimeTraceLineSink,
    activity: [ActivityEventDraft]
  ) throws -> String {
    let diagnosticRecords = try traceLines.records().filter { record in
      guard let name = record["name"] as? String else { return false }
      return name.hasPrefix("terminal.ssh.")
        || name.hasPrefix("terminal.process_exit.")
        || name == "terminal.lifecycle.process_exit"
    }
    let traceData = try JSONSerialization.data(
      withJSONObject: diagnosticRecords,
      options: [.sortedKeys]
    )
    return String(decoding: traceData, as: UTF8.self) + String(describing: activity)
  }
}

private final class SSH09MutableProfileLoader: @unchecked Sendable {
  private let lock = NSLock()
  private var storedResults: [SSHProfileReadResult]
  private var calls = 0

  init(results: [SSHProfileReadResult]) {
    storedResults = results
  }

  var results: [SSHProfileReadResult] {
    get { lock.withLock { storedResults } }
    set { lock.withLock { storedResults = newValue } }
  }

  var callCount: Int { lock.withLock { calls } }

  func load() throws -> [SSHProfileReadResult] {
    lock.withLock {
      calls += 1
      return storedResults
    }
  }
}

private actor SSH09CountingLocalPortScanner: LocalPortScanning {
  private var calls = 0

  func callCount() -> Int { calls }

  func scan(requestID: LocalPortRequestID?, generation: Int) async -> LocalPortSnapshot {
    calls += 1
    return LocalPortSnapshot(
      requestID: requestID,
      generation: generation,
      status: .ready,
      scannedAt: Date(timeIntervalSince1970: 1),
      freshness: LocalPortFreshness(
        refreshedAt: Date(timeIntervalSince1970: 1),
        staleAfter: 5
      )
    )
  }
}
