import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoServices

/// New tabs and workspaces and workspace deletes go out as one server command from the owner's
/// runtime and from a viewer's graph alike. The rows come in on the stream, and the Mac that asked
/// then shows the new tab or workspace with the keyboard on it.
@MainActor
final class SessionCreateWiringTests: XCTestCase {
  private let newTab = ActionRequest(id: "workspace_tab.create")
  private let newWorkspace = ActionRequest(id: "workspace.create")
  private let deleteFeature = ActionRequest(
    id: "workspace.delete", payload: ["workspace_id": .string("feature")])

  static func receipt(_ id: ActionID, tab: String, pane: String, workspace: String? = nil)
    -> ActionDispatchResult
  {
    var details: [String: LocalControlJSONValue] = [
      "workspace_tab_id": .string(tab), "pane_id": .string(pane),
    ]
    if let workspace { details["workspace_id"] = .string(workspace) }
    return .succeeded(ActionDispatchReceipt(actionID: id, details: details))
  }

  /// The peer adds a tab to the shown workspace and reports it as `tab.create` does.
  private func peerTab(_ peer: WorkspaceStore, _ channel: RecordingCommandChannel) throws -> (
    tab: WorkspaceTabID, pane: PaneContentID
  ) {
    guard case .created(let tabID) = peer.selectedTabStore.createTab(select: false),
      let pane = peer.selectedTabStore.tabs.last?.paneContents.first?.id
    else { throw CancellationError() }
    channel.created = ["tabID": tabID.rawValue, "paneID": pane.rawValue, "slotID": "slot"]
    return (tabID, pane)
  }

  /// The peer adds a workspace and reports it as `workspace.create` does.
  private func peerWorkspace(_ peer: WorkspaceStore, _ channel: RecordingCommandChannel) throws -> (
    workspace: WorkspaceID, tab: WorkspaceTabID, pane: PaneContentID
  ) {
    guard case .created(let workspaceID) = peer.createWorkspace(name: "Workspace 3"),
      let workspace = peer.workspaces.first(where: { $0.id == workspaceID }),
      let tab = workspace.tabStore.tabs.first, let pane = tab.paneContents.first?.id
    else { throw CancellationError() }
    peer.selectWorkspace(WorkspaceStore.defaultWorkspaceID)
    channel.created = [
      "workspaceID": workspaceID.rawValue, "tabID": tab.id.rawValue, "paneID": pane.rawValue,
      "slotID": "slot",
    ]
    return (workspaceID, tab.id, pane)
  }

  private func choose(_ actionID: ActionID, _ query: String, in palette: CommandPaletteController)
    async throws
  {
    await palette.waitForPendingSearchForTesting()
    palette.updateQuery(query)
    await palette.waitForPendingSearchForTesting()
    let index = try XCTUnwrap(
      palette.flatRows.firstIndex { $0.primaryAction.actionID == actionID }, "\(actionID) not found")
    palette.moveSelection(index - palette.selectedIndex)
  }

  func testOwnerPaletteProgramRowAsksForATabRunningIt() async throws {
    var config = IbudoConfig.defaults
    config.terminal.programs = [
      TerminalProgram(id: "lazygit", name: "Lazygit", command: "lazygit", openIn: .tab)
    ]
    let harness = try await StreamHarness(
      configuration: ConfigurationBootstrapResult(
        config: config, keymap: .defaults,
        paths: ConfigurationPaths(
          configURL: URL(fileURLWithPath: "/dev/null"),
          keymapURL: URL(fileURLWithPath: "/dev/null")),
        createdFiles: [], configState: .loaded, keymapState: .defaulted, diagnostics: []))
    try await harness.start()
    let channel = RecordingCommandChannel.attach(to: try XCTUnwrap(harness.writer.sessionCommands))
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let created = try peerTab(peer, channel)
    let palette = harness.viewer.commandPaletteController
    palette.open(context: harness.viewer.currentActionContext(focusedWindowID: nil))
    try await choose("program.open", "lazygit", in: palette)

    palette.runSelected()
    try await eventually { channel.sent.count == 1 }
    XCTAssertEqual(channel.sent.map(\.operation), ["tab.create"])
    XCTAssertEqual(channel.sent.first?.arguments["program"], "lazygit")

    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    await palette.waitForPendingDispatchForTesting()
    XCTAssertEqual(harness.store.selectedTabStore.selectedTabID, created.tab)
    try await harness.stop()
  }

