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

    for line in lines.lines {
      let object = try XCTUnwrap(
        JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
      let attributes = try XCTUnwrap(object["attributes"] as? [String: Any])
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
    XCTAssertFalse(lines.joined.contains(String(repeating: "r", count: 200)))
  }


}
