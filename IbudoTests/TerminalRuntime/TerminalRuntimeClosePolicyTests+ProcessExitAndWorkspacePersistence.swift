import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
extension TerminalRuntimeClosePolicyTests {

  func testPrepareExistingTerminalsCanDeferRestoredSessionLaunches() {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/tmp/ibudo-close-policy"
    )
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let bootstrap = TerminalRuntimeBootstrap(
      registry: registry,
      defaultTerminalCWD: "/tmp/ibudo-close-policy"
    )

    bootstrap.prepareExistingTerminals(in: store, launchMode: .deferRestoredSession)

    XCTAssertEqual(adapter.prepareRequests, [])
  }

  func testWorkspaceTabCloseDestroysAllTerminalHandlesInClosedTab() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-2"), .succeeded)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.close", payload: ["workspace_tab_id": .string("tab-2")]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close")))
    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-2", "pane-3"])
    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id), ["tab-1"])
  }

  func testWorkspaceTabCloseDestroysSSHTerminalHandlesInClosedTab() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    try Self.replacePaneWithSSHTerminal("pane-2", in: runtime)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.close", payload: ["workspace_tab_id": .string("tab-2")]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close")))
    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-2"])
    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id), ["tab-1"])
  }

  func testWorkspaceTabCloseLastTabRejectionDoesNotDestroyTerminalHandle() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.close", payload: ["workspace_tab_id": .string("tab-1")]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Cannot close the last workspace tab.",
          diagnosticCode: "last_workspace_tab"
        ))
    )
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [])
    XCTAssertEqual(runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-1")?.state, .running)
  }

  func testMissingOwnerProcessExitRecordsRegistryExitWithoutCrashing() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let lines = InMemoryTraceLineSink()
    let runtime = try Self.runtime(adapter: adapter, lineSink: lines.enqueue)

    adapter.emitProcessExit("missing-pane", status: .exited(code: 0))

    XCTAssertNil(runtime.terminalRuntimeRegistry.debugSnapshot(for: "missing-pane"))
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [])
    XCTAssertEqual(
      runtime.selectedWorkspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-1"])
    XCTAssertTrue(lines.lines.contains { $0.contains("terminal.lifecycle.process_exit_stale") })
  }
}

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
