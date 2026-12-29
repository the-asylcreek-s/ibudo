import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import XCTest
import os

@testable import IbudoAppShell
@testable import IbudoServices

/// A command channel that records each command and answers it, at once or when released.
final class HeldCommandChannel: ServerSessionConnection, Sendable {
  struct Sent: Equatable {
    let operation: String
    let arguments: [String: String]
  }

  private struct State {
    var sent: [Sent] = []
    var refusal: String?
    var holds = false
    var held: [(id: String, commandID: String)] = []
  }

  let frames = AsyncThrowingStream<Data, Error>.makeStream().stream
  private let routes = ServiceRoutes()
  private let state = OSAllocatedUnfairLock(initialState: State())

  var sent: [Sent] { state.withLock { $0.sent } }
  /// The code every command is refused with.
  var refusal: String? {
    get { state.withLock { $0.refusal } }
    set { state.withLock { $0.refusal = newValue } }
  }
  /// Keeps every answer back until `release()`.
  var holds: Bool {
    get { state.withLock { $0.holds } }
    set { state.withLock { $0.holds = newValue } }
  }

  static func attach(to commands: ServerSessionCommands) -> HeldCommandChannel {
    let channel = HeldCommandChannel()
    _ = commands.attach(
      channel, routes: channel.routes, identity: ServerIdentity(serverID: "owner", epoch: "e1"))
    return channel
  }

  func send(_ frame: Data) throws {
    let envelope = try JSONSerialization.jsonObject(with: frame) as? [String: Any]
    let service = try XCTUnwrap(envelope?["service"] as? [String: Any])
    let payload = try XCTUnwrap(service["payload"] as? [String: Any])
    let id = try XCTUnwrap(service["id"] as? String)
    let commandID = try XCTUnwrap(payload["commandId"] as? String)
    let arguments = (payload["arguments"] as? [String: Any] ?? [:]).mapValues { value in
      (value as? String) ?? (value as? NSNumber)?.stringValue ?? "\(value)"
    }
    let operation = payload["operation"] as? String ?? ""
    let holds = state.withLock { state -> Bool in
      state.sent.append(Sent(operation: operation, arguments: arguments))
      if state.holds { state.held.append((id, commandID)) }
      return state.holds
    }
    if !holds { answer(id: id, commandID: commandID) }
  }

  func release() {
    let pending = state.withLock { state -> [(id: String, commandID: String)] in
      state.holds = false
      defer { state.held = [] }
      return state.held
    }
    for command in pending { answer(id: command.id, commandID: command.commandID) }
  }

  private func answer(id: String, commandID: String) {
    let outcome =
      refusal.map { #""error":{"code":"\#($0)","message":"refused"}"# }
      ?? #""result":{"commandId":"\#(commandID)","sequence":5}"#
    let reply =
      #"{"type":"service","service":{"version":1,"id":"\#(id)","#
      + #""identity":{"serverID":"owner","epoch":"e1"},"revision":7,\#(outcome)}}"#
    _ = routes.deliver(id, Data(reply.utf8))
  }

  func close() {}
}

/// The actions of a tab `pane-a | pane-b`, with the command each must become.
@MainActor
enum PaneArrangementFixture {
  struct Case {
    let name: String
    let request: ActionRequest
    let sent: HeldCommandChannel.Sent
  }

  static func request(_ id: ActionID, _ pane: String, _ extra: [String: ActionPayload] = [:])
    -> ActionRequest
  {
    var payload: [String: ActionPayload] = [
      "workspace_tab_id": .string("tab-a"), "pane_id": .string(pane),
    ]
    payload.merge(extra) { $1 }
    return ActionRequest(id: id, payload: payload)
  }

