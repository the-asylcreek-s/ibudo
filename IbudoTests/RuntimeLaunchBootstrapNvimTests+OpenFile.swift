import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

extension RuntimeLaunchBootstrapNvimTests {
  func testOpenFileModesInvokeRegisteredRPCWithoutMutatingPanes() throws {
    let modes: [NvimOpenFileMode] = [.currentWindow, .verticalSplit, .horizontalSplit]
    for mode in modes {
      try XCTContext.runActivity(named: mode.rawValue) { _ in
        try assertAcceptedOpen(mode: mode)
      }
    }
  }

  func testOpenFileUsesLastTerminalLikeNvimContextWhenFocusIsPreviewPane() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient()
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let terminalPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let fileURL = directory.appendingPathComponent("last-terminal.swift")
    try "let value = 1\n".write(to: fileURL, atomically: true, encoding: .utf8)
    registerProvider(runtime: runtime, paneID: terminalPaneID, directory: directory)
    let previewResult = try await runtime.dispatchPreviewOpen(
      ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)]),
      context: runtime.currentActionContext()
    )
    XCTAssertEqual(previewResult, .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    let stateBefore = Self.state(runtime)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "tool.nvim.open_file", payload: ["path": .string(fileURL.path)]),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file")))
    XCTAssertEqual(fakeRPC.requests.map(\.paneID), [terminalPaneID])
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  func testOpenFileTargetsExplicitRegisteredPaneOutsideCurrentContext() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient()
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let selectedTabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    guard case .created(let targetTabID) = runtime.workspaceTabStore.createTab() else {
      return XCTFail("Expected workspace tab creation to succeed")
    }
    let targetTab = try XCTUnwrap(runtime.workspaceTabStore.tabs.first { $0.id == targetTabID })
    let targetPaneID = try XCTUnwrap(targetTab.focusState.selectedPaneContentID)
    let fileURL = directory.appendingPathComponent("explicit-pane.swift")
    try "let value = 1\n".write(to: fileURL, atomically: true, encoding: .utf8)
    registerProvider(runtime: runtime, paneID: targetPaneID, directory: directory)
    XCTAssertEqual(runtime.workspaceTabStore.selectTab(selectedTabID), .selected(selectedTabID))
    let context = runtime.currentActionContext()
    XCTAssertNil(context.keyboardOwnerPane)
    XCTAssertNotEqual(context.selectedPane?.id, targetPaneID)
    XCTAssertNotEqual(context.commandDeliveryTargetPane?.id, targetPaneID)
    XCTAssertNotEqual(context.lastTerminalLikePane?.id, targetPaneID)
    let stateBefore = Self.state(runtime)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.nvim.open_file",
        payload: [
          "path": .string(fileURL.path),
          "pane_id": .string(targetPaneID.rawValue),
        ]
      ),
      context: context
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file")))
    XCTAssertEqual(fakeRPC.requests.map(\.paneID), [targetPaneID])
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  func testOpenFileRejectsStaleInstanceWithoutRPCOrMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient()
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(
      runtime: runtime,
      paneID: paneID,
      directory: directory,
      lastSeenAt: Date(timeIntervalSince1970: 1),
      staleAfter: 1
    )
    let fileURL = directory.appendingPathComponent("stale.swift")
    try "let value = 1\n".write(to: fileURL, atomically: true, encoding: .utf8)
    let stateBefore = Self.state(runtime)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "tool.nvim.open_file", payload: ["path": .string(fileURL.path)]),
      context: runtime.currentActionContext()
    )

    Self.expectUnavailable(result, code: "nvim_instance_stale")
    XCTAssertEqual(fakeRPC.requests, [])
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  func testOpenFileRejectsExpiredAbsoluteStaleAfterWithoutRPCOrMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient()
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(
      runtime: runtime,
      paneID: paneID,
      directory: directory,
      lastSeenAt: Date(),
      staleAfter: Date().addingTimeInterval(-1).timeIntervalSince1970
    )
    let fileURL = directory.appendingPathComponent("expired.swift")
    try "let value = 1\n".write(to: fileURL, atomically: true, encoding: .utf8)
    let stateBefore = Self.state(runtime)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "tool.nvim.open_file", payload: ["path": .string(fileURL.path)]),
      context: runtime.currentActionContext()
    )

    Self.expectUnavailable(result, code: "nvim_instance_stale")
    XCTAssertEqual(fakeRPC.requests, [])
    let stateAfter = Self.state(runtime)
    XCTAssertEqual(stateAfter.focusedPaneID, stateBefore.focusedPaneID)
    XCTAssertEqual(stateAfter.paneKinds, stateBefore.paneKinds)
  }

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

  func testOpenFileSendsOutsidePathToRegisteredRPCWithoutMutatingPanes() throws {
    let directory = try runtimeTemporaryDirectory()
    let otherDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: directory)
      try? FileManager.default.removeItem(at: otherDirectory)
    }
    let fakeRPC = RecordingNvimRPCClient()
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(runtime: runtime, paneID: paneID, directory: directory)
    let fileURL = otherDirectory.appendingPathComponent("outside.swift")
    try "let value = 1\n".write(to: fileURL, atomically: true, encoding: .utf8)
    let stateBefore = Self.state(runtime)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "tool.nvim.open_file", payload: ["path": .string(fileURL.path)]),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file")))
    XCTAssertEqual(fakeRPC.requests.map(\.path), [fileURL.path])
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  func testOpenFileRejectsInvalidModeBeforeRPCOrMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient()
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(runtime: runtime, paneID: paneID, directory: directory)
    let fileURL = directory.appendingPathComponent("invalid-mode.swift")
    try "let value = 1\n".write(to: fileURL, atomically: true, encoding: .utf8)
    let stateBefore = Self.state(runtime)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.nvim.open_file",
        payload: ["path": .string(fileURL.path), "mode": .string("tab")]
      ),
      context: runtime.currentActionContext()
    )

    Self.expectFailure(result, code: "invalid_nvim_open_mode")
    XCTAssertEqual(fakeRPC.requests, [])
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  func testOpenFileRejectsUnsupportedCapabilityModeBeforeRPCOrMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient()
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(
      runtime: runtime,
      paneID: paneID,
      directory: directory,
      supportedOpenModes: [],
      nvimCapabilities: [.openFileInCurrentWindow]
    )
    let fileURL = directory.appendingPathComponent("unsupported-capability.swift")
    try "let value = 1\n".write(to: fileURL, atomically: true, encoding: .utf8)
    let stateBefore = Self.state(runtime)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.nvim.open_file",
        payload: [
          "path": .string(fileURL.path),
          "mode": .string(NvimOpenFileMode.verticalSplit.rawValue),
        ]
      ),
      context: runtime.currentActionContext()
    )

    Self.expectFailure(result, code: "invalid_nvim_open_mode")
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

  func testOpenFileMapsRPCFailuresWithoutMutatingPanes() throws {
    let rejectionDetail = String(repeating: "r", count: 300)
    let cases: [(failure: NvimRPCOpenFileFailure, code: String, message: String?)] = [
      (.timeout, "nvim_rpc_timeout", nil),
      (.unavailable, "nvim_rpc_unavailable", nil),
      (.rejected(rejectionDetail), "nvim_rpc_rejected", String(rejectionDetail.prefix(256))),
    ]

    for testCase in cases {
      try XCTContext.runActivity(named: testCase.code) { _ in
        try assertRPCFailure(
          testCase.failure,
          expectedResultCode: testCase.code,
          expectedFailureMessage: testCase.message
        )
      }
    }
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
