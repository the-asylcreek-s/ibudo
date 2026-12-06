import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

/// Closing a pane or a tab only sends a server command; the layout changes when the rows arrive.
@MainActor
final class PaneCloseCommandTests: XCTestCase {
  private struct Sent: Equatable {
    let target: PaneCloser.Target
    let acknowledged: Bool
  }

  @MainActor private final class Recorder {
    var sent: [Sent] = []
    var replies: [Error?] = []
    var present = true
    /// Makes the first command slow, as `ssh.close` can be, and fails the second.
    var firstSendTakes: Duration?
    var secondError: Error?

    func closer() -> PaneCloser {
      PaneCloser(
        sender: { [self] in
          { [self] target, acknowledged in
            sent.append(Sent(target: target, acknowledged: acknowledged))
            let number = sent.count
            if number == 1, let firstSendTakes {
              try await Task.sleep(for: firstSendTakes)
              present = false
              return
            }
            if number == 2, let secondError { throw secondError }
            if !replies.isEmpty, let error = replies.removeFirst() { throw error }
            present = false
          }
        },
        isPresent: { [self] _ in present },
        presenceWait: .milliseconds(100), pollInterval: .milliseconds(5))
    }
  }

  private func remote(_ code: String) -> Error {
    ServerServiceError.remote(code: code, message: code)
  }

  // MARK: PaneCloser

  func testPaneCloseSendsOneCommandAndSucceedsWhenTheRowLeaves() async {
    let recorder = Recorder()
    let result = await recorder.closer().close(pane: "p1", in: "t1", confirmation: .none)

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
    XCTAssertEqual(recorder.sent, [Sent(target: .pane("p1", in: "t1"), acknowledged: false)])
  }

  func testTabCloseSendsOneCommandAndSucceedsWhenTheRowLeaves() async {
    let recorder = Recorder()
    let result = await recorder.closer().closeTab("t1", confirmation: .none)

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close")))
    XCTAssertEqual(recorder.sent, [Sent(target: .tab("t1"), acknowledged: false)])
  }

  func testWorkspaceDeleteConfirmsWithItsOwnTitleThenResendsAcknowledged() async {
    let recorder = Recorder()
    recorder.replies = [remote("requires_confirmation")]
    let closer = recorder.closer()

    guard case .requiresConfirmation(let prompt) = await closer.deleteWorkspace("w1", confirmation: .none)
    else { return XCTFail("Expected a confirmation prompt") }
    XCTAssertEqual(prompt.title, "Delete Workspace?")

    let confirmed = await closer.deleteWorkspace("w1", confirmation: .confirmed(prompt.id))
    XCTAssertEqual(confirmed, .succeeded(ActionDispatchReceipt(actionID: "workspace.delete")))
    XCTAssertEqual(
      recorder.sent,
      [
        Sent(target: .workspace("w1"), acknowledged: false),
        Sent(target: .workspace("w1"), acknowledged: true),
      ])
  }

  func testWorkspaceDeleteRefusalsSurfaceAsUnavailable() async {
    for code in ["protected_default_workspace", "workspace_not_found"] {
      let recorder = Recorder()
      recorder.replies = [remote(code)]
      let result = await recorder.closer().deleteWorkspace("w1", confirmation: .none)
      guard case .unavailable(let unavailable) = result else {
        return XCTFail("\(code) must be unavailable, got \(result)")
      }
      XCTAssertEqual(unavailable.diagnosticCode, code)
    }
  }

