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
final class SSH07RuntimeIntegrationTests: XCTestCase {
  func testInitialFailureIsNotEmptyAndLaterFailureRetainsLastSafeRows() async throws {
    let profile = try Self.profile()
    let loader = SSH07ProfileLoader([
      .failure(SSH07LoaderFailure.failed),
      .success([.valid(profile)]),
      .failure(SSH07LoaderFailure.failed),
    ])
    let store = SSHProfileRuntimeStore(loadProfiles: loader.load)

    store.refresh()
    await store.waitForPendingLoadForTesting()
    XCTAssertEqual(
      store.snapshot,
      .refreshFailed(failure: .loadFailed, lastSafeSnapshot: nil)
    )

    store.refresh()
    await store.waitForPendingLoadForTesting()
    let loaded = SSHProfilesLoadedSnapshot(validProfiles: [profile], invalidProfiles: [])
    XCTAssertEqual(store.snapshot, .loaded(loaded))

    store.refresh()
    await store.waitForPendingLoadForTesting()
    XCTAssertEqual(
      store.snapshot,
      .refreshFailed(failure: .loadFailed, lastSafeSnapshot: loaded)
    )
    XCTAssertEqual(store.validProfiles, [profile])
  }

  func testLatestGenerationMapsValidAndInvalidRowsAndDropsStaleLoad() async throws {
    let stale = try Self.profile(name: "Stale")
    let current = try Self.profile(name: "Current")
    let invalidID = UUID()
    let loader = SSH07OverlappingLoader(
      first: [.valid(stale)],
      second: [
        .valid(current),
        .invalid(try SSHProfileInvalidResult(profileID: invalidID, reasonCodes: [.emptyAddress])),
        .invalid(
          try SSHProfileInvalidResult(profileID: nil, reasonCodes: [.invalidSourceIdentity])),
      ]
    )
    let store = SSHProfileRuntimeStore(loadProfiles: loader.load)

    store.refresh()
    await loader.waitForFirstLoadToStart()
    store.refresh()
    await store.waitForPendingLoadForTesting()
    loader.finishFirstLoad()
    await store.waitForAllPendingLoadsForTesting()

    XCTAssertEqual(
      store.snapshot,
      .loaded(
        SSHProfilesLoadedSnapshot(
          validProfiles: [current],
          invalidProfiles: [
            try SSHProfilesInvalidRowInput(profileID: invalidID, reasonCodes: [.emptyAddress]),
            try SSHProfilesInvalidRowInput(
              profileID: nil,
              reasonCodes: [.invalidSourceIdentity]
            ),
          ]
        ))
    )
    XCTAssertEqual(loader.callCount, 2)
  }

  func testObserversAreIndependentAndRemovable() async throws {
    let profile = try Self.profile()
    let loader = SSH07ProfileLoader([.success([.valid(profile)])])
    let store = SSHProfileRuntimeStore(loadProfiles: loader.load)
    var firstCount = 0
    var secondCount = 0
    let first = store.addObserver { firstCount += 1 }
    let second = store.addObserver { secondCount += 1 }

    store.refresh()
    await store.waitForPendingLoadForTesting()
    XCTAssertEqual(firstCount, 1)
    XCTAssertEqual(secondCount, 1)

    store.removeObserver(first)
    store.publishPaneProjection([
      .profile(profileID: profile.id, processState: .running)
    ])
    XCTAssertEqual(firstCount, 1)
    XCTAssertEqual(secondCount, 2)
    withExtendedLifetime(second) {}
  }

  func testPaneOnlyPublicationUsesAllCurrentInputsWithoutReloadingDatabase() async throws {
    let profile = try Self.profile()
    let invalidID = UUID()
    let loader = SSH07ProfileLoader([
      .success([
        .valid(profile),
        .invalid(try SSHProfileInvalidResult(profileID: invalidID, reasonCodes: [.emptyAddress])),
      ])
    ])
    let store = SSHProfileRuntimeStore(loadProfiles: loader.load)
    store.refresh()
    await store.waitForPendingLoadForTesting()

    store.publishPaneProjection([
      .profile(profileID: profile.id, processState: .launching),
      .profile(profileID: profile.id, processState: .running),
      .profile(profileID: invalidID, processState: .exited),
      .manual(processState: .running),
    ])

    let projection = try XCTUnwrap(store.panelProjection)
    XCTAssertEqual(projection.validRows.first?.processCounts.launching, 1)
    XCTAssertEqual(projection.validRows.first?.processCounts.running, 1)
    XCTAssertEqual(projection.invalidRows.first?.processCounts.exited, 1)
    let publishedStateNames = Set(
      projection.validRows.flatMap(\.processCounts.nonzeroCounts).map { $0.state.rawValue }
        + projection.invalidRows.flatMap(\.processCounts.nonzeroCounts).map { $0.state.rawValue }
    )
    XCTAssertTrue(
      publishedStateNames.isDisjoint(with: ["connected", "authenticated", "trusted", "ready"])
    )
    XCTAssertEqual(loader.callCount, 1)
  }

