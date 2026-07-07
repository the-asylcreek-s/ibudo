import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@MainActor
final class RuntimeLaunchBootstrapNvimTests: XCTestCase {
  func testOpenFileInCurrentWindowInvokesRegisteredRPCWithoutMutatingPanes() throws {
    try assertAcceptedOpen(mode: .currentWindow)
  }

  func testOpenFileInVerticalSplitInvokesRegisteredRPCWithoutMutatingPanes() throws {
    try assertAcceptedOpen(mode: .verticalSplit)
  }

  func testOpenFileInHorizontalSplitInvokesRegisteredRPCWithoutMutatingPanes() throws {
    try assertAcceptedOpen(mode: .horizontalSplit)
  }

  func testOpenFileUsesLastTerminalLikeNvimContextWhenFocusIsPreviewPane() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient()
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let terminalPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let fileURL = directory.appendingPathComponent("last-terminal.swift")
    try "let value = 1\n".write(to: fileURL, atomically: true, encoding: .utf8)
    registerProvider(runtime: runtime, paneID: terminalPaneID, directory: directory)
    let previewResult = runtime.actionDispatcher.dispatch(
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

  func testOpenFileRejectsOutOfContextPathWithoutRPCOrMutation() throws {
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

    Self.expectFailure(result, code: "nvim_path_outside_trusted_context")
    XCTAssertEqual(fakeRPC.requests, [])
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
      sshTerminalContext: SSHTerminalPaneContext(hostIntent: SSHHostIntent(rawHost: "prod")),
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

  func testOpenFileMapsRPCTimeoutWithoutMutatingPanes() throws {
    try assertRPCFailure(.timeout, expectedResultCode: "nvim_rpc_timeout")
  }

  func testOpenFileMapsRPCUnavailableWithoutMutatingPanes() throws {
    try assertRPCFailure(.unavailable, expectedResultCode: "nvim_rpc_unavailable")
  }

  func testOpenFileMapsRPCRejectionWithoutMutatingPanes() throws {
    let rejectionDetail = String(repeating: "r", count: 300)
    try assertRPCFailure(
      .rejected(rejectionDetail),
      expectedResultCode: "nvim_rpc_rejected",
      expectedFailureMessage: String(rejectionDetail.prefix(256))
    )
  }

  func testTryMoveNvimSplitSendsRegisteredNavigationRPCWithoutMutatingPanes() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient(navigationResult: .success(.handled))
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(
      runtime: runtime,
      paneID: paneID,
      directory: directory,
      nvimCapabilities: [.tryMove]
    )
    let stateBefore = Self.state(runtime)

    let result = await runtime.moveNvimSplit(
      paneID: paneID,
      direction: .right,
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .handledMovement)
    XCTAssertEqual(
      fakeRPC.navigationRequests,
      [
        NvimRPCNavigationRequest(
          kind: .tryMove,
          rpcAddress: "/tmp/ibudo-nvim.sock",
          paneID: paneID,
          instanceID: "nvim-1",
          direction: .right
        )
      ]
    )
    let stateAfter = Self.state(runtime)
    XCTAssertEqual(stateAfter.focusedPaneID, stateBefore.focusedPaneID)
    XCTAssertEqual(stateAfter.paneKinds, stateBefore.paneKinds)
  }

  func testTryMoveNvimSplitMapsEdgeUnavailableStaleAndFailedWithoutMutation() async throws {
    try await assertNvimNavigationResult(
      kind: .tryMove,
      rpcResult: .success(.edge),
      expectedResult: .toolEdge
    )
    try await assertNvimNavigationResult(
      kind: .tryMove,
      rpcResult: .success(.unavailable),
      expectedResult: .unavailableEndpoint
    )
    try await assertNvimNavigationResult(
      kind: .tryMove,
      rpcResult: .failure(.unavailable),
      expectedResult: .unavailableEndpoint
    )
    try await assertNvimNavigationResult(
      kind: .tryMove,
      rpcResult: .failure(.timeout),
      expectedResult: .failedToolAction
    )
    try await assertNvimNavigationResult(
      kind: .tryMove,
      rpcResult: .failure(.rejected("mismatch")),
      expectedResult: .sourceMismatch
    )
  }

  func testTryMoveNvimSplitRejectsMissingCapabilityAndStaleProviderBeforeRPC() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient(navigationResult: .success(.handled))
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(runtime: runtime, paneID: paneID, directory: directory)
    let unsupportedState = Self.state(runtime)

    let unsupported = await runtime.moveNvimSplit(
      paneID: paneID,
      direction: .left,
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(unsupported, .unavailableHelper)
    XCTAssertEqual(fakeRPC.navigationRequests, [])
    XCTAssertEqual(Self.state(runtime), unsupportedState)

    registerProvider(
      runtime: runtime,
      paneID: paneID,
      directory: directory,
      lastSeenAt: Date(timeIntervalSince1970: 1),
      staleAfter: 1,
      nvimCapabilities: [.tryMove]
    )
    let staleState = Self.state(runtime)

    let stale = await runtime.moveNvimSplit(
      paneID: paneID,
      direction: .left,
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(stale, .staleRequest)
    XCTAssertEqual(fakeRPC.navigationRequests, [])
    XCTAssertEqual(Self.state(runtime), staleState)
  }

  func testTryMoveNvimSplitRejectsSourceMismatchBeforeRPC() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient(navigationResult: .success(.handled))
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(
      runtime: runtime,
      paneID: paneID,
      directory: directory,
      nvimCapabilities: [.tryMove]
    )
    let staleContext = runtime.currentActionContext()
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: directory.path,
        instanceID: "nvim-2",
        bufferFilePaths: [directory.appendingPathComponent("buffer.swift").path],
        rpcAddress: "/tmp/ibudo-nvim.sock",
        supportedOpenModes: [.currentWindow, .verticalSplit, .horizontalSplit],
        nvimCapabilities: [.tryMove],
        lastSeenAt: Date(),
        staleAfter: Date().addingTimeInterval(60).timeIntervalSince1970
      ),
      for: paneID
    )
    let stateBefore = Self.state(runtime)

