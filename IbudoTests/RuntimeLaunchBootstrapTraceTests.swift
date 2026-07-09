import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapTraceTests: XCTestCase {
  func testAppDispatchTraceContextRecordsLifecycleWarningAndActivityEvent() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let recorder = InMemoryLifecycleRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      shellActions: Self.unavailableCopyActionShellActions(),
      recorder: recorder
    )

    let result = RuntimeLaunchBootstrap.dispatchWithTrace(
      ActionRequest(id: "diagnostics.copy_action_context"),
      context: ActionContextSnapshot(),
      runtime: runtime.commandRoutingRuntime,
      source: "menu",
      tracing: appActionTraceContext(runtime: runtime, recorder: recorder)
    )

    let events = try runtime.activityEventStore.recent(limit: 10)
    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Action context copying is not available yet.",
          diagnosticCode: "missing_action_context_copy"
        ))
    )
    XCTAssertEqual(
      recorder.events,
      [
        .warning(
          "command_routing.dispatch.unavailable "
            + "action_id=diagnostics.copy_action_context "
            + "diagnostic_code=missing_action_context_copy"
        )
      ]
    )
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].draft.eventType, "command.dispatch.unavailable")
    XCTAssertEqual(events[0].draft.actionID, "diagnostics.copy_action_context")
  }

  func testPaletteDispatchRecordsLifecycleWarningAndActivityEvent() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let recorder = InMemoryLifecycleRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      shellActions: Self.unavailableCopyActionShellActions(),
      recorder: recorder
    )

    runtime.commandPaletteController.open(context: ActionContextSnapshot())
    runtime.commandPaletteController.updateQuery("copy_action_context")
    runtime.commandPaletteController.runSelected()

    let events = try runtime.activityEventStore.recent(limit: 10)
    XCTAssertEqual(
      recorder.events,
      [
        .warning(
          "command_routing.dispatch.unavailable "
            + "action_id=diagnostics.copy_action_context "
            + "diagnostic_code=missing_action_context_copy"
        )
      ]
    )
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].draft.eventType, "command.dispatch.unavailable")
    XCTAssertEqual(events[0].draft.actionID, "diagnostics.copy_action_context")
  }

  func testDispatchWithTraceMenuSourceCapturesTraceContextOnFailure() throws {
    let commandRouting = try Self.commandRoutingWithUnavailableCopyAction()
    let database = try StorageTestFixture.migratedDatabase()
    let lines = TraceTestLineSink()
    let activityEventStore = ActivityEventStore(database: database)

    let result = RuntimeLaunchBootstrap.dispatchWithTrace(
      ActionRequest(id: "diagnostics.copy_action_context"),
      context: ActionContextSnapshot(
        focusedWindowID: "menu-window",
        workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "")
      ),
      runtime: commandRouting,
      source: "menu",
      tracing: ActionDispatchTraceContext(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
        recorder: InMemoryLifecycleRecorder(),
        appendActivity: { result, request, context, traceContext in
          ActivityLaunchRecorder.record(
            result,
            request: request,
            context: context,
            store: activityEventStore,
            traceContext: traceContext
          )
        }
      )
    )

    let events = try activityEventStore.recent(limit: 10)
    guard
      let event = events.first(where: { $0.draft.eventType == "command.dispatch.unavailable" })?
        .draft
    else {
      return XCTFail("Expected unavailable command dispatch activity event to be recorded")
    }

    let dispatchRecord = try Self.parseTraceObject(from: lines.lines, named: "action.dispatch")
    let attributes = try XCTUnwrap(dispatchRecord["attributes"] as? [String: Any])
    guard case .unavailable(let unavailable) = result else {
      return XCTFail("Expected diagnostics.copy_action_context to be unavailable")
    }
    XCTAssertEqual(
      unavailable,
      ActionUnavailable(
        reason: "Action context copying is not available yet.",
        diagnosticCode: "missing_action_context_copy"
      )
    )
    XCTAssertEqual(attributes["action.id"] as? String, "diagnostics.copy_action_context")
    XCTAssertEqual(attributes["action.source"] as? String, "menu")
    XCTAssertEqual(attributes["action.result"] as? String, "unavailable")
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "missing_action_context_copy")

    let traceID = try XCTUnwrap(dispatchRecord["traceId"] as? String)
    let spanID = try XCTUnwrap(dispatchRecord["spanId"] as? String)
    XCTAssertEqual(event.traceID, traceID)
    XCTAssertEqual(event.spanID, spanID)
  }

  func testDispatchTraceBoundsRepoPathAttribute() throws {
    let commandRouting = try Self.commandRoutingWithUnavailableCopyAction()
    let lines = TraceTestLineSink()
    let repoPath = "/Users/example/" + String(repeating: "private-repo-segment/", count: 20)

    _ = RuntimeLaunchBootstrap.dispatchWithTrace(
      ActionRequest(id: "diagnostics.copy_action_context"),
      context: ActionContextSnapshot(
        workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: ""),
        repo: RepoActionContext(root: repoPath)
      ),
      runtime: commandRouting,
      source: "menu",
      tracing: ActionDispatchTraceContext(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
        recorder: InMemoryLifecycleRecorder()
      )
    )

    let dispatchRecord = try Self.parseTraceObject(from: lines.lines, named: "action.dispatch")
    let attributes = try XCTUnwrap(dispatchRecord["attributes"] as? [String: Any])
    let recordedRepoPath = try XCTUnwrap(attributes["context.repo_path"] as? String)
    XCTAssertNotEqual(recordedRepoPath, repoPath)
    XCTAssertLessThanOrEqual(recordedRepoPath.count, 160)
    XCTAssertFalse(lines.joined.contains(repoPath))
  }

  func testDispatchWithTraceAppendFailureRecordsActivityEventAppendFailed() throws {
    let commandRouting = try Self.commandRoutingWithUnavailableCopyAction()
    let lines = TraceTestLineSink()

    _ = RuntimeLaunchBootstrap.dispatchWithTrace(
      ActionRequest(id: "diagnostics.copy_action_context"),
      context: ActionContextSnapshot(),
      runtime: commandRouting,
      source: "command_palette",
      tracing: ActionDispatchTraceContext(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
        recorder: InMemoryLifecycleRecorder(),
        appendActivity: { _, _, _, _ in TraceStubFailure.generic }
      )
    )

    let dispatchRecord = try Self.parseTraceObject(from: lines.lines, named: "action.dispatch")
    let events = try XCTUnwrap(dispatchRecord["events"] as? [[String: Any]])
    let appendFailedEvent = try XCTUnwrap(
      events.first { ($0["name"] as? String) == "activity_event.append.failed" }
    )
    XCTAssertEqual(appendFailedEvent["name"] as? String, "activity_event.append.failed")
  }

  func testPaletteProducerSpansAreRecorded() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    let lines = TraceTestLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in }
    )

    let openResult = runtime.commandRoutingRuntime.dispatcher.dispatch(
      ActionRequest(id: "command_palette.open"),
      context: ActionContextSnapshot(focusedWindowID: "window-1")
    )
    runtime.commandPaletteController.updateQuery("copy")
    runtime.commandPaletteController.runSelected()

    for _ in 0..<20
    where !lines.lines.contains(where: { $0.contains("storage.command_usage.record_use") }) {
      try await Task.sleep(nanoseconds: 20_000_000)
    }

    XCTAssertEqual(openResult, .succeeded(ActionDispatchReceipt(actionID: "command_palette.open")))
    _ = try Self.parseTraceObject(from: lines.lines, named: "palette.open")
    _ = try Self.parseTraceObject(from: lines.lines, named: "palette.search")
    _ = try Self.parseTraceObject(from: lines.lines, named: "palette.dispatch_selected")
    _ = try Self.parseTraceObject(from: lines.lines, named: "storage.command_usage.record_use")
  }

  func testActivityEventAppendRecordsStorageTraceSpan() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = ActivityEventStore(database: database)
    let lines = TraceTestLineSink()
    let draft = ActivityLaunchRecorder.draft(
      forUnavailableActionID: "terminal.clear",
      reason: "No pane",
      diagnosticCode: "missing_pane",
      context: ActionContextSnapshot()
    )

    let appendError = ActivityLaunchRecorder.append(
      draft,
      store: store,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue)
    )

    XCTAssertNil(appendError)
    _ = try Self.parseTraceObject(from: lines.lines, named: "storage.activity_event.append")
  }

  func testTerminalContextTraceRecordsSelectedAndSkippedProvidersWithBoundedAttributes() throws {
    let lines = TraceTestLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/private/secret-project",
        instanceID: "nvim-1",
        lastSeenAt: Date(),
        staleAfter: Date().addingTimeInterval(30).timeIntervalSince1970,
        capabilities: [.reportLocalCWD, .reportFocusedFile]
      ),
      for: paneID
    )
    runtime.recordTmuxTerminalContextProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        socketPath: "/private/tmp/tmux-501/default",
        activeSessionID: "$1",
        activeWindowID: "@2",
        activePaneID: "%99",
        activePaneCWD: "/private/other-secret",
        lastSeenAt: Date(),
        staleAfter: Date().addingTimeInterval(30).timeIntervalSince1970,
        capabilities: [.reportLocalCWD, .reportActivePane]
      ),
      for: paneID
    )

    _ = runtime.currentActionContext()

    let record = try Self.parseTraceObject(from: lines.lines, named: "terminal.context.resolve")
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    let events = try Self.traceEvents(in: record)
    let resolved = try XCTUnwrap(events.first(named: "terminal.context.resolved"))
    let selected = try XCTUnwrap(events.first(named: "terminal.context.provider_selected"))
    let skipped = try XCTUnwrap(
      events.first(named: "terminal.context.provider_skipped", providerKind: "tmux"))

    XCTAssertEqual(record["category"] as? String, "diagnostics")
    XCTAssertEqual(
      attributes["workspace.id"] as? String, WorkspaceStore.defaultWorkspaceID.rawValue)
    XCTAssertEqual(attributes["workspace_tab.id"] as? String, "tab-1")
    XCTAssertEqual(attributes["pane.id"] as? String, paneID.rawValue)
    XCTAssertEqual(attributes["pane.kind"] as? String, PaneKind.terminal.rawValue)
    XCTAssertEqual(resolved.attributes["cwd.source"] as? String, "nvim_plugin")
    XCTAssertEqual(resolved.attributes["cwd.local.resolved"] as? Bool, true)
    XCTAssertEqual(resolved.attributes["cwd.remote.resolved"] as? Bool, false)
    XCTAssertEqual(selected.attributes["provider.kind"] as? String, "nvim")
    XCTAssertEqual(selected.attributes["provider.status"] as? String, "available")
    XCTAssertEqual(selected.attributes["provider.capability.0"] as? String, "report_local_cwd")
    XCTAssertEqual(skipped.attributes["provider.status"] as? String, "available")
    XCTAssertEqual(skipped.attributes["diagnostic.code"] as? String, "provider_not_selected")
    XCTAssertFalse(lines.joined.contains("/private/secret-project"))
    XCTAssertFalse(lines.joined.contains("/private/other-secret"))
    XCTAssertFalse(lines.joined.contains("%99"))
  }

  func testTerminalContextTraceRecordsStaleAndInvalidProvidersWithoutRawDetails() throws {
    let lines = TraceTestLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in }
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        focusedFilePath: "/Users/asyl/secret-token.txt",
        workingDirectory: "relative/path-with-token",
        toolContext: TerminalToolContextSnapshot(
          providerKind: .nvimPlugin,
          displayName: "Bearer raw-helper-token",
          displayDetails: ["command output with secret"]
        ),
        capabilities: [.reportFocusedFile, .reportLocalCWD]
      ),
      for: paneID
    )
    runtime.recordTmuxTerminalContextProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .stale,
        activePaneID: "raw-pane-id",
        activePaneCWD: "/Users/asyl/stale-secret",
        capabilities: [.reportActivePane],
        unavailableReasons: [.staleContext]
      ),
      for: paneID
    )

    _ = runtime.currentActionContext()

    let record = try Self.parseTraceObject(from: lines.lines, named: "terminal.context.resolve")
    let events = try Self.traceEvents(in: record)
    let stale = try XCTUnwrap(
      events.first(named: "terminal.context.provider_stale", providerKind: "tmux"))
    let invalid = try XCTUnwrap(
      events.first(named: "terminal.context.provider_invalid", providerKind: "nvim"))

    XCTAssertEqual(stale.attributes["diagnostic.code"] as? String, "stale_context")
    XCTAssertEqual(stale.attributes["provider.capability.0"] as? String, "report_active_pane")
    XCTAssertEqual(invalid.attributes["diagnostic.code"] as? String, "invalid_context")
    XCTAssertEqual(invalid.attributes["provider.capability.0"] as? String, "report_focused_file")
    XCTAssertFalse(lines.joined.contains("relative/path-with-token"))
    XCTAssertFalse(lines.joined.contains("/Users/asyl/secret-token.txt"))
    XCTAssertFalse(lines.joined.contains("Bearer raw-helper-token"))
    XCTAssertFalse(lines.joined.contains("command output with secret"))
    XCTAssertFalse(lines.joined.contains("raw-pane-id"))
    XCTAssertFalse(lines.joined.contains("/Users/asyl/stale-secret"))
  }

  func testTerminalContextTraceRecordsExactNvimStaleEventName() throws {
    let lines = TraceTestLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in }
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/Users/asyl/raw-nvim-cwd",
        instanceID: "nvim-raw-instance",
        lastSeenAt: Date(timeIntervalSince1970: 1),
        staleAfter: 1,
        capabilities: [.reportLocalCWD]
      ),
      for: paneID
    )

    _ = runtime.currentActionContext()

    let record = try Self.parseTraceObject(from: lines.lines, named: "terminal.context.resolve")
    let events = try Self.traceEvents(in: record)
    let stale = try XCTUnwrap(events.first(named: "terminal.context.nvim.stale"))

    XCTAssertEqual(stale.attributes["provider.kind"] as? String, "nvim")
    XCTAssertEqual(stale.attributes["provider.status"] as? String, "stale")
    XCTAssertEqual(stale.attributes["diagnostic.code"] as? String, "stale_context")
    XCTAssertFalse(lines.joined.contains("/Users/asyl/raw-nvim-cwd"))
    XCTAssertFalse(lines.joined.contains("nvim-raw-instance"))
  }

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

  private static func commandRoutingWithUnavailableCopyAction() throws -> CommandRoutingRuntime {
    try CommandRoutingLaunchBootstrap.runtime(
      configuration: nil,
      shellActions: unavailableCopyActionShellActions()
    )
  }

  private static func unavailableCopyActionShellActions() -> ShellActionHandlers {
    ShellActionHandlers(
      openCommandPalette: { _ in
        .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
      },
      copyActionContext: { _ in
        .unavailable(
          ActionUnavailable(
            reason: "Action context copying is not available yet.",
            diagnosticCode: "missing_action_context_copy"
          ))
      }
    )
  }

  private static func parseTraceObject(
    from lines: [String],
    named name: String
  ) throws -> [String: Any] {
    guard let line = lines.first(where: { $0.contains("\"name\":\"\(name)\"") }) else {
      throw RuntimeLaunchTraceParseError.missingTraceLine(name: name)
    }
    return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
  }

  private static func traceEvents(in record: [String: Any]) throws -> [TraceEventObject] {
    let events = try XCTUnwrap(record["events"] as? [[String: Any]])
    return events.map { event in
      TraceEventObject(
        name: event["name"] as? String,
        attributes: event["attributes"] as? [String: Any] ?? [:]
      )
    }
  }
}

