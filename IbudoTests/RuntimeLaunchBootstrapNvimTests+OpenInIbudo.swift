import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

extension RuntimeLaunchBootstrapNvimTests {






  func testOpenFileInIbudoRejectsMissingInstanceWithoutMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try Self.runtime()
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let fileURL = directory.appendingPathComponent("missing-instance.swift")
    try "missing\n".write(to: fileURL, atomically: true, encoding: .utf8)
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: directory.path,
        lastSeenAt: Date(),
        staleAfter: Date().addingTimeInterval(60).timeIntervalSince1970
      ),
      for: paneID
    )
    let stateBefore = Self.state(runtime)

    let result = openFileInIbudo(runtime, path: fileURL.path)

    Self.expectUnavailable(result, code: "nvim_instance_missing")
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }


  func testOpenFileInIbudoRejectsInstanceMismatchAsMissingInstanceWithoutMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try Self.runtime()
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let fileURL = directory.appendingPathComponent("preview-mismatch.swift")
    try "mismatch\n".write(to: fileURL, atomically: true, encoding: .utf8)
    registerProvider(runtime: runtime, paneID: paneID, directory: directory)
    let staleContext = runtime.currentActionContext()
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: directory.path,
        instanceID: "nvim-2",
        bufferFilePaths: [fileURL.path],
        rpcAddress: "/tmp/ibudo-nvim.sock",
        supportedOpenModes: [.currentWindow, .verticalSplit, .horizontalSplit],
        nvimCapabilities: [.openFileInCurrentWindow],
        lastSeenAt: Date(),
        staleAfter: Date().addingTimeInterval(60).timeIntervalSince1970
      ),
      for: paneID
    )
    let stateBefore = Self.state(runtime)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "tool.nvim.open_file_in_ibudo", payload: ["path": .string(fileURL.path)]),
      context: staleContext
    )

    Self.expectUnavailable(result, code: "nvim_instance_missing")
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  func testOpenFileInIbudoRejectsSSHPaneWithoutMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try Self.runtime()
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let sshPane = PaneContentRecord(
      id: paneID,
      displayIndex: 1,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod")),
      fallbackTitle: "ssh prod"
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.replacePaneContent(paneID, with: sshPane, in: tabID),
      .replaced(oldPaneContentID: paneID, newPaneContentID: paneID)
    )
    registerProvider(runtime: runtime, paneID: paneID, directory: directory)
    let fileURL = directory.appendingPathComponent("ssh.swift")
    try "ssh\n".write(to: fileURL, atomically: true, encoding: .utf8)
    let stateBefore = Self.state(runtime)

    let result = openFileInIbudo(runtime, path: fileURL.path)

    Self.expectUnavailable(result, code: "nvim_instance_missing")
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }


  private func openFileInIbudo(
    _ runtime: IbudoRuntime,
    path: String,
    sourceLabel: String? = nil
  ) -> ActionDispatchResult {
    _ = runtime.paneCreateServer
    var payload: [String: ActionPayload] = ["path": .string(path)]
    if let sourceLabel {
      payload["source_label"] = .string(sourceLabel)
    }
    return runtime.actionDispatcher.dispatch(
      ActionRequest(id: "tool.nvim.open_file_in_ibudo", payload: payload),
      context: runtime.currentActionContext()
    )
  }

  private static func observedPaths(_ actions: [ActionRequest]) -> [String] {
    actions.compactMap { request in
      guard case .string(let path) = request.payload["path"] else {
        return nil
      }
      return path
    }
  }

  private static func localControlAddress(
    workspace: WorkspaceID,
    tab: WorkspaceTabID,
    pane: PaneContentID,
    appBootID: String,
    contextGeneration: Int
  ) throws -> LocalControlAddress {
    let envelope: [String: Any] = [
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "decode-address",
      "source": ["kind": "helper", "tool": "tests"],
      "address": [
        "window": "window:main",
        "workspace": "workspace:\(workspace.rawValue)",
        "workspace_tab": "tab:\(tab.rawValue)",
        "pane": "pane:\(pane.rawValue)",
        "origin_workspace": "workspace:\(workspace.rawValue)",
        "origin_workspace_tab": "tab:\(tab.rawValue)",
        "origin_pane": "pane:\(pane.rawValue)",
        "app_boot_id": appBootID,
        "context_generation": contextGeneration,
      ],
      "intent": ["kind": "app.ping"],
    ]
    let data = try JSONSerialization.data(withJSONObject: envelope)
    return try XCTUnwrap(LocalControlRequest.decode(from: data).address)
  }

}