  func testOwnerPaletteNewTabWaitsForTheRowThenSelectsItWithTheKeyboard() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let channel = RecordingCommandChannel.attach(to: try XCTUnwrap(harness.writer.sessionCommands))
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let created = try peerTab(peer, channel)
    let before = harness.store.selectedTabStore.tabs.map(\.id)
    let selected = harness.store.selectedTabStore.selectedTabID
    let palette = harness.viewer.commandPaletteController
    palette.open(context: harness.viewer.currentActionContext(focusedWindowID: nil))
    try await choose("workspace_tab.create", "new tab", in: palette)

    palette.runSelected()
    try await eventually { channel.sent.count == 1 }
    XCTAssertEqual(channel.sent.map(\.operation), ["tab.create"])
    XCTAssertEqual(harness.store.selectedTabStore.tabs.map(\.id), before)
    XCTAssertEqual(harness.store.selectedTabStore.selectedTabID, selected)

    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    await palette.waitForPendingDispatchForTesting()

    XCTAssertEqual(harness.store.selectedTabStore.selectedTabID, created.tab)
    XCTAssertEqual(harness.viewer.paneKeyboardOwner(in: created.tab), created.pane)
    try await harness.stop()
  }

  func testOwnerSyncNewTabUpdatesTheTabStripWhenTheRowArrives() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let channel = RecordingCommandChannel.attach(to: try XCTUnwrap(harness.writer.sessionCommands))
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let created = try peerTab(peer, channel)
    let oldTab = harness.store.selectedTabStore.selectedTabID

    let result = harness.viewer.actionDispatcher.dispatch(
      newTab, context: harness.viewer.currentActionContext())
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: newTab.id)))
    harness.projection.refresh()
    try await eventually { channel.sent.count == 1 }
    XCTAssertEqual(harness.projection.model.selectedTabID, oldTab)

    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    try await eventually { harness.store.selectedTabStore.selectedTabID == created.tab }

    XCTAssertEqual(harness.projection.model.tabs.filter(\.isSelected).map(\.id), [created.tab])
    XCTAssertEqual(harness.projection.model.selectedTabID, created.tab)
    try await harness.stop()
  }

  func testOwnerSyncNewWorkspaceUpdatesTheTabStripWhenTheRowsArrive() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let channel = RecordingCommandChannel.attach(to: try XCTUnwrap(harness.writer.sessionCommands))
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let created = try peerWorkspace(peer, channel)

    let result = harness.viewer.actionDispatcher.dispatch(
      newWorkspace, context: harness.viewer.currentActionContext())
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: newWorkspace.id)))
    harness.projection.refresh()
    try await eventually { channel.sent.count == 1 }

    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    try await eventually { harness.store.selectedWorkspaceID == created.workspace }

    XCTAssertEqual(harness.projection.model.selectedTabID, created.tab)
    try await harness.stop()
  }

  func testNewestInFlightCreateSelectsItsTabInEitherReplyOrder() async throws {
    try await assertNewestCreateWins(replyOrder: [0, 1])
    try await assertNewestCreateWins(replyOrder: [1, 0])
  }

  private func assertNewestCreateWins(replyOrder: [Int]) async throws {
    let store = WorkspaceStore()
    let tabs = store.selectedTabStore
    let source = try XCTUnwrap(tabs.selectedTab?.paneContents.first?.id)
    let original = tabs.selectedTabID
    var replies: [CheckedContinuation<SessionCreatedTab, Never>] = []
    let creator = SessionCreator(
      sender: { { _ in await withCheckedContinuation { replies.append($0) } } },
      store: { store }, layoutChanges: LayoutChangeSignal())
    let creatorCopy = creator

    func start(_ creator: SessionCreator) -> Task<ActionDispatchResult, Never> {
      Task { @MainActor in
        await creator.createTab(
          from: source, in: store.selectedWorkspaceID, actionID: "workspace_tab.create"
        ) { _ = tabs.selectTab($0.tabID) }
      }
    }

    let first = start(creator)
    try await eventually { replies.count == 1 }
    let second = start(creatorCopy)
    try await eventually { replies.count == 2 }
    let requests = [first, second]
    let createdTabs: [WorkspaceTabID] = ["first-create", "second-create"]
    var expectedSelection = original
    for index in replyOrder {
      let tab = createdTabs[index]
      let pane = PaneContentID("pane-\(tab.rawValue)")
      replies[index].resume(
        returning: SessionCreatedTab(workspaceID: nil, tabID: tab.rawValue, paneID: pane.rawValue))
      _ = tabs.createTab(tabID: tab, paneID: pane, select: false)
      let result = await requests[index].value
      XCTAssertEqual(
        result,
        Self.receipt("workspace_tab.create", tab: tab.rawValue, pane: pane.rawValue))
      if index == 1 { expectedSelection = tab }
      XCTAssertEqual(tabs.selectedTabID, expectedSelection, "Reply order: \(replyOrder)")
    }
    XCTAssertTrue(tabs.tabs.contains { $0.id == createdTabs[0] })
    XCTAssertEqual(tabs.selectedTabID, createdTabs[1], "Reply order: \(replyOrder)")
  }

  func testOwnerNewTabKeepsTheSelectionWhenTheUserMovedOn() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let channel = RecordingCommandChannel.attach(to: try XCTUnwrap(harness.writer.sessionCommands))
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let created = try peerTab(peer, channel)
    let store = harness.store.selectedTabStore
    let other = try XCTUnwrap(store.tabs.first { $0.id != store.selectedTabID }).id
    let dispatcher = harness.viewer.actionDispatcher
    let context = harness.viewer.currentActionContext()

    let creating = Task { @MainActor in try await dispatcher.dispatchAsync(newTab, context: context) }
    try await eventually { channel.sent.count == 1 }
    _ = store.selectTab(other)
    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    let result = try await creating.value

    XCTAssertEqual(
      result,
      Self.receipt("workspace_tab.create", tab: created.tab.rawValue, pane: created.pane.rawValue))
    XCTAssertEqual(store.selectedTabID, other)
    XCTAssertTrue(store.tabs.map(\.id).contains(created.tab))
    try await harness.stop()
  }

  func testOwnerNewWorkspaceSendsOneCommandAndShowsItWhenTheRowsArrive() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let channel = RecordingCommandChannel.attach(to: try XCTUnwrap(harness.writer.sessionCommands))
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let created = try peerWorkspace(peer, channel)
    let count = harness.store.workspaces.count
    let dispatcher = harness.viewer.actionDispatcher
    let context = harness.viewer.currentActionContext()

    let creating = Task { @MainActor in
      try await dispatcher.dispatchAsync(newWorkspace, context: context)
    }
    try await eventually { channel.sent.count == 1 }
    XCTAssertEqual(channel.sent, [.init(operation: "workspace.create", arguments: ["name": ""])])
    XCTAssertEqual(harness.store.workspaces.count, count)

    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    let result = try await creating.value

    XCTAssertEqual(
      result,
      Self.receipt(
        "workspace.create", tab: created.tab.rawValue, pane: created.pane.rawValue,
        workspace: created.workspace.rawValue))
    XCTAssertEqual(harness.store.selectedWorkspaceID, created.workspace)
    XCTAssertEqual(harness.viewer.paneKeyboardOwner(in: created.tab), created.pane)
    try await harness.stop()
  }

  func testOwnerRefusalIsUnavailableAndChangesNothing() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let channel = RecordingCommandChannel.attach(to: try XCTUnwrap(harness.writer.sessionCommands))
    channel.refusal = "cwd_unavailable"
    let before = harness.store.selectedTabStore.tabs.map(\.id)

    let result = try await harness.viewer.actionDispatcher.dispatchAsync(
      newTab, context: harness.viewer.currentActionContext())

    guard case .unavailable(let unavailable) = result else { return XCTFail("\(result)") }
    XCTAssertEqual(unavailable.diagnosticCode, "cwd_unavailable")
    XCTAssertEqual(harness.store.selectedTabStore.tabs.map(\.id), before)
    try await harness.stop()
  }

  func testOwnerWorkspaceDeleteAsksThenSendsAcknowledgedAndWaitsForTheRows() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let channel = RecordingCommandChannel.attach(to: try XCTUnwrap(harness.writer.sessionCommands))
    channel.refusal = "requires_confirmation"
    let dispatcher = harness.viewer.actionDispatcher
    let context = harness.viewer.currentActionContext()

    let asked = try await dispatcher.dispatchAsync(deleteFeature, context: context)
    guard case .requiresConfirmation(let prompt) = asked else { return XCTFail("\(asked)") }
    XCTAssertEqual(prompt.title, "Delete Workspace?")
    XCTAssertEqual(harness.store.workspaces.count, 2)

    channel.refusal = nil
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    XCTAssertTrue(peer.removeSessionWorkspace("feature"))
    let deleting = Task { @MainActor in
      try await dispatcher.dispatchAsync(
        deleteFeature, context: context, confirmation: .confirmed(prompt.id))
    }
    try await eventually { channel.sent.count == 2 }
    XCTAssertEqual(channel.sent.map(\.operation), ["workspace.delete", "workspace.delete"])
    XCTAssertEqual(channel.sent.map { $0.arguments["acknowledged"] }, ["false", "true"])
    XCTAssertEqual(harness.store.workspaces.count, 2)

    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    let result = try await deleting.value

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace.delete")))
    XCTAssertEqual(harness.store.workspaces.map(\.id), [WorkspaceStore.defaultWorkspaceID])
    try await harness.stop()
  }

  func testPeerDeleteOfTheShownWorkspaceFallsBackAndAnotherMacKeepsItsSelection() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    XCTAssertTrue(peer.removeSessionWorkspace("feature"))
    harness.store.selectWorkspace("feature")

    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(2)

    XCTAssertEqual(harness.store.workspaces.map(\.id), [WorkspaceStore.defaultWorkspaceID])
    XCTAssertEqual(harness.store.selectedWorkspaceID, WorkspaceStore.defaultWorkspaceID)
    XCTAssertNotNil(harness.store.selectedTabStore.selectedTab)
    try await harness.stop()
  }

  func testPeerDeleteOfAnotherWorkspaceLeavesTheSelectionAlone() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    XCTAssertTrue(peer.removeSessionWorkspace("feature"))
    let shown = harness.store.selectedWorkspaceID
    let selectedTab = harness.store.selectedTabStore.selectedTabID

    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(2)

    XCTAssertEqual(harness.store.selectedWorkspaceID, shown)
    XCTAssertEqual(harness.store.selectedTabStore.selectedTabID, selectedTab)
    try await harness.stop()
  }

  /// The palette, the keyboard and local control pick the awaited path from the descriptor.
  func testCreatesAndDeletesNeedTheAsyncDispatchOnTheOwner() async throws {
    let harness = try await StreamHarness()
    let dispatcher = harness.viewer.actionDispatcher
    for request in [newTab, newWorkspace, deleteFeature] {
      XCTAssertTrue(dispatcher.requiresAsyncDispatch(request), "\(request.id)")
    }
  }
}

