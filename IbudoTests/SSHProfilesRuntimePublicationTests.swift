import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

#if !IBUDO_COMPONENT_TESTS
@testable import Ibudo
#endif
@testable import IbudoAppShell

@MainActor
final class SSHProfilesRuntimePublicationTests: XCTestCase {
  func testViewObservationInvalidatesForDatabaseAndPanePublicationsUntilCancelled() async throws {
    let profileID = UUID()
    let initialProfile = try Self.profile(id: profileID, name: "Initial")
    let updatedProfile = try Self.profile(id: profileID, name: "Updated")
    let loader = SSHProfilesMountedProfileLoader([.valid(initialProfile)])
    let store = SSHProfileRuntimeStore(loadProfiles: loader.load)
    store.refresh()
    await store.waitForPendingLoadForTesting()
    let invalidationState = SSHProfilesRuntimeInvalidationState()
    let observation = SSHProfileRuntimeViewObservation(
      store: store,
      invalidationState: invalidationState
    )
    XCTAssertEqual(invalidationState.revision, 0)

    let loadBaseline = loader.callCount
    store.publishPaneProjection([
      .profile(profileID: profileID, processState: .running)
    ])
    XCTAssertEqual(invalidationState.revision, 1)
    XCTAssertEqual(store.panelProjection?.validRows.first?.processCounts.running, 1)
    XCTAssertEqual(loader.callCount, loadBaseline)

    loader.results = [.valid(updatedProfile)]
    store.refresh()
    await store.waitForPendingLoadForTesting()
    XCTAssertEqual(invalidationState.revision, 2)
    XCTAssertEqual(
      store.panelProjection?.validRows.first?.profile.displayName,
      "Updated"
    )

    observation.cancel()
    let revisionAfterCancellation = invalidationState.revision
    store.publishPaneProjection([])
    XCTAssertEqual(invalidationState.revision, revisionAfterCancellation)
    withExtendedLifetime(observation) {}
  }

  func testDatabaseAndPaneObserversReceiveOnlyTheirPublicationKinds() async throws {
    let profile = try Self.profile()
    let store = SSHProfileRuntimeStore(loadProfiles: { [.valid(profile)] })
    var databasePublications = 0
    var panePublications = 0
    var panelPublications = 0
    let database = store.addObserver(for: [.databaseSnapshot]) {
      databasePublications += 1
    }
    let pane = store.addObserver(for: [.paneProjection]) {
      panePublications += 1
    }
    let panel = store.addObserver {
      panelPublications += 1
    }

    store.refresh()
    await store.waitForPendingLoadForTesting()
    store.publishPaneProjection([])
    store.publishPaneProjection([
      .profile(profileID: profile.id, processState: .launching)
    ])
    store.publishPaneProjection([
      .profile(profileID: profile.id, processState: .launching)
    ])
    store.publishPaneProjection([
      .profile(profileID: profile.id, processState: .running)
    ])

    XCTAssertEqual(databasePublications, 1)
    XCTAssertEqual(panePublications, 2)
    XCTAssertEqual(panelPublications, 3)
    withExtendedLifetime([database, pane, panel]) {}
  }

  func testSubscriptionsAreIndependentExplicitlyRemovableAndCancelledOnDeinit() throws {
    let profile = try Self.profile()
    let store = SSHProfileRuntimeStore(loadProfiles: { [.valid(profile)] })
    var firstPublications = 0
    var secondPublications = 0
    var transientPublications = 0
    let first = store.addObserver { firstPublications += 1 }
    let second = store.addObserver { secondPublications += 1 }
    weak var releasedSubscription: SSHProfileRuntimeObservation?

    do {
      let transient = store.addObserver { transientPublications += 1 }
      releasedSubscription = transient
      store.publishPaneProjection([
        .profile(profileID: profile.id, processState: .launching)
      ])
      XCTAssertEqual(transientPublications, 1)
    }
    XCTAssertNil(releasedSubscription)

    store.removeObserver(first)
    store.publishPaneProjection([
      .profile(profileID: profile.id, processState: .running)
    ])

    XCTAssertEqual(firstPublications, 1)
    XCTAssertEqual(secondPublications, 2)
    XCTAssertEqual(transientPublications, 1)
    withExtendedLifetime(second) {}
  }