  func testConfirmationPromptsThenResendsAcknowledged() async {
    let recorder = Recorder()
    recorder.replies = [remote("requires_confirmation")]
    let closer = recorder.closer()

    guard case .requiresConfirmation = await closer.close(pane: "p1", in: "t1", confirmation: .none)
    else { return XCTFail("Expected a confirmation prompt") }
    XCTAssertEqual(recorder.sent.count, 1)

    let confirmed = await closer.close(pane: "p1", in: "t1", confirmation: .confirmed("c"))
    XCTAssertEqual(confirmed, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
    XCTAssertEqual(recorder.sent.map(\.acknowledged), [false, true])
  }

  func testRefusalsSurfaceAsUnavailable() async {
    for code in ["last_pane_rejected", "last_workspace_tab", "pane_not_found", "tab_not_found"] {
      let recorder = Recorder()
      recorder.replies = [remote(code)]
      let result = await recorder.closer().close(pane: "p1", in: "t1", confirmation: .none)
      guard case .unavailable(let unavailable) = result else {
        return XCTFail("\(code) must be unavailable, got \(result)")
      }
      XCTAssertEqual(unavailable.diagnosticCode, code)
      XCTAssertEqual(recorder.sent.count, 1)
    }
  }

  func testWithoutASessionNothingIsSent() async {
    let closer = PaneCloser(sender: { nil }, isPresent: { _ in true })
    let result = await closer.close(pane: "p1", in: "t1", confirmation: .none)
    guard case .unavailable(let unavailable) = result else { return XCTFail("\(result)") }
    XCTAssertEqual(unavailable.diagnosticCode, "session_unavailable")
  }

  func testAReplyWhoseRemovalNeverArrivesIsNotASuccess() async {
    let recorder = Recorder()
    let closer = PaneCloser(
      sender: { { target, acknowledged in recorder.sent.append(Sent(target: target, acknowledged: acknowledged)) } },
      isPresent: { _ in true }, presenceWait: .milliseconds(30), pollInterval: .milliseconds(5))
    let result = await closer.close(pane: "p1", in: "t1", confirmation: .none)
    guard case .unavailable(let unavailable) = result else { return XCTFail("\(result)") }
    XCTAssertEqual(unavailable.diagnosticCode, "close_not_applied")
  }

  func testNotFoundWhileAnEarlierCloseRunsSucceedsOnceTheRowLeaves() async {
    let recorder = Recorder()
    recorder.firstSendTakes = .milliseconds(60)
    recorder.secondError = remote("pane_not_found")
    let closer = PaneCloser(
      sender: recorder.closer().sender, isPresent: { [recorder] _ in recorder.present },
      presenceWait: .milliseconds(500), pollInterval: .milliseconds(5))

    async let first = closer.close(pane: "p1", in: "t1", confirmation: .none)
    try? await Task.sleep(for: .milliseconds(20))
    let second = await closer.close(pane: "p1", in: "t1", confirmation: .none)

    XCTAssertEqual(second, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
    let firstResult = await first
    XCTAssertEqual(firstResult, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
  }

  func testNotFoundForATabThisMacNeverHadIsUnavailable() async {
    let recorder = Recorder()
    recorder.present = false
    recorder.replies = [remote("tab_not_found")]
    let result = await recorder.closer().closeTab("t1", confirmation: .none)
    guard case .unavailable(let unavailable) = result else { return XCTFail("\(result)") }
    XCTAssertEqual(unavailable.diagnosticCode, "tab_not_found")
  }

  func testARepeatCloseLeavesTheFirstClosesMarkInPlace() async {
    let state = WorkspaceStore(defaultTerminalCWD: "/").selectedTabStore.managedSSHCloseState
    state.begin(.pane("p1"), covering: ["p1"], managedPaneIDs: ["p1"])
    let closer = PaneCloser(
      sender: { { _, _ in throw ServerServiceError.remote(code: "requires_confirmation", message: "") } },
      isPresent: { _ in true },
      sshScope: { _ in PaneCloser.SSHScope(paneIDs: ["p1"], state: state) })

    _ = await closer.close(pane: "p1", in: "t1", confirmation: .none)

    XCTAssertEqual(state.coveredPaneIDs, ["p1"])
  }

  func testAnSSHPaneIsMarkedClosingWhileTheCommandIsInFlight() async throws {
    let store = WorkspaceStore(defaultTerminalCWD: "/").selectedTabStore
    let state = store.managedSSHCloseState
    var during: (covered: Set<PaneContentID>, closing: Set<PaneContentID>)?
    var present = true
    let closer = PaneCloser(
      sender: {
        { _, _ in
          during = (state.coveredPaneIDs, state.paneIDs)
          present = false
        }
      },
      isPresent: { _ in present },
      sshScope: { _ in PaneCloser.SSHScope(paneIDs: ["p1"], state: state) },
      presenceWait: .milliseconds(100), pollInterval: .milliseconds(5))

    _ = await closer.close(pane: "p1", in: "t1", confirmation: .none)

    XCTAssertEqual(during?.covered, ["p1"])
    XCTAssertEqual(during?.closing, ["p1"])
    XCTAssertTrue(state.coveredPaneIDs.isEmpty)
    XCTAssertTrue(state.paneIDs.isEmpty)
  }

  func testTheClosingMarkIsClearedWhenTheServerRefuses() async {
    let state = WorkspaceStore(defaultTerminalCWD: "/").selectedTabStore.managedSSHCloseState
    let closer = PaneCloser(
      sender: { { _, _ in throw ServerServiceError.remote(code: "requires_confirmation", message: "") } },
      isPresent: { _ in true },
      sshScope: { _ in PaneCloser.SSHScope(paneIDs: ["p1"], state: state) })

    _ = await closer.close(pane: "p1", in: "t1", confirmation: .none)

    XCTAssertTrue(state.coveredPaneIDs.isEmpty)
    XCTAssertTrue(state.paneIDs.isEmpty)
  }

  func testEveryConfirmationUsesOneWording() async {
    let state = WorkspaceStore(defaultTerminalCWD: "/").selectedTabStore.managedSSHCloseState
    func prompt(ssh: Bool, tab: Bool) async -> ActionConfirmationPrompt? {
      let closer = PaneCloser(
        sender: { { _, _ in throw ServerServiceError.remote(code: "requires_confirmation", message: "") } },
        isPresent: { _ in true },
        sshScope: { _ in ssh ? PaneCloser.SSHScope(paneIDs: ["p1"], state: state) : nil })
      let result =
        tab
        ? await closer.closeTab("t1", confirmation: .none)
        : await closer.close(pane: "p1", in: "t1", confirmation: .none)
      guard case .requiresConfirmation(let prompt) = result else { return nil }
      return prompt
    }

    let prompts = [
      await prompt(ssh: false, tab: false), await prompt(ssh: true, tab: false),
      await prompt(ssh: true, tab: true),
    ]
    XCTAssertEqual(prompts.map { $0?.title }, ["Close Tab?", "Close Tab?", "Close Tab?"])
    XCTAssertEqual(Set(prompts.map { $0?.message }), ["This ends a running command or SSH session."])
    XCTAssertEqual(prompts.compactMap { $0?.destructive }, [true, true, true])
    XCTAssertEqual(prompts.map { $0?.id }, ["terminal-close-p1", "terminal-close-p1", "terminal-close-t1"])
  }

  // MARK: Entry points on a real store

  private struct SplitFixture {
    let runtime: IbudoRuntime
    let surface: BonsplitWorkspaceTabSurface
    let tabID: WorkspaceTabID
  }

  private func splitFixture() throws -> SplitFixture {
    let runtime = try TerminalRuntimeClosePolicyTests.runtime(
      adapter: RecordingClosePolicyTerminalRuntimeAdapter())
    let surface = try TerminalRuntimeClosePolicyTests.selectedSurface(runtime)
    XCTAssertNotNil(
      runtime.workspaceTabStore.splitTestPane(
        from: "pane-1", surface: surface,
        prepare: { runtime.terminalRuntimeBootstrap.prepare($0, in: $1) }))
    return SplitFixture(runtime: runtime, surface: surface, tabID: runtime.workspaceTabStore.selectedTabID)
  }

  private func dispatcher(
    _ fixture: SplitFixture, closer: PaneCloser
  ) throws -> ActionDispatcher {
    let store = fixture.runtime.workspaceTabStore
    let registry = try ActionRegistry.builtIns(
      shellActions: .unavailable,
      workspaceTabActions: .storeBacked(store, closer: closer),
      paneActions: .storeBacked(
        store: store, closer: closer,
        surfaceForTab: fixture.runtime.bonsplitWorkspaceTabSurfaceRegistry.surface(for:)))
    return ActionDispatcher(registry: registry)
  }

  func testPaneCloseActionSendsOneCommandAndLeavesTheStoreAlone() async throws {
    let fixture = try splitFixture()
    let store = fixture.runtime.workspaceTabStore
    let before = store.tabs
    let recorder = Recorder()
    // The server's batch has not arrived: the row stays, so the action reports the missing removal.
    let closer = PaneCloser(
      sender: { { target, acknowledged in recorder.sent.append(Sent(target: target, acknowledged: acknowledged)) } },
      isPresent: { PaneCloser.isPresent($0, in: fixture.runtime.workspaceStore) },
      presenceWait: .milliseconds(30), pollInterval: .milliseconds(5))
    let dispatcher = try dispatcher(fixture, closer: closer)

    _ = try await dispatcher.dispatchAsync(
      ActionRequest(
        id: "pane.close",
        payload: [
          "workspace_tab_id": .string(fixture.tabID.rawValue), "pane_id": .string("pane-1"),
        ]),
      context: fixture.runtime.currentActionContext(focusedWindowID: "window-1"))

    XCTAssertEqual(recorder.sent, [Sent(target: .pane("pane-1", in: fixture.tabID), acknowledged: false)])
    XCTAssertEqual(store.tabs, before, "A close must not edit the store; the server's rows do")
  }

  func testTabCloseActionSendsOneCommandAndLeavesTheStoreAlone() async throws {
    let fixture = try splitFixture()
    let store = fixture.runtime.workspaceTabStore
    let before = store.tabs
    let recorder = Recorder()
    let closer = PaneCloser(
      sender: { { target, acknowledged in recorder.sent.append(Sent(target: target, acknowledged: acknowledged)) } },
      isPresent: { PaneCloser.isPresent($0, in: fixture.runtime.workspaceStore) },
      presenceWait: .milliseconds(30), pollInterval: .milliseconds(5))
    let dispatcher = try dispatcher(fixture, closer: closer)

    _ = try await dispatcher.dispatchAsync(
      ActionRequest(
        id: "workspace_tab.close", payload: ["workspace_tab_id": .string(fixture.tabID.rawValue)]),
      context: fixture.runtime.currentActionContext(focusedWindowID: "window-1"))

    XCTAssertEqual(recorder.sent, [Sent(target: .tab(fixture.tabID), acknowledged: false)])
    XCTAssertEqual(store.tabs, before)
  }

  func testTheSyncCloseHandlersNeverTouchTheStore() throws {
    let fixture = try splitFixture()
    let store = fixture.runtime.workspaceTabStore
    let before = store.tabs
    let recorder = Recorder()
    let dispatcher = try dispatcher(fixture, closer: recorder.closer())
    let context = fixture.runtime.currentActionContext(focusedWindowID: "window-1")

    for request in [
      ActionRequest(
        id: "pane.close",
        payload: [
          "workspace_tab_id": .string(fixture.tabID.rawValue), "pane_id": .string("pane-1"),
        ]),
      ActionRequest(
        id: "workspace_tab.close", payload: ["workspace_tab_id": .string(fixture.tabID.rawValue)]),
    ] {
      guard case .unavailable = dispatcher.dispatch(request, context: context) else {
        return XCTFail("\(request.id) must not close synchronously")
      }
    }
    XCTAssertEqual(store.tabs, before)
    XCTAssertTrue(recorder.sent.isEmpty)
  }

  // MARK: Bonsplit

  func testBonsplitCloseGesturesAskForTheActionAndChangeNothingLocally() throws {
    let fixture = try splitFixture()
    let surface = fixture.surface
    let store = fixture.runtime.workspaceTabStore
    let before = store.tabs
    var requests: [ActionRequest] = []
    surface.dispatchAction = { request, _ in
      requests.append(request)
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    }
    let controller = surface.controller
    let bonsplitPane = try XCTUnwrap(controller.allPaneIds.first)
    let tab = try XCTUnwrap(controller.tabs(inPane: bonsplitPane).first)

    XCTAssertFalse(surface.splitTabBar(controller, shouldClosePane: bonsplitPane))
    XCTAssertFalse(surface.splitTabBar(controller, shouldCloseTab: tab, inPane: bonsplitPane))
    _ = surface.requestCloseFromBonsplitTabChrome(paneContentID: "pane-1")

    XCTAssertEqual(requests.map(\.id), ["pane.close", "pane.close", "pane.close"])
    XCTAssertEqual(store.tabs, before)
    XCTAssertEqual(controller.allPaneIds.count, 2)
  }
}

// MARK: Owner wiring

/// The owner's real runtime, its real closer and a recording command channel. The rows that
/// remove the pane or tab arrive on the stream, as the server sends them.
extension PaneCloseCommandTests {
  private func paneShape(_ store: WorkspaceStore) -> [String] {
    store.workspaces.flatMap(\.tabStore.tabs).map {
      "\($0.id.rawValue):\($0.paneContents.map(\.id.rawValue))"
    }
  }

  private func ownerClose(
    _ request: ActionRequest, sends expected: RecordingCommandChannel.Sent,
    removing remove: (WorkspaceStore) -> Void
  ) async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let channel = RecordingCommandChannel.attach(to: try XCTUnwrap(harness.writer.sessionCommands))
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let before = paneShape(harness.store)
    let dispatcher = harness.viewer.actionDispatcher
    let context = harness.viewer.currentActionContext()

    let closing = Task { @MainActor in
      try await dispatcher.dispatchAsync(request, context: context)
    }
    try await eventually { channel.sent.count == 1 }
    XCTAssertEqual(channel.sent, [expected])
    XCTAssertEqual(paneShape(harness.store), before, "Nothing changes before the rows arrive")
    let writtenBeforeRows = await harness.replaces()
    XCTAssertTrue(writtenBeforeRows.isEmpty)

    remove(peer)
    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(2)
    let result = try await closing.value

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: request.id)))
    XCTAssertNotEqual(paneShape(harness.store), before)
    let written = await harness.replaces()
    XCTAssertTrue(written.isEmpty)
    try await harness.stop()
  }

  func testOwnerPaneCloseSendsTheCommandAndWaitsForTheRows() async throws {
    try await ownerClose(
      ActionRequest(
        id: "pane.close",
        payload: ["workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-b")]),
      sends: .init(
        operation: "pane.close", arguments: ["paneID": "pane-b", "acknowledged": "false"])
    ) { _ = $0.selectedTabStore.closePaneContent("pane-b", in: "tab-a") }
  }

  func testOwnerTabCloseSendsTheCommandAndWaitsForTheRows() async throws {
    try await ownerClose(
      ActionRequest(
        id: "workspace_tab.close", payload: ["workspace_tab_id": .string("tab-b")]),
      sends: .init(
        operation: "tab.close", arguments: ["workspaceTabID": "tab-b", "acknowledged": "false"])
    ) { _ = $0.selectedTabStore.closeTab("tab-b") }
  }

  func testAPreviewRuntimeIsReleasedWhenTheStreamRemovesItsPane() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let peer = try harness.peerStore()
    var base = try harness.rows(of: peer)
    let preview = try StreamFixtures.preview(peer)
    var next = try harness.rows(of: peer)
    harness.send(harness.batch(2, "peer1", from: base, to: next))
    try await harness.waitForSequence(2)
    await harness.viewer.reconcileFilePreviewRuntimes()
    XCTAssertNotNil(harness.viewer.filePreviewRuntimeStore.model(for: preview))

    base = next
    _ = peer.selectedTabStore.closePaneContent(preview, in: "tab-a")
    next = try harness.rows(of: peer)
    harness.send(harness.batch(3, "peer2", from: base, to: next))
    try await harness.waitForSequence(3)

    try await eventually { harness.viewer.filePreviewRuntimeStore.model(for: preview) == nil }
    try await harness.stop()
  }
}
