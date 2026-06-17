import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapTests {
  func testPrimaryCommandsBelongToViewMenu() {
    XCTAssertEqual(IbudoCommandMenuDescriptor.newTabMenu, .view)
    XCTAssertEqual(IbudoCommandMenuDescriptor.commandPaletteMenu, .view)
  }

  func testRuntimeRetainsRuntimeTraceRecorder() throws {
    let database = try Self.migratedDatabase()
    let traceRecorder = RuntimeTraceRecorder(lineSink: { _ in })

    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: traceRecorder
    )

    XCTAssertTrue(runtime.runtimeTraceRecorder === traceRecorder)
  }

  func testRuntimeRetainsPostDispatchObserver() throws {
    let database = try Self.migratedDatabase()
    var observedRequestID: ActionID?
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      postDispatchObserver: { request, _ in
        observedRequestID = request.id
      }
    )

    let request = ActionRequest(id: "workspace_tab.next")
    runtime.postDispatchObserver?(request, .succeeded(ActionDispatchReceipt(actionID: request.id)))

    XCTAssertEqual(observedRequestID, "workspace_tab.next")
  }

  func testRuntimeCreatesPaletteControllerAndUsageStore() throws {
    let database = try Self.migratedDatabase()
    let runtimeTraceRecorder = Self.testTraceRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      copyToPasteboard: { _ in }
    )

    XCTAssertNotNil(runtime.commandPaletteController)
    XCTAssertNotNil(runtime.commandUsageStore)
  }

  func testRuntimeRouteContextReflectsSelectedWorkspaceTab() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let context = runtime.currentActionContext(focusedWindowID: "window-1")

    XCTAssertEqual(context.focusedWindowID, "window-1")
    XCTAssertEqual(context.workspaceTab?.id, "tab-2")
    XCTAssertEqual(context.workspaceTab?.index, 2)
  }

  func testDuplicateShortcutActionBindingsDoNotCrashRuntimeBootstrap() throws {
    let database = try Self.migratedDatabase()
    let configuration = ConfigurationBootstrapResult(
      config: .defaults,
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .workspace,
          shortcut: Shortcut("cmd-p"),
          value: .action("command_palette.open", payload: [:])
        ),
        KeymapBinding(
          context: .workspace,
          shortcut: Shortcut("cmd-shift-p"),
          value: .action("command_palette.open", payload: [:])
        ),
      ]),
      paths: ConfigurationPaths(
        configURL: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
          "config.toml"),
        keymapURL: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
          "keymap.jsonc")
      ),
      createdFiles: [],
      configState: .defaulted,
      keymapState: .loaded,
      diagnostics: []
    )

    XCTAssertNoThrow(
      try RuntimeLaunchBootstrap.runtime(
        configuration: configuration,
        database: database,
        runtimeTraceRecorder: Self.testTraceRecorder(),
        copyToPasteboard: { _ in }
      ))
  }

  func testRootSearchContextIncludesFocusedPaneAndPanelContexts() {
    let contexts = ActionContextDeriver.activeContexts(
      for: ActionContextSnapshot(
        workspaceTab: WorkspaceTabContext(id: "workspace-tab-0", index: 0, title: "Workspace"),
        focusedPane: PaneActionContext(id: "pane-1", index: 0, kind: .terminal, title: "Terminal"),
        activePanelMode: .git
      ))

    XCTAssertEqual(contexts, [.terminalPane, .gitPanel, .workspaceTab, .workspace])
  }

  func testRootSearchContextIncludesTerminalLikeContextsForSSHTerminalPane() {
    let contexts = ActionContextDeriver.activeContexts(
      for: ActionContextSnapshot(
        workspaceTab: WorkspaceTabContext(id: "workspace-tab-0", index: 0, title: "Workspace"),
        focusedPane: PaneActionContext(id: "pane-1", index: 0, kind: .sshTerminal, title: "SSH"),
        activePanelMode: .git
      ))

    XCTAssertEqual(contexts, [.sshPane, .terminalPane, .gitPanel, .workspaceTab, .workspace])
  }

  func testRuntimeRecordsShortcutDiagnosticsAtLaunch() throws {
    let database = try Self.migratedDatabase()
    let recorder = InMemoryLifecycleRecorder()
    let configuration = ConfigurationBootstrapResult(
      config: .defaults,
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .workspace,
          shortcut: Shortcut("cmd-y"),
          value: .action("missing.action", payload: [:])
        )
      ]),
      paths: ConfigurationPaths(
        configURL: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
          "config.toml"),
        keymapURL: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
          "keymap.jsonc")
      ),
      createdFiles: [],
      configState: .defaulted,
      keymapState: .loaded,
      diagnostics: []
    )

    _ = try RuntimeLaunchBootstrap.runtime(
      configuration: configuration,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      recorder: recorder
    )

    XCTAssertEqual(
      recorder.events,
      [
        .warning(
          "command_routing.shortcut.invalid action_id=missing.action "
            + "context=Workspace shortcut=cmd-y diagnostic_code=unknown_action_id"
        )
      ]
    )
  }

  func testRuntimeStartupCommandRoutingSpanIsChildOfRuntimeSpan() throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    _ = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in }
    )

    let runtimeRecord = try Self.parseTraceObject(
      from: lines.lines,
      named: "startup.runtime"
    )
    let commandRoutingRecord = try Self.parseTraceObject(
      from: lines.lines,
      named: "startup.command_routing"
    )

    let runtimeTraceID = try XCTUnwrap(runtimeRecord["traceId"] as? String)
    let runtimeSpanID = try XCTUnwrap(runtimeRecord["spanId"] as? String)
    let commandRoutingTraceID = try XCTUnwrap(commandRoutingRecord["traceId"] as? String)
    let commandRoutingParentSpanID = try XCTUnwrap(commandRoutingRecord["parentSpanId"] as? String)

    XCTAssertEqual(runtimeTraceID, commandRoutingTraceID)
    XCTAssertEqual(runtimeSpanID, commandRoutingParentSpanID)
  }
}