    let result = await runtime.moveNvimSplit(
      paneID: paneID,
      direction: .right,
      context: staleContext
    )

    XCTAssertEqual(result, .sourceMismatch)
    XCTAssertEqual(fakeRPC.navigationRequests, [])
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  func testFocusNvimEdgeSendsRegisteredNavigationRPC() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient(navigationResult: .success(.handled))
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(
      runtime: runtime,
      paneID: paneID,
      directory: directory,
      nvimCapabilities: [.focusEdge]
    )

    let result = await runtime.focusNvimEdge(
      paneID: paneID,
      incomingEdge: .left,
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .handledMovement)
    XCTAssertEqual(
      fakeRPC.navigationRequests,
      [
        NvimRPCNavigationRequest(
          kind: .focusEdge,
          rpcAddress: "/tmp/ibudo-nvim.sock",
          paneID: paneID,
          instanceID: "nvim-1",
          direction: .left
        )
      ]
    )
  }

  func testFocusNvimEdgeMapsEdgeUnavailableAndFailedWithoutMutation() async throws {
    try await assertNvimNavigationResult(
      kind: .focusEdge,
      rpcResult: .success(.edge),
      expectedResult: .toolEdge
    )
    try await assertNvimNavigationResult(
      kind: .focusEdge,
      rpcResult: .success(.unavailable),
      expectedResult: .unavailableEndpoint
    )
    try await assertNvimNavigationResult(
      kind: .focusEdge,
      rpcResult: .failure(.unavailable),
      expectedResult: .unavailableEndpoint
    )
    try await assertNvimNavigationResult(
      kind: .focusEdge,
      rpcResult: .failure(.timeout),
      expectedResult: .failedToolAction
    )
    try await assertNvimNavigationResult(
      kind: .focusEdge,
      rpcResult: .failure(.rejected("identity mismatch")),
      expectedResult: .sourceMismatch
    )
  }

  func testFocusNvimEdgeRejectsStaleProviderBeforeRPC() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient(navigationResult: .success(.handled))
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(
      runtime: runtime,
      paneID: paneID,
      directory: directory,
      lastSeenAt: Date(timeIntervalSince1970: 1),
      staleAfter: 1,
      nvimCapabilities: [.focusEdge]
    )
    let stateBefore = Self.state(runtime)

    let result = await runtime.focusNvimEdge(
      paneID: paneID,
      incomingEdge: .right,
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .staleRequest)
    XCTAssertEqual(fakeRPC.navigationRequests, [])
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  func testOpenFileInIbudoDispatchesPreviewForCurrentBufferSelectedAndExplicitPaths() throws {
    let directory = try runtimeTemporaryDirectory()
    let currentFile = directory.appendingPathComponent("current.swift")
    let bufferFile = directory.appendingPathComponent("buffer.swift")
    let explicitFile = directory.appendingPathComponent("nested/explicit.swift")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(
      at: explicitFile.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try "current\n".write(to: currentFile, atomically: true, encoding: .utf8)
    try "buffer\n".write(to: bufferFile, atomically: true, encoding: .utf8)
    try "explicit\n".write(to: explicitFile, atomically: true, encoding: .utf8)
    var observedActions: [ActionRequest] = []
    let runtime = try Self.runtime(postDispatchObserver: { request, _ in
      observedActions.append(request)
    })
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(
      runtime: runtime,
      paneID: paneID,
      directory: directory,
      currentFilePath: currentFile.path,
      bufferFilePaths: [bufferFile.path]
    )

    let currentResult = openFileInIbudo(
      runtime, path: currentFile.path, sourceLabel: "current_buffer")
    let bufferResult = openFileInIbudo(runtime, path: bufferFile.path, sourceLabel: "selection")
    let explicitResult = openFileInIbudo(
      runtime,
      path: explicitFile.path,
      sourceLabel: "explicit_path"
    )

    XCTAssertEqual(
      currentResult, .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo")))
    XCTAssertEqual(
      bufferResult, .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo")))
    XCTAssertEqual(
      explicitResult, .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo")))
    XCTAssertEqual(
      observedActions.map(\.id), ["file_preview.open", "file_preview.open", "file_preview.open"])
    XCTAssertEqual(
      Self.observedPaths(observedActions), [currentFile.path, bufferFile.path, explicitFile.path])
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.filter { $0.kind == .filePreview }.count,
      3
    )
  }

  func testOpenFileInIbudoNormalizesAndFocusesExistingPreviewWithoutDuplicate() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let requestedFile = directory.appendingPathComponent("nested/../repeat.swift")
    let normalizedFile = directory.appendingPathComponent("repeat.swift")
    try "repeat\n".write(to: normalizedFile, atomically: true, encoding: .utf8)
    var observedActions: [ActionRequest] = []
    let runtime = try Self.runtime(postDispatchObserver: { request, _ in
      observedActions.append(request)
    })
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(runtime: runtime, paneID: paneID, directory: directory)

    let first = openFileInIbudo(runtime, path: requestedFile.path, sourceLabel: "path_under_cursor")
    let previewPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview }
    )
    let second = openFileInIbudo(
      runtime, path: normalizedFile.path, sourceLabel: "path_under_cursor")

    XCTAssertEqual(
      first, .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo")))
    XCTAssertEqual(
      second, .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo")))
    XCTAssertEqual(observedActions.map(\.id), ["file_preview.open", "file_preview.open"])
    XCTAssertEqual(Self.observedPaths(observedActions), [normalizedFile.path, normalizedFile.path])
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.filter { $0.kind == .filePreview }.count,
      1
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, previewPane.id)
  }

  func testOpenFileInIbudoPropagatesUnavailablePreviewRuntimeWithoutMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("unavailable.swift")
    try "unavailable\n".write(to: fileURL, atomically: true, encoding: .utf8)
    var observedActions: [ActionRequest] = []
    let runtime = try Self.runtime(postDispatchObserver: { request, _ in
      observedActions.append(request)
    })
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(runtime: runtime, paneID: paneID, directory: directory)
    try registerRejectedPreviewSurface(runtime)
    let stateBefore = Self.state(runtime)

    let result = openFileInIbudo(runtime, path: fileURL.path)

    Self.expectUnavailable(result, code: "pane_operation_rejected")
    XCTAssertEqual(observedActions.map(\.id), ["file_preview.open"])
    XCTAssertEqual(Self.observedPaths(observedActions), [fileURL.path])
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  func testOpenFileInIbudoTargetsAddressedNonSelectedWorkspaceTab() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("addressed.swift")
    try "addressed\n".write(to: fileURL, atomically: true, encoding: .utf8)
    let runtime = try Self.runtime()
    let selectedTabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    guard case .created(let addressedTabID) = runtime.workspaceTabStore.createTab() else {
      return XCTFail("Expected workspace tab creation to succeed")
    }
    let addressedTab = try XCTUnwrap(
      runtime.workspaceTabStore.tabs.first { $0.id == addressedTabID })
    let addressedPaneID = try XCTUnwrap(addressedTab.focusState.selectedPaneContentID)
    registerProvider(runtime: runtime, paneID: addressedPaneID, directory: directory)
    XCTAssertEqual(runtime.workspaceTabStore.selectTab(selectedTabID), .selected(selectedTabID))
    runtime.localControlRuntimeIdentity.recordContextMutation(from: runtime.workspaceStore)
    let address = try Self.localControlAddress(
      workspace: try XCTUnwrap(runtime.workspaceStore.selectedWorkspace?.id),
      tab: addressedTabID,
      pane: addressedPaneID,
      appBootID: runtime.localControlRuntimeIdentity.appBootID,
      contextGeneration: runtime.localControlRuntimeIdentity.contextGeneration
    )
    let bridge = LocalControlDispatchBridge(
      resolver: LocalControlTargetResolver(
        workspaceStore: runtime.workspaceStore,
        identity: runtime.localControlRuntimeIdentity
      ),
      dispatcher: runtime.commandRoutingRuntime.dispatcher
    )

    let response = bridge.dispatch(
      requestID: "nvim-preview-addressed-tab",
      address: address,
      kind: .run,
      request: ActionRequest(
        id: "tool.nvim.open_file_in_ibudo",
        payload: ["path": .string(fileURL.path)]
      )
    )

    XCTAssertTrue(response.ok)
    XCTAssertEqual(response.target?["workspace_tab"], "tab:\(addressedTabID.rawValue)")
    XCTAssertEqual(response.target?["pane"], "pane:\(addressedPaneID.rawValue)")
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, selectedTabID)
    XCTAssertEqual(
      runtime.workspaceTabStore.tabs.first { $0.id == selectedTabID }?.paneContents.filter {
        $0.kind == .filePreview
      }.count,
      0
    )
    let preview = try XCTUnwrap(
      runtime.workspaceTabStore.tabs.first { $0.id == addressedTabID }?.paneContents.first {
        $0.kind == .filePreview
      })
    XCTAssertEqual(preview.filePreviewContext?.location.path, fileURL.path)
  }

  func testOpenFileInIbudoRejectsOutOfContextPathWithoutMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    let otherDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: directory)
      try? FileManager.default.removeItem(at: otherDirectory)
    }
    let runtime = try Self.runtime()
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(runtime: runtime, paneID: paneID, directory: directory)
    let outside = otherDirectory.appendingPathComponent("outside.swift")
    try "outside\n".write(to: outside, atomically: true, encoding: .utf8)
    let stateBefore = Self.state(runtime)

    let result = openFileInIbudo(runtime, path: outside.path)

    Self.expectFailure(result, code: "nvim_path_outside_trusted_context")
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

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

  func testOpenFileInIbudoRejectsStaleContextWithoutMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try Self.runtime()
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
    try "stale\n".write(to: fileURL, atomically: true, encoding: .utf8)
    let stateBefore = Self.state(runtime)

    let result = openFileInIbudo(runtime, path: fileURL.path)

    Self.expectUnavailable(result, code: "nvim_instance_stale")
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
      sshTerminalContext: SSHTerminalPaneContext(hostIntent: SSHHostIntent(rawHost: "prod")),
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

  func testOpenFileInIbudoRejectsInvalidPathWithoutMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try Self.runtime()
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(runtime: runtime, paneID: paneID, directory: directory)
    let stateBefore = Self.state(runtime)

    let result = openFileInIbudo(runtime, path: "ssh://prod/repo/file.swift")

    Self.expectFailure(result, code: "invalid_nvim_path")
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

  private func assertNvimNavigationResult(
    kind: NvimRPCNavigationKind,
    rpcResult: Result<NvimRPCNavigationOutcome, NvimRPCNavigationFailure>,
    expectedResult: ToolPaneNavigationResult
  ) async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient(navigationResult: rpcResult)
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(
      runtime: runtime,
      paneID: paneID,
      directory: directory,
      nvimCapabilities: [kind.requiredCapability]
    )
    let stateBefore = Self.state(runtime)
    let context = runtime.currentActionContext()

    let result: ToolPaneNavigationResult
    switch kind {
    case .tryMove:
      result = await runtime.moveNvimSplit(paneID: paneID, direction: .right, context: context)
    case .focusEdge:
      result = await runtime.focusNvimEdge(paneID: paneID, incomingEdge: .right, context: context)
    }

    XCTAssertEqual(result, expectedResult)
    XCTAssertEqual(fakeRPC.navigationRequests.count, 1)
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  private static func runtime(
    fakeRPC: RecordingNvimRPCClient = RecordingNvimRPCClient(),
    postDispatchObserver: ActionPostDispatchObserver? = nil
  ) throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      postDispatchObserver: postDispatchObserver,
      nvimRPCClient: fakeRPC
    )
  }

  private func registerProvider(
    runtime: IbudoRuntime,
    paneID: PaneContentID,
    directory: URL,
    lastSeenAt: Date = Date(),
    staleAfter: TimeInterval = Date().addingTimeInterval(60).timeIntervalSince1970,
    supportedOpenModes: [NvimOpenFileMode] = [.currentWindow, .verticalSplit, .horizontalSplit],
    nvimCapabilities: [NvimTerminalContextCapability] = [],
    currentFilePath: String? = nil,
    bufferFilePaths: [String]? = nil
  ) {
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: directory.path,
        instanceID: "nvim-1",
        currentFilePath: currentFilePath,
        bufferFilePaths: bufferFilePaths ?? [directory.appendingPathComponent("buffer.swift").path],
        rpcAddress: "/tmp/ibudo-nvim.sock",
        supportedOpenModes: supportedOpenModes,
        nvimCapabilities: nvimCapabilities,
        lastSeenAt: lastSeenAt,
        staleAfter: staleAfter
      ),
      for: paneID
    )
  }

  private func openFileInIbudo(
    _ runtime: IbudoRuntime,
    path: String,
    sourceLabel: String? = nil
  ) -> ActionDispatchResult {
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

  private func registerRejectedPreviewSurface(_ runtime: IbudoRuntime) throws {
    let tab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let surface = BonsplitWorkspaceTabSurface(
      workspaceTabID: tab.id,
      layoutState: tab.layoutState,
      paneContents: tab.paneContents,
      reservePane: { _ in
        ReservedPanePlaceholder(
          slotID: "slot-rejected",
          paneContent: PaneContentRecord(
            id: "pane-rejected",
            displayIndex: 999,
            kind: .filePreview,
            fallbackTitle: "Rejected Preview"
          )
        )
      },
      applySnapshot: { _, _ in
        .rejected("file_preview_runtime_unavailable")
      },
      focusPaneContent: { paneID in
        .focused(paneID)
      }
    )
    runtime.bonsplitWorkspaceTabSurfaceRegistry.register(surface, for: tab.id)
  }

  private static func state(_ runtime: IbudoRuntime) -> RuntimeNvimMutationState {
    let tab = runtime.workspaceTabStore.selectedTab
    return RuntimeNvimMutationState(
      focusedPaneID: tab?.focusState.selectedPaneContentID,
      paneKinds: tab?.paneContents.map(\.kind) ?? [],
      providerSnapshot: runtime.terminalContextProviderSnapshot()
    )
  }

  private static func expectUnavailable(_ result: ActionDispatchResult, code: String) {
    guard case .unavailable(let unavailable) = result else {
      XCTFail("Expected unavailable, got \(result)")
      return
    }
    XCTAssertEqual(unavailable.diagnosticCode, code)
  }

  private static func expectFailure(
    _ result: ActionDispatchResult,
    code: String,
    message: String? = nil
  ) {
    guard case .failed(let failure) = result else {
      XCTFail("Expected failure, got \(result)")
      return
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, code)
    if let message {
      XCTAssertEqual(failure.message, message)
    }
  }
}

