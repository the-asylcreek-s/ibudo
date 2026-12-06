import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell
@testable import IbudoServices

@MainActor
extension ForwardedPaneOwnershipTests {
  func testPaneTitlesChangeOnlyAfterStreamRowsArrive() async throws {
    let owner = try await StreamHarness()
    try await owner.start()
    let viewer = try await startViewerStream()
    defer { viewer.graph.retire() }
    let ownerChannel = RecordingCommandChannel.attach(to: try XCTUnwrap(owner.writer.sessionCommands))
    let viewerChannel = RecordingCommandChannel.attach(
      to: try XCTUnwrap(viewer.graph.sessionWriter.sessionCommands))

    let paneID: PaneContentID = "pane-b"
    let tabID: WorkspaceTabID = "tab-a"
    let metadata = ServerSessionEvent.metadata([paneID.rawValue: .init(cwd: nil, title: "Editor")])
    owner.send(metadata)
    viewer.send(metadata)
    try await eventually {
      [owner.tab(tabID), viewer.tab(tabID)].allSatisfy {
        $0?.paneContents.first { $0.id == paneID }?.effectiveTitle == "Editor"
      }
    }

    let ownerSurface = try XCTUnwrap(owner.projection.selectedBonsplitSurface())
    let viewerSurface = try XCTUnwrap(viewer.graph.selectedSurface())
    let ownerFocus = owner.tab(tabID)?.focusState
    let viewerFocus = viewer.tab(tabID)?.focusState
    let ownerFocusEvents = owner.adapter.focusedPaneContentIDs
    let viewerFocusEvents = viewer.adapter.focusedPaneContentIDs

    func assertTitle(
      _ override: String?, label: String, source: TerminalTitleSource,
      file: StaticString = #filePath, line: UInt = #line
    ) throws {
      for tab in [owner.tab(tabID), viewer.tab(tabID)] {
        let pane = try XCTUnwrap(tab?.paneContents.first { $0.id == paneID }, file: file, line: line)
        XCTAssertEqual(pane.titleOverride, override, file: file, line: line)
      }
      for surface in [ownerSurface, viewerSurface] {
        let id = try XCTUnwrap(surface.controller.allTabIds.first {
          surface.placeholderItem(for: $0)?.id == paneID
        }, file: file, line: line)
        XCTAssertEqual(surface.controller.tab(id)?.title, label, file: file, line: line)
        XCTAssertEqual(surface.controller.tab(id)?.hasCustomTitle, override != nil, file: file, line: line)
      }
      for registry in [owner.viewer.terminalRuntimeRegistry, viewer.graph.terminalRuntimeRegistry] {
        let entry = try XCTUnwrap(registry.debugSnapshot(for: paneID), file: file, line: line)
        XCTAssertEqual(entry.titleSource, source, file: file, line: line)
        XCTAssertEqual(entry.hasUserTitleOverride, override != nil, file: file, line: line)
      }
      XCTAssertEqual(owner.tab(tabID)?.focusState, ownerFocus, file: file, line: line)
      XCTAssertEqual(viewer.tab(tabID)?.focusState, viewerFocus, file: file, line: line)
      XCTAssertEqual(owner.adapter.focusedPaneContentIDs, ownerFocusEvents, file: file, line: line)
      XCTAssertEqual(viewer.adapter.focusedPaneContentIDs, viewerFocusEvents, file: file, line: line)
    }

    var arguments: [String: ActionPayload] = [
      "workspace_tab_id": .string(tabID.rawValue), "pane_id": .string(paneID.rawValue),
    ]
    var expected: [RecordingCommandChannel.Sent] = []
    var previous = owner.rows
    for (index, title) in [String?("Review"), nil].enumerated() {
      let operation = title == nil ? "pane.clear_title" : "pane.rename"
      arguments["title"] = title.map(ActionPayload.string)
      let request = ActionRequest(id: ActionID(rawValue: operation), payload: arguments)
      let context = owner.viewer.currentActionContext()
      let ownerResult = try await owner.viewer.actionDispatcher.dispatchAsync(request, context: context)
      owner.viewer.postDispatchObserver?(request, ownerResult)
      let viewerResult = try await viewer.graph.dispatchAsync(request)
      XCTAssertEqual(ownerResult, .succeeded(.init(actionID: request.id)))
      XCTAssertEqual(viewerResult, .succeeded(.init(actionID: request.id)))

      var wireArguments = ["paneID": paneID.rawValue]
      wireArguments["title"] = title
      expected.append(.init(operation: operation, arguments: wireArguments))
      XCTAssertEqual(ownerChannel.sent, expected)
      XCTAssertEqual(viewerChannel.sent, expected)
      if index == 0 {
        try assertTitle(nil, label: "Editor", source: .program)
      } else {
        try assertTitle("Review", label: "Review", source: .userOverride)
      }

      let sequence = UInt64(index + 2)
      let next = try SessionRestoreFixture.settingPaneTitle(title, paneID: paneID, in: previous)
      owner.send(owner.batch(sequence, "peer\(sequence)", from: previous, to: next))
      try await viewer.sendPeerChange(editRows: { _ in next })
      try await owner.waitForSequence(sequence)
      try assertTitle(title, label: title ?? "Editor", source: title == nil ? .program : .userOverride)
      previous = next
    }

    try await owner.stop()
    try await viewer.graph.sessionWriter.finishSaving()
    let ownerWrites = await owner.replaces()
    let viewerWrites = await viewer.owner.layout.submissions.filter { $0.method == "replace" }
    XCTAssertTrue(ownerWrites.isEmpty)
    XCTAssertTrue(viewerWrites.isEmpty)
  }

