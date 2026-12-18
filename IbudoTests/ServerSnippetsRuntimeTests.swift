import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import Observation
import XCTest


@MainActor
final class ServerSnippetsRuntimeTests: XCTestCase {
  func testServerSnapshotInvalidatesPanelObservationWithoutSidebarChanges() async throws {
    let first = try snippet("first")
    let second = try snippet("second")
    let service = SnippetRuntimeServiceFixture(snippets: [first])
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingPasteTerminalAdapter() },
      snippetsService: service
    )
    runtime.selectedWorkspaceTabStore.showSidebarMode(
      .snippets, for: runtime.selectedWorkspaceTabStore.selectedTabID)
    let sidebar = runtime.selectedWorkspaceTabStore.selectedTab?.sidebarState
    XCTAssertEqual(runtime.snippetsLoadState, .loading)
    let loaded = expectation(description: "Snippet panel observes loading completion")
    withObservationTracking {
      _ = runtime.snippetsLoadState
    } onChange: {
      loaded.fulfill()
    }

    await fulfillment(of: [loaded], timeout: 1)
    await settle { runtime.snippetsLoadState == .idle }
    XCTAssertEqual(runtime.snippets, [first])

    let changed = expectation(description: "Snippet panel observes a server revision")
    withObservationTracking {
      _ = runtime.snippets
    } onChange: {
      changed.fulfill()
    }
    await service.replace([second])

    await fulfillment(of: [changed], timeout: 1)
    await settle { runtime.snippets == [second] }
    XCTAssertEqual(runtime.snippets, [second])
    XCTAssertEqual(runtime.snippetsLoadState, .idle)
    XCTAssertEqual(runtime.selectedWorkspaceTabStore.selectedTab?.sidebarState, sidebar)
  }

  func testRevisionChangeReloadsSnapshot() async throws {
    let first = try snippet("first")
    let second = try snippet("second")
    let service = SnippetRuntimeServiceFixture(snippets: [first])
    let runtime = ServerSnippetsRuntime(service: service)
    runtime.refresh()
    await settle { runtime.snippets == [first] }
    XCTAssertEqual(runtime.snippets, [first])
    await service.replace([second])
    await settle { runtime.snippets == [second] }
    XCTAssertEqual(runtime.snippets, [second])
  }

  func testCreateRestartsThePollOnce() async throws {
    let service = SnippetRuntimeServiceFixture(snippets: [])
    await service.acceptCreates()
    let runtime = ServerSnippetsRuntime(service: service)
    runtime.refresh()
    await settle { runtime.loadState == .idle }

    let result = await runtime.dispatch(
      createRequest, context: ActionContextSnapshot(), confirmation: .none
    ) { _ in .unavailable }

    guard case .succeeded = result else { return XCTFail("Expected the create to succeed") }
    await settle { runtime.snippets.count == 1 }
    XCTAssertEqual(runtime.snippets.map(\.title), ["title"])
    let lists = await service.listCount
    XCTAssertEqual(lists, 2)
  }

  func testCreateAfterStopObservingDoesNotRestartThePoll() async throws {
    let service = SnippetRuntimeServiceFixture(snippets: [])
    await service.acceptCreates()
    let runtime = ServerSnippetsRuntime(service: service)
    runtime.refresh()
    await settle { runtime.loadState == .idle }
    runtime.stopObserving(preservingSnapshot: true)

    _ = await runtime.dispatch(
      createRequest, context: ActionContextSnapshot(), confirmation: .none
    ) { _ in .unavailable }

    // A restarted poll lists on its first turn; give it a few turns to show itself.
    for _ in 0..<10 where await service.listCount == 1 {
      try await Task.sleep(for: .milliseconds(2))
    }
    let lists = await service.listCount
    XCTAssertEqual(lists, 1)
    XCTAssertTrue(runtime.snippets.isEmpty)
  }

  private var createRequest: ActionRequest {
    ActionRequest(
      id: "snippet.create", payload: ["title": .string("title"), "body": .string("body")])
  }

  func testDelayedReadUsesCanonicalBodyAndCapturedPasteTarget() async throws {
    let original = try snippet("original")
    let service = SnippetRuntimeServiceFixture(snippets: [original])
    let runtime = ServerSnippetsRuntime(service: service)
    runtime.refresh()
    await settle { runtime.loadState == .idle }
    await service.suspendRead()
    let recorder = SnippetPasteRecorder()
    let terminal = terminalSnapshot()
    let context = ActionContextSnapshot(
      deliveryTargetPane: PaneActionContext(
        id: terminal.paneContentID, index: 0, kind: terminal.paneKind, title: "Original",
        resolvedTerminalContext: terminal))
    let request = ActionRequest(
      id: "snippet.paste", payload: ["snippet_id": .string(original.id.rawValue)])
    let task = Task { @MainActor in
      await runtime.dispatch(
        request, context: context, confirmation: .none,
        currentTerminalTarget: { _ in terminal.contextTarget }
      ) { canonical in
        SnippetActionHandlers(
          snippet: { _ in canonical }, create: { _ in throw ServerServiceError.unsupported },
          edit: { _ in }, update: { _, _ in nil }, delete: { _ in false }, copyBody: { _ in },
          pasteSnippet: { pane, body in
            MainActor.assumeIsolated {
              recorder.target = pane
              recorder.body = body
            }
            return .succeeded
          })
      }
    }
    for _ in 0..<100 {
      if await service.readStarted { break }
      try? await Task.sleep(for: .milliseconds(10))
    }
    let readStarted = await service.readStarted
    XCTAssertTrue(readStarted)
    let canonical = try Snippet(
      id: original.id, title: "Current", body: "exact\r\nbody\0", createdAt: .distantPast,
      updatedAt: .distantPast)
    await service.finishRead(canonical)
    let result = await task.value
    guard case .succeeded = result else { return XCTFail("Expected canonical paste") }
    XCTAssertEqual(recorder.target, "original-pane")
    XCTAssertEqual(recorder.body, canonical.body)
  }

  func testDelayedReadRejectsReconnectedSessionInSamePane() async throws {
    let original = try snippet("original")
    let service = SnippetRuntimeServiceFixture(snippets: [original])
    let runtime = ServerSnippetsRuntime(service: service)
    runtime.refresh()
    await settle { runtime.loadState == .idle }
    await service.suspendRead()
    let terminal = terminalSnapshot()
    let recorder = SnippetPasteRecorder()
    recorder.currentTarget = terminal.contextTarget
    let context = ActionContextSnapshot(
      deliveryTargetPane: PaneActionContext(
        id: terminal.paneContentID, index: 0, kind: terminal.paneKind, title: "Original",
        resolvedTerminalContext: terminal))
    let request = ActionRequest(
      id: "snippet.paste", payload: ["snippet_id": .string(original.id.rawValue)])
    let task = Task { @MainActor in
      await runtime.dispatch(
        request, context: context, confirmation: .none,
        currentTerminalTarget: { _ in recorder.currentTarget }
      ) { _ in
        recorder.effectsRequested = true
        return .unavailable
      }
    }
    for _ in 0..<100 {
      if await service.readStarted { break }
      try? await Task.sleep(for: .milliseconds(10))
    }
    let readStarted = await service.readStarted
    XCTAssertTrue(readStarted)
    // The pane still exists, but a reconnect replaced its connection generation and session.
    recorder.currentTarget = terminalSnapshot().contextTarget
    await service.finishRead(original)
    let result = await task.value
    guard case .failed = result else { return XCTFail("Expected replaced session rejection") }
    XCTAssertFalse(recorder.effectsRequested)
  }

  func testUncertainRecoveryDoesNotAssociateOriginalReceiptWithChangedDraft() async throws {
    let service = SnippetRuntimeServiceFixture(snippets: [])
    let recovery = SnippetUncertainRecoveryFixture()
    let runtime = ServerSnippetsRuntime(
      service: service, recover: { try await recovery.resolve($0) })
    let original = ActionRequest(
      id: "snippet.create", payload: ["title": .string("A"), "body": .string("A")])
    let changed = ActionRequest(
      id: "snippet.create", payload: ["title": .string("B"), "body": .string("B")])
    _ = await runtime.dispatch(original, context: ActionContextSnapshot(), confirmation: .none) {
      _ in .unavailable
    }
    _ = await runtime.dispatch(changed, context: ActionContextSnapshot(), confirmation: .none) {
      _ in .unavailable
    }
    let result = await runtime.dispatch(
      changed, context: ActionContextSnapshot(), confirmation: .none
    ) { _ in .unavailable }
    var state = SnippetsPanelState(editor: .creating(title: "B", body: "B"))
    state.finishAsyncDispatch(changed, result: result)
    guard case .failed = result else { return XCTFail("Original A receipt must not acknowledge B") }
    XCTAssertEqual(state.editor, .creating(title: "B", body: "B"))
    let writes = await service.createCount
    let receipts = await recovery.operations
    XCTAssertEqual(writes, 1)
    XCTAssertEqual(receipts.map(\.id), ["original-operation", "original-operation"])
  }

  func testFailedSaveKeepsDraftAndDoesNotReplayMutation() async throws {
    let service = SnippetRuntimeServiceFixture(snippets: [])
    let runtime = ServerSnippetsRuntime(service: service)
    let request = ActionRequest(
      id: "snippet.create", payload: ["title": .string("title"), "body": .string("body")])
    var state = SnippetsPanelState(editor: .creating(title: "title", body: "body"))
    let result = await runtime.dispatch(
      request, context: ActionContextSnapshot(), confirmation: .none
    ) { _ in .unavailable }
    state.finishAsyncDispatch(request, result: result)
    XCTAssertEqual(state.editor, .creating(title: "title", body: "body"))
    XCTAssertNotNil(state.failureMessage)
    _ = await runtime.dispatch(request, context: ActionContextSnapshot(), confirmation: .none) {
      _ in .unavailable
    }
    let writes = await service.createCount
    XCTAssertEqual(writes, 1)
    XCTAssertTrue(runtime.hasPendingMutation)
  }

  func testReceiptTheServerLostStopsBlockingLaterSaves() async throws {
    for lost in [
      ServerServiceError.staleIdentity,
      .remote(code: "missing_operation", message: "Missing"),
    ] {
      let service = SnippetRuntimeServiceFixture(snippets: [])
      let runtime = ServerSnippetsRuntime(service: service, recover: { _ in throw lost })
      let request = ActionRequest(
        id: "snippet.create", payload: ["title": .string("title"), "body": .string("body")])
      for expectedWrites in [1, 1, 2] {
        let result = await runtime.dispatch(
          request, context: ActionContextSnapshot(), confirmation: .none
        ) { _ in .unavailable }
        guard case .failed = result else { return XCTFail("Expected a failed save") }
        let writes = await service.createCount
        XCTAssertEqual(writes, expectedWrites)
      }
    }
  }

  func testReceiptRecoveryFinishesOriginalSaveWithoutCreatingAgain() async throws {
    let service = SnippetRuntimeServiceFixture(snippets: [])
    let recovery = SnippetReceiptRecorder()
    let runtime = ServerSnippetsRuntime(
      service: service,
      recover: {
        await recovery.record($0)
        return true
      })
    let request = ActionRequest(
      id: "snippet.create", payload: ["title": .string("title"), "body": .string("body")])
    _ = await runtime.dispatch(request, context: ActionContextSnapshot(), confirmation: .none) {
      _ in .unavailable
    }
    let result = await runtime.dispatch(
      request, context: ActionContextSnapshot(), confirmation: .none
    ) { _ in .unavailable }
    guard case .succeeded = result else { return XCTFail("Expected receipt recovery success") }
    let writes = await service.createCount
    let operations = await recovery.operations
    XCTAssertEqual(writes, 1)
    XCTAssertEqual(operations.map(\.id), ["original-operation"])
    XCTAssertFalse(runtime.hasPendingMutation)
  }

  func testPendingPanelResultKeepsDraftUntilCompletion() {
    var state = SnippetsPanelState(editor: .creating(title: "title", body: "body"))
    state.save(
      model: SnippetsPanelModel(snippets: []),
      dispatch: { _, _ in
        .unavailable(ActionUnavailable(reason: "Pending", diagnosticCode: "snippet_action_pending"))
      })
    XCTAssertEqual(state.editor, .creating(title: "title", body: "body"))
    XCTAssertNil(state.failureMessage)
  }

  private func terminalSnapshot() -> ResolvedTerminalContextSnapshot {
    ResolvedTerminalContextSnapshot(
      workspaceID: "workspace", workspaceTabID: "tab", paneContentID: "original-pane",
      paneKind: .sshTerminal, resolvedAt: Date(),
      remoteConnectionGeneration: SSHCapabilityConnectionGeneration(),
      remoteCapabilitySessionID: UUID().uuidString)
  }

  private func snippet(_ title: String) throws -> Snippet {
    try Snippet(
      id: SnippetID(title), title: title, body: title, createdAt: .distantPast,
      updatedAt: .distantPast)
  }

  private func settle(_ condition: @MainActor () -> Bool) async {
    for _ in 0..<100 {
      if condition() { return }
      try? await Task.sleep(for: .milliseconds(10))
    }
  }
}

private actor SnippetReceiptRecorder {
  var operations: [ServerSnippetOperation] = []
  func record(_ operation: ServerSnippetOperation) { operations.append(operation) }
}

@MainActor
private final class SnippetPasteRecorder {
  var target: PaneContentID?
  var body: String?
  var currentTarget: TerminalContextTarget?
  var effectsRequested = false
}

private actor SnippetUncertainRecoveryFixture {
  var operations: [ServerSnippetOperation] = []
  func resolve(_ operation: ServerSnippetOperation) throws -> Bool {
    operations.append(operation)
    if operations.count == 1 { throw ServerSnippetMutationError.unconfirmed(operation) }
    return true
  }
}
