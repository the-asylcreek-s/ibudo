import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

/// New terminal pane, split right and split down: the action sends one `pane.create`, and the pane
/// reaches the store through the server's rows, never through the action.
@MainActor
final class PaneCreationTests: XCTestCase {
  private struct Sent: Equatable {
    let tabID: WorkspaceTabID
    let source: PaneContentID
    let placement: PaneCreatePlacement
    var cwd: String?
  }

  private struct Case {
    let action: ActionID
    let placement: PaneCreatePlacement
  }

  private static let cases = [
    Case(action: "terminal.new_pane", placement: .sameSlot),
    Case(action: "pane.split_right", placement: .splitRight),
    Case(action: "pane.split_down", placement: .splitBelow),
  ]

  /// A store, the stream's `pane.create` and the keyboard claim, recorded.
  @MainActor private final class Device {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let newPane: PaneContentID = "pane-new"
    private(set) var sent: [Sent] = []
    /// Whether the new pane was in the store when the keyboard was claimed for it.
    private(set) var claims: [(pane: PaneContentID, inStore: Bool)] = []
    private(set) var failures: [String] = []
    var refusal: String?
    var mayFocus = true
    var hasSender = true
    /// False answers the command without the pane ever arriving.
    var deliversPane = true
    let layoutChanges = LayoutChangeSignal()
    private(set) lazy var dispatcher = makeDispatcher()

    var tab: WorkspaceTabID { store.selectedTabID }
    var source: PaneContentID { store.selectedTab!.focusState.selectedPaneContentID! }

    func expected(_ placement: PaneCreatePlacement) -> Sent {
      Sent(tabID: tab, source: source, placement: placement)
    }

    private func makeDispatcher() -> ActionDispatcher {
      let creation = PaneCreation(
        sender: { [unowned self] in hasSender ? send : nil },
        focusGuard: { [unowned self] _ in { [unowned self] in mayFocus } },
        layoutChanges: layoutChanges,
        failed: { [unowned self] _, code in failures.append(code) },
        paneWait: .milliseconds(300))
      let registry = try! ActionRegistry.builtIns(
        shellActions: .unavailable,
        workspaceTabActions: .storeBacked(store),
        paneActions: .storeBacked(
          store: store,
          claimPaneKeyboardFocus: { [unowned self] _, pane, _, _ in
            claims.append((pane, hasPane(pane)))
            return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
          },
          creation: creation, surfaceForTab: { _ in nil }))
      return ActionDispatcher(registry: registry)
    }

