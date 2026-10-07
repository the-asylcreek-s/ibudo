import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
@testable import IbudoDebug
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@MainActor
final class NvimSourceCommentHostedTests: XCTestCase {
  func testCommentTargetsOriginTabPreservesFocusAndRetriesIdempotently() throws {
    var projection: WorkspaceTabActionContextProjection?
    let runtime = try makeRuntime(refresh: { projection?.refresh() })
    let store = runtime.workspaceTabStore
    let selectedID = store.selectedTabID
    guard case .created(let originID) = store.createTab() else { return XCTFail("create tab") }
    let origin = try XCTUnwrap(store.tabs.first { $0.id == originID })
    let paneID = try XCTUnwrap(origin.focusState.selectedPaneContentID)
    register(runtime, paneID: paneID)
    let originContext = runtime.currentActionContext()
    _ = store.selectTab(selectedID)
    let focused = store.selectedTab?.focusState
    let panes = origin.paneContents
    projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)
    let request = commentRequest()

    for _ in 0..<2 {
      XCTAssertEqual(
        runtime.actionDispatcher.dispatch(request, context: originContext),
        .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.add_comment")))
    }
    let updated = try XCTUnwrap(store.tabs.first { $0.id == originID })
    XCTAssertEqual(updated.composerState.composerDraft.sourceComments.count, 1)
    XCTAssertEqual(
      projection?.composerProjection(for: originID)?.composerDraft.sourceComments,
      updated.composerState.composerDraft.sourceComments)
    XCTAssertEqual(
      updated.composerState.composerDraft.sourceComments.first?.selectedText, "unsaved source")
    XCTAssertEqual(updated.paneContents, panes)
    XCTAssertEqual(store.selectedTabID, selectedID)
    XCTAssertEqual(store.selectedTab?.focusState, focused)
    XCTAssertTrue(store.selectedTab?.composerState.composerDraft.sourceComments.isEmpty == true)

    let collision = runtime.actionDispatcher.dispatch(
      commentRequest(text: "changed"), context: originContext)
    guard case .failed(let failure) = collision else {
      return XCTFail("Expected collision failure")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "nvim_comment_id_collision")
    XCTAssertEqual(
      store.tabs.first { $0.id == originID }?.composerState.composerDraft.sourceComments.count, 1)
  }

  func testCommentRejectsStaleInstanceAndUntrustedPath() throws {
    let runtime = try makeRuntime()
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    register(runtime, paneID: paneID)
    let context = runtime.currentActionContext()
    let untrusted = runtime.actionDispatcher.dispatch(
      commentRequest(path: "/outside/file.swift"), context: context)
    guard case .failed = untrusted else { return XCTFail("Expected untrusted path failure") }
    register(runtime, paneID: paneID, instance: "replacement")
    let stale = runtime.actionDispatcher.dispatch(commentRequest(), context: context)
    guard case .unavailable = stale else { return XCTFail("Expected stale instance failure") }
    XCTAssertTrue(
      runtime.workspaceTabStore.selectedTab?.composerState.composerDraft.sourceComments.isEmpty
        == true)
  }

  func testLocalEndpointValidatesIdentityAndAcceptsBoundedLargeSnapshot() throws {
    let runtime = try makeRuntime()
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    register(runtime, paneID: paneID)
    let identity = runtime.localControlRuntimeIdentity
    let endpoint = LocalControlEndpoint(
      identity: identity, workspaceStore: runtime.workspaceStore, bundleID: "com.ibudo.tests",
      pid: getpid(),
      bridge: LocalControlDispatchBridge(
        resolver: LocalControlTargetResolver(
          workspaceStore: runtime.workspaceStore, identity: identity,
          terminalContextProviders: { runtime.terminalContextProviderSnapshot() }
        ), dispatcher: runtime.actionDispatcher),
      traceRecorder: LocalControlTraceRecorder(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
        identity: identity),
      nvimLifecycle: LocalControlNvimProviderLifecycle(activeProvider: { _ in
        NvimTerminalContextProviderSnapshot(status: .available, instanceID: "nvim-comments")
      })
    )
    let workspace = try XCTUnwrap(runtime.workspaceStore.selectedWorkspace?.id)
    let tab = runtime.workspaceTabStore.selectedTabID
    let address: [String: Any] = [
      "window": "window:main", "workspace": "workspace:\(workspace.rawValue)",
      "workspace_tab": "tab:\(tab.rawValue)", "pane": "pane:\(paneID.rawValue)",
      "origin_workspace": "workspace:\(workspace.rawValue)",
      "origin_workspace_tab": "tab:\(tab.rawValue)", "origin_pane": "pane:\(paneID.rawValue)",
      "app_boot_id": identity.appBootID, "context_generation": identity.contextGeneration,
    ]
    func submit(instance: String) throws -> [String: Any] {
      let envelope: [String: Any] = [
        "protocol": "ibudo-control", "schema_version": 1, "request_id": "comment-endpoint",
        "source": ["kind": "helper", "tool": "nvim", "instance_id": instance], "address": address,
        "intent": [
          "kind": "action.run", "action_id": "tool.nvim.add_comment",
          "payload": [
            "comment_id": "large-comment", "path": "/repo/unsaved.swift", "start_line": 1,
            "end_line": 2,
            "selected_text": String(repeating: "a", count: 65536) + "\n",
            "comment_text": String(repeating: "c", count: 8192),
          ],
        ],
      ]
      let data = try JSONSerialization.data(withJSONObject: envelope)
      XCTAssertLessThan(data.count, LocalControlSocketServer.maxRequestBytes)
      return try XCTUnwrap(
        JSONSerialization.jsonObject(with: endpoint.handle(data)) as? [String: Any])
    }
    let stale = try submit(instance: "stale-instance")
    XCTAssertEqual(stale["ok"] as? Bool, false)
    XCTAssertEqual(
      (stale["error"] as? [String: Any])?["diagnostic_code"] as? String, "nvim_instance_mismatch")
    identity.advanceContextGeneration()
    let valid = try submit(instance: "nvim-comments")
    XCTAssertEqual(valid["ok"] as? Bool, true, "\(valid)")
    identity.advanceContextGeneration()
    XCTAssertEqual(try submit(instance: "nvim-comments")["ok"] as? Bool, true)
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.composerState.composerDraft.sourceComments.count, 1)
    let comment = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.composerState.composerDraft.sourceComments.first)
    XCTAssertTrue(comment.selectedTextWasTruncated)
    XCTAssertEqual(comment.selectedText.utf8.count, 65536)
    XCTAssertEqual(comment.commentText.utf8.count, 8192)
  }

  private func makeRuntime(refresh: (@MainActor () -> Void)? = nil) throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }), copyToPasteboard: { _ in },
      workspaceProjectionInvalidationObserver: refresh)
  }

  private func register(
    _ runtime: IbudoRuntime, paneID: PaneContentID, instance: String = "nvim-comments"
  ) {
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available, workingDirectory: "/repo", instanceID: instance,
        currentFilePath: "/repo/unsaved.swift", bufferFilePaths: ["/repo/unsaved.swift"],
        lastSeenAt: Date(), staleAfter: Date().addingTimeInterval(60).timeIntervalSince1970
      ), for: paneID)
  }

  private func commentRequest(text: String = "explain", path: String = "/repo/unsaved.swift")
    -> ActionRequest
  {
    ActionRequest(
      id: "tool.nvim.add_comment",
      payload: [
        "comment_id": .string("stable-comment"), "path": .string(path),
        "start_line": .number(2), "end_line": .number(3),
        "selected_text": .string("unsaved source"), "comment_text": .string(text),
      ])
  }
}