private enum RuntimeLaunchTraceParseError: Error {
  case missingTraceLine(name: String)
}

private enum TraceStubFailure: Error {
  case generic
}

private struct TraceEventObject {
  let name: String?
  let attributes: [String: Any]
}

extension Array where Element == TraceEventObject {
  fileprivate func first(named name: String, providerKind: String? = nil) -> TraceEventObject? {
    first {
      $0.name == name
        && (providerKind == nil || $0.attributes["provider.kind"] as? String == providerKind)
    }
  }
}

private final class TraceTestLineSink: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String] = []

  var lines: [String] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }

  func enqueue(_ line: String) {
    lock.lock()
    storage.append(line)
    lock.unlock()
  }

  var joined: String {
    lines.joined(separator: "\n")
  }
}

private final class TraceRecordingNvimRPCClient: NvimRPCClient, @unchecked Sendable {
  private(set) var requests: [NvimRPCOpenFileRequest] = []
  private(set) var navigationRequests: [NvimRPCNavigationRequest] = []

  func openFile(_ request: NvimRPCOpenFileRequest) -> Result<Void, NvimRPCOpenFileFailure> {
    requests.append(request)
    return .success(())
  }

  func navigate(_ request: NvimRPCNavigationRequest)
    -> Result<NvimRPCNavigationOutcome, NvimRPCNavigationFailure>
  {
    navigationRequests.append(request)
    return .success(.handled)
  }
}
