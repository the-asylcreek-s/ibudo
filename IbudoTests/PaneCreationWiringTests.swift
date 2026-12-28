import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

/// A split goes out as `pane.create` from the owner's runtime and from a viewer's graph alike. The
/// pane comes in on the stream, and the Mac that asked then has the keyboard on it.
@MainActor
final class PaneCreationWiringTests: XCTestCase {
  private let sent = RecordingCommandChannel.Sent(
    operation: "pane.create",
    arguments: [
      "workspaceTabID": "tab-a", "sourcePaneID": "pane-a", "placement": "splitRight",
      "kind": "terminal",
    ])
  private let request = ActionRequest(
    id: "pane.split_right",
    payload: ["workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-a")])

  private func paneShape(_ store: WorkspaceStore) -> [String] {
    store.workspaces.flatMap(\.tabStore.tabs).map {
      "\($0.id.rawValue):\($0.paneContents.map(\.id.rawValue))"
    }
  }

  func testOwnerSplitSendsTheCommandAndTakesTheKeyboardWhenTheRowArrives() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let channel = RecordingCommandChannel.attach(to: try XCTUnwrap(harness.writer.sessionCommands))
    let peer = try harness.peerStore()
    let base = try harness.rows(of: peer)
    let created = try StreamFixtures.split(peer, tab: "tab-a")
    channel.createdPaneID = created.rawValue
    let before = paneShape(harness.store)
    let dispatcher = harness.viewer.actionDispatcher
    let context = harness.viewer.currentActionContext()

    let splitting = Task { @MainActor in
      try await dispatcher.dispatchAsync(request, context: context)
    }
    try await eventually { channel.sent.count == 1 }
    XCTAssertEqual(channel.sent, [sent])
    XCTAssertEqual(paneShape(harness.store), before, "Nothing changes before the row arrives")

    harness.send(harness.batch(2, "peer1", from: base, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(2)
    let result = try await splitting.value

    XCTAssertEqual(
      result,
      .succeeded(
        ActionDispatchReceipt(actionID: request.id, details: ["pane_id": .string(created.rawValue)])))
    XCTAssertNotEqual(paneShape(harness.store), before)
    XCTAssertEqual(harness.viewer.paneKeyboardOwner(in: "tab-a"), created)
    try await harness.stop()
  }
}

@MainActor
extension ForwardedPaneOwnershipTests {
  func testViewerSplitSendsTheCommandAndTakesTheKeyboardWhenTheRowArrives() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    let channel = RecordingCommandChannel.attach(
      to: try XCTUnwrap(stream.graph.sessionWriter.sessionCommands))
    let created = try StreamFixtures.split(stream.peer, tab: "tab-a")
    channel.createdPaneID = created.rawValue
    let before = stream.tab("tab-a")
    let request = ActionRequest(
      id: "pane.split_right",
      payload: ["workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-a")])

    let splitting = Task { @MainActor in try await stream.graph.dispatchAsync(request) }
    try await eventually { channel.sent.count == 1 }
    XCTAssertEqual(
      channel.sent,
      [
        .init(
          operation: "pane.create",
          arguments: [
            "workspaceTabID": "tab-a", "sourcePaneID": "pane-a", "placement": "splitRight",
            "kind": "terminal",
          ])
      ])
    XCTAssertEqual(stream.tab("tab-a"), before, "Nothing changes before the row arrives")
    XCTAssertTrue(stream.holdsFocus("pane-a"))

    try await stream.sendPeerChange()
    let result = try await splitting.value

    XCTAssertEqual(
      result,
      .succeeded(
        ActionDispatchReceipt(
          actionID: "pane.split_right", details: ["pane_id": .string(created.rawValue)])))
    XCTAssertEqual(stream.tab("tab-a")?.paneContents.map(\.id).contains(created), true)
    XCTAssertTrue(stream.holdsFocus(created))
  }

  func testViewerProgramOpensWhereTheOwnersListSays() async throws {
    let stream = try await startViewerStream(programs: [
      TerminalProgram(id: "lazygit", name: "Lazygit", command: "lazygit", openIn: .splitRight)
    ])
    defer { stream.graph.retire() }
    let channel = RecordingCommandChannel.attach(
      to: try XCTUnwrap(stream.graph.sessionWriter.sessionCommands))
    let created = try StreamFixtures.split(stream.peer, tab: "tab-a")
    channel.createdPaneID = created.rawValue
    let request = ActionRequest(id: "program.open", payload: ["program": .string("lazygit")])

    let creating = Task { @MainActor in try await stream.graph.dispatchAsync(request) }
    try await eventually { channel.sent.count == 1 }
    XCTAssertEqual(
      channel.sent,
      [
        .init(
          operation: "pane.create",
          arguments: [
            "workspaceTabID": "tab-a", "sourcePaneID": "pane-a", "placement": "splitRight",
            "kind": "terminal", "program": "lazygit",
          ])
      ])
    try await stream.sendPeerChange()
    let result = try await creating.value

    XCTAssertEqual(
      result,
      .succeeded(
        ActionDispatchReceipt(
          actionID: "program.open", details: ["pane_id": .string(created.rawValue)])))
  }

  func testViewerTerminalInAFolderSendsTheFolderToTheOwner() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    let channel = RecordingCommandChannel.attach(
      to: try XCTUnwrap(stream.graph.sessionWriter.sessionCommands))
    channel.createdPaneID = try StreamFixtures.split(stream.peer, tab: "tab-a").rawValue
    let request = ActionRequest(
      id: "terminal.new_pane", payload: ["cwd": .string("/work/app feature")])

    let creating = Task { @MainActor in try await stream.graph.dispatchAsync(request) }
    try await eventually { channel.sent.count == 1 }
    XCTAssertEqual(channel.sent.first?.arguments["cwd"], "/work/app feature")
    try await stream.sendPeerChange()
    XCTAssertSuccess(try await creating.value)
  }
}