    private func send(
      _ tab: WorkspaceTabID, _ source: PaneContentID, _ placement: PaneCreatePlacement,
      _ cwd: String?, _ program: String?
    ) async throws -> PaneContentID {
      sent.append(Sent(tabID: tab, source: source, placement: placement, cwd: cwd))
      if let refusal { throw ServerServiceError.remote(code: refusal, message: "refused") }
      if deliversPane {
        // The row arrives after the reply, as on the stream.
        Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(30))
          _ = store.createLocalTerminalPane(inheritingFrom: source, in: tab, paneID: newPane)
          layoutChanges.fire()
        }
      }
      return newPane
    }

    func hasPane(_ pane: PaneContentID) -> Bool {
      store.tabs.contains { $0.paneContents.contains { $0.id == pane } }
    }
  }

  func testEachActionSendsOnePaneCreateAndTheStoreOnlyChangesWhenTheRowArrives() async throws {
    for useCase in Self.cases {
      let sync = Device()
      let before = sync.store.tabs
      let expectedSync = sync.expected(useCase.placement)
      XCTAssertEqual(
        sync.dispatcher.dispatch(ActionRequest(id: useCase.action), context: ActionContextSnapshot()),
        .succeeded(ActionDispatchReceipt(actionID: useCase.action)), "\(useCase.action)")
      XCTAssertEqual(sync.store.tabs, before, "The action must not edit the store")
      try await eventually { sync.claims.count == 1 }
      XCTAssertEqual(sync.sent, [expectedSync], "\(useCase.action)")
      XCTAssertEqual(sync.claims.map(\.pane), [sync.newPane])
      XCTAssertEqual(sync.claims.map(\.inStore), [true], "The keyboard moves after the pane arrived")

      let async = Device()
      let expectedAsync = async.expected(useCase.placement)
      let result = try await async.dispatcher.dispatchAsync(
        ActionRequest(id: useCase.action), context: ActionContextSnapshot())
      XCTAssertEqual(
        result,
        .succeeded(
          ActionDispatchReceipt(actionID: useCase.action, details: ["pane_id": .string("pane-new")])),
        "The receipt names the created pane")
      XCTAssertTrue(async.hasPane(async.newPane), "The async result waits for the pane")
      XCTAssertEqual(async.sent, [expectedAsync], "\(useCase.action)")
      XCTAssertEqual(async.claims.map(\.inStore), [true])
    }
  }

  func testTheKeyboardStaysPutWhenTheClickNoLongerOwnsIt() async throws {
    let device = Device()
    device.mayFocus = false
    let result = try await device.dispatcher.dispatchAsync(
      ActionRequest(id: "pane.split_right"), context: ActionContextSnapshot())
    XCTAssertEqual(
      result,
      .succeeded(
        ActionDispatchReceipt(actionID: "pane.split_right", details: ["pane_id": .string("pane-new")])))
    XCTAssertTrue(device.hasPane(device.newPane))
    XCTAssertTrue(device.claims.isEmpty)
  }

  func testAPaneThatNeverArrivesIsNotASuccessAndTakesNoFocus() async throws {
    let device = Device()
    device.deliversPane = false
    let result = try await device.dispatcher.dispatchAsync(
      ActionRequest(id: "pane.split_down"), context: ActionContextSnapshot())
    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "The new item has not appeared yet. It may still arrive.",
          diagnosticCode: "pane_not_arrived")))
    XCTAssertTrue(device.claims.isEmpty)
  }

  func testNoSessionStreamIsUnavailableAndSendsNothing() async throws {
    for useCase in Self.cases {
      let device = Device()
      device.hasSender = false
      let sync = device.dispatcher.dispatch(
        ActionRequest(id: useCase.action), context: ActionContextSnapshot())
      let async = try await device.dispatcher.dispatchAsync(
        ActionRequest(id: useCase.action), context: ActionContextSnapshot())
      XCTAssertEqual(Self.code(of: sync), "session_unavailable", "\(useCase.action)")
      XCTAssertEqual(Self.code(of: async), "session_unavailable", "\(useCase.action)")
      XCTAssertTrue(device.sent.isEmpty)
    }
  }

  func testRefusalSurfacesWithTheServersCodeFromAsyncAndIsLoggedFromSync() async throws {
    let device = Device()
    device.refusal = "source_pane_not_found"
    let async = try await device.dispatcher.dispatchAsync(
      ActionRequest(id: "pane.split_right"), context: ActionContextSnapshot())
    XCTAssertEqual(Self.code(of: async), "source_pane_not_found")

    let sync = device.dispatcher.dispatch(
      ActionRequest(id: "pane.split_right"), context: ActionContextSnapshot())
    XCTAssertEqual(sync, .succeeded(ActionDispatchReceipt(actionID: "pane.split_right")))
    try await eventually { device.failures == ["source_pane_not_found"] }
    XCTAssertTrue(device.claims.isEmpty)
    XCTAssertFalse(device.hasPane(device.newPane))
  }

  func testAFolderReachesTheServerAndAMissingOneSaysWhy() async throws {
    let sentence = "That folder no longer exists. If it was a worktree, run git worktree prune."
    let device = Device()
    device.refusal = "folder_missing"
    var expected = device.expected(.sameSlot)
    expected.cwd = "/gone"
    let request = ActionRequest(id: "terminal.new_pane", payload: ["cwd": .string("/gone")])

    let async = try await device.dispatcher.dispatchAsync(request, context: ActionContextSnapshot())
    XCTAssertEqual(
      async,
      .unavailable(ActionUnavailable(reason: sentence, diagnosticCode: "folder_missing")))

    var messages: [String] = []
    try await GestureFailurePresenter.$override.withValue(
      GestureFailurePresenter { _, message in messages.append(message) }
    ) {
      _ = device.dispatcher.dispatch(request, context: ActionContextSnapshot())
      try await eventually { !messages.isEmpty }
    }
    XCTAssertEqual(messages, [sentence])
    XCTAssertEqual(device.sent, [expected, expected])
  }

  private static func code(of result: ActionDispatchResult) -> String? {
    if case .unavailable(let unavailable) = result { return unavailable.diagnosticCode }
    return nil
  }
}
