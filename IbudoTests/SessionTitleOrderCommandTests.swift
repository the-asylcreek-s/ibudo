import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest
import os

@testable import IbudoAppShell
@testable import IbudoServices

/// A command channel that records each command the way the server would see it, and answers it.
final class RecordingCommandChannel: ServerSessionConnection, Sendable {
  struct Sent: Equatable {
    let operation: String
    let arguments: [String: String]
  }

  let frames = AsyncThrowingStream<Data, Error>.makeStream().stream
  private let routes = ServiceRoutes()
  private let state = OSAllocatedUnfairLock(
    initialState: (sent: [Sent](), refusal: String?.none, created: [String: String]?.none, arguments: [Data]()))
  private let held = OSAllocatedUnfairLock(initialState: [(id: String, reply: Data)]?.none)

  var sent: [Sent] { state.withLock { $0.sent } }
  /// The code every later command is refused with.
  var refusal: String? {
    get { state.withLock { $0.refusal } }
    set { state.withLock { $0.refusal = newValue } }
  }

  /// What every later accepted command reports as created, as `diff.open` and `pane.create` do.
  var created: [String: String]? {
    get { state.withLock { $0.created } }
    set { state.withLock { $0.created = newValue } }
  }
  /// The pane id every later `pane.create` is answered with.
  var createdPaneID: String? {
    get { created?["paneID"] }
    set { created = newValue.map { ["paneID": $0, "slotID": "slot", "outcome": "created"] } }
  }
  /// Each command's `arguments` object as it went over the wire.
  var sentArguments: [Data] { state.withLock { $0.arguments } }

  /// Keeps every later answer back until `releaseReplies()`, as a slow server.
  func holdReplies() { held.withLock { $0 = [] } }

  func releaseReplies() {
    let replies = held.withLock { held in
      defer { held = nil }
      return held ?? []
    }
    for (id, reply) in replies { _ = routes.deliver(id, reply) }
  }

  static func attach(to commands: ServerSessionCommands) -> RecordingCommandChannel {
    let channel = RecordingCommandChannel()
    _ = commands.attach(
      channel, routes: channel.routes, identity: ServerIdentity(serverID: "owner", epoch: "e1"))
    return channel
  }

  /// Gives a writer whose test has no session stream a command channel that answers every command.
  @MainActor
  static func install(on writer: ServerSessionPersistence) -> RecordingCommandChannel {
    let commands = ServerSessionCommands()
    writer.sessionCommands = commands
    return attach(to: commands)
  }

  private static func text(_ value: Any) -> String {
    guard let number = value as? NSNumber else { return value as? String ?? "\(value)" }
    guard CFGetTypeID(number) == CFBooleanGetTypeID() else { return number.stringValue }
    return number.boolValue ? "true" : "false"
  }

  func send(_ frame: Data) throws {
    let envelope = try JSONSerialization.jsonObject(with: frame) as? [String: Any]
    let service = try XCTUnwrap(envelope?["service"] as? [String: Any])
    let payload = try XCTUnwrap(service["payload"] as? [String: Any])
    let id = try XCTUnwrap(service["id"] as? String)
    let commandID = try XCTUnwrap(payload["commandId"] as? String)
    let command = Sent(
      operation: payload["operation"] as? String ?? "",
      arguments: (payload["arguments"] as? [String: Any] ?? [:]).mapValues(Self.text))
    let wireArguments = (payload["arguments"]).flatMap {
      try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys])
    }
    let (refusal, created) = state.withLock { state -> (String?, [String: String]?) in
      state.sent.append(command)
      if let wireArguments { state.arguments.append(wireArguments) }
      return (state.refusal, state.created)
    }
    let createdJSON = try created.map {
      #","created":"# + String(decoding: try JSONEncoder().encode($0), as: UTF8.self)
    } ?? ""
    let outcome =
      refusal.map { #""error":{"code":"\#($0)","message":"refused"}"# }
      ?? #""result":{"commandId":"\#(commandID)","sequence":5\#(createdJSON)}"#
    let reply =
      #"{"type":"service","service":{"version":1,"id":"\#(id)","#
      + #""identity":{"serverID":"owner","epoch":"e1"},"revision":7,\#(outcome)}}"#
    let isHeld = held.withLock { held in
      held?.append((id, Data(reply.utf8)))
      return held != nil
    }
    if !isHeld { _ = routes.deliver(id, Data(reply.utf8)) }
  }

  func close() {}
}