  func testRestorePublishesValidAndRecoverableInvalidProfilePaneCounts() async throws {
    let valid = try Self.profile(name: "Restored Valid")
    let invalidIdentity = try Self.profile(name: "Restored Invalid")
    let loader = SSH07ProfileLoader([
      .success([
        .valid(valid),
        .invalid(
          try SSHProfileInvalidResult(
            profileID: invalidIdentity.id,
            reasonCodes: [.emptyAddress]
          )),
      ])
    ])
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: loader.load)
    let tabID = WorkspaceTabID("ssh07-restore-tab")
    let validPaneID = PaneContentID("ssh07-valid-pane")
    let invalidPaneID = PaneContentID("ssh07-invalid-pane")
    let rows = try SessionRestoreFixture.rows(
      tabs: [
        SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: validPaneID)
      ],
      panes: [
        SessionRestoreFixture.panePayload(
          id: validPaneID,
          tabID: tabID,
          kind: .sshTerminal,
          terminalContext: nil,
          sshTerminalContext: SSHTerminalPaneContext(
            launchIdentity: try SSHPaneLaunchIdentity(profile: valid)
          )
        ),
        SessionRestoreFixture.panePayload(
          id: invalidPaneID,
          tabID: tabID,
          kind: .sshTerminal,
          terminalContext: nil,
          sshTerminalContext: SSHTerminalPaneContext(
            launchIdentity: try SSHPaneLaunchIdentity(profile: invalidIdentity)
          )
        ),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [validPaneID, invalidPaneID],
          slotIDs: ["ssh07-valid-slot", "ssh07-invalid-slot"]
        )
      ]
    )
    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/tmp/ibudo-ssh07").plan(
      from: rows,
      restoreOnStartup: .lastSession
    )
    _ = try Self.runtime(
      profileRuntime: profileRuntime,
      restorePlan: plan
    )
    await profileRuntime.waitForPendingLoadForTesting()

    let projection = try XCTUnwrap(profileRuntime.panelProjection)
    XCTAssertEqual(projection.validRows.first?.processCounts.totalCount, 1)
    XCTAssertEqual(projection.invalidRows.first?.processCounts.totalCount, 1)
    XCTAssertEqual(loader.callCount, 1)
  }

  func testProductionActionsUseStorageAndRefreshImmediateAndAcknowledgedConflicts() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    _ = try MigrationRunner(migrations: [
      .sshProfileSchema, .sshProfileLaunchAttemptSchema,
    ]).migrate(database)
    let profile = try Self.profile(id: UUID(), name: "Action Target")
    let storage = SSHProfileStore(database: database)
    try storage.insert(profile: profile)
    let loader = SSH07CountingStoreLoader(storage.listProfiles)
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: loader.load)
    let presentations = SSH07PresentationRecorder()
    let runtime = try Self.runtime(
      database: database,
      profileRuntime: profileRuntime,
      presentation: presentations.record
    )
    await profileRuntime.waitForPendingLoadForTesting()
    let baselineReads = loader.callCount
    let context = runtime.currentActionContext(focusedWindowID: "window-1")

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "ssh.open_create_profile_modal"),
        context: context
      ),
      .succeeded(ActionDispatchReceipt(actionID: "ssh.open_create_profile_modal"))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "ssh.edit_profile",
          payload: ["profile_id": .string(profile.id.uuidString)]
        ),
        context: context
      ),
      .succeeded(ActionDispatchReceipt(actionID: "ssh.edit_profile"))
    )
    XCTAssertEqual(presentations.requests.count, 2)

    let staleFavorite = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "ssh.set_profile_favorite",
        payload: [
          "profile_id": .string(profile.id.uuidString),
          "expected_revision": .string("2"),
          "is_favorite": .bool(true),
        ]
      ),
      context: context
    )
    guard case .failed(let favoriteFailure) = staleFavorite else {
      return XCTFail("Expected stale favorite failure")
    }
    XCTAssertEqual(favoriteFailure.diagnostic.diagnosticCode, "ssh_profile_conflict")
    await profileRuntime.waitForPendingLoadForTesting()
    XCTAssertEqual(loader.callCount, baselineReads + 1)
    guard case .valid(let unchanged) = try XCTUnwrap(storage.profile(id: profile.id)) else {
      return XCTFail("Expected valid profile")
    }
    XCTAssertFalse(unchanged.isFavorite)

    let draft = try SSHProfileActionDraftPayload.encode(
      SSHProfileEditableDraft(
        displayName: profile.displayName,
        address: profile.address,
        isFavorite: profile.isFavorite
      ))
    let staleUpdate = ActionRequest(
      id: "ssh.update_profile",
      payload: [
        "profile_id": .string(profile.id.uuidString),
        "expected_revision": .string("2"),
        "draft": .string(draft),
      ]
    )
    let first = runtime.actionDispatcher.dispatch(staleUpdate, context: context)
    guard case .requiresConfirmation(let conflict) = first else {
      return XCTFail("Expected conflict acknowledgement")
    }
    XCTAssertEqual(loader.callCount, baselineReads + 1)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        staleUpdate,
        context: context,
        confirmation: .confirmed(conflict.id)
      ),
      .succeeded(ActionDispatchReceipt(actionID: "ssh.update_profile"))
    )
    await profileRuntime.waitForPendingLoadForTesting()
    XCTAssertEqual(loader.callCount, baselineReads + 2)

    let missingID = UUID()
    let missingFavorite = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "ssh.set_profile_favorite",
        payload: [
          "profile_id": .string(missingID.uuidString),
          "expected_revision": .string("1"),
          "is_favorite": .bool(true),
        ]
      ),
      context: context
    )
    guard case .failed(let missingFavoriteFailure) = missingFavorite else {
      return XCTFail("Expected missing favorite failure")
    }
    XCTAssertEqual(missingFavoriteFailure.diagnostic.diagnosticCode, "ssh_profile_missing")
    await profileRuntime.waitForPendingLoadForTesting()
    XCTAssertEqual(loader.callCount, baselineReads + 3)

    let recovery = ActionRequest(
      id: "ssh.recover_profile",
      payload: [
        "profile_id": .string(profile.id.uuidString),
        "recovery_token": .string("AQID"),
        "draft": .string(draft),
      ]
    )
    let recoveryConflict = try Self.conflictPrompt(
      runtime.actionDispatcher.dispatch(recovery, context: context),
      message: "Expected recovery conflict"
    )
    XCTAssertEqual(loader.callCount, baselineReads + 3)
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        recovery,
        context: context,
        confirmation: .confirmed(recoveryConflict.id)
      ),
      .succeeded(ActionDispatchReceipt(actionID: "ssh.recover_profile"))
    )
    await profileRuntime.waitForPendingLoadForTesting()
    XCTAssertEqual(loader.callCount, baselineReads + 4)

    let duplicate = ActionRequest(
      id: "ssh.duplicate_profile",
      payload: [
        "profile_id": .string(profile.id.uuidString),
        "expected_revision": .string("2"),
      ]
    )
    let duplicateConflict = try Self.conflictPrompt(
      runtime.actionDispatcher.dispatch(duplicate, context: context),
      message: "Expected duplicate source revision conflict"
    )
    XCTAssertEqual(loader.callCount, baselineReads + 4)
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        duplicate,
        context: context,
        confirmation: .confirmed(duplicateConflict.id)
      ),
      .succeeded(ActionDispatchReceipt(actionID: "ssh.duplicate_profile"))
    )
    await profileRuntime.waitForPendingLoadForTesting()
    XCTAssertEqual(loader.callCount, baselineReads + 5)

    let delete = ActionRequest(
      id: "ssh.delete_profile",
      payload: [
        "profile_id": .string(profile.id.uuidString),
        "expected_revision": .string("2"),
      ]
    )
    let deletePrompt = try Self.conflictPrompt(
      runtime.actionDispatcher.dispatch(delete, context: context),
      message: "Expected delete confirmation"
    )
    let deleteConflict = try Self.conflictPrompt(
      runtime.actionDispatcher.dispatch(
        delete,
        context: context,
        confirmation: .confirmed(deletePrompt.id)
      ),
      message: "Expected delete revision conflict"
    )
    XCTAssertEqual(loader.callCount, baselineReads + 5)
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        delete,
        context: context,
        confirmation: .confirmed(deleteConflict.id)
      ),
      .succeeded(ActionDispatchReceipt(actionID: "ssh.delete_profile"))
    )
    await profileRuntime.waitForPendingLoadForTesting()
    XCTAssertEqual(loader.callCount, baselineReads + 6)
    XCTAssertEqual(try storage.listProfiles(), [.valid(profile)])
  }

  func testMutationAndSuccessfulImportPublishPanelAndOpenRootSearchObservers() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    _ = try MigrationRunner(migrations: [
      .sshProfileSchema, .sshProfileLaunchAttemptSchema,
    ]).migrate(database)
    let storage = SSHProfileStore(database: database)
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: storage.listProfiles)
    let runtime = try Self.runtime(database: database, profileRuntime: profileRuntime)
    await profileRuntime.waitForPendingLoadForTesting()

    var panelPublicationCount = 0
    let panelObservation = profileRuntime.addObserver { panelPublicationCount += 1 }
    runtime.commandPaletteController.open(
      context: runtime.currentActionContext(focusedWindowID: "window-1"))
    runtime.commandPaletteController.updateQuery("Created Runtime")
    XCTAssertFalse(Self.paletteRows(runtime).contains { $0.title == "Created Runtime" })

    let createdDraft = try SSHProfileEditableDraft(
      displayName: "Created Runtime",
      address: "created.example.com"
    )
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "ssh.create_profile",
          payload: [
            "draft": .string(try SSHProfileActionDraftPayload.encode(createdDraft))
          ]
        ),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "ssh.create_profile"))
    )
    await profileRuntime.waitForPendingLoadForTesting()
    XCTAssertTrue(
      profileRuntime.panelProjection?.validRows.contains {
        $0.profile.displayName == "Created Runtime"
      } == true)
    let created = try XCTUnwrap(
      profileRuntime.validProfiles.first {
        $0.displayName == "Created Runtime"
      })
    XCTAssertTrue(Self.paletteRows(runtime).contains { $0.id == Self.profileRowID(created) })

    let imported = try Self.profile(name: "Imported Runtime")
    runtime.commandPaletteController.updateQuery("Imported Runtime")
    XCTAssertFalse(Self.paletteRows(runtime).contains { $0.title == "Imported Runtime" })
    let coordinator = SSHImportCoordinator(
      state: SSHImportPreviewState(),
      chooseConfig: { nil },
      loadPreview: { _ in try! SSHImportPreview() },
      confirmProfiles: RuntimeLaunchBootstrap.makeSSHImportConfirmation(store: storage),
      refreshProfiles: runtime.refreshSSHProfiles
    )

    let importResult = await coordinator.confirm([imported])
    XCTAssertEqual(importResult, .succeeded(importedCount: 1))
    await profileRuntime.waitForPendingLoadForTesting()
    XCTAssertTrue(
      profileRuntime.panelProjection?.validRows.contains {
        $0.profile.displayName == "Imported Runtime"
      } == true)
    let persistedImport = try XCTUnwrap(
      profileRuntime.validProfiles.first {
        $0.displayName == "Imported Runtime"
      })
    XCTAssertTrue(
      Self.paletteRows(runtime).contains {
        $0.id == Self.profileRowID(persistedImport)
      })
    XCTAssertGreaterThanOrEqual(panelPublicationCount, 2)
    withExtendedLifetime(panelObservation) {}
  }

  func testRuntimeProjectsAllWorkspacesProcessTransitionsAndConfirmedCloseWithoutReload()
    async throws
  {
    let profile = try Self.profile(name: "Pane Target")
    let invalidID = UUID()
    let loader = SSH07ProfileLoader([
      .success([
        .valid(profile),
        .invalid(try SSHProfileInvalidResult(profileID: invalidID, reasonCodes: [.emptyAddress])),
      ])
    ])
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: loader.load)
    let reader = SSH07MutableProfileReader(.valid(profile))
    let adapter = RuntimeLaunchBootstrapHostManagedSSHDebugAdapter()
    let closePrompt = ActionConfirmationPrompt(
      id: "ssh07-running-pane-close",
      title: "Close running SSH pane",
      message: "Close the running SSH pane?",
      destructive: true
    )
    let runtime = try Self.runtime(
      profileRuntime: profileRuntime,
      profileRead: reader.read,
      adapter: adapter
    )
    await profileRuntime.waitForPendingLoadForTesting()

    try await Self.connect(profile, in: runtime)
    let baseRequest = try XCTUnwrap(adapter.sshPrepareRequests.first)
    XCTAssertEqual(profileRuntime.panelProjection?.validRows.first?.processCounts.launching, 1)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace.create", payload: ["name": .string("Feature")]),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.create"))
    )
    try await Self.connect(profile, in: runtime)
    let featureRequest = try XCTUnwrap(adapter.sshPrepareRequests.last)
    adapter.closeHandler = { paneID, reason in
      guard paneID == featureRequest.paneContentID else { return .closed(paneID) }
      switch reason {
      case .userRequested:
        return .requiresConfirmation(closePrompt)
      case .userConfirmed(closePrompt.id):
        return .closed(paneID)
      default:
        return .requiresConfirmation(closePrompt)
      }
    }
    XCTAssertNotEqual(baseRequest.workspaceTabID, featureRequest.workspaceTabID)
    XCTAssertEqual(profileRuntime.panelProjection?.validRows.first?.processCounts.launching, 2)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace_tab.create"),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create"))
    )

    adapter.startHostManagedSSH(for: featureRequest.paneContentID)
    XCTAssertEqual(profileRuntime.panelProjection?.validRows.first?.processCounts.launching, 1)
    XCTAssertEqual(profileRuntime.panelProjection?.validRows.first?.processCounts.running, 1)

    let featureContext = runtime.currentActionContext(focusedWindowID: "window-1")
    let close = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace_tab.close",
        payload: [
          "workspace_tab_id": .string(featureRequest.workspaceTabID.rawValue)
        ]
      ),
      context: featureContext
    )
    guard case .requiresConfirmation(let confirmation) = close else {
      return XCTFail("Expected running terminal close confirmation")
    }
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "workspace_tab.close",
          payload: [
            "workspace_tab_id": .string(featureRequest.workspaceTabID.rawValue)
          ]
        ),
        context: featureContext,
        confirmation: .confirmed(confirmation.id)
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close"))
    )
    XCTAssertEqual(profileRuntime.panelProjection?.validRows.first?.processCounts.launching, 1)
    XCTAssertEqual(profileRuntime.panelProjection?.validRows.first?.processCounts.running, 0)
    XCTAssertEqual(loader.callCount, 1)
  }

  func testWorkspaceCreateActivationAndDeletionRepublishAllWorkspaceCountsWithoutReload()
    async throws
  {
    let profile = try Self.profile(name: "Workspace Projection")
    let loader = SSH07CountingStoreLoader { [.valid(profile)] }
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: loader.load)
    let reader = SSH07MutableProfileReader(.valid(profile))
    let adapter = RuntimeLaunchBootstrapHostManagedSSHDebugAdapter()
    let runtime = try Self.runtime(
      profileRuntime: profileRuntime,
      profileRead: reader.read,
      adapter: adapter
    )
    await profileRuntime.waitForPendingLoadForTesting()

    try await Self.connect(profile, in: runtime)
    XCTAssertEqual(profileRuntime.panelProjection?.validRows.first?.processCounts.totalCount, 1)
    var publicationCount = 0
    let publicationObservation = profileRuntime.addObserver { publicationCount += 1 }

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace.create", payload: ["name": .string("Feature")]),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.create"))
    )
    let afterCreate = publicationCount
    XCTAssertEqual(afterCreate, 0)

    try await Self.connect(profile, in: runtime)
    XCTAssertEqual(profileRuntime.panelProjection?.validRows.first?.processCounts.totalCount, 2)
    let afterPaneCreate = publicationCount
    XCTAssertGreaterThan(afterPaneCreate, afterCreate)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace.select", payload: ["workspace_id": .string("base")]),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.select"))
    )
    let afterActivation = publicationCount
    XCTAssertEqual(afterActivation, afterPaneCreate)
    XCTAssertEqual(profileRuntime.panelProjection?.validRows.first?.processCounts.totalCount, 2)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "workspace.delete",
          payload: ["workspace_id": .string("workspace-1")]
        ),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.delete"))
    )
    XCTAssertEqual(publicationCount, afterActivation + 1)
    XCTAssertEqual(profileRuntime.panelProjection?.validRows.first?.processCounts.totalCount, 1)
    XCTAssertEqual(loader.callCount, 1)
    withExtendedLifetime(publicationObservation) {}
  }

  func testAcceptedProfileRecencySuccessRefreshesWhileManualAndUnavailableDoNotRecord()
    async throws
  {
    let profile = try Self.profile(name: "Recency Success")
    let loader = SSH07CountingStoreLoader { [.valid(profile)] }
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: loader.load)
    let reader = SSH07MutableProfileReader(.valid(profile))
    let scheduler = SSH07OperationScheduler()
    let recency = SSH07RecencyRecorder(.succeeded(SSHProfileMutationAcknowledgement()))
    let timestamp = Date(timeIntervalSince1970: 2_468)
    let runtime = try Self.runtime(
      profileRuntime: profileRuntime,
      profileRead: reader.read,
      launchAttemptClock: { timestamp },
      launchAttemptScheduler: scheduler.schedule,
      recordLaunchAttempt: recency.record
    )
    await profileRuntime.waitForPendingLoadForTesting()

    try await Self.connect(profile, in: runtime)
    XCTAssertTrue(recency.attempts.isEmpty)
    scheduler.runAll()
    await profileRuntime.waitForPendingLoadForTesting()
    XCTAssertEqual(recency.attempts, [SSH07LaunchAttempt(profileID: profile.id, at: timestamp)])
    XCTAssertEqual(loader.callCount, 2)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "ssh.new_pane", payload: ["host": .string("manual.example.com")]),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "ssh.new_pane"))
    )
    scheduler.runAll()
    XCTAssertEqual(recency.attempts.count, 1)

    reader.result = nil
    try await Self.connect(profile, in: runtime)
    scheduler.runAll()
    XCTAssertEqual(recency.attempts.count, 1)
  }

  func testAcceptedProfilePaneRecordsRecencyAndFailureKeepsPaneWithBoundedDiagnostic()
    async throws
  {
    let sentinelID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    let profile = try Self.profile(id: sentinelID, name: "PRIVATE_PROFILE_SENTINEL")
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: { [.valid(profile)] })
    let reader = SSH07MutableProfileReader(.valid(profile))
    let scheduler = SSH07OperationScheduler()
    let recency = SSH07RecencyRecorder(.failed(.transactionFailed))
    let diagnostics = SSH07LaunchDiagnosticRecorder()
    let timestamp = Date(timeIntervalSince1970: 1_234)
    let runtime = try Self.runtime(
      profileRuntime: profileRuntime,
      profileRead: reader.read,
      launchAttemptClock: { timestamp },
      launchAttemptScheduler: scheduler.schedule,
      recordLaunchAttempt: recency.record,
      recordLaunchAttemptDiagnostic: diagnostics.record
    )
    await profileRuntime.waitForPendingLoadForTesting()

    try await Self.connect(profile, in: runtime)
    let profilePaneCount = runtime.workspaceStore.workspaces
      .flatMap { $0.tabStore.tabs }
      .flatMap(\.paneContents)
      .filter { $0.kind == .sshTerminal }.count
    XCTAssertEqual(profilePaneCount, 1)
    XCTAssertTrue(recency.attempts.isEmpty)

    scheduler.runAll()
    XCTAssertEqual(recency.attempts, [SSH07LaunchAttempt(profileID: profile.id, at: timestamp)])
    XCTAssertEqual(diagnostics.records.count, 1)
    XCTAssertEqual(diagnostics.records.first?.failureCode, .transactionFailed)
    XCTAssertEqual(
      runtime.workspaceStore.workspaces.flatMap { $0.tabStore.tabs }
        .flatMap(\.paneContents).filter { $0.kind == .sshTerminal }.count,
      1
    )
    let diagnosticText = String(describing: diagnostics.records)
    XCTAssertFalse(diagnosticText.contains(profile.id.uuidString))
    XCTAssertFalse(diagnosticText.contains(profile.displayName))

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "ssh.new_pane", payload: ["host": .string("manual.example.com")]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    scheduler.runAll()
    XCTAssertEqual(recency.attempts.count, 1)

    reader.result = nil
    try await Self.connect(profile, in: runtime)
    scheduler.runAll()
    XCTAssertEqual(recency.attempts.count, 1)
  }

  static func connect(_ profile: SSHProfile, in runtime: IbudoRuntime) async throws {
    runtime.commandPaletteController.open(
      context: runtime.currentActionContext(focusedWindowID: "window-1"))
    runtime.commandPaletteController.updateQuery(profile.displayName)
    runtime.commandPaletteController.runSelected()
    await runtime.commandPaletteController.waitForPendingDispatchForTesting()
  }

  static func paletteRows(_ runtime: IbudoRuntime) -> [RootSearchRow] {
    runtime.commandPaletteController.results.sections.flatMap(\.rows)
  }

  static func profileRowID(_ profile: SSHProfile) -> String {
    "ssh-profile:\(profile.id.uuidString)"
  }

  private static func conflictPrompt(
    _ result: ActionDispatchResult,
    message: String
  ) throws -> ActionConfirmationPrompt {
    guard case .requiresConfirmation(let prompt) = result else {
      XCTFail(message)
      throw SSH07TestFailure.missingPrompt
    }
    return prompt
  }

  static func runtime(
    database: AppDatabase? = nil,
    profileRuntime: SSHProfileRuntimeStore,
    profileRead: (@Sendable (UUID) throws -> SSHProfileReadResult?)? = nil,
    presentation:
      @escaping @Sendable (SSHProfileActionPresentationRequest) ->
      SSHProfileActionEffectResult = { _ in .unavailable },
    adapter: TerminalRuntimeAdapter = RecordingBootstrapTerminalRuntimeAdapter(),
    launchAttemptClock: @escaping @MainActor @Sendable () -> Date = { Date() },
    launchAttemptScheduler: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = {
      $0()
    },
    recordLaunchAttempt: (
      @Sendable (UUID, Date) throws ->
        SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement>
    )? = nil,
    recordLaunchAttemptDiagnostic: @escaping @Sendable (SSHProfileLaunchAttemptDiagnostic) -> Void =
      {
        _ in
      },
    restorePlan: SessionRestorePlan? = nil,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    importOpenSSHConfig:
      @escaping @MainActor @Sendable (ActionContextSnapshot) -> ActionDispatchResult = { _ in
        .unavailable(
          ActionUnavailable(
            reason: "SSH import runtime is not available.",
            diagnosticCode: "missing_ssh_import_runtime"
          ))
      }
  ) throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: try database ?? StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: runtimeTraceRecorder ?? RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      importOpenSSHConfig: importOpenSSHConfig,
      sshProfileSearchRuntime: profileRuntime,
      sshCurrentProfileRead: profileRead,
      sshProfileActionPresentation: presentation,
      sshLaunchAttemptClock: launchAttemptClock,
      sshLaunchAttemptScheduler: launchAttemptScheduler,
      sshRecordLaunchAttempt: recordLaunchAttempt,
      sshLaunchAttemptDiagnosticRecorder: recordLaunchAttemptDiagnostic,
      restorePlan: restorePlan,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/tmp/ibudo-ssh07",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace"),
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil }
    )
  }

  static func profile(
    id: UUID = UUID(),
    name: String = "Production"
  ) throws -> SSHProfile {
    try SSHProfile(
      id: id,
      displayName: name,
      address: "host.example.com",
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
  }
}