  func testProductionPaletteRetainsDatabaseObservationAndReleasesItWithRuntime() async throws {
    let profile = try Self.profile()
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: { [.valid(profile)] })
    let traceLines = RuntimeTraceLineSink()
    var runtime: IbudoRuntime? = try SSHProfilesRuntimeIntegrationTests.runtime(
      profileRuntime: profileRuntime,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue)
    )
    await profileRuntime.waitForPendingLoadForTesting()
    try await waitForPaletteStartup(in: XCTUnwrap(runtime))
    weak let releasedController = runtime?.commandPaletteController
    runtime?.commandPaletteController.open(
      context: runtime?.currentActionContext(focusedWindowID: "window-1")
        ?? ActionContextSnapshot()
    )
    await runtime?.commandPaletteController.waitForPendingSearchForTesting()
    let baselineSearches = try traceLines.records(named: "palette.search.initial").count

    profileRuntime.publishPaneProjection([
      .profile(profileID: profile.id, processState: .running)
    ])
    XCTAssertEqual(
      try traceLines.records(named: "palette.search.initial").count,
      baselineSearches
    )
    profileRuntime.refresh()
    await profileRuntime.waitForPendingLoadForTesting()
    await runtime?.commandPaletteController.waitForPendingSearchForTesting()
    XCTAssertEqual(
      try traceLines.records(named: "palette.search.initial").count,
      baselineSearches + 1
    )

    runtime = nil
    let releaseDeadline = ContinuousClock.now.advanced(by: .seconds(10))
    while releasedController != nil && ContinuousClock.now < releaseDeadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertNil(releasedController)
    profileRuntime.refresh()
    await profileRuntime.waitForPendingLoadForTesting()
    XCTAssertEqual(
      try traceLines.records(named: "palette.search.initial").count,
      baselineSearches + 1
    )
  }

  func testObservedSessionLayoutPublishesDirectProfilePaneMutationWithoutReload() async throws {
    let profile = try Self.profile()
    let loader = SSHProfilesCountingStoreLoader { [.valid(profile)] }
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: loader.load)
    let runtime = try SSHProfilesRuntimeIntegrationTests.runtime(profileRuntime: profileRuntime)
    await profileRuntime.waitForPendingLoadForTesting()
    var panePublications = 0
    let observation = profileRuntime.addObserver(for: [.paneProjection]) {
      panePublications += 1
    }

    guard
      case .created = runtime.selectedWorkspaceTabStore.createSSHTerminalPane(
        launchIdentity: try SSHPaneLaunchIdentity(profile: profile)
      )
    else {
      return XCTFail("Expected direct profile pane creation")
    }
    XCTAssertEqual(profileRuntime.panelProjection?.validRows.first?.processCounts.totalCount, 0)

    runtime.recordObservedSessionLayoutMutation(reason: "pane.layout.geometry")

    XCTAssertEqual(profileRuntime.panelProjection?.validRows.first?.processCounts.notStarted, 1)
    XCTAssertEqual(panePublications, 1)
    XCTAssertEqual(loader.callCount, 1)
    withExtendedLifetime(observation) {}
  }

  func testDeletingProfileRemovesRowButRetainsImmutableProfilePane() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let profile = try Self.profile()
    let storage = SSHProfileStore(database: database)
    try storage.insert(profile: profile)
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: storage.listProfiles)
    let runtime = try SSHProfilesRuntimeIntegrationTests.runtime(
      database: database,
      profileRuntime: profileRuntime
    )
    await profileRuntime.waitForPendingLoadForTesting()
    try await SSHProfilesRuntimeIntegrationTests.connect(profile, in: runtime)
    let request = ActionRequest(
      id: "ssh.delete_profile",
      payload: [
        "profile_id": .string(profile.id.uuidString),
        "expected_revision": .string("1"),
      ]
    )
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    guard
      case .requiresConfirmation(let prompt) =
        try await runtime.actionDispatcher.dispatchAsync(request, context: context)
    else {
      return XCTFail("Expected delete confirmation")
    }

    let deleted = try await runtime.actionDispatcher.dispatchAsync(
      request,
      context: context,
      confirmation: .confirmed(prompt.id)
    )
    XCTAssertEqual(deleted, .succeeded(ActionDispatchReceipt(actionID: "ssh.delete_profile")))
    await profileRuntime.waitForPendingLoadForTesting()

    XCTAssertTrue(profileRuntime.validProfiles.isEmpty)
    XCTAssertTrue(try storage.listProfiles().isEmpty)
    var retainedProfilePaneCount = 0
    for workspace in runtime.workspaceStore.workspaces {
      for tab in workspace.tabStore.tabs {
        for pane in tab.paneContents {
          guard let context = pane.sshTerminalContext,
            case .profile(let profileID, _, _) = context.launchIdentity,
            profileID == profile.id
          else { continue }
          retainedProfilePaneCount += 1
        }
      }
    }
    XCTAssertEqual(retainedProfilePaneCount, 1)
    XCTAssertTrue(profileRuntime.panelProjection?.validRows.isEmpty == true)
  }

  func testAcceptedRecencyPersistsAfterLaunchFailureExit() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let profile = try Self.profile()
    let storage = SSHProfileStore(database: database)
    try storage.insert(profile: profile)
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: storage.listProfiles)
    let adapter = RuntimeLaunchBootstrapHostManagedSSHDebugAdapter()
    let scheduler = SSHProfilesOperationScheduler()
    let timestamp = Date(timeIntervalSince1970: 12_345)
    let runtime = try SSHProfilesRuntimeIntegrationTests.runtime(
      database: database,
      profileRuntime: profileRuntime,
      adapter: adapter,
      launchAttemptClock: { timestamp },
      launchAttemptScheduler: scheduler.schedule
    )
    await profileRuntime.waitForPendingLoadForTesting()

    try await SSHProfilesRuntimeIntegrationTests.connect(profile, in: runtime)
    scheduler.runAll()
    await profileRuntime.waitForPendingLoadForTesting()
    let request = try XCTUnwrap(adapter.sshPrepareRequests.first)
    adapter.startHostManagedSSH(for: request.paneContentID)
    adapter.simulateSSHExit(
      request.paneContentID,
      report: .statusOnly(.exited(code: 42))
    )
    await Task.yield()

    guard case .valid(let persisted) = try XCTUnwrap(storage.listProfiles().first) else {
      return XCTFail("Expected persisted profile")
    }
    XCTAssertEqual(persisted.lastLaunchAttemptAt, timestamp)
  }

  func testProductionPostDispatchPublishesOnlyDatabaseChangesForNonLayoutActions()
    async throws
  {
    let database = try StorageTestFixture.migratedDatabase()
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let profile = try SSHProfilesRuntimeIntegrationTests.profile(name: "Existing")
    let storage = SSHProfileStore(database: database)
    try storage.insert(profile: profile)
    let loader = SSHProfilesCountingStoreLoader(storage.listProfiles)
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: loader.load)
    let presentations = SSHProfilesPresentationRecorder()
    let scheduler = SSHProfilesOperationScheduler()
    let traceLines = RuntimeTraceLineSink()
    let cancelImport = SSHImportCoordinator(
      state: SSHImportPreviewState(),
      chooseConfig: { nil },
      loadPreview: { _ in try! SSHImportPreview() },
      confirmProfiles: { _ in .cancelled },
      refreshProfiles: profileRuntime.refresh
    )
    let failedImport = SSHImportCoordinator(
      state: SSHImportPreviewState(),
      chooseConfig: { nil },
      loadPreview: { _ in try! SSHImportPreview() },
      confirmProfiles: { _ in .failure(.confirmationFailed) },
      refreshProfiles: profileRuntime.refresh
    )
    let runtime = try SSHProfilesRuntimeIntegrationTests.runtime(
      database: database,
      profileRuntime: profileRuntime,
      presentation: presentations.record,
      launchAttemptScheduler: scheduler.schedule,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue),
      importOpenSSHConfig: { _ in cancelImport.beginImport() }
    )
    await profileRuntime.waitForPendingLoadForTesting()
    try await waitForPaletteStartup(in: runtime)
    let baselineLoads = loader.callCount
    var databasePublications = 0
    var panePublications = 0
    let databaseObservation = profileRuntime.addObserver(for: [.databaseSnapshot]) {
      databasePublications += 1
    }
    let paneObservation = profileRuntime.addObserver(for: [.paneProjection]) {
      panePublications += 1
    }
    runtime.commandPaletteController.open(
      context: runtime.currentActionContext(focusedWindowID: "window-1"))
    runtime.commandPaletteController.updateQuery("Existing")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    let baselineSearches = try traceLines.records(named: "palette.search").count
    let context = runtime.currentActionContext(focusedWindowID: "main-window")

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "ssh.open_create_profile_modal"),
        context: context
      ),
      .succeeded(ActionDispatchReceipt(actionID: "ssh.open_create_profile_modal"))
    )
    let edited = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(
        id: "ssh.edit_profile",
        payload: ["profile_id": .string(profile.id.uuidString)]
      ),
      context: context
    )
    XCTAssertEqual(edited, .succeeded(ActionDispatchReceipt(actionID: "ssh.edit_profile")))
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "ssh.import_openssh_config"),
        context: context
      ),
      .succeeded(ActionDispatchReceipt(actionID: "ssh.import_openssh_config"))
    )
    let cancelledResult = await cancelImport.confirm([])
    XCTAssertEqual(cancelledResult, .cancelled)
    let failedResult = await failedImport.confirm([])
    XCTAssertEqual(
      failedResult,
      .failure(.confirmationFailed)
    )
    XCTAssertEqual(loader.callCount, baselineLoads)
    XCTAssertEqual(databasePublications, 0)
    XCTAssertEqual(panePublications, 0)
    XCTAssertEqual(scheduler.pendingCount, 0)

    let draft = try SSHProfileEditableDraft(
      displayName: "Created",
      address: "created.example.com"
    )
    let created = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(
        id: "ssh.create_profile",
        payload: [
          "draft": .string(try SSHProfileActionDraftPayload.encode(draft))
        ]
      ),
      context: context
    )
    XCTAssertEqual(created, .succeeded(ActionDispatchReceipt(actionID: "ssh.create_profile")))
    await profileRuntime.waitForPendingLoadForTesting()
    await runtime.commandPaletteController.waitForPendingSearchForTesting()

    XCTAssertEqual(presentations.requests.count, 2)
    XCTAssertEqual(loader.callCount, baselineLoads + 1)
    XCTAssertEqual(databasePublications, 1)
    XCTAssertEqual(panePublications, 0)
    XCTAssertEqual(scheduler.pendingCount, 0)
    XCTAssertEqual(
      try traceLines.records(named: "palette.search").count,
      baselineSearches + 1
    )
    withExtendedLifetime([databaseObservation, paneObservation]) {}
  }

  private func waitForPaletteStartup(in runtime: IbudoRuntime) async throws {
    await runtime.waitForPendingCommandUsageLoad()
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    while runtime.snippetsLoadState == .loading && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(runtime.snippetsLoadState, .idle)
  }

  func testProductionPaneLifecyclePublishesExactChangesWithoutDatabaseReload()
    async throws
  {
    let database = try StorageTestFixture.migratedDatabase()
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let profile = try SSHProfilesRuntimeIntegrationTests.profile(name: "Lifecycle")
    let storage = SSHProfileStore(database: database)
    try storage.insert(profile: profile)
    let loader = SSHProfilesCountingStoreLoader(storage.listProfiles)
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: loader.load)
    let adapter = RuntimeLaunchBootstrapHostManagedSSHDebugAdapter()
    let scheduler = SSHProfilesOperationScheduler()
    let traceLines = RuntimeTraceLineSink()
    let runtime = try SSHProfilesRuntimeIntegrationTests.runtime(
      database: database,
      profileRuntime: profileRuntime,
      adapter: adapter,
      launchAttemptScheduler: scheduler.schedule,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue)
    )
    await profileRuntime.waitForPendingLoadForTesting()
    let baselineLoads = loader.callCount
    var databasePublications = 0
    var panePublications = 0
    let databaseObservation = profileRuntime.addObserver(for: [.databaseSnapshot]) {
      databasePublications += 1
    }
    let paneObservation = profileRuntime.addObserver(for: [.paneProjection]) {
      panePublications += 1
    }

    try await SSHProfilesRuntimeIntegrationTests.connect(profile, in: runtime)
    XCTAssertEqual(panePublications, 1)
    XCTAssertEqual(scheduler.pendingCount, 1)
    let request = try XCTUnwrap(adapter.sshPrepareRequests.first)
    try await waitForPaletteStartup(in: runtime)
    await runtime.waitForPendingCommandUsageWrites()
    runtime.commandPaletteController.open(
      context: runtime.currentActionContext(focusedWindowID: "window-1"))
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    func readySearchCount() throws -> Int {
      try traceLines.records(named: "palette.search.publication").count {
        ($0["attributes"] as? [String: Any])?["search.phase"] as? String == "ready"
      }
    }
    let baselineSearches = try readySearchCount()

    adapter.startHostManagedSSH(for: request.paneContentID)
    XCTAssertEqual(panePublications, 2)
    XCTAssertEqual(try readySearchCount(), baselineSearches)
    adapter.simulateSSHExit(
      request.paneContentID,
      report: .statusOnly(.exited(code: 42))
    )
    // Closing the pane refreshes the palette context synchronously. The local file
    // index can refresh it again once the remaining pane's search root is available.
    XCTAssertEqual(try readySearchCount(), baselineSearches + 1)
    // Let any database reload the exit started finish before asserting there was none.
    await profileRuntime.waitForAllPendingLoadsForTesting()

    XCTAssertEqual(panePublications, 4)
    XCTAssertEqual(databasePublications, 0)
    XCTAssertEqual(loader.callCount, baselineLoads)
    XCTAssertEqual(scheduler.pendingCount, 1)
    withExtendedLifetime([databaseObservation, paneObservation]) {}
  }

  private static func profile(
    id: UUID = UUID(),
    name: String = "Publication"
  ) throws -> SSHProfile {
    try SSHProfile(
      id: id,
      displayName: name,
      address: "publication.example.com",
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
  }
}

private final class SSHProfilesMountedProfileLoader: @unchecked Sendable {
  private let lock = NSLock()
  private var storedResults: [SSHProfileReadResult]
  private var calls = 0

  init(_ results: [SSHProfileReadResult]) {
    storedResults = results
  }

  var results: [SSHProfileReadResult] {
    get { lock.withLock { storedResults } }
    set { lock.withLock { storedResults = newValue } }
  }

  var callCount: Int { lock.withLock { calls } }

  func load() -> [SSHProfileReadResult] {
    lock.withLock {
      calls += 1
      return storedResults
    }
  }
}