/// One of the four actions that go to the server, with the command it must become.
struct TitleOrderCase {
  let request: ActionRequest
  let command: RecordingCommandChannel.Sent

  static let all: [TitleOrderCase] = [
    TitleOrderCase(
      request: ActionRequest(
        id: "workspace_tab.rename",
        payload: ["workspace_tab_id": .string("tab-b"), "title": .string("Build")]),
      command: .init(
        operation: "tab.rename", arguments: ["workspaceTabID": "tab-b", "title": "Build"])),
    TitleOrderCase(
      request: ActionRequest(
        id: "workspace_tab.clear_title", payload: ["workspace_tab_id": .string("tab-a")]),
      command: .init(operation: "tab.clear_title", arguments: ["workspaceTabID": "tab-a"])),
    TitleOrderCase(
      request: ActionRequest(
        id: "workspace_tab.reorder",
        payload: [
          "workspace_tab_id": .string("tab-b"), "before_workspace_tab_id": .string("tab-a"),
        ]),
      command: .init(
        operation: "tab.reorder",
        arguments: ["workspaceTabID": "tab-b", "beforeWorkspaceTabID": "tab-a"])),
    TitleOrderCase(
      request: ActionRequest(
        id: "workspace_tab.reorder", payload: ["workspace_tab_id": .string("tab-a")]),
      command: .init(operation: "tab.reorder", arguments: ["workspaceTabID": "tab-a"])),
    TitleOrderCase(
      request: ActionRequest(
        id: "workspace.rename",
        payload: ["workspace_id": .string("feature"), "name": .string("Renamed")]),
      command: .init(
        operation: "workspace.rename", arguments: ["workspaceID": "feature", "name": "Renamed"])),
    TitleOrderCase(
      request: ActionRequest(
        id: "workspace_tab.move_left", payload: ["workspace_tab_id": .string("tab-b")]),
      command: .init(
        operation: "tab.reorder",
        arguments: ["workspaceTabID": "tab-b", "beforeWorkspaceTabID": "tab-a"])),
    // Without a tab ID they are about the current tab, the first of two.
    TitleOrderCase(
      request: ActionRequest(id: "workspace_tab.move_right"),
      command: .init(operation: "tab.reorder", arguments: ["workspaceTabID": "tab-a"])),
    TitleOrderCase(
      request: ActionRequest(id: "workspace_tab.clear_title"),
      command: .init(operation: "tab.clear_title", arguments: ["workspaceTabID": "tab-a"])),
  ]

  /// Requests the handler refuses before it sends anything.
  static let refused: [ActionRequest] = [
    ActionRequest(
      id: "workspace_tab.rename",
      payload: ["workspace_tab_id": .string("tab-a"), "title": .string("  ")]),
    ActionRequest(
      id: "workspace_tab.rename",
      payload: ["workspace_tab_id": .string("nope"), "title": .string("T")]),
    ActionRequest(
      id: "workspace_tab.clear_title", payload: ["workspace_tab_id": .string("nope")]),
    ActionRequest(
      id: "workspace_tab.reorder",
      payload: ["workspace_tab_id": .string("tab-a"), "before_workspace_tab_id": .string("nope")]),
    ActionRequest(
      id: "workspace.rename", payload: ["workspace_id": .string("base"), "name": .string("X")]),
    ActionRequest(
      id: "workspace.rename", payload: ["workspace_id": .string("nope"), "name": .string("X")]),
    ActionRequest(
      id: "workspace.rename", payload: ["workspace_id": .string("feature"), "name": .string(" ")]),
    ActionRequest(id: "workspace_tab.move_left"),
    ActionRequest(
      id: "workspace_tab.move_right", payload: ["workspace_tab_id": .string("tab-b")]),
    ActionRequest(
      id: "workspace_tab.open_rename_modal", payload: ["workspace_tab_id": .string("nope")]),
  ]

