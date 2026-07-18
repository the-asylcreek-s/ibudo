import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapTraceTests {
  func testTmuxRuntimeTraceRecordsSelectionEventsWithBoundedAttributes() throws {
    let lines = TraceTestLineSink()
    let recorder = TmuxRuntimeTraceRecorder(
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue)
    )
    let provider = TmuxTerminalContextProviderSnapshot(
      status: .available,
      socketPath: "/private/tmp/raw-tmux-socket",
      activeSessionID: "$1",
      activeWindowID: "@2",
      activePaneID: "%3",
      activePaneCWD: "/Users/asyl/private-token-path",
      activePaneCurrentCommand: "zsh",
      activePanePID: 4321,
      capabilities: [.reportActivePane]
    )

    recorder.recordSelectRequested(
      actionID: "tool.tmux.select_window",
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      provider: provider,
      targetID: "@5"
    )
    recorder.recordSelectSucceeded(
      actionID: "tool.tmux.select_window",
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      provider: provider,
      targetID: "@5"
    )
    recorder.recordSelectFailed(
      actionID: "tool.tmux.select_window",
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      provider: provider,
      targetID: "@5",
      diagnosticCode: "tmux_target_missing"
    )

    let requested = try Self.parseTraceObject(
      from: lines.lines,
      named: "terminal.context.tmux.select_requested"
    )
    _ = try Self.parseTraceObject(
      from: lines.lines,
      named: "terminal.context.tmux.select_succeeded"
    )
    let failed = try Self.parseTraceObject(
      from: lines.lines,
      named: "terminal.context.tmux.select_failed"
    )
    let requestedAttributes = try XCTUnwrap(requested["attributes"] as? [String: Any])
    let failedAttributes = try XCTUnwrap(failed["attributes"] as? [String: Any])

    XCTAssertEqual(requestedAttributes["action.id"] as? String, "tool.tmux.select_window")
    XCTAssertEqual(requestedAttributes["provider.kind"] as? String, "tmux")
    XCTAssertEqual(requestedAttributes["tmux.session_id"] as? String, "$1")
    XCTAssertEqual(requestedAttributes["tmux.window_id"] as? String, "@2")
    XCTAssertEqual(requestedAttributes["tmux.pane_id"] as? String, "%3")
    XCTAssertEqual(requestedAttributes["tmux.current_command"] as? String, "zsh")
    XCTAssertEqual(requestedAttributes["tmux.pane_pid"] as? Double, 4321)
    XCTAssertEqual(requestedAttributes["cwd.local.resolved"] as? Bool, true)
    XCTAssertEqual(failedAttributes["diagnostic.code"] as? String, "tmux_target_missing")
    XCTAssertFalse(lines.joined.contains("/Users/asyl/private-token-path"))
    XCTAssertFalse(lines.joined.contains("/private/tmp/raw-tmux-socket"))
  }

  func testTmuxRuntimeTraceRecordsQueryLifecycleEventsWithBoundedAttributes() throws {
    let lines = TraceTestLineSink()
    let recorder = TmuxRuntimeTraceRecorder(
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue)
    )
    let provider = TmuxTerminalContextProviderSnapshot(
      status: .available,
      socketPath: "/private/tmp/raw-tmux-socket",
      activeSessionID: "$1",
      activeWindowID: "@2",
      activePaneID: "%3",
      activePaneCWD: "/Users/asyl/private-token-path",
      activePaneCurrentCommand: "zsh",
      activePanePID: 4321,
      capabilities: [.reportActivePane]
    )

    recorder.recordQueryDetected(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      tmuxPaneID: "%3"
    )
    recorder.recordQuerySucceeded(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      provider: provider
    )
    recorder.recordQueryFailed(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      provider: provider,
      diagnosticCode: "tmux_timeout"
    )
    recorder.recordQueryStale(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      provider: provider,
      diagnosticCode: "tmux_stale_context"
    )

    let detected = try Self.parseTraceObject(
      from: lines.lines,
      named: "terminal.context.tmux.detected"
    )
    let succeeded = try Self.parseTraceObject(
      from: lines.lines,
      named: "terminal.context.tmux.query_succeeded"
    )
    let failed = try Self.parseTraceObject(
      from: lines.lines,
      named: "terminal.context.tmux.query_failed"
    )
    let stale = try Self.parseTraceObject(
      from: lines.lines,
      named: "terminal.context.tmux.stale"
    )
    let detectedAttributes = try XCTUnwrap(detected["attributes"] as? [String: Any])
    let succeededAttributes = try XCTUnwrap(succeeded["attributes"] as? [String: Any])
    let failedAttributes = try XCTUnwrap(failed["attributes"] as? [String: Any])
    let staleAttributes = try XCTUnwrap(stale["attributes"] as? [String: Any])

    XCTAssertEqual(detectedAttributes["provider.kind"] as? String, "tmux")
    XCTAssertEqual(detectedAttributes["tmux.pane_id"] as? String, "%3")
    XCTAssertEqual(succeededAttributes["provider.status"] as? String, "available")
    XCTAssertEqual(succeededAttributes["tmux.session_id"] as? String, "$1")
    XCTAssertEqual(failedAttributes["diagnostic.code"] as? String, "tmux_timeout")
    XCTAssertEqual(staleAttributes["diagnostic.code"] as? String, "tmux_stale_context")
    XCTAssertFalse(lines.joined.contains("/Users/asyl/private-token-path"))
    XCTAssertFalse(lines.joined.contains("/private/tmp/raw-tmux-socket"))
  }

  func testTmuxRuntimeTraceRecordsNavigationEventsWithBoundedAttributes() throws {
    let lines = TraceTestLineSink()
    let recorder = TmuxRuntimeTraceRecorder(
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue)
    )
    let provider = TmuxTerminalContextProviderSnapshot(
      status: .available,
      socketPath: "/private/tmp/raw-tmux-socket",
      activeSessionID: "$1",
      activeWindowID: "@2",
      activePaneID: "%3",
      activePaneCWD: "/Users/asyl/private-token-path",
      activePaneCurrentCommand: "zsh",
      activePanePID: 4321,
      capabilities: [.reportActivePane]
    )

    recorder.recordNavigationHandled(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      provider: provider,
      direction: .right
    )
    recorder.recordNavigationEdge(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      provider: provider,
      direction: .left
    )
    recorder.recordNavigationFailed(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      provider: provider,
      direction: .up,
      diagnosticCode: ToolPaneNavigationDiagnosticCase.failedTmuxCommand.rawValue
    )

    let handled = try Self.parseTraceObject(
      from: lines.lines,
      named: ToolPaneNavigationDiagnosticCase.handledTmuxPane.rawValue
    )
    let edge = try Self.parseTraceObject(
      from: lines.lines,
      named: ToolPaneNavigationDiagnosticCase.unhandledSurfaceEdge.rawValue
    )
    let failed = try Self.parseTraceObject(
      from: lines.lines,
      named: ToolPaneNavigationDiagnosticCase.failedTmuxCommand.rawValue
    )
    let handledAttributes = try XCTUnwrap(handled["attributes"] as? [String: Any])
    let edgeAttributes = try XCTUnwrap(edge["attributes"] as? [String: Any])
    let failedAttributes = try XCTUnwrap(failed["attributes"] as? [String: Any])

    XCTAssertEqual(handledAttributes["navigation.direction"] as? String, "right")
    XCTAssertEqual(handledAttributes["navigation.result"] as? String, "handled_movement")
    XCTAssertEqual(handledAttributes["provider.kind"] as? String, "tmux")
    XCTAssertEqual(handledAttributes["provider.status"] as? String, "available")
    XCTAssertEqual(handledAttributes["tmux.session_id"] as? String, "$1")
    XCTAssertEqual(handledAttributes["tmux.window_id"] as? String, "@2")
    XCTAssertEqual(handledAttributes["tmux.pane_id"] as? String, "%3")
    XCTAssertEqual(edgeAttributes["navigation.result"] as? String, "tool_edge")
    XCTAssertEqual(failedAttributes["navigation.result"] as? String, "failed_tool_action")
    XCTAssertEqual(
      failedAttributes["diagnostic.code"] as? String,
      ToolPaneNavigationDiagnosticCase.failedTmuxCommand.rawValue
    )
    XCTAssertFalse(lines.joined.contains("/Users/asyl/private-token-path"))
    XCTAssertFalse(lines.joined.contains("/private/tmp/raw-tmux-socket"))
  }

  func testNvimRuntimeTraceRecordsLifecycleEventsWithBoundedAttributes() throws {
    let lines = TraceTestLineSink()
    let recorder = NvimRuntimeTraceRecorder(
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue)
    )

    recorder.recordRegistered(
      workspaceID: "workspace-with-long-name",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      requestID: String(repeating: "r", count: 200),
      instanceID: String(repeating: "n", count: 200),
      cwdSource: .nvimPlugin,
      providerStatus: .available,
      diagnosticCode: nil
    )
    recorder.recordUpdated(
      workspaceID: "workspace-with-long-name",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      requestID: "update-request",
      instanceID: "nvim-1",
      cwdSource: .nvimPlugin,
      providerStatus: .available,
      diagnosticCode: nil,
      diagnosticCodes: [
        "nvim_invalid_current_file_dropped",
        "nvim_invalid_buffer_dropped",
      ]
    )
    recorder.recordHeartbeat(
      workspaceID: "workspace-with-long-name",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      requestID: "heartbeat-request",
      instanceID: "nvim-1",
      cwdSource: .nvimPlugin,
      revivedProvider: false,
      providerStatus: .available
    )
    recorder.recordUnregistered(
      workspaceID: "workspace-with-long-name",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      requestID: "unregister-request",
      instanceID: "nvim-1",
      cwdSource: .none,
      providerStatus: .notRegistered
    )

    let registered = try Self.parseTraceObject(
      from: lines.lines,
      named: "terminal.context.nvim.registered"
    )
    let updated = try Self.parseTraceObject(
      from: lines.lines,
      named: "terminal.context.nvim.updated"
    )
    let heartbeat = try Self.parseTraceObject(
      from: lines.lines,
      named: "terminal.context.nvim.heartbeat"
    )
    let unregistered = try Self.parseTraceObject(
      from: lines.lines,
      named: "terminal.context.nvim.unregistered"
    )

    let registeredAttributes = try XCTUnwrap(registered["attributes"] as? [String: Any])
    let updatedAttributes = try XCTUnwrap(updated["attributes"] as? [String: Any])
    let heartbeatAttributes = try XCTUnwrap(heartbeat["attributes"] as? [String: Any])
    let unregisteredAttributes = try XCTUnwrap(unregistered["attributes"] as? [String: Any])
    XCTAssertEqual(registeredAttributes["workspace.id"] as? String, "workspace-with-long-name")
    XCTAssertEqual(registeredAttributes["provider.kind"] as? String, "nvim")
    XCTAssertEqual(registeredAttributes["provider.status"] as? String, "available")
    XCTAssertEqual(registeredAttributes["cwd.source"] as? String, "nvim_plugin")
    XCTAssertEqual(
      registeredAttributes["request.id"] as? String, String(repeating: "r", count: 128))
    XCTAssertEqual((registeredAttributes["source.instance_id"] as? String)?.count, 128)
    XCTAssertEqual(updatedAttributes["request.id"] as? String, "update-request")
    XCTAssertEqual(
      updatedAttributes["diagnostic.code"] as? String,
      "nvim_invalid_current_file_dropped"
    )
    XCTAssertEqual(
      updatedAttributes["diagnostic.code.1"] as? String,
      "nvim_invalid_buffer_dropped"
    )
    XCTAssertEqual(heartbeatAttributes["request.id"] as? String, "heartbeat-request")
    XCTAssertEqual(heartbeatAttributes["cwd.source"] as? String, "nvim_plugin")
    XCTAssertEqual(heartbeatAttributes["provider.status"] as? String, "available")
    XCTAssertEqual(heartbeatAttributes["provider.revived"] as? Bool, false)
    XCTAssertEqual(unregisteredAttributes["request.id"] as? String, "unregister-request")
    XCTAssertEqual(unregisteredAttributes["cwd.source"] as? String, "none")
    XCTAssertEqual(unregisteredAttributes["provider.status"] as? String, "not_registered")
    XCTAssertFalse(lines.joined.contains(String(repeating: "n", count: 200)))
    XCTAssertFalse(lines.joined.contains(String(repeating: "r", count: 200)))
  }

  func testRecoveryTraceEventsUseExactNamesAndRedactTransportValues() throws {
    let lines = TraceTestLineSink()
    let runtimeTraceRecorder = RuntimeTraceRecorder(lineSink: lines.enqueue)
    let tmuxRecorder = TmuxRuntimeTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder)
    let nvimRecorder = NvimRuntimeTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder)

    for event in TmuxRecoveryTraceEvent.allCases {
      tmuxRecorder.recordRecovery(
        event,
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        paneID: "pane-1",
        instanceID: "tmux-1",
        reason: .endpointUnavailable,
        attempt: 2,
        bindingEpoch: "epoch-2",
        tmuxPaneID: "%3",
        providerStatus: .available
      )
    }
    for event in NvimRecoveryTraceEvent.allCases {
      nvimRecorder.recordRecovery(
        event,
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        paneID: "pane-1",
        instanceID: "nvim-1",
        reason: .appBootIDMismatch,
        attempt: 3,
        bindingEpoch: "epoch-3",
        tmuxPaneID: "%7",
        providerStatus: .available
      )
    }

    for event in TmuxRecoveryTraceEvent.allCases {
      let object = try Self.parseTraceObject(from: lines.lines, named: event.rawValue)
      let attributes = try XCTUnwrap(object["attributes"] as? [String: Any])
      XCTAssertEqual(attributes["recovery.reason"] as? String, "endpoint_unavailable")
      XCTAssertEqual(attributes["recovery.attempt"] as? Double, 2)
      XCTAssertEqual(attributes["binding.epoch"] as? String, "epoch-2")
      XCTAssertFalse(attributes.keys.contains { $0.contains("socket") || $0.contains("payload") })
    }
    for event in NvimRecoveryTraceEvent.allCases {
      let object = try Self.parseTraceObject(from: lines.lines, named: event.rawValue)
      let attributes = try XCTUnwrap(object["attributes"] as? [String: Any])
      XCTAssertEqual(attributes["recovery.reason"] as? String, "app_boot_id_mismatch")
      XCTAssertEqual(attributes["recovery.attempt"] as? Double, 3)
      XCTAssertEqual(attributes["tmux.pane_id"] as? String, "%7")
      XCTAssertFalse(attributes.keys.contains { $0.contains("socket") || $0.contains("payload") })
    }
  }

  func testNvimRuntimeTraceRecordsRoutingEventsWithBoundedAttributes() throws {
    let lines = TraceTestLineSink()
    let recorder = NvimRuntimeTraceRecorder(
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue)
    )

    recorder.recordOpenRequested(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      requestID: String(repeating: "r", count: 200),
      instanceID: "nvim-1",
      openMode: .verticalSplit,
      capabilityNames: [.openFileInVerticalSplit]
    )
    recorder.recordOpenSucceeded(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      requestID: "request-1",
      instanceID: "nvim-1",
      openMode: .verticalSplit
    )
    recorder.recordOpenFailed(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      requestID: "request-2",
      instanceID: "nvim-1",
      openMode: .verticalSplit,
      controlErrorCode: "control_unavailable",
      diagnosticCode: "nvim_rpc_rejected"
    )
    recorder.recordFilePreviewRequested(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      requestID: "request-3",
      instanceID: "nvim-1",
      capabilityNames: [.openFileInCurrentWindow]
    )
    recorder.recordFilePreviewRejected(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      requestID: "request-4",
      instanceID: "nvim-1",
      controlErrorCode: "invalid_request",
      diagnosticCode: "nvim_path_outside_trusted_context"
    )
    recorder.recordNavigationHandled(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      instanceID: "nvim-1",
      requestID: "tool.nvim.try_move",
      direction: .right
    )
    recorder.recordNavigationEdge(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      instanceID: "nvim-1",
      requestID: "tool.nvim.try_move",
      direction: .left
    )
    recorder.recordNavigationFailed(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      instanceID: "nvim-1",
      requestID: "tool.nvim.focus_edge",
      direction: .up
    )

    let requested = try Self.parseTraceObject(
      from: lines.lines,
      named: "terminal.context.nvim.open_requested"
    )
    _ = try Self.parseTraceObject(from: lines.lines, named: "terminal.context.nvim.open_succeeded")
    let failed = try Self.parseTraceObject(
      from: lines.lines,
      named: "terminal.context.nvim.open_failed"
    )
    let previewRequested = try Self.parseTraceObject(
      from: lines.lines,
      named: "terminal.context.nvim.file_preview_requested"
    )
    let previewRejected = try Self.parseTraceObject(
      from: lines.lines,
      named: "terminal.context.nvim.file_preview_rejected"
    )
    let navigationHandled = try Self.parseTraceObject(
      from: lines.lines,
      named: ToolPaneNavigationDiagnosticCase.handledNvimSplit.rawValue
    )
    let navigationEdge = try Self.parseTraceObject(
      from: lines.lines,
      named: ToolPaneNavigationDiagnosticCase.unhandledSurfaceEdge.rawValue
    )
    let navigationFailed = try Self.parseTraceObject(
      from: lines.lines,
      named: ToolPaneNavigationDiagnosticCase.failedNvimRPC.rawValue
    )
    let requestedAttributes = try XCTUnwrap(requested["attributes"] as? [String: Any])
    let failedAttributes = try XCTUnwrap(failed["attributes"] as? [String: Any])
    let previewRequestedAttributes = try XCTUnwrap(
      previewRequested["attributes"] as? [String: Any])
    let previewRejectedAttributes = try XCTUnwrap(
      previewRejected["attributes"] as? [String: Any])
    let navigationHandledAttributes = try XCTUnwrap(
      navigationHandled["attributes"] as? [String: Any])
    let navigationEdgeAttributes = try XCTUnwrap(navigationEdge["attributes"] as? [String: Any])
    let navigationFailedAttributes = try XCTUnwrap(
      navigationFailed["attributes"] as? [String: Any])

    XCTAssertEqual(requestedAttributes["request.id"] as? String, String(repeating: "r", count: 128))
    XCTAssertEqual(requestedAttributes["open.mode"] as? String, "vertical_split")
    XCTAssertEqual(
      requestedAttributes["provider.capability.0"] as? String,
      "open_file_vertical_split"
    )
    XCTAssertEqual(failedAttributes["control.error_code"] as? String, "control_unavailable")
    XCTAssertEqual(failedAttributes["diagnostic.code"] as? String, "nvim_rpc_rejected")
    XCTAssertEqual(
      previewRequestedAttributes["provider.capability.0"] as? String,
      "open_file_current_window"
    )
    XCTAssertEqual(previewRejectedAttributes["control.error_code"] as? String, "invalid_request")
    XCTAssertEqual(
      previewRejectedAttributes["diagnostic.code"] as? String,
      "nvim_path_outside_trusted_context"
    )
    XCTAssertEqual(navigationHandledAttributes["navigation.direction"] as? String, "right")
    XCTAssertEqual(navigationHandledAttributes["navigation.result"] as? String, "handled_movement")
    XCTAssertEqual(navigationEdgeAttributes["navigation.result"] as? String, "tool_edge")
    XCTAssertEqual(navigationFailedAttributes["navigation.result"] as? String, "failed_tool_action")
    XCTAssertEqual(
      navigationFailedAttributes["diagnostic.code"] as? String,
      ToolPaneNavigationDiagnosticCase.failedNvimRPC.rawValue
    )
    XCTAssertFalse(lines.joined.contains(String(repeating: "r", count: 200)))
  }

  func testNvimRoutingActionsEmitBoundedTraceEvents() throws {
    let directory = try runtimeTemporaryDirectory()
    let otherDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: directory)
      try? FileManager.default.removeItem(at: otherDirectory)
    }
    let acceptedFile = directory.appendingPathComponent("accepted.swift")
    let rejectedFile = otherDirectory.appendingPathComponent("rejected.swift")
    let rawFileContents = "let token = \"raw-file-content-token\"\n"
    try rawFileContents.write(to: acceptedFile, atomically: true, encoding: .utf8)
    try rawFileContents.write(to: rejectedFile, atomically: true, encoding: .utf8)
    let lines = TraceTestLineSink()
    let fakeRPC = TraceRecordingNvimRPCClient()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      nvimRPCClient: fakeRPC
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: directory.path,
        instanceID: "nvim-1",
        bufferFilePaths: [acceptedFile.path],
        rpcAddress: "/tmp/ibudo-nvim.sock",
        supportedOpenModes: [.currentWindow, .verticalSplit],
        nvimCapabilities: [.openFileInCurrentWindow, .openFileInVerticalSplit],
        lastSeenAt: Date(),
        staleAfter: Date().addingTimeInterval(60).timeIntervalSince1970,
        capabilities: [.reportLocalCWD]
      ),
      for: paneID
    )

    let openResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.nvim.open_file",
        payload: ["path": .string(acceptedFile.path), "mode": .string("vertical_split")]
      ),
      context: runtime.currentActionContext()
    )
    let failedOpenResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "tool.nvim.open_file", payload: ["path": .string(rejectedFile.path)]),
      context: runtime.currentActionContext()
    )
    let previewResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.nvim.open_file_in_ibudo", payload: ["path": .string(acceptedFile.path)]),
      context: runtime.currentActionContext()
    )
    let rejectedPreviewResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.nvim.open_file_in_ibudo", payload: ["path": .string(rejectedFile.path)]),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(openResult, .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file")))
    guard case .failed(let openFailure) = failedOpenResult else {
      return XCTFail("Expected failed open result")
    }
    XCTAssertEqual(
      openFailure.diagnostic.diagnosticCode,
      "nvim_path_outside_trusted_context"
    )
    XCTAssertEqual(
      previewResult,
      .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo"))
    )
    guard case .failed(let previewFailure) = rejectedPreviewResult else {
      return XCTFail("Expected rejected preview result")
    }
    XCTAssertEqual(
      previewFailure.diagnostic.diagnosticCode,
      "nvim_path_outside_trusted_context"
    )

    _ = try Self.parseTraceObject(from: lines.lines, named: "terminal.context.nvim.open_requested")
    _ = try Self.parseTraceObject(from: lines.lines, named: "terminal.context.nvim.open_succeeded")
    let failed = try Self.parseTraceObject(
      from: lines.lines,
      named: "terminal.context.nvim.open_failed"
    )
    _ = try Self.parseTraceObject(
      from: lines.lines,
      named: "terminal.context.nvim.file_preview_requested"
    )
    let rejected = try Self.parseTraceObject(
      from: lines.lines,
      named: "terminal.context.nvim.file_preview_rejected"
    )
    let failedAttributes = try XCTUnwrap(failed["attributes"] as? [String: Any])
    let rejectedAttributes = try XCTUnwrap(rejected["attributes"] as? [String: Any])

    XCTAssertEqual(failedAttributes["request.id"] as? String, "tool.nvim.open_file")
    XCTAssertEqual(
      failedAttributes["diagnostic.code"] as? String,
      "nvim_path_outside_trusted_context"
    )
    XCTAssertEqual(
      rejectedAttributes["request.id"] as? String,
      "tool.nvim.open_file_in_ibudo"
    )
    XCTAssertEqual(
      rejectedAttributes["diagnostic.code"] as? String,
      "nvim_path_outside_trusted_context"
    )
    XCTAssertFalse(lines.joined.contains(acceptedFile.path))
    XCTAssertFalse(lines.joined.contains(rejectedFile.path))
    XCTAssertFalse(
      lines.joined.contains(rawFileContents.trimmingCharacters(in: .whitespacesAndNewlines)))
    XCTAssertFalse(lines.joined.contains("/tmp/ibudo-nvim.sock"))
  }

}
