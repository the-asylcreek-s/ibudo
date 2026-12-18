import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import XCTest

@MainActor
final class AppShellSSHImportTests: XCTestCase {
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
        loadPreview: { SSHImportPreview() },
        confirmAliases: { _ in result },
        refreshProfiles: { refreshCount += 1 }
      )

      _ = await coordinator.confirm([])
    }

    XCTAssertEqual(refreshCount, 1)
  }

  func testProductionDiagnosticEmissionRecordsOnlyAllowedAggregateMetadata() async throws {
    let activityStore = InMemoryActivityEventSink()
    let lines = TraceLines()
    let traceRecorder = RuntimeTraceRecorder(lineSink: lines.append)
    let sentinels = ["PRIVATE_ALIAS", "/private/source"]
    let preview = SSHImportPreview(aliases: [
      SSHImportAlias(
        alias: sentinels[0], sourceFile: sentinels[1], line: 7, alreadyImported: false)
    ])
    let state = SSHImportPreviewState()
    let emit: @MainActor @Sendable (SSHImportDiagnostic) -> Void = { diagnostic in
      RuntimeLaunchBootstrap.recordSSHImportDiagnostic(
        diagnostic, runtimeTraceRecorder: traceRecorder, activityEventStore: activityStore)
    }
    let coordinator = SSHImportCoordinator(
      state: state, loadPreview: { preview },
      confirmAliases: { _ in .failure(.confirmationFailed) }, recordDiagnostic: emit)
    _ = coordinator.beginImport()
    await coordinator.waitForImportForTesting()
    coordinator.cancel()
    emit(
      SSHImportDiagnostic(
        operation: "preview", result: "failed",
        aliasCount: SSHImportLimits.maxAliases, newCount: 1, selectedCount: 0,
        durationBucket: "under_1s", boundedErrorCode: .unreadableRoot))

    let traces = lines.values
    let events = try activityStore.recent(limit: 3)
    let allowed = Set([
      "operation", "result", "alias_count", "new_count", "selected_count", "duration_bucket",
      "bounded_error_code",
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
    let state = SSHImportPreviewState()
    state.present(SSHImportPreview(aliases: [alias("retained")]))

    await state.confirm { _ in .cancelled }

    XCTAssertTrue(state.isPresented)
    XCTAssertEqual(state.selectedAliasList, ["retained"])
    XCTAssertEqual(state.confirmationResult, .cancelled)
    XCTAssertNil(state.confirmationFailureMessage)
    XCTAssertFalse(state.isConfirming)
  }

  func testCancellingInFlightImportPublishesNothingAndAllowsFreshImport() async throws {
    let preview = SSHImportPreview(aliases: [alias("fresh")])
    let gate = MultiImportGate(preview: preview)
    let state = SSHImportPreviewState()
    var diagnostics: [SSHImportDiagnostic] = []
    let coordinator = SSHImportCoordinator(
      state: state,
      loadPreview: { await gate.load() },
      confirmAliases: { _ in .cancelled },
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

  func testBeginImportLoadsWithoutChoosingAFileAndKeepsMainActorResponsive() async throws {
    let preview = SSHImportPreview(aliases: [alias("captured"), alias("old", imported: true)])
    let gate = ImportGate(preview: preview)
    let state = SSHImportPreviewState()
    let coordinator = SSHImportCoordinator(
      state: state,
      loadPreview: { await gate.load() },
      confirmAliases: { _ in .failure(.confirmationFailed) }
    )

    _ = coordinator.beginImport()
    await gate.waitUntilStarted()
    var mainActorProgressed = false
    await MainActor.run { mainActorProgressed = true }

    XCTAssertTrue(mainActorProgressed)
    XCTAssertNil(state.preview)

    await gate.finish()
    await coordinator.waitForImportForTesting()

    XCTAssertEqual(state.preview, preview)
    XCTAssertEqual(state.selectedAliasList, ["captured"])
  }

  func testImportCoordinatorConfirmsOnlySelectedNewAliases() async throws {
    let preview = SSHImportPreview(aliases: [
      alias("web1"), alias("db"), alias("old", imported: true),
    ])
    let state = SSHImportPreviewState()
    let imported = ValueRecorder<[String]>()
    let coordinator = SSHImportCoordinator(
      state: state,
      loadPreview: { preview },
      confirmAliases: { aliases in
        await imported.append(aliases)
        return .succeeded(importedCount: aliases.count)
      }
    )

    _ = coordinator.beginImport()
    await coordinator.waitForImportForTesting()
    state.setSelected("web1", false)
    await state.confirm(using: coordinator.confirm)

    let importedAliases = await imported.values()
    XCTAssertEqual(importedAliases, [["db"]])
    XCTAssertEqual(state.confirmationResult, .succeeded(importedCount: 1))
  }

  func testPreviewSelectsNewAliasesAndAlreadyImportedOnesAreNeverSelectable() throws {
    let preview = SSHImportPreview(aliases: [
      alias("web1"), alias("old", imported: true), alias("db"),
    ])
    let state = SSHImportPreviewState()

    state.present(preview)

    XCTAssertEqual(state.selectedAliasList, ["web1", "db"])
    XCTAssertEqual(state.selectedCount, 2)
    state.setSelected("old", true)
    state.setSelected("unknown", true)
    XCTAssertEqual(state.selectedAliasList, ["web1", "db"])
    state.setSelected("web1", false)
    XCTAssertEqual(state.selectedAliasList, ["db"])
  }

  func testConfirmWithNothingSelectedSendsEmptyListAndCloses() async throws {
    let state = SSHImportPreviewState()
    state.present(SSHImportPreview(aliases: [alias("web1")]))
    state.setSelected("web1", false)
    var received: [[String]] = []

    await state.confirm { aliases in
      received.append(aliases)
      return .succeeded(importedCount: aliases.count)
    }

    XCTAssertEqual(received, [[]])
    XCTAssertEqual(state.confirmationResult, .succeeded(importedCount: 0))
    XCTAssertFalse(state.isPresented)
  }

  func testConfirmationGatesReentryAndUsesFiniteFailurePresentation() async throws {
    let state = SSHImportPreviewState()
    state.present(SSHImportPreview())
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
    let state = SSHImportPreviewState()
    state.present(SSHImportPreview(aliases: [alias("original")]))
    let gate = ConfirmationGate()

    let confirmation = Task { await state.confirm(using: gate.confirm) }
    await gate.waitUntilStarted()
    state.present(SSHImportPreview(aliases: [alias("replacement")]))

    XCTAssertEqual(state.selectedAliasList, ["original"])
    XCTAssertTrue(state.isConfirming)
    gate.finish(.failure(.confirmationFailed))
    await confirmation.value
    XCTAssertEqual(state.selectedAliasList, ["original"])
    XCTAssertTrue(state.isPresented)
    XCTAssertFalse(state.isConfirming)
  }

  func testDismissInvalidatesOldSuccessAndFailureCompletionsAfterReplacement() async throws {
    for result in [
      SSHImportConfirmationResult.succeeded(importedCount: 1),
      SSHImportConfirmationResult.failure(.confirmationFailed),
    ] {
      let state = SSHImportPreviewState()
      state.present(SSHImportPreview(aliases: [alias("old")]))
      let gate = ConfirmationGate()
      let confirmation = Task { await state.confirm(using: gate.confirm) }
      await gate.waitUntilStarted()

      state.dismiss()
      state.present(SSHImportPreview(aliases: [alias("new")]))
      gate.finish(result)
      await confirmation.value

      XCTAssertTrue(state.isPresented)
      XCTAssertEqual(state.selectedAliasList, ["new"])
      XCTAssertFalse(state.isConfirming)
      XCTAssertNil(state.confirmationResult)
      XCTAssertNil(state.confirmationFailureMessage)
    }
  }

  func testDismissKeepsContentForTheClosingSheet() throws {
    let state = SSHImportPreviewState()
    let preview = SSHImportPreview(aliases: [alias("web1")])
    state.present(preview)

    state.dismiss()

    XCTAssertFalse(state.isPresented)
    XCTAssertEqual(state.preview, preview)
    XCTAssertEqual(state.selectedAliasList, ["web1"])
  }

  func testRootFailureMessagesAreBoundedAndLeaveNothingSelectable() throws {
    let empty = SSHImportPreviewState()
    empty.present(SSHImportPreview())
    XCTAssertEqual(empty.selectedCount, 0)
    XCTAssertNil(empty.rootFailureMessage)

    for failure in [SSHImportRootFailure.unreadableRoot, .invalidRoot, .resourceLimitExceeded] {
      let failed = SSHImportPreviewState()
      failed.present(SSHImportPreview(rootFailure: failure))
      XCTAssertNotNil(failed.rootFailureMessage)
      XCTAssertLessThanOrEqual(failed.rootFailureMessage?.count ?? .max, 512)
      XCTAssertTrue(failed.selectedAliasList.isEmpty)
    }
  }

  private func profile(name: String) throws -> SSHProfile {
    try SSHProfile(
      id: UUID(),
      displayName: name,
      address: "\(name).example.com",
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1)
    )
  }

  private func alias(_ name: String, imported: Bool = false) -> SSHImportAlias {
    SSHImportAlias(alias: name, sourceFile: "/owner/.ssh/config", line: 1, alreadyImported: imported)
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
  private var started = false
  private var continuation: CheckedContinuation<Void, Never>?

  init(preview: SSHImportPreview) {
    self.preview = preview
  }

  func load() async -> SSHImportPreview {
    started = true
    await withCheckedContinuation { continuation = $0 }
    return preview
  }

  func waitUntilStarted() async {
    while !started { await Task.yield() }
  }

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

  func load() async -> SSHImportPreview {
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

  func confirm(_ aliases: [String]) async -> SSHImportConfirmationResult {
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
