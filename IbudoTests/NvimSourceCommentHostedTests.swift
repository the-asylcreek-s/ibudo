import Foundation
import IbudoCommands
import IbudoCore
@testable import IbudoDebug
import IbudoDiagnostics
import IbudoStorage
import XCTest

@MainActor
final class NvimSourceCommentHostedTests: XCTestCase {
  func testLocalEndpointRejectsLegacyCommentWithoutMutatingComposer() throws {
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
    XCTAssertEqual(valid["ok"] as? Bool, false)
    XCTAssertTrue(
      runtime.workspaceTabStore.selectedTab?.composerState.composerDraft.sourceComments.isEmpty
        == true)
  }

  private func makeRuntime() throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }), copyToPasteboard: { _ in })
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
}
