import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import XCTest

@MainActor
final class AppShellSSHImportTests: XCTestCase {
  func testDiagnosticErrorCodesAreFiniteAndKnown() {
    XCTAssertEqual(
      Set(SSHImportBoundedErrorCode.allCases.map(\.rawValue)),
      ["unreadable_root", "invalid_root", "resource_limit_exceeded", "confirmation_failed"])
  }

  func testProductionConfirmationPersistsImmutablePreviewProjectionWithSentinelPreserved()
    async throws
  {
    let databaseURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).appendingPathExtension("sqlite")
    let database = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let store = SSHProfileStore(database: database)
    let sentinel = try profile(name: "existing-sentinel")
    try store.insert(profile: sentinel)
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ssh-import-\(UUID().uuidString)")
    try """
    Host accepted
      HostName accepted.example.com
    Host warned
      HostName warned.example.com
      PermitLocalCommand yes
      LocalCommand echo ready
    """.write(to: root, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: root) }
    let state = SSHImportPreviewState()
    let coordinator = SSHImportCoordinator(
      state: state,
      chooseConfig: { root },
      loadPreview: OpenSSHConfigImporter().preview(rootURL:),
      confirmProfiles: RuntimeLaunchBootstrap.makeSSHImportConfirmation(store: store)
    )

    _ = coordinator.beginImport()
    await coordinator.waitForImportForTesting()
    let preview = try XCTUnwrap(state.preview)
    let previewIDs = Set(
      preview.outcomes.compactMap { outcome -> UUID? in
        switch outcome {
        case .accepted(let candidate): candidate.profile.id
        case .warned(let candidate): candidate.profile.id
        case .rejected: nil
        }
      })
    for outcome in preview.outcomes {
      guard case .warned(let candidate) = outcome else { continue }
      state.setExecutableRiskAcknowledged(candidate.profile.id, acknowledged: true)
      XCTAssertTrue(state.setWarnedSelected(candidate.profile.id, selected: true))
    }
    try "Host changed\n  HostName changed.example.com\n".write(
      to: root, atomically: true, encoding: .utf8)
    let mutatedSource = try Data(contentsOf: root)

    await state.confirm(using: coordinator.confirm)

    XCTAssertEqual(try Data(contentsOf: root), mutatedSource)
    let reopenedStore = SSHProfileStore(database: try AppDatabase.open(at: databaseURL))
    let persisted = try reopenedStore.listProfiles().compactMap { result -> SSHProfile? in
      guard case .valid(let profile) = result else { return nil }
      return profile
    }
    XCTAssertEqual(persisted.map(\.displayName), ["existing-sentinel", "accepted", "warned"])
    XCTAssertEqual(persisted[0], sentinel)
    XCTAssertTrue(Set(persisted.dropFirst().map(\.id)).isDisjoint(with: previewIDs))
    XCTAssertEqual(persisted[1].createdAt, persisted[2].createdAt)
    XCTAssertEqual(persisted[1].updatedAt, persisted[2].updatedAt)
  }

  func testProductionConfirmationZeroSelectionDoesNotWrite() async throws {
    let databaseURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).appendingPathExtension("sqlite")
    let database = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let store = SSHProfileStore(database: database)
    let sentinel = try profile(name: "existing")
    try store.insert(profile: sentinel)

    let result = await RuntimeLaunchBootstrap.makeSSHImportConfirmation(store: store)([])

    XCTAssertEqual(result, .succeeded(importedCount: 0))
    XCTAssertEqual(try store.listProfiles(), [.valid(sentinel)])
  }

  func testProfileSearchRuntimePublishesOnlyValidRowsAndRefreshReadsOnce() async throws {
    let valid = try profile(name: "valid")
    let invalid = try SSHProfileInvalidResult(
      profileID: UUID(), reasonCodes: [.emptyAddress])
    let loader = SSHProfileLoaderRecorder(results: [.valid(valid), .invalid(invalid)])
    let runtime = SSHProfileRuntimeStore(loadProfiles: loader.load)

    runtime.refresh()
    await runtime.waitForPendingLoadForTesting()

    XCTAssertEqual(runtime.validProfiles, [valid])
    XCTAssertEqual(loader.callCount, 1)
    XCTAssertFalse(loader.calledOnMainThread)

    runtime.refresh()
    await runtime.waitForPendingLoadForTesting()
    XCTAssertEqual(loader.callCount, 2)
  }

  func testProfileSearchRuntimeDiscardsOlderGenerationReleasedAfterNewerGeneration() async throws {
    let older = try profile(name: "older")
    let newer = try profile(name: "newer")
    let olderStarted = expectation(description: "older profile load started")
    let newerStarted = expectation(description: "newer profile load started")
    let loader = ControlledSSHProfileLoader(
      results: [[.valid(older)], [.valid(newer)]],
      started: [olderStarted, newerStarted]
    )
    let runtime = SSHProfileRuntimeStore(loadProfiles: loader.load)
    var publications: [[SSHProfile]] = []
    let observation = runtime.addObserver { publications.append(runtime.validProfiles) }

    runtime.refresh()
    await fulfillment(of: [olderStarted], timeout: 10)
    runtime.refresh()
    await fulfillment(of: [newerStarted], timeout: 10)

    loader.releaseLoad(at: 1)
    await runtime.waitForPendingLoadForTesting()

    XCTAssertEqual(runtime.validProfiles, [newer])
    XCTAssertEqual(publications, [[newer]])

    loader.releaseLoad(at: 0)
    await runtime.waitForAllPendingLoadsForTesting()

    XCTAssertEqual(runtime.validProfiles, [newer])
    XCTAssertEqual(publications, [[newer]])
    withExtendedLifetime(observation) {}
  }

  func testImportConfirmationRefreshesProfilesOnlyAfterSuccess() async throws {
    var refreshCount = 0
    for result in [
      SSHImportConfirmationResult.succeeded(importedCount: 0),
      .cancelled,
      .failure(.confirmationFailed),
    ] {
      let coordinator = SSHImportCoordinator(
        state: SSHImportPreviewState(),
        chooseConfig: { nil },
        loadPreview: { _ in try! SSHImportPreview() },
        confirmProfiles: { _ in result },
        refreshProfiles: { refreshCount += 1 }
      )

      _ = await coordinator.confirm([])
    }

    XCTAssertEqual(refreshCount, 1)
  }

  func testProductionDiagnosticEmissionPersistsOnlyAllowedAggregateMetadata() async throws {
    let databaseURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).appendingPathExtension("sqlite")
    let database = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let activityStore = ActivityEventStore(database: database)
    let lines = TraceLines()
    let traceRecorder = RuntimeTraceRecorder(lineSink: lines.append)
    let sentinels = [
      "PRIVATE_DISPLAY", "PRIVATE_ADDRESS", "PRIVATE_USER", "PRIVATE_TAG",
      "11111111-1111-1111-1111-111111111111", "22222222-2222-2222-2222-222222222222",
      "/private/identity", "/private/source", "PRIVATE_CONTENT", "PRIVATE_ENV",
      "PRIVATE_COMMAND",
    ]
    let profileID = try XCTUnwrap(UUID(uuidString: sentinels[4]))
    let credentialID = try XCTUnwrap(UUID(uuidString: sentinels[5]))
    let profile = try SSHProfile(
      id: profileID, displayName: sentinels[0], address: sentinels[1], username: sentinels[2],
      authenticationMode: .identityFile,
      identityFileReferences: [try SSHIdentityFileReference(path: sentinels[6])],
      supportedOptions: try SSHProfileOptions(
        setEnv: [try SSHEnvironmentAssignment(name: "TOKEN", value: sentinels[9])],
        permitLocalCommand: .yes, localCommand: sentinels[10]),
      credentialLinks: [
        SSHProfileCredentialLink(
          purpose: .loginPassword, credentialID: SSHCredentialID(credentialID))
      ],
      tags: [sentinels[3]],
      sourceProvenance: SSHProfileSourceProvenance(
        sourceID: sentinels[7], hostSelector: sentinels[8],
        declaration: try SSHSourceSpan(sourceID: sentinels[7], startLine: 1, endLine: 2),
        importerVersion: 1),
      createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 1))
    let preview = try SSHImportPreview(outcomes: [
      .warned(
        try SSHImportWarnedCandidate(
          profile: profile, reasonCodes: [.localCommandExecution]))
    ])
    let state = SSHImportPreviewState()
    let emit: @MainActor @Sendable (SSHImportDiagnostic) -> Void = { diagnostic in
      RuntimeLaunchBootstrap.recordSSHImportDiagnostic(
        diagnostic, runtimeTraceRecorder: traceRecorder, activityEventStore: activityStore)
    }
    let coordinator = SSHImportCoordinator(
      state: state, chooseConfig: { URL(fileURLWithPath: sentinels[7]) },
      loadPreview: { _ in preview }, confirmProfiles: { _ in .failure(.confirmationFailed) },
      recordDiagnostic: emit)
    _ = coordinator.beginImport()
    await coordinator.waitForImportForTesting()
    coordinator.cancel()
    emit(
      SSHImportDiagnostic(
        operation: "preview", result: "failed",
        acceptedCount: SSHImportLimits.maxPreviewOutcomes,
        warnedCount: 1, rejectedCount: 2, selectedCount: 0,
        sourceFileCount: SSHImportLimits.maxDistinctFiles,
        durationBucket: "under_1s", boundedErrorCode: .unreadableRoot))

    let traces = lines.values
    let events = try activityStore.recent(limit: 3)
    let allowed = Set([
      "operation", "result", "accepted_count", "warned_count", "rejected_count",
      "selected_count", "source_file_count", "duration_bucket", "bounded_error_code",
    ])
    XCTAssertEqual(traces.count, 3)
    XCTAssertEqual(events.count, 3)
    let cancelledEvent = try XCTUnwrap(
      events.first { event in
        event.draft.metadata["result"] == .string("cancelled")
      })
    XCTAssertEqual(cancelledEvent.draft.status, .blocked)
    for event in events {
      XCTAssertEqual(
        Set(event.draft.metadata.keys), allowed.union(["producer_kind", "producer_instance"]))
      XCTAssertEqual(event.draft.metadata["producer_kind"], .string("client"))
    }
    for trace in traces {
      let json = try XCTUnwrap(
        JSONSerialization.jsonObject(with: Data(trace.utf8)) as? [String: Any])
      let attributes = try XCTUnwrap(json["attributes"] as? [String: Any])
      XCTAssertEqual(Set(attributes.keys), allowed)
    }
    let persistedDiagnostics = traces.joined() + String(describing: events.map(\.draft))
    for sentinel in sentinels { XCTAssertFalse(persistedDiagnostics.contains(sentinel)) }
    let reopenedEvents = try ActivityEventStore(
      database: AppDatabase.open(at: databaseURL)
    ).recent(limit: 3)
    let storedRows = String(describing: reopenedEvents.map(\.draft))
    for sentinel in sentinels { XCTAssertFalse(storedRows.contains(sentinel)) }
  }

  func testShortcutPaletteIncludesSSHImportForAppKitMainWindowContext() throws {
    let context = ActionContextSnapshot(focusedWindowID: "18488")
    let registry = try ActionRegistry.builtIns(
      sshActions: SSHActionHandlers(
        importOpenSSHConfigAvailability: { _, context in
          RuntimeLaunchBootstrap.isMainWindowSSHImportContext(context)
            ? .available
            : .unavailable(
              ActionUnavailable(
                reason: "SSH import is available from the main window.",
                diagnosticCode: "ssh_import_requires_main_window"))
        }
      ))
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    let rows = source.rows(
      context: RootSearchContext(
        capturedActionContext: context,
        activeContexts: [.workspace],
        paletteOpen: true))

    XCTAssertTrue(rows.contains { $0.actionID == "ssh.import_openssh_config" })
  }

  func testSSHImportRoutingAcceptsCurrentMainWindowContexts() {
    XCTAssertTrue(
      RuntimeLaunchBootstrap.isMainWindowSSHImportContext(
        ActionContextSnapshot(focusedWindowID: "main-window")))
    XCTAssertTrue(
      RuntimeLaunchBootstrap.isMainWindowSSHImportContext(
        ActionContextSnapshot(focusedWindowID: "18488")))
    XCTAssertFalse(
      RuntimeLaunchBootstrap.isMainWindowSSHImportContext(
        ActionContextSnapshot(focusedWindowID: "detached-window")))
    XCTAssertFalse(
      RuntimeLaunchBootstrap.isMainWindowSSHImportContext(ActionContextSnapshot()))
  }

  func testCancelledConfirmationRetainsPreviewWithoutFailurePresentation() async throws {
    let accepted = try profile(name: "retained")
    let state = SSHImportPreviewState()
    state.present(
      try SSHImportPreview(outcomes: [
        .accepted(try SSHImportAcceptedCandidate(profile: accepted))
      ]))

    await state.confirm { _ in .cancelled }

    XCTAssertTrue(state.isPresented)
    XCTAssertEqual(state.selectedProfiles, [accepted])
    XCTAssertEqual(state.confirmationResult, .cancelled)
    XCTAssertNil(state.confirmationFailureMessage)
    XCTAssertFalse(state.isConfirming)
  }

  func testCancellingInFlightImportPublishesNothingAndAllowsFreshImport() async throws {
    let preview = try SSHImportPreview(outcomes: [
      .accepted(try SSHImportAcceptedCandidate(profile: profile(name: "fresh")))
    ])
    let gate = MultiImportGate(preview: preview)
    let state = SSHImportPreviewState()
    var diagnostics: [SSHImportDiagnostic] = []
    let coordinator = SSHImportCoordinator(
      state: state,
      chooseConfig: { URL(fileURLWithPath: "/tmp/config") },
      loadPreview: { url in await gate.load(url) },
      confirmProfiles: { _ in .cancelled },
      recordDiagnostic: { diagnostics.append($0) })

    _ = coordinator.beginImport()
    await gate.waitForCallCount(1)
    coordinator.cancel()
    await gate.finish(call: 0)
    await Task.yield()
    XCTAssertNil(state.preview)
    XCTAssertEqual(diagnostics.map(\.result), ["cancelled"])

    _ = coordinator.beginImport()
    await gate.waitForCallCount(2)
    await gate.finish(call: 1)
    await coordinator.waitForImportForTesting()
    XCTAssertEqual(state.preview, preview)
    XCTAssertEqual(diagnostics.map(\.result), ["cancelled", "succeeded"])
  }

  func testImportCoordinatorCancellationDoesNotInvokeImporterOrPublishPreview() async throws {
    let state = SSHImportPreviewState()
    let importCount = ValueRecorder<URL>()
    let coordinator = SSHImportCoordinator(
      state: state,
      chooseConfig: { nil },
      loadPreview: { url in
        await importCount.append(url)
        return try! SSHImportPreview()
      },
      confirmProfiles: { _ in .failure(.confirmationFailed) }
    )

    let result = coordinator.beginImport()
    await Task.yield()

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "ssh.import_openssh_config")))
    let capturedImportCount = await importCount.count()
    XCTAssertEqual(capturedImportCount, 0)
    XCTAssertNil(state.preview)
  }

  func testImportCoordinatorForwardsExactURLAndKeepsMainActorResponsive() async throws {
    let selectedURL = URL(fileURLWithPath: "/tmp/custom-ssh-root")
    let expected = try profile(name: "captured")
    let preview = try SSHImportPreview(outcomes: [
      .accepted(try SSHImportAcceptedCandidate(profile: expected))
    ])
    let gate = ImportGate(preview: preview)
    let state = SSHImportPreviewState()
    let coordinator = SSHImportCoordinator(
      state: state,
      chooseConfig: { selectedURL },
      loadPreview: { url in await gate.load(url) },
      confirmProfiles: { _ in .failure(.confirmationFailed) }
    )

    _ = coordinator.beginImport()
    await gate.waitUntilStarted()
    var mainActorProgressed = false
    await MainActor.run { mainActorProgressed = true }

    XCTAssertTrue(mainActorProgressed)
    let receivedURL = await gate.receivedURL()
    XCTAssertEqual(receivedURL, selectedURL)
    XCTAssertNil(state.preview)

    await gate.finish()
    await coordinator.waitForImportForTesting()

    XCTAssertEqual(state.preview, preview)
    XCTAssertEqual(state.selectedProfiles, [expected])
  }

  func testImportCoordinatorConfirmsImmutableProjectionWithoutRereadingSource() async throws {
    let accepted = try profile(name: "immutable")
    let preview = try SSHImportPreview(outcomes: [
      .accepted(try SSHImportAcceptedCandidate(profile: accepted))
    ])
    let state = SSHImportPreviewState()
    let imported = ValueRecorder<[SSHProfile]>()
    let coordinator = SSHImportCoordinator(
      state: state,
      chooseConfig: { URL(fileURLWithPath: "/tmp/config") },
      loadPreview: { _ in preview },
      confirmProfiles: { profiles in
        await imported.append(profiles)
        return .succeeded(importedCount: profiles.count)
      }
    )

    _ = coordinator.beginImport()
    await coordinator.waitForImportForTesting()
    await state.confirm(using: coordinator.confirm)

    let importedProfiles = await imported.values()
    XCTAssertEqual(importedProfiles, [[accepted]])
    XCTAssertEqual(state.confirmationResult, .succeeded(importedCount: 1))
  }

  func testImportDiagnosticsContainOnlyBoundedAggregateMetadata() async throws {
    let sentinel = "PRIVATE_SENTINEL"
    let accepted = try profile(name: sentinel, localCommand: "echo \(sentinel)")
    let preview = try SSHImportPreview(outcomes: [
      .warned(
        try SSHImportWarnedCandidate(
          profile: accepted, reasonCodes: [.localCommandExecution])),
      .rejected(
        try SSHImportRejection(
          location: SSHSourceSpan(
            sourceID: "/private/\(sentinel)/config", startLine: 1, endLine: 1),
          reasonCodes: [.includeUnavailable])),
    ])
    let state = SSHImportPreviewState()
    var diagnostics: [SSHImportDiagnostic] = []
    let coordinator = SSHImportCoordinator(
      state: state,
      chooseConfig: { URL(fileURLWithPath: "/private/\(sentinel)/config") },
      loadPreview: { _ in preview },
      confirmProfiles: { _ in .failure(.confirmationFailed) },
      recordDiagnostic: { diagnostics.append($0) }
    )

    _ = coordinator.beginImport()
    await coordinator.waitForImportForTesting()

    let diagnostic = try XCTUnwrap(diagnostics.first)
    XCTAssertEqual(diagnostic.operation, "preview")
    XCTAssertEqual(diagnostic.result, "succeeded")
    XCTAssertEqual(diagnostic.acceptedCount, 0)
    XCTAssertEqual(diagnostic.warnedCount, 1)
    XCTAssertEqual(diagnostic.rejectedCount, 1)
    XCTAssertEqual(diagnostic.sourceFileCount, 2)
    XCTAssertLessThanOrEqual(diagnostic.sourceFileCount, SSHImportLimits.maxDistinctFiles)
    XCTAssertFalse(String(describing: diagnostic).contains(sentinel))
    XCTAssertFalse(String(describing: diagnostic).contains("/private/"))
  }

  func testExecutableCommandAcknowledgementCopyStatesExecutionRisk() {
    let copy = SSHImportPreviewView.executableRiskAcknowledgement

    XCTAssertTrue(copy.contains("LocalCommand"))
    XCTAssertTrue(copy.contains("ProxyCommand"))
    XCTAssertTrue(copy.contains("locally before connection"))
    XCTAssertTrue(copy.contains("locally after connection"))
  }

  func testProxyCommandImportRequiresExplicitSelectionAndAcknowledgement() throws {
    let profile = try SSHProfile(
      displayName: "Proxy host", address: "host",
      supportedOptions: SSHProfileOptions(proxyCommand: "coder ssh --stdio %h"),
      createdAt: .now, updatedAt: .now)
    let preview = try SSHImportPreview(outcomes: [
      .warned(try SSHImportWarnedCandidate(
        profile: profile, reasonCodes: [.proxyCommandExecution]))
    ])
    let state = SSHImportPreviewState()
    state.present(preview)
    XCTAssertTrue(state.selectedProfiles.isEmpty)
    XCTAssertFalse(state.setWarnedSelected(profile.id, selected: true))
    state.setExecutableRiskAcknowledged(profile.id, acknowledged: true)
    XCTAssertTrue(state.setWarnedSelected(profile.id, selected: true))
    XCTAssertEqual(state.selectedProfiles.map(\.id), [profile.id])
  }

  func testPreviewDefaultsAcceptedOnWarnedOffAndRejectedNeverSelectable() throws {
    let accepted = try profile(name: "accepted")
    let warned = try profile(name: "warned", localCommand: "notify-send ready")
    let preview = try SSHImportPreview(outcomes: [
      .accepted(try SSHImportAcceptedCandidate(profile: accepted)),
      .warned(
        try SSHImportWarnedCandidate(
          profile: warned, reasonCodes: [.localCommandExecution])),
      .rejected(
        try SSHImportRejection(
          location: SSHSourceSpan(sourceID: "included.conf", startLine: 4, endLine: 5),
          reasonCodes: [.includeUnavailable])),
    ])
    let state = SSHImportPreviewState()

    state.present(preview)

    XCTAssertEqual(state.acceptedCount, 1)
    XCTAssertEqual(state.warnedCount, 1)
    XCTAssertEqual(state.rejectedCount, 1)
    XCTAssertEqual(state.selectedProfiles, [accepted])
    XCTAssertFalse(state.setWarnedSelected(warned.id, selected: true))
    state.setExecutableRiskAcknowledged(warned.id, acknowledged: true)
    XCTAssertEqual(state.selectedProfiles, [accepted])
    XCTAssertTrue(state.setWarnedSelected(warned.id, selected: true))
    XCTAssertEqual(state.selectedProfiles, [accepted, warned])
    state.setAcceptedSelected(accepted.id, selected: false)
    XCTAssertEqual(state.selectedProfiles, [warned])
  }

  func testConfirmUsesExactImmutableProjectionAndZeroSelectionIsNoOpResult() async throws {
    let accepted = try profile(name: "accepted")
    let state = SSHImportPreviewState()
    state.present(
      try SSHImportPreview(outcomes: [
        .accepted(try SSHImportAcceptedCandidate(profile: accepted))
      ]))
    state.setAcceptedSelected(accepted.id, selected: false)
    var received: [[SSHProfile]] = []

    await state.confirm { profiles in
      received.append(profiles)
      return .succeeded(importedCount: profiles.count)
    }

    XCTAssertEqual(received, [[]])
    XCTAssertEqual(state.confirmationResult, .succeeded(importedCount: 0))
    XCTAssertFalse(state.isPresented)
  }

  func testCandidateSummaryBoundsSupportedOptionsWithoutExposingRawLocalCommand() throws {
    let sentinel = "SECRET_COMMAND_" + String(repeating: "x", count: 1_000)
    let profile = try profile(
      name: "options",
      localCommand: sentinel,
      identitiesOnly: .yes,
      addKeysToAgent: .confirm,
      setEnv: [
        try SSHEnvironmentAssignment(name: "FIRST", value: String(repeating: "a", count: 1_000)),
        try SSHEnvironmentAssignment(name: "SECOND", value: "secret"),
      ],
      identityFileCount: 2
    )

    let summary = SSHImportCandidateSummary(profile: profile)

    XCTAssertLessThanOrEqual(summary.destination.count, 512)
    XCTAssertLessThanOrEqual(summary.supportedOptions.count, 512)
    XCTAssertTrue(summary.supportedOptions.contains("Authentication: identity file"))
    XCTAssertTrue(summary.supportedOptions.contains("Identity files: 2"))
    XCTAssertTrue(summary.supportedOptions.contains("IdentitiesOnly: yes"))
    XCTAssertTrue(summary.supportedOptions.contains("AddKeysToAgent: confirm"))
    XCTAssertTrue(summary.supportedOptions.contains("SetEnv: 2 (FIRST, SECOND)"))
    XCTAssertTrue(summary.supportedOptions.contains("PermitLocalCommand: yes"))
    XCTAssertTrue(summary.supportedOptions.contains("LocalCommand: present (executes locally)"))
    XCTAssertFalse(summary.supportedOptions.contains(sentinel))
    XCTAssertFalse(summary.supportedOptions.contains("secret"))
  }

  func testConfirmationGatesReentryAndUsesFiniteFailurePresentation() async throws {
    let state = SSHImportPreviewState()
    state.present(try SSHImportPreview())
    let gate = ConfirmationGate()

    let first = Task { await state.confirm(using: gate.confirm) }
    await gate.waitUntilStarted()
    XCTAssertTrue(state.isConfirming)
    await state.confirm(using: gate.confirm)
    XCTAssertEqual(gate.callCount, 1)
    gate.finish(.failure(.confirmationFailed))
    await first.value

    XCTAssertFalse(state.isConfirming)
    XCTAssertTrue(state.isPresented)
    XCTAssertEqual(state.confirmationFailureMessage, "SSH profiles could not be imported.")
    XCTAssertLessThanOrEqual(state.confirmationFailureMessage?.count ?? .max, 512)
  }

  func testPresentIsIgnoredDuringConfirmationAndStaleCompletionCannotDismissReplacement()
    async throws
  {
    let original = try profile(name: "original")
    let replacement = try profile(name: "replacement")
    let state = SSHImportPreviewState()
    state.present(
      try SSHImportPreview(outcomes: [
        .accepted(try SSHImportAcceptedCandidate(profile: original))
      ]))
    let gate = ConfirmationGate()

    let confirmation = Task { await state.confirm(using: gate.confirm) }
    await gate.waitUntilStarted()
    state.present(
      try SSHImportPreview(outcomes: [
        .accepted(try SSHImportAcceptedCandidate(profile: replacement))
      ]))

    XCTAssertEqual(state.selectedProfiles, [original])
    XCTAssertTrue(state.isConfirming)
    gate.finish(.failure(.confirmationFailed))
    await confirmation.value
    XCTAssertEqual(state.selectedProfiles, [original])
    XCTAssertTrue(state.isPresented)
    XCTAssertFalse(state.isConfirming)
  }

  func testDismissInvalidatesOldSuccessAndFailureCompletionsAfterReplacement() async throws {
    for result in [
      SSHImportConfirmationResult.succeeded(importedCount: 1),
      SSHImportConfirmationResult.failure(.confirmationFailed),
    ] {
      let original = try profile(name: "old-\(result)")
      let replacement = try profile(name: "new-\(result)")
      let state = SSHImportPreviewState()
      state.present(
        try SSHImportPreview(outcomes: [
          .accepted(try SSHImportAcceptedCandidate(profile: original))
        ]))
      let gate = ConfirmationGate()
      let confirmation = Task { await state.confirm(using: gate.confirm) }
      await gate.waitUntilStarted()

      state.dismiss()
      state.present(
        try SSHImportPreview(outcomes: [
          .accepted(try SSHImportAcceptedCandidate(profile: replacement))
        ]))
      gate.finish(result)
      await confirmation.value

      XCTAssertTrue(state.isPresented)
      XCTAssertEqual(state.selectedProfiles, [replacement])
      XCTAssertFalse(state.isConfirming)
      XCTAssertNil(state.confirmationResult)
      XCTAssertNil(state.confirmationFailureMessage)
    }
  }

  func testCancelClearsOnlyTransientPreview() throws {
    let state = SSHImportPreviewState()
    state.present(try SSHImportPreview())

    state.dismiss()

    XCTAssertFalse(state.isPresented)
    XCTAssertNil(state.preview)
    XCTAssertTrue(state.selectedProfiles.isEmpty)
  }

  func testMissingRootRootFailureAndRecoverableRejectionsRemainBounded() throws {
    let missingRoot = SSHImportPreviewState()
    missingRoot.present(try SSHImportPreview())
    XCTAssertEqual(missingRoot.acceptedCount, 0)
    XCTAssertNil(missingRoot.rootFailureMessage)

    let failedRoot = SSHImportPreviewState()
    failedRoot.present(try SSHImportPreview(rootFailure: .unreadableRoot))
    XCTAssertNotNil(failedRoot.rootFailureMessage)
    XCTAssertLessThanOrEqual(failedRoot.rootFailureMessage?.count ?? .max, 512)
    XCTAssertTrue(failedRoot.selectedProfiles.isEmpty)

    let accepted = try profile(name: "independent")
    let warned = try profile(name: "warned-independent", localCommand: "echo ready")
    let recoverable = SSHImportPreviewState()
    recoverable.present(
      try SSHImportPreview(outcomes: [
        .rejected(
          try SSHImportRejection(
            location: SSHSourceSpan(sourceID: "blocked.conf", startLine: 1, endLine: 1),
            reasonCodes: [.includeUnavailable, .resourceLimitExceeded])),
        .rejected(
          try SSHImportRejection(
            location: SSHSourceSpan(sourceID: "values.conf", startLine: 4, endLine: 6),
            reasonCodes: [.invalidSetEnv, .invalidPort, .unsupportedOption])),
        .accepted(try SSHImportAcceptedCandidate(profile: accepted)),
        .warned(
          try SSHImportWarnedCandidate(
            profile: warned, reasonCodes: [.localCommandExecution])),
      ]))
    XCTAssertEqual(recoverable.selectedProfiles, [accepted])
    XCTAssertEqual(recoverable.warnedCount, 1)
    XCTAssertEqual(recoverable.rejectedCount, 2)
    XCTAssertFalse(recoverable.setWarnedSelected(warned.id, selected: true))
    recoverable.setExecutableRiskAcknowledged(warned.id, acknowledged: true)
    XCTAssertTrue(recoverable.setWarnedSelected(warned.id, selected: true))
    XCTAssertEqual(recoverable.selectedProfiles, [accepted, warned])
    guard case .rejected(let includeFailure) = recoverable.preview?.outcomes[0],
      case .rejected(let valueFailure) = recoverable.preview?.outcomes[1]
    else {
      return XCTFail("Expected preserved rejections")
    }
    XCTAssertEqual(includeFailure.location.sourceID, "blocked.conf")
    XCTAssertEqual(includeFailure.reasonCodes, [.includeUnavailable, .resourceLimitExceeded])
    XCTAssertEqual(valueFailure.location.startLine, 4)
    XCTAssertEqual(valueFailure.reasonCodes, [.invalidSetEnv, .invalidPort, .unsupportedOption])
  }

  private func profile(
    name: String,
    localCommand: String? = nil,
    identitiesOnly: SSHYesNo? = nil,
    addKeysToAgent: SSHAddKeysToAgentValue? = nil,
    setEnv: [SSHEnvironmentAssignment] = [],
    identityFileCount: Int = 0
  ) throws -> SSHProfile {
    let options = try SSHProfileOptions(
      identitiesOnly: identitiesOnly,
      addKeysToAgent: addKeysToAgent,
      setEnv: setEnv,
      permitLocalCommand: localCommand == nil ? nil : .yes,
      localCommand: localCommand
    )
    let declaration = try SSHSourceSpan(sourceID: "config", startLine: 1, endLine: 2)
    let contribution = try SSHSourceSpan(sourceID: "included", startLine: 7, endLine: 8)
    return try SSHProfile(
      id: UUID(),
      displayName: name,
      address: "\(name).example.com",
      authenticationMode: identityFileCount == 0 ? .agentOrDefault : .identityFile,
      identityFileReferences: try (0..<identityFileCount).map {
        try SSHIdentityFileReference(path: "/private/key-\($0)")
      },
      supportedOptions: options,
      sourceProvenance: SSHProfileSourceProvenance(
        sourceID: "config",
        hostSelector: name,
        declaration: declaration,
        contributingSpans: [contribution],
        importerVersion: 1
      ),
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1)
    )
  }

  private func migratedSSHDatabase() throws -> AppDatabase {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).appendingPathExtension("sqlite")
    let database = try AppDatabase.open(at: url)
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    return database
  }
}