  /// Every action that needs a payload or a neighbour, on a tab with `pane-a | pane-b`.
  static func cases(slotA: String, slotB: String) -> [Case] {
    [
      Case(
        name: "move_to_slot",
        request: Self.request(
          "pane.move_to_slot", "pane-a",
          ["target_slot_id": .string(slotB), "target_index": .number(0)]),
        sent: .init(
          operation: "pane.move_to_slot",
          arguments: ["paneID": "pane-a", "targetSlotID": slotB, "targetIndex": "0"])),
      Case(
        name: "reorder_in_slot",
        request: Self.request("pane.reorder_in_slot", "pane-b", ["target_index": .number(0)]),
        sent: .init(
          operation: "pane.reorder_in_slot",
          arguments: ["paneID": "pane-b", "targetIndex": "0"])),
      Case(
        name: "split_with_pane",
        request: Self.request(
          "pane.split_with_pane", "pane-a",
          ["target_slot_id": .string(slotB), "edge": .string("right")]),
        sent: .init(
          operation: "pane.split_with_pane",
          arguments: ["paneID": "pane-a", "targetSlotID": slotB, "edge": "right"])),
      Case(
        name: "move_right",
        request: Self.request("pane.move_right", "pane-a"),
        sent: .init(
          operation: "pane.move_to_slot", arguments: ["paneID": "pane-a", "targetSlotID": slotB])),
      Case(
        name: "move_left",
        request: Self.request("pane.move_left", "pane-b"),
        sent: .init(
          operation: "pane.move_to_slot", arguments: ["paneID": "pane-b", "targetSlotID": slotA])),
    ]
  }

  static func slots(_ store: WorkspaceStore) throws -> (a: String, b: String) {
    let tab = try XCTUnwrap(store.workspaces.flatMap(\.tabStore.tabs).first { $0.id == "tab-a" })
    let ids = tab.layoutState.root.leafSlotIDs.map(\.rawValue)
    return (ids[0], ids[1])
  }

  static func tabs(_ store: WorkspaceStore) -> [WorkspaceTabRecord] {
    store.workspaces.flatMap(\.tabStore.tabs)
  }

  /// What the server owns of the tabs: the tree, and which panes sit in which slot. The keyboard
  /// claim that follows an action changes only the selection.
  static func layout(_ store: WorkspaceStore) -> [String] {
    tabs(store).map { tab in
      let slots = tab.layoutState.slotRecords.map { "\($0.id.rawValue):\($0.contentIDs.map(\.rawValue))" }
      return "\(tab.id.rawValue) \(tab.layoutState.root) \(slots)"
    }
  }
}

/// Move, reorder, split-with-pane and dividers go to the server as one command, from the owner's
/// runtime and from a viewer's graph alike. The layout changes when the server's rows arrive.
@MainActor
final class PaneArrangementTests: XCTestCase {
  // MARK: Owner

  func testOwnerActionsSendOneCommandAndTheStoreOnlyChangesWhenRowsArrive() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let channel = HeldCommandChannel.attach(to: try XCTUnwrap(harness.writer.sessionCommands))
    _ = try XCTUnwrap(harness.projection.bonsplitSurface(for: "tab-a"))
    let slots = try PaneArrangementFixture.slots(harness.store)
    let before = PaneArrangementFixture.layout(harness.store)
    let dispatcher = harness.viewer.actionDispatcher
    let context = harness.viewer.currentActionContext()

    for useCase in PaneArrangementFixture.cases(slotA: slots.a, slotB: slots.b) {
      let sentBefore = channel.sent.count
      XCTAssertEqual(
        dispatcher.dispatch(useCase.request, context: context),
        .succeeded(ActionDispatchReceipt(actionID: useCase.request.id)), useCase.name)
      try await eventually { channel.sent.count == sentBefore + 1 }
      XCTAssertEqual(channel.sent.last, useCase.sent, useCase.name)

      let result = try await dispatcher.dispatchAsync(useCase.request, context: context)
      XCTAssertEqual(
        result, .succeeded(ActionDispatchReceipt(actionID: useCase.request.id)), useCase.name)
      XCTAssertEqual(channel.sent.count, sentBefore + 2, useCase.name)
      XCTAssertEqual(channel.sent.last, useCase.sent, useCase.name)
      XCTAssertEqual(PaneArrangementFixture.layout(harness.store), before, "\(useCase.name) must not edit the store")
    }
    try await harness.stop()
  }

  func testOwnerRefusalSurfacesFromAsyncAndTheLayoutStaysPut() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let channel = HeldCommandChannel.attach(to: try XCTUnwrap(harness.writer.sessionCommands))
    channel.refusal = "slot_not_found"
    _ = try XCTUnwrap(harness.projection.bonsplitSurface(for: "tab-a"))
    let slots = try PaneArrangementFixture.slots(harness.store)
    let before = PaneArrangementFixture.layout(harness.store)
    let useCase = PaneArrangementFixture.cases(slotA: slots.a, slotB: slots.b)[0]

    let result = try await harness.viewer.actionDispatcher.dispatchAsync(
      useCase.request, context: harness.viewer.currentActionContext())