@MainActor
extension ForwardedPaneOwnershipTests {
  func testViewerNewTabSendsOneCommandAndShowsItWhenTheRowArrives() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    let channel = RecordingCommandChannel.attach(
      to: try XCTUnwrap(stream.graph.sessionWriter.sessionCommands))
    guard case .created(let tabID) = stream.peer.selectedTabStore.createTab(select: false),
      let pane = stream.peer.selectedTabStore.tabs.last?.paneContents.first?.id
    else { return XCTFail("The peer made no tab") }
    channel.created = ["tabID": tabID.rawValue, "paneID": pane.rawValue, "slotID": "slot"]
    let tabs = stream.graph.workspaceStore.selectedTabStore
    let before = tabs.tabs.map(\.id)
    XCTAssertTrue(
      ActionDispatcher(registry: stream.graph.actionRegistry).requiresAsyncDispatch(
        ActionRequest(id: "workspace_tab.create")))

    let creating = Task { @MainActor in
      try await stream.graph.dispatchAsync(ActionRequest(id: "workspace_tab.create"))
    }
    try await eventually { channel.sent.count == 1 }
    XCTAssertEqual(channel.sent.map(\.operation), ["tab.create"])
    XCTAssertEqual(tabs.tabs.map(\.id), before)

    try await stream.sendPeerChange()
    let result = try await creating.value

