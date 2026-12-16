import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

extension RuntimeLaunchBootstrapNvimTests {





  func testOpenFileRejectsInstanceMismatchAsMissingInstanceWithoutRPCOrMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient()
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let fileURL = directory.appendingPathComponent("mismatch.swift")
    try "let value = 1\n".write(to: fileURL, atomically: true, encoding: .utf8)
    registerProvider(runtime: runtime, paneID: paneID, directory: directory)
    let staleContext = runtime.currentActionContext()
    registerProvider(
      runtime: runtime,
      paneID: paneID,
      directory: directory,
      nvimCapabilities: [.openFileInCurrentWindow]
    )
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
      ActionRequest(id: "tool.nvim.open_file", payload: ["path": .string(fileURL.path)]),
      context: staleContext
    )

    Self.expectUnavailable(result, code: "nvim_instance_missing")
    XCTAssertEqual(fakeRPC.requests, [])
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }




  func testOpenFileRejectsMissingProviderWithoutRPCOrMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient()
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let fileURL = directory.appendingPathComponent("missing.swift")
    try "let value = 1\n".write(to: fileURL, atomically: true, encoding: .utf8)
    let stateBefore = Self.state(runtime)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "tool.nvim.open_file", payload: ["path": .string(fileURL.path)]),
      context: runtime.currentActionContext()
    )

    Self.expectUnavailable(result, code: "nvim_instance_missing")
    XCTAssertEqual(fakeRPC.requests, [])
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  func testOpenFileRejectsSSHPaneWithoutRPCOrMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient()
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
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
    try "let value = 1\n".write(to: fileURL, atomically: true, encoding: .utf8)
    let stateBefore = Self.state(runtime)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "tool.nvim.open_file", payload: ["path": .string(fileURL.path)]),
      context: runtime.currentActionContext()
    )

    Self.expectUnavailable(result, code: "nvim_instance_missing")
    XCTAssertEqual(fakeRPC.requests, [])
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }


  private func assertAcceptedOpen(mode: NvimOpenFileMode) throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient()
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let fileURL = directory.appendingPathComponent("\(mode.rawValue).swift")
    try "let value = 1\n".write(to: fileURL, atomically: true, encoding: .utf8)
    registerProvider(runtime: runtime, paneID: paneID, directory: directory)
    let stateBefore = Self.state(runtime)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.nvim.open_file",
        payload: [
          "path": .string(fileURL.path),
          "mode": .string(mode.rawValue),
          "pane_id": .string(paneID.rawValue),
        ]
      ),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file")))
    XCTAssertEqual(
      fakeRPC.requests,
      [
        NvimRPCOpenFileRequest(
          rpcAddress: "/tmp/ibudo-nvim.sock",
          paneID: paneID,
          instanceID: "nvim-1",
          path: fileURL.path,
          mode: mode
        )
      ]
    )
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  private func assertRPCFailure(
    _ failure: NvimRPCOpenFileFailure,
    expectedResultCode: String,
    expectedFailureMessage: String? = nil
  ) throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient(result: .failure(failure))
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let fileURL = directory.appendingPathComponent("rpc-failure.swift")
    try "let value = 1\n".write(to: fileURL, atomically: true, encoding: .utf8)
    registerProvider(runtime: runtime, paneID: paneID, directory: directory)
    let stateBefore = Self.state(runtime)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "tool.nvim.open_file", payload: ["path": .string(fileURL.path)]),
      context: runtime.currentActionContext()
    )

    if let expectedFailureMessage {
      Self.expectFailure(result, code: expectedResultCode, message: expectedFailureMessage)
    } else if expectedResultCode == "nvim_rpc_timeout" {
      Self.expectFailure(result, code: expectedResultCode)
    } else {
      Self.expectUnavailable(result, code: expectedResultCode)
    }
    XCTAssertEqual(fakeRPC.requests.count, 1)
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

}