final class SSH07CountingStoreLoader: @unchecked Sendable {
  private let lock = NSLock()
  private let operation: @Sendable () throws -> [SSHProfileReadResult]
  private var calls = 0

  init(_ operation: @escaping @Sendable () throws -> [SSHProfileReadResult]) {
    self.operation = operation
  }

  var callCount: Int { lock.withLock { calls } }

  func load() throws -> [SSHProfileReadResult] {
    lock.withLock { calls += 1 }
    return try operation()
  }
}

final class SSH07PresentationRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var storedRequests: [SSHProfileActionPresentationRequest] = []
  var requests: [SSHProfileActionPresentationRequest] { lock.withLock { storedRequests } }

  func record(_ request: SSHProfileActionPresentationRequest) -> SSHProfileActionEffectResult {
    lock.withLock { storedRequests.append(request) }
    return .succeeded
  }
}

final class SSH07MutableProfileReader: @unchecked Sendable {
  private let lock = NSLock()
  private var storedResult: SSHProfileReadResult?

  init(_ result: SSHProfileReadResult?) {
    storedResult = result
  }

  var result: SSHProfileReadResult? {
    get { lock.withLock { storedResult } }
    set { lock.withLock { storedResult = newValue } }
  }

  func read(_ id: UUID) -> SSHProfileReadResult? {
    lock.withLock {
      guard storedResult?.profileID == id else { return nil }
      return storedResult
    }
  }
}