  /// Moving the last tab to the end changes nothing, so nothing is sent.
  static let unchanged = ActionRequest(
    id: "workspace_tab.reorder", payload: ["workspace_tab_id": .string("tab-b")])

  /// The workspaces, their names, and their tabs with titles, in order.
  @MainActor
  static func shape(of store: WorkspaceStore) -> [String] {
    store.workspaces.flatMap { workspace in
      ["w:\(workspace.id.rawValue):\(workspace.name)"]
        + workspace.tabStore.tabs.map {
          "t:\($0.id.rawValue):\($0.userTitleOverride ?? "-")"
        }
    }
  }

  static func diagnostic(of result: ActionDispatchResult) -> String? {
    if case .unavailable(let unavailable) = result { return unavailable.diagnosticCode }
    return nil
  }
}

@MainActor
final class SessionTitleOrderCommandTests: XCTestCase {
  private func start() async throws -> (StreamHarness, RecordingCommandChannel) {
    let harness = try await StreamHarness()
    try await harness.start()
    let commands = try XCTUnwrap(harness.writer.sessionCommands)
    return (harness, RecordingCommandChannel.attach(to: commands))
  }

  func testEachActionSendsOneCommandAndLeavesTheStoreAndTheSessionAlone() async throws {
    let (harness, channel) = try await start()
    let before = TitleOrderCase.shape(of: harness.store)
    let dispatcher = harness.viewer.actionDispatcher
    var expected: [RecordingCommandChannel.Sent] = []
    for useCase in TitleOrderCase.all {
      expected.append(useCase.command)
      let sync = dispatcher.dispatch(useCase.request, context: harness.viewer.currentActionContext())
      XCTAssertEqual(sync, .succeeded(ActionDispatchReceipt(actionID: useCase.request.id)))
      try await eventually { channel.sent.count == expected.count }

      expected.append(useCase.command)
      let async = try await dispatcher.dispatchAsync(
        useCase.request, context: harness.viewer.currentActionContext())
      XCTAssertEqual(async, .succeeded(ActionDispatchReceipt(actionID: useCase.request.id)))
      // The async result is the server's answer, so the command was sent by now.
      XCTAssertEqual(channel.sent.count, expected.count)
      XCTAssertEqual(channel.sent.last, useCase.command)
    }
    XCTAssertEqual(channel.sent, expected)
    XCTAssertEqual(TitleOrderCase.shape(of: harness.store), before)
    for useCase in TitleOrderCase.all {
      XCTAssertFalse(harness.coordinator.isLocalViewAction(useCase.request.id))
    }
    try await harness.stop()
  }

  func testMovingATabRightPutsItAfterItsNeighborNotAtTheEnd() async throws {
    let (harness, channel) = try await start()
    guard case .created(let third) = harness.store.selectedTabStore.createTab() else {
      return XCTFail("Expected a third tab")
    }
    _ = harness.viewer.actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace_tab.move_right", payload: ["workspace_tab_id": .string("tab-a")]),
      context: harness.viewer.currentActionContext())
    try await eventually { channel.sent.count == 1 }
    XCTAssertEqual(
      channel.sent,
      [
        .init(
          operation: "tab.reorder",
          arguments: ["workspaceTabID": "tab-a", "beforeWorkspaceTabID": third.rawValue])
      ])
    try await harness.stop()
  }

  func testRefusedAndUnchangedRequestsSendNothing() async throws {
    let (harness, channel) = try await start()
    let dispatcher = harness.viewer.actionDispatcher
    let context = harness.viewer.currentActionContext()
    for request in TitleOrderCase.refused {
      let sync = dispatcher.dispatch(request, context: context)
      let async = try await dispatcher.dispatchAsync(request, context: context)
      XCTAssertEqual(sync.isSucceeded, false, "\(request)")
      XCTAssertEqual(async.isSucceeded, false, "\(request)")
    }
    let sync = dispatcher.dispatch(TitleOrderCase.unchanged, context: context)
    let async = try await dispatcher.dispatchAsync(TitleOrderCase.unchanged, context: context)
    XCTAssertEqual(sync.isSucceeded, true)
    XCTAssertEqual(async.isSucceeded, true)
    XCTAssertEqual(channel.sent, [])
    try await harness.stop()
  }

  func testNoSessionStreamIsUnavailableAndRefusalSurfacesWithTheServersCode() async throws {
    let (harness, channel) = try await start()
    let dispatcher = harness.viewer.actionDispatcher
    let context = harness.viewer.currentActionContext()
    let request = TitleOrderCase.all[0].request

    channel.refusal = "tab_not_found"
    let refused = try await dispatcher.dispatchAsync(request, context: context)
    XCTAssertEqual(TitleOrderCase.diagnostic(of: refused), "tab_not_found")

    harness.writer.sessionCommands = nil
    let sync = dispatcher.dispatch(request, context: context)
    let async = try await dispatcher.dispatchAsync(request, context: context)
    XCTAssertEqual(TitleOrderCase.diagnostic(of: sync), "session_unavailable")
    XCTAssertEqual(TitleOrderCase.diagnostic(of: async), "session_unavailable")
    XCTAssertEqual(channel.sent.count, 1)
    try await harness.stop()
  }
}