  func testPaneTitleRefusalReturnsServerCodeWithoutMutation() async throws {
    let owner = try await StreamHarness()
    try await owner.start()
    let runtime = owner.viewer
    let channel = RecordingCommandChannel.attach(to: try XCTUnwrap(owner.writer.sessionCommands))
    channel.refusal = "pane_not_found"
    let identity = runtime.localControlRuntimeIdentity
    let endpoint = LocalControlEndpoint(
      identity: identity, workspaceStore: owner.store, bundleID: "test", pid: getpid(),
      bridge: LocalControlDispatchBridge(
        resolver: LocalControlTargetResolver(workspaceStore: owner.store, identity: identity),
        dispatcher: runtime.commandRoutingRuntime.dispatcher,
        runActionAsync: RuntimeLaunchBootstrap.localControlAsyncRunner(
          commandRoutingRuntime: runtime.commandRoutingRuntime,
          runtimeTraceRecorder: runtime.runtimeTraceRecorder,
          postDispatchObserver: runtime.postDispatchObserver)),
      traceRecorder: LocalControlTraceRecorder(
        runtimeTraceRecorder: runtime.runtimeTraceRecorder, identity: identity))
    let before = owner.store.sessionPanes()
    let response = try await LocalControlEndpointFixture().responseAsync(
      from: endpoint, request: LocalControlEndpointTests.request(
        address: [
          "pane": "pane:pane-a", "workspace_tab": "tab:tab-a", "workspace": "workspace:base",
          "app_boot_id": identity.appBootID, "context_generation": identity.contextGeneration,
        ],
        intent: ["kind": "action.run", "action_id": "pane.rename", "payload": ["title": "Refused"]]))
    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.code, .actionUnavailable)
    XCTAssertEqual(response.error?.diagnosticCode, "pane_not_found")
    XCTAssertEqual(channel.sent, [
      .init(operation: "pane.rename", arguments: ["paneID": "pane-a", "title": "Refused"]),
    ])
    XCTAssertEqual(owner.store.sessionPanes(), before)
    try await owner.stop()
  }
}

/// Delivers a command acknowledgement without installing any rows.
@MainActor
func recordPaneTitleCommands(on runtime: IbudoRuntime) -> RecordingCommandChannel {
  let commands = ServerSessionCommands()
  runtime.sessionCommandsForTesting = commands
  return RecordingCommandChannel.attach(to: commands)
}