struct SSH07LaunchAttempt: Equatable {
  let profileID: UUID
  let at: Date
}

final class SSH07RecencyRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private let outcome: SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement>
  private var storedAttempts: [SSH07LaunchAttempt] = []

  init(_ outcome: SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement>) {
    self.outcome = outcome
  }

  var attempts: [SSH07LaunchAttempt] { lock.withLock { storedAttempts } }

  func record(
    _ profileID: UUID,
    _ at: Date
  ) -> SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> {
    lock.withLock { storedAttempts.append(SSH07LaunchAttempt(profileID: profileID, at: at)) }
    return outcome
  }
}

final class SSH07OperationScheduler: @unchecked Sendable {
  private let lock = NSLock()
  private var operations: [@Sendable () -> Void] = []

  func schedule(_ operation: @escaping @Sendable () -> Void) {
    lock.withLock { operations.append(operation) }
  }

  func runAll() {
    let pending = lock.withLock {
      let pending = operations
      operations.removeAll()
      return pending
    }
    pending.forEach { $0() }
  }

  var pendingCount: Int {
    lock.withLock { operations.count }
  }
}

private final class SSH07LaunchDiagnosticRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var storedRecords: [SSHProfileLaunchAttemptDiagnostic] = []
  var records: [SSHProfileLaunchAttemptDiagnostic] { lock.withLock { storedRecords } }

  func record(_ diagnostic: SSHProfileLaunchAttemptDiagnostic) {
    lock.withLock { storedRecords.append(diagnostic) }
  }
}