private final class TraceLines: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String] = []
  var values: [String] { lock.withLock { storage } }
  func append(_ line: String) { lock.withLock { storage.append(line) } }
}

private final class SSHProfileLoaderRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private let results: [SSHProfileReadResult]
  private var calls = 0
  private var didCallOnMainThread = false

  init(results: [SSHProfileReadResult]) {
    self.results = results
  }

  var callCount: Int { lock.withLock { calls } }
  var calledOnMainThread: Bool { lock.withLock { didCallOnMainThread } }

  func load() throws -> [SSHProfileReadResult] {
    lock.withLock {
      calls += 1
      didCallOnMainThread = didCallOnMainThread || Thread.isMainThread
    }
    return results
  }
}

private final class ControlledSSHProfileLoader: @unchecked Sendable {
  private let condition = NSCondition()
  private let results: [[SSHProfileReadResult]]
  private let started: [XCTestExpectation]
  private var releasedLoads: Set<Int> = []
  private var calls = 0

  init(results: [[SSHProfileReadResult]], started: [XCTestExpectation]) {
    self.results = results
    self.started = started
  }

  func load() throws -> [SSHProfileReadResult] {
    condition.lock()
    let index = calls
    calls += 1
    condition.unlock()

    started[index].fulfill()

    condition.lock()
    while !releasedLoads.contains(index) {
      condition.wait()
    }
    condition.unlock()
    return results[index]
  }