    guard case .unavailable = result else { return XCTFail("Expected a refusal, got \(result)") }
    XCTAssertEqual(PaneArrangementFixture.layout(harness.store), before)
    try await harness.stop()
  }

  func testOwnerPaletteWaitsForTheReplyBeforeItReportsARefusal() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let channel = HeldCommandChannel.attach(to: try XCTUnwrap(harness.writer.sessionCommands))
    channel.holds = true
    channel.refusal = "slot_not_found"
    _ = try XCTUnwrap(harness.projection.bonsplitSurface(for: "tab-a"))
    let palette = harness.viewer.commandPaletteController
    let refusals = PaletteRefusals(palette)
    palette.open(context: harness.viewer.currentActionContext())
    palette.updateQuery("pane.move_right")
    await palette.waitForPendingSearchForTesting()
    let row = try XCTUnwrap(palette.flatRows.firstIndex { $0.primaryAction.actionID == "pane.move_right" })
    palette.moveSelection(row)

    palette.runSelected()
    try await eventually { channel.sent.count == 1 }
    for _ in 0..<20 { await Task.yield() }
    XCTAssertNil(refusals.last, "The palette must not finish before the server answered")

    channel.release()
    try await eventually { refusals.last != nil }
    XCTAssertEqual(channel.sent.map(\.operation), ["pane.move_to_slot"])
    try await harness.stop()
  }

  // MARK: Dividers

  private func dividerFixture() async throws -> (
    StreamHarness, HeldCommandChannel, BonsplitWorkspaceTabSurface, UUID
  ) {
    let harness = try await StreamHarness()
    try await harness.start()
    let channel = HeldCommandChannel.attach(to: try XCTUnwrap(harness.writer.sessionCommands))
    harness.projection.arrangement = PaneArrangement.owner { [weak harness] in harness?.viewer }
    let surface = try XCTUnwrap(harness.projection.bonsplitSurface(for: "tab-a"))
    surface.programmaticSplitSuppressionNow = { .distantFuture }
    let slots = try PaneArrangementFixture.slots(harness.store)
    let split = try XCTUnwrap(
      surface.splitID(matchingLeafSlotIDs: [PaneSlotID(slots.a), PaneSlotID(slots.b)]))
    return (harness, channel, surface, split)
  }

  private func liveRatio(_ surface: BonsplitWorkspaceTabSurface) -> Double? {
    guard case .split(let branch) = surface.currentLayoutSnapshot().root else { return nil }
    return branch.ratio
  }

  private func reportGeometry(_ surface: BonsplitWorkspaceTabSurface) {
    surface.splitTabBar(surface.controller, didChangeGeometry: surface.controller.layoutSnapshot())
  }

  func testDraggingADividerSendsOneSetRatioAndARepeatedCallbackSendsNone() async throws {
    let (harness, channel, surface, split) = try await dividerFixture()
    let slots = try PaneArrangementFixture.slots(harness.store)

    reportGeometry(surface)
    XCTAssertTrue(channel.sent.isEmpty, "An unmoved divider sends nothing")

    surface.controller.setDividerPosition(0.3, forSplit: split, fromExternal: true)
    reportGeometry(surface)
    reportGeometry(surface)
    try await eventually { !channel.sent.isEmpty }
    for _ in 0..<20 { await Task.yield() }

    XCTAssertEqual(channel.sent.map(\.operation), ["layout.set_ratio"])
    let sent = try XCTUnwrap(channel.sent.first)
    XCTAssertEqual(sent.arguments["workspaceTabID"], "tab-a")
    XCTAssertEqual(sent.arguments["branchID"], "branch-\(slots.b)")
    XCTAssertEqual(try XCTUnwrap(Double(sent.arguments["ratio"] ?? "")), 0.3, accuracy: 0.001)
    try await harness.stop()
  }

  func testAPeerRatioDoesNotMoveADividerTheUserIsDragging() async throws {
    let (harness, channel, surface, split) = try await dividerFixture()
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    var layout = try XCTUnwrap(PaneArrangementFixture.tabs(peer).first { $0.id == "tab-a" }).layoutState
    guard case .split(var branch) = layout.root else { return XCTFail("Expected a split") }
    branch.ratio = 0.8
    layout.root = .split(branch)
    _ = peer.selectedTabStore.applyBonsplitLayoutSnapshot(layout, to: "tab-a")

    surface.controller.setDividerPosition(0.3, forSplit: split, fromExternal: true)
    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(2)

    XCTAssertEqual(try XCTUnwrap(liveRatio(surface)), 0.3, accuracy: 0.001)
    reportGeometry(surface)
    try await eventually { channel.sent.count == 1 }
    XCTAssertEqual(try XCTUnwrap(Double(channel.sent[0].arguments["ratio"] ?? "")), 0.3, accuracy: 0.001)
    try await harness.stop()
  }

  func testARefusedRatioSnapsTheDividerBack() async throws {
    let (harness, channel, surface, split) = try await dividerFixture()
    channel.refusal = "branch_not_found"
    let serverRatio = try XCTUnwrap(liveRatio(surface))

    surface.controller.setDividerPosition(0.3, forSplit: split, fromExternal: true)
    reportGeometry(surface)

    try await eventually { abs((self.liveRatio(surface) ?? 0) - serverRatio) < 0.001 }
    XCTAssertEqual(channel.sent.map(\.operation), ["layout.set_ratio"])
    try await harness.stop()
  }

  func testReconcileOnFocusChangeKeepsTheStoresDividerRatio() async throws {
    let (harness, _, surface, split) = try await dividerFixture()
    let storedTab = try XCTUnwrap(PaneArrangementFixture.tabs(harness.store).first { $0.id == "tab-a" })
    guard case .split(let initialBranch) = storedTab.layoutState.root else {
      return XCTFail("Expected a split")
    }
    let serverRatio = initialBranch.ratio

    surface.controller.setDividerPosition(0.3, forSplit: split, fromExternal: true)
    XCTAssertEqual(try XCTUnwrap(liveRatio(surface)), 0.3, accuracy: 0.001)
    XCTAssertEqual(surface.performFocus(paneContentID: "pane-b"), .succeeded)

    let afterTab = try XCTUnwrap(PaneArrangementFixture.tabs(harness.store).first { $0.id == "tab-a" })
    guard case .split(let afterBranch) = afterTab.layoutState.root else {
      return XCTFail("Expected a split")
    }
    XCTAssertEqual(afterBranch.ratio, serverRatio, accuracy: 0.001)
    XCTAssertEqual(afterBranch.id, initialBranch.id)
    try await harness.stop()
  }

  func testAHeldResizeKeySendsOneRatioWhereTheDividerCameToRest() async throws {
    let (harness, channel, surface, _) = try await dividerFixture()
    surface.controller.setContainerFrame(CGRect(x: 0, y: 0, width: 1000, height: 800))
    surface.dividerSaveDelay = .milliseconds(20)
    let start = try XCTUnwrap(liveRatio(surface))

    for _ in 0..<3 {
      XCTAssertEqual(
        dispatch("pane.resize_right", in: harness),
        .succeeded(ActionDispatchReceipt(actionID: "pane.resize_right")))
    }
    XCTAssertEqual(try XCTUnwrap(liveRatio(surface)), start + 0.09, accuracy: 0.001)
    XCTAssertTrue(channel.sent.isEmpty)

    try await eventually { !channel.sent.isEmpty }
    for _ in 0..<20 { await Task.yield() }
    XCTAssertEqual(channel.sent.map(\.operation), ["layout.set_ratio"])
    XCTAssertEqual(
      try XCTUnwrap(Double(channel.sent[0].arguments["ratio"] ?? "")), start + 0.09, accuracy: 0.001)

    _ = dispatch("pane.resize_left", points: 60, in: harness)
    XCTAssertEqual(try XCTUnwrap(liveRatio(surface)), start + 0.03, accuracy: 0.001)
    _ = dispatch("pane.balance", in: harness)
    XCTAssertEqual(try XCTUnwrap(liveRatio(surface)), 0.5, accuracy: 0.001)
    try await harness.stop()
  }

  func testAResizeIsSavedWhenItsWorkspaceIsLeftRightAfter() async throws {
    let harness: StreamHarness
    let channel: HeldCommandChannel
    weak var left: BonsplitWorkspaceTabSurface?
    do {
      let fixture = try await dividerFixture()
      (harness, channel) = (fixture.0, fixture.1)
      left = fixture.2
      fixture.2.controller.setContainerFrame(CGRect(x: 0, y: 0, width: 1000, height: 800))
      fixture.2.dividerSaveDelay = .milliseconds(20)
      _ = dispatch("pane.resize_right", in: harness)
    }

    harness.viewer.bonsplitWorkspaceTabSurfaceRegistry.transitionSelection(
      to: "elsewhere", activeTabIDs: ["elsewhere"])

    try await eventually { !channel.sent.isEmpty }
    XCTAssertEqual(channel.sent.map(\.operation), ["layout.set_ratio"])
    try await eventually { left == nil }
    try await harness.stop()
  }

  func testResizeIsRefusedWithoutABorderToMove() async throws {
    let (harness, _, surface, _) = try await dividerFixture()
    surface.controller.setContainerFrame(CGRect(x: 0, y: 0, width: 1000, height: 800))
    func refusal(_ id: ActionID, points: Double? = nil) -> String? {
      guard case .unavailable(let refusal) = dispatch(id, points: points, in: harness) else { return nil }
      return refusal.diagnosticCode
    }

    XCTAssertEqual(refusal("pane.resize_up"), "pane_divider_missing")
    XCTAssertEqual(refusal("pane.resize_left", points: 0), "invalid_request")

    _ = dispatch("pane.toggle_maximize", in: harness)
    XCTAssertEqual(refusal("pane.resize_left"), "pane_divider_missing")
    XCTAssertEqual(refusal("pane.balance"), "pane_divider_missing")
    try await harness.stop()
  }

  private func dispatch(
    _ id: ActionID, points: Double? = nil, in harness: StreamHarness
  ) -> ActionDispatchResult {
    var payload: [String: ActionPayload] = ["pane_id": .string("pane-a")]
    if let points { payload["points"] = .number(points) }
    return harness.viewer.actionDispatcher.dispatch(
      ActionRequest(id: id, payload: payload), context: harness.viewer.currentActionContext())
  }

  func testAwaitedMoveDoesNotClaimFocusIfUserMovedOnWhileInFlight() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let channel = HeldCommandChannel.attach(to: try XCTUnwrap(harness.writer.sessionCommands))
    _ = try XCTUnwrap(harness.projection.bonsplitSurface(for: "tab-a"))
    channel.holds = true
    let context = harness.viewer.currentActionContext()
    let request = PaneArrangementFixture.request("pane.move_right", "pane-a")
    let target = PaneActionTarget.resolve(
      request: request, context: context, store: harness.store.selectedTabStore)
    var claimed: [PaneContentID] = []

    let arranging = Task { @MainActor in
      await PaneActionHandlers.arrangePane(
        .moveAdjacent(.right), request: request, target: target, context: context,
        arrangement: PaneArrangement.owner { [weak harness] in harness?.viewer },
        surfaceForTab: harness.projection.bonsplitSurface(for:),
        claimPaneKeyboardFocus: { _, paneID, _, _ in
          claimed.append(paneID)
          return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
        })
    }
    try await eventually { channel.sent.count == 1 }
    XCTAssertEqual(
      harness.viewer.actionDispatcher.dispatch(
        PaneArrangementFixture.request("pane.focus", "pane-b"), context: context),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))

    channel.release()
    let result = await arranging.value
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.move_right")))
    XCTAssertTrue(claimed.isEmpty, "Must not claim focus after the user moved on")
    try await harness.stop()
  }

  func testAwaitedMoveStillSucceedsWhenFocusClaimIsUnavailable() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    _ = HeldCommandChannel.attach(to: try XCTUnwrap(harness.writer.sessionCommands))
    _ = try XCTUnwrap(harness.projection.bonsplitSurface(for: "tab-a"))
    let context = harness.viewer.currentActionContext()
    let request = PaneArrangementFixture.request("pane.move_right", "pane-a")
    let target = PaneActionTarget.resolve(
      request: request, context: context, store: harness.store.selectedTabStore)
    var claimed: [PaneContentID] = []

    let result = await PaneActionHandlers.arrangePane(
      .moveAdjacent(.right), request: request, target: target, context: context,
      arrangement: PaneArrangement.owner { [weak harness] in harness?.viewer },
      surfaceForTab: harness.projection.bonsplitSurface(for:),
      claimPaneKeyboardFocus: { _, paneID, _, _ in
        claimed.append(paneID)
        return .unavailable(
          ActionUnavailable(
            reason: "Workspace is not displayed.",
            diagnosticCode: "local_workspace_not_displayed"))
      })

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.move_right")))
    XCTAssertEqual(claimed, ["pane-a"])
    try await harness.stop()
  }

  func testAwaitedMoveClaimsFocusWhenFocusIsUnchanged() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let channel = HeldCommandChannel.attach(to: try XCTUnwrap(harness.writer.sessionCommands))
    _ = try XCTUnwrap(harness.projection.bonsplitSurface(for: "tab-a"))
    channel.holds = true
    let context = harness.viewer.currentActionContext()
    let request = PaneArrangementFixture.request("pane.move_right", "pane-a")
    let target = PaneActionTarget.resolve(
      request: request, context: context, store: harness.store.selectedTabStore)
    var claimed: [PaneContentID] = []

    let arranging = Task { @MainActor in
      await PaneActionHandlers.arrangePane(
        .moveAdjacent(.right), request: request, target: target, context: context,
        arrangement: PaneArrangement.owner { [weak harness] in harness?.viewer },
        surfaceForTab: harness.projection.bonsplitSurface(for:),
        claimPaneKeyboardFocus: { _, paneID, _, _ in
          claimed.append(paneID)
          return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
        })
    }
    try await eventually { channel.sent.count == 1 }
    channel.release()
    let result = await arranging.value
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.move_right")))
    XCTAssertEqual(claimed, ["pane-a"])
    try await harness.stop()
  }

  func testMoveRightIsUnavailableForTwoStackedPanesInOneSlotWhileFocusRightStaysAvailable()
    async throws
  {
    let harness = try await StreamHarness()
    try await harness.start()
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let slots = try PaneArrangementFixture.slots(peer)
    let now = Date()
    let stacked = WorkspaceTabLayoutState(
      root: .leaf(slotID: PaneSlotID(slots.a)),
      selectedSlotID: PaneSlotID(slots.a),
      slotRecords: [
        PaneSlotRecord(
          id: PaneSlotID(slots.a),
          contentIDs: ["pane-a", "pane-b"],
          selectedContentID: "pane-a",
          createdAt: now,
          updatedAt: now
        )
      ]
    )
    _ = peer.selectedTabStore.applyBonsplitLayoutSnapshot(stacked, to: "tab-a")
    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(2)
    _ = try XCTUnwrap(harness.projection.bonsplitSurface(for: "tab-a"))

    let context = harness.viewer.currentActionContext()
    let moveRight = harness.viewer.actionDispatcher.availability(
      PaneArrangementFixture.request("pane.move_right", "pane-a"), context: context)
    let focusRight = harness.viewer.actionDispatcher.availability(
      PaneArrangementFixture.request("pane.focus_right", "pane-a"), context: context)
    guard case .unavailable(let unavailable) = moveRight else {
      return XCTFail("Expected pane.move_right unavailable, got \(moveRight)")
    }
    XCTAssertEqual(unavailable.diagnosticCode, "pane_adjacent_target_missing")
    XCTAssertEqual(focusRight, .available)
    try await harness.stop()
  }
}