    XCTAssertEqual(
      result,
      SessionCreateWiringTests.receipt(
        "workspace_tab.create", tab: tabID.rawValue, pane: pane.rawValue))
    XCTAssertEqual(tabs.selectedTabID, tabID)
    XCTAssertTrue(stream.holdsFocus(pane, in: tabID))
  }

  func testViewerNewWorkspaceSendsOneCommandAndShowsItWhenTheRowsArrive() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    let channel = RecordingCommandChannel.attach(
      to: try XCTUnwrap(stream.graph.sessionWriter.sessionCommands))
    guard case .created(let workspaceID) = stream.peer.createWorkspace(name: "Workspace 3"),
      let workspace = stream.peer.workspaces.first(where: { $0.id == workspaceID }),
      let tab = workspace.tabStore.tabs.first, let pane = tab.paneContents.first?.id
    else { return XCTFail("The peer made no workspace") }
    stream.peer.selectWorkspace(WorkspaceStore.defaultWorkspaceID)
    channel.created = [
      "workspaceID": workspaceID.rawValue, "tabID": tab.id.rawValue, "paneID": pane.rawValue,
      "slotID": "slot",
    ]
    let count = stream.graph.workspaceStore.workspaces.count

    let creating = Task { @MainActor in
      try await stream.graph.dispatchAsync(ActionRequest(id: "workspace.create"))
    }
    try await eventually { channel.sent.count == 1 }
    XCTAssertEqual(channel.sent, [.init(operation: "workspace.create", arguments: ["name": ""])])
    XCTAssertEqual(stream.graph.workspaceStore.workspaces.count, count)

    try await stream.sendPeerChange()
    let result = try await creating.value

    XCTAssertEqual(
      result,
      SessionCreateWiringTests.receipt(
        "workspace.create", tab: tab.id.rawValue, pane: pane.rawValue,
        workspace: workspaceID.rawValue))
    XCTAssertEqual(stream.graph.workspaceStore.selectedWorkspaceID, workspaceID)
    XCTAssertTrue(stream.holdsFocus(pane, in: tab.id))
  }

  func testViewerWorkspaceDeleteAsksThenSendsAcknowledgedAndWaitsForTheRows() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    let channel = RecordingCommandChannel.attach(
      to: try XCTUnwrap(stream.graph.sessionWriter.sessionCommands))
    channel.refusal = "requires_confirmation"
    let request = ActionRequest(
      id: "workspace.delete", payload: ["workspace_id": .string("feature")])

    let asked = try await stream.graph.dispatchAsync(request)
    guard case .requiresConfirmation(let prompt) = asked else { return XCTFail("\(asked)") }
    XCTAssertEqual(prompt.title, "Delete Workspace?")

    channel.refusal = nil
    XCTAssertTrue(stream.peer.removeSessionWorkspace("feature"))
    let deleting = Task { @MainActor in
      try await stream.graph.dispatchAsync(request, confirmation: .confirmed(prompt.id))
    }
    try await eventually { channel.sent.count == 2 }
    XCTAssertEqual(channel.sent.map { $0.arguments["acknowledged"] }, ["false", "true"])
    XCTAssertEqual(stream.graph.workspaceStore.workspaces.count, 2)

    try await stream.sendPeerChange()
    let result = try await deleting.value

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace.delete")))
    XCTAssertEqual(
      stream.graph.workspaceStore.workspaces.map(\.id), [WorkspaceStore.defaultWorkspaceID])
  }
}