  func releaseLoad(at index: Int) {
    condition.lock()
    releasedLoads.insert(index)
    condition.broadcast()
    condition.unlock()
  }
}

private actor ImportGate {
  private let preview: SSHImportPreview
  private var url: URL?
  private var continuation: CheckedContinuation<Void, Never>?

  init(preview: SSHImportPreview) {
    self.preview = preview
  }

  func load(_ url: URL) async -> SSHImportPreview {
    self.url = url
    await withCheckedContinuation { continuation = $0 }
    return preview
  }

  func waitUntilStarted() async {
    while url == nil { await Task.yield() }
  }

  func receivedURL() -> URL? { url }

  func finish() {
    continuation?.resume()
    continuation = nil
  }
}

private actor MultiImportGate {
  private let preview: SSHImportPreview
  private var callCount = 0
  private var continuations: [CheckedContinuation<Void, Never>?] = []

  init(preview: SSHImportPreview) { self.preview = preview }

  func load(_ url: URL) async -> SSHImportPreview {
    callCount += 1
    let index = callCount - 1
    continuations.append(nil)
    await withCheckedContinuation { continuations[index] = $0 }
    return preview
  }

  func waitForCallCount(_ expected: Int) async {
    while callCount < expected { await Task.yield() }
  }

  func finish(call index: Int) {
    continuations[index]?.resume()
    continuations[index] = nil
  }
}

private actor ValueRecorder<Value: Sendable> {
  private var recorded: [Value] = []

  func append(_ value: Value) { recorded.append(value) }
  func count() -> Int { recorded.count }
  func values() -> [Value] { recorded }
}

@MainActor
private final class ConfirmationGate {
  private(set) var callCount = 0
  private var continuation: CheckedContinuation<SSHImportConfirmationResult, Never>?

  func confirm(_ profiles: [SSHProfile]) async -> SSHImportConfirmationResult {
    callCount += 1
    return await withCheckedContinuation { continuation = $0 }
  }

  func waitUntilStarted() async {
    while callCount == 0 { await Task.yield() }
  }

  func finish(_ result: SSHImportConfirmationResult) {
    continuation?.resume(returning: result)
    continuation = nil
  }
}