@MainActor
extension ForwardedPaneOwnershipTests {
  func testViewerArrangementActionsSendOneCommandAndWaitForTheReply() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    let channel = HeldCommandChannel.attach(
      to: try XCTUnwrap(stream.graph.sessionWriter.sessionCommands))
    let slots = try PaneArrangementFixture.slots(stream.graph.workspaceStore)
    let before = PaneArrangementFixture.layout(stream.graph.workspaceStore)

    for useCase in PaneArrangementFixture.cases(slotA: slots.a, slotB: slots.b) {
      let sentBefore = channel.sent.count
      XCTAssertEqual(
        stream.graph.dispatch(useCase.request),
        .succeeded(ActionDispatchReceipt(actionID: useCase.request.id)), useCase.name)
      try await eventually { channel.sent.count == sentBefore + 1 }
      XCTAssertEqual(channel.sent.last, useCase.sent, useCase.name)

      channel.holds = true
      let finished = OSAllocatedUnfairLock(initialState: false)
      let dispatching = Task { @MainActor in
        defer { finished.withLock { $0 = true } }
        return try await stream.graph.dispatchAsync(useCase.request)
      }
      try await eventually { channel.sent.count == sentBefore + 2 }
      for _ in 0..<20 { await Task.yield() }
      XCTAssertFalse(finished.withLock { $0 }, "\(useCase.name) finished before the reply")
      XCTAssertEqual(channel.sent.last, useCase.sent, useCase.name)

      channel.release()
      let result = try await dispatching.value
      XCTAssertEqual(
        result, .succeeded(ActionDispatchReceipt(actionID: useCase.request.id)), useCase.name)
      XCTAssertEqual(PaneArrangementFixture.layout(stream.graph.workspaceStore), before, "\(useCase.name) must not edit the store")
    }
  }
}
