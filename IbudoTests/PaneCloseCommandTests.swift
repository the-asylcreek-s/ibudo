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

    func closer() -> PaneCloser {
      PaneCloser(
        sender: { [self] in
          { [self] target, acknowledged in
            sent.append(Sent(target: target, acknowledged: acknowledged))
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
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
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