private struct RuntimeNvimMutationState: Equatable {
  var focusedPaneID: PaneContentID?
  var paneKinds: [PaneKind]
  var providerSnapshot: TerminalContextProviderStoreSnapshot
}

private final class RecordingNvimRPCClient: NvimRPCClient, @unchecked Sendable {
  private let result: Result<Void, NvimRPCOpenFileFailure>
  private let navigationResult: Result<NvimRPCNavigationOutcome, NvimRPCNavigationFailure>
  private(set) var requests: [NvimRPCOpenFileRequest] = []
  private(set) var navigationRequests: [NvimRPCNavigationRequest] = []

  init(
    result: Result<Void, NvimRPCOpenFileFailure> = .success(()),
    navigationResult: Result<NvimRPCNavigationOutcome, NvimRPCNavigationFailure> = .success(
      .handled)
  ) {
    self.result = result
    self.navigationResult = navigationResult
  }

  func openFile(_ request: NvimRPCOpenFileRequest) -> Result<Void, NvimRPCOpenFileFailure> {
    requests.append(request)
    return result
  }

  func navigate(_ request: NvimRPCNavigationRequest)
    -> Result<NvimRPCNavigationOutcome, NvimRPCNavigationFailure>
  {
    navigationRequests.append(request)
    return navigationResult
  }
}

extension NvimRPCNavigationKind {
  fileprivate var requiredCapability: NvimTerminalContextCapability {
    switch self {
    case .tryMove:
      .tryMove
    case .focusEdge:
      .focusEdge
    }
  }
}