extension SessionTitleOrderCommandTests {
  /// No handler renames the store any more, so the switcher follows the arriving workspace row.
  func testAStreamedWorkspaceRenameRefreshesTheSwitcher() throws {
    let rows = try liveLayoutRows()
    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo")
      .plan(from: rows)
    let store = WorkspaceStore(
      restoredWorkspaces: try XCTUnwrap(AppShellRestorer.restoredWorkspaceRecords(from: plan)),
      selectedWorkspaceID: "base")
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { store.selectedTabStore },
      workspaceSwitcherModelProvider: { store.workspaceSwitcherModel() })
    XCTAssertEqual(projection.workspaceSwitcherModel?.items.map(\.name).contains("Feature"), true)
    let applier = SessionBatchApplier(
      workspaceStore: store,
      planner: SessionRestorePlanner(defaultTerminalCWD: "/repo", usesReportedCWDForRelaunch: false))
    applier.mirror = SessionRowMirror(snapshot: rows, sequence: 1, sessionRevision: "r1")
    let old = try XCTUnwrap(rows.workspaces.first { $0.payload.contains("\"Feature\"") })
    let renamed = SessionWorkspaceRow(
      id: old.id, windowID: old.windowID, position: old.position,
      payload: old.payload.replacingOccurrences(of: "\"Feature\"", with: "\"Renamed\""),
      updatedAt: old.updatedAt)

    let outcome = AppShellRestorer.applyBatch(
      SessionRowBatch(sequence: 2, sessionRevision: "r2", workspaces: [renamed]),
      applier: applier, in: store, projection: projection,
      terminalRegistry: TerminalRuntimeRegistry(adapter: RecordingClosePolicyTerminalRuntimeAdapter()),
      isGraphActive: true)

    guard case .applied = outcome else { return XCTFail("not applied: \(outcome)") }
    let names = projection.workspaceSwitcherModel?.items.map(\.name) ?? []
    XCTAssertTrue(names.contains("Renamed"), "\(names)")
    XCTAssertFalse(names.contains("Feature"), "\(names)")
  }
}

extension ActionDispatchResult {
  fileprivate var isSucceeded: Bool {
    if case .succeeded = self { return true }
    return false
  }
}

extension TitleOrderCommand {
  /// A sender that applies the command to a store at once, as the arriving row would.
  @MainActor
  static func applying(to store: WorkspaceTabStore) -> TitleOrderSender {
    { command in
      switch command {
      case .renameTab(let id, let title): _ = store.renameTab(id, title: title)
      case .clearTabTitle(let id): _ = store.clearTabTitle(id)
      case .reorderTab(let id, let before): _ = store.reorderTab(id, before: before)
      case .renameWorkspace, .renamePane, .clearPaneTitle: break
      }
    }
  }
}