extension SSHProfileReadResult {
  fileprivate var profileID: UUID? {
    switch self {
    case .valid(let profile): profile.id
    case .invalid(let invalid): invalid.profileID
    }
  }
}

private enum SSH07LoaderFailure: Error {
  case failed
}

private enum SSH07TestFailure: Error {
  case missingPrompt
}

private final class SSH07ProfileLoader: @unchecked Sendable {
  private let lock = NSLock()
  private var results: [Result<[SSHProfileReadResult], Error>]
  private var calls = 0

  init(_ results: [Result<[SSHProfileReadResult], Error>]) {
    self.results = results
  }

  var callCount: Int { lock.withLock { calls } }

  func load() throws -> [SSHProfileReadResult] {
    try lock.withLock {
      calls += 1
      return try results.removeFirst().get()
    }
  }
}

private final class SSH07OverlappingLoader: @unchecked Sendable {
  private let lock = NSLock()
  private let finishFirst = DispatchSemaphore(value: 0)
  private let first: [SSHProfileReadResult]
  private let second: [SSHProfileReadResult]
  private var calls = 0
  private var firstLoadStarted = false
  private var firstLoadWaiters: [CheckedContinuation<Void, Never>] = []

  init(first: [SSHProfileReadResult], second: [SSHProfileReadResult]) {
    self.first = first
    self.second = second
  }

  var callCount: Int { lock.withLock { calls } }

  func load() -> [SSHProfileReadResult] {
    let call = lock.withLock {
      calls += 1
      return calls
    }
    guard call == 1 else { return second }
    let waiters = lock.withLock {
      firstLoadStarted = true
      defer { firstLoadWaiters.removeAll() }
      return firstLoadWaiters
    }
    waiters.forEach { $0.resume() }
    finishFirst.wait()
    return first
  }

  func waitForFirstLoadToStart() async {
    await withCheckedContinuation { continuation in
      let resumeImmediately = lock.withLock {
        guard !firstLoadStarted else { return true }
        firstLoadWaiters.append(continuation)
        return false
      }
      if resumeImmediately {
        continuation.resume()
      }
    }
  }

  func finishFirstLoad() {
    finishFirst.signal()
  }
}
