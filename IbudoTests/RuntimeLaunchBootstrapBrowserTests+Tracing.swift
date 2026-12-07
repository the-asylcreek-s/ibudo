import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import XCTest

@MainActor
extension RuntimeLaunchBootstrapBrowserTests {
  func testBrowserDispatchTraceUsesValidatedExplicitTargetInsteadOfAmbientTarget() async throws {
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let traceRecorder = RuntimeTraceRecorder(lineSink: lines.enqueue)
    let runtime = try Self.runtime(runtimeTraceRecorder: traceRecorder)
    let target = try prepareBrowserPane(in: runtime)
    _ = try await runtime.dispatchBrowserOpen(
      ActionRequest(id: "browser.open_url", payload: ["url": .string("second.example")]),
      context: runtime.currentActionContext())
    let ambient = try XCTUnwrap(runtime.browserPanes().first { $0.id != target.id })
    var context = runtime.currentActionContext()
    context.deliveryTargetPane = PaneActionContext(
      id: ambient.id,
      index: ambient.displayIndex,
      kind: .browser,
      title: ambient.effectiveTitle)

    let result = RuntimeLaunchBootstrap.dispatchWithTrace(
      explicitRequest(
        "browser.copy_url",
        tabID: runtime.workspaceTabStore.selectedTabID,
        paneID: target.id),
      context: context,
      runtime: runtime.commandRoutingRuntime,
      source: "menu",
      tracing: ActionDispatchTraceContext(runtimeTraceRecorder: traceRecorder))

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "browser.copy_url")))
    let records = try RuntimeLaunchBootstrapTests.parseTraceObjects(
      from: lines.lines,
      named: "action.dispatch")
    let attributes = try XCTUnwrap(records.last?["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["action.id"] as? String, "browser.copy_url")
    XCTAssertEqual(attributes["action.source"] as? String, "menu")
    XCTAssertEqual(attributes["action.result"] as? String, "succeeded")
    XCTAssertEqual(
      attributes["context.workspace_tab_id"] as? String,
      runtime.workspaceTabStore.selectedTabID.rawValue)
    XCTAssertEqual(attributes["context.pane_id"] as? String, target.id.rawValue)
    XCTAssertEqual(attributes["context.pane_kind"] as? String, "browser")

    let terminal = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first {
        $0.kind.isTerminalLike
      })
    _ = RuntimeLaunchBootstrap.dispatchWithTrace(
      explicitRequest(
        "browser.copy_url",
        tabID: runtime.workspaceTabStore.selectedTabID,
        paneID: terminal.id),
      context: context,
      runtime: runtime.commandRoutingRuntime,
      source: "menu",
      tracing: ActionDispatchTraceContext(runtimeTraceRecorder: traceRecorder))
    let invalidAttributes = try XCTUnwrap(
      RuntimeLaunchBootstrapTests.parseTraceObjects(
        from: lines.lines,
        named: "action.dispatch"
      ).last?["attributes"] as? [String: Any])
    XCTAssertNil(invalidAttributes["context.pane_kind"])

    context.keyboardOwnerPane = PaneActionContext(
      id: target.id,
      index: target.displayIndex,
      kind: .browser,
      title: target.effectiveTitle)
    _ = RuntimeLaunchBootstrap.dispatchWithTrace(
      ActionRequest(id: "browser.copy_url"),
      context: context,
      runtime: runtime.commandRoutingRuntime,
      source: "shortcut",
      tracing: ActionDispatchTraceContext(runtimeTraceRecorder: traceRecorder))
    let capturedAttributes = try XCTUnwrap(
      RuntimeLaunchBootstrapTests.parseTraceObjects(
        from: lines.lines,
        named: "action.dispatch"
      ).last?["attributes"] as? [String: Any])
    XCTAssertEqual(capturedAttributes["context.pane_id"] as? String, target.id.rawValue)
    XCTAssertEqual(capturedAttributes["context.pane_kind"] as? String, "browser")
  }
}
